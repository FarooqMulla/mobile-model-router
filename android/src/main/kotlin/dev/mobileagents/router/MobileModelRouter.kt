package dev.mobileagents.router

enum class ModelExecutionTarget(val wireName: String) {
    ON_DEVICE_SLM("on_device_slm"),
    CLOUD_FRONTIER_LLM("cloud_frontier_llm")
}

enum class ModelRoutingReason(val wireName: String) {
    STRICT_PRIVACY_LOCAL_ONLY("strict_privacy_local_only"),
    OFFLINE_MODE("offline_mode"),
    THERMAL_OR_BATTERY_CLOUD_OFFLOAD("thermal_or_battery_cloud_offload"),
    COMPLEX_TASK_REQUIRES_CLOUD("complex_task_requires_cloud"),
    LOW_LATENCY_LOCAL_FIT("low_latency_local_fit"),
    FALLBACK_AFTER_PRIMARY_FAILURE("fallback_after_primary_failure")
}

data class DeviceEnvironmentSignal(
    val isOnline: Boolean = true,
    val batteryPercent: Int = 80,
    val isThermalSeriousOrCritical: Boolean = false,
    val onDeviceSLMAvailable: Boolean = true
)

data class PromptRoutingRequest(
    val prompt: String,
    val estimatedTokens: Int = 256,
    val toolCount: Int = 1,
    val requiresDeepReasoning: Boolean = false,
    val strictLocalOnly: Boolean = false
)

sealed class MobileModelRouterException(message: String) : RuntimeException(message) {
    class NoAvailableExecutionTarget(val reason: String) :
        MobileModelRouterException("No available execution target: $reason")
    class BothPrimaryAndFallbackFailed :
        MobileModelRouterException("Both primary and fallback model backends failed")
}

data class RedactedPromptBundle(
    val sanitizedText: String,
    val tokenMap: Map<String, String>
) {
    fun rehydrate(responseText: String): String {
        var output = responseText
        for ((token, original) in tokenMap) {
            output = output.replace(token, original)
        }
        return output
    }
}

class ReversiblePIIVault {
    private val patterns = listOf(
        "EMAIL" to Regex("[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}"),
        "SSN" to Regex("\\b\\d{3}-\\d{2}-\\d{4}\\b")
    )

    fun redact(input: String): RedactedPromptBundle {
        var working = input
        val map = linkedMapOf<String, String>()

        for ((label, regex) in patterns) {
            var index = 1
            while (true) {
                val match = regex.find(working) ?: break
                val placeholder = "[PII_${label}_$index]"
                map[placeholder] = match.value
                working = working.replaceRange(match.range, placeholder)
                index += 1
            }
        }
        return RedactedPromptBundle(working, map)
    }
}

data class RoutingDecision(
    val primaryTarget: ModelExecutionTarget,
    val fallbackTarget: ModelExecutionTarget?,
    val reason: ModelRoutingReason
)

data class RoutedModelResponse(
    val targetUsed: ModelExecutionTarget,
    val reason: ModelRoutingReason,
    val promptSentToModel: String,
    val finalRehydratedAnswer: String,
    val piiTokensRedacted: Int
)

interface RoutedModelBackend {
    val target: ModelExecutionTarget
    fun generate(prompt: String): String
}

class DeterministicModelBackend(
    override val target: ModelExecutionTarget,
    private val shouldFail: Boolean = false
) : RoutedModelBackend {
    override fun generate(prompt: String): String {
        if (shouldFail) {
            throw MobileModelRouterException.BothPrimaryAndFallbackFailed()
        }
        return "[${target.wireName}] Processed: $prompt"
    }
}

class UnifiedMobileModelRouter(
    private val onDeviceBackend: RoutedModelBackend = DeterministicModelBackend(ModelExecutionTarget.ON_DEVICE_SLM),
    private val cloudBackend: RoutedModelBackend = DeterministicModelBackend(ModelExecutionTarget.CLOUD_FRONTIER_LLM),
    private val piiVault: ReversiblePIIVault = ReversiblePIIVault(),
    val maxOnDeviceTokenThreshold: Int = 2048,
    val maxOnDeviceToolThreshold: Int = 3
) {
    fun decideRoute(
        request: PromptRoutingRequest,
        signal: DeviceEnvironmentSignal
    ): RoutingDecision {
        if (request.strictLocalOnly) {
            if (!signal.onDeviceSLMAvailable) {
                throw MobileModelRouterException.NoAvailableExecutionTarget(
                    "strictLocalOnly requested but on-device SLM is unavailable"
                )
            }
            return RoutingDecision(
                primaryTarget = ModelExecutionTarget.ON_DEVICE_SLM,
                fallbackTarget = null,
                reason = ModelRoutingReason.STRICT_PRIVACY_LOCAL_ONLY
            )
        }

        if (!signal.isOnline) {
            if (!signal.onDeviceSLMAvailable) {
                throw MobileModelRouterException.NoAvailableExecutionTarget(
                    "Device is offline and on-device SLM is unavailable"
                )
            }
            return RoutingDecision(
                primaryTarget = ModelExecutionTarget.ON_DEVICE_SLM,
                fallbackTarget = null,
                reason = ModelRoutingReason.OFFLINE_MODE
            )
        }

        if (signal.isThermalSeriousOrCritical || signal.batteryPercent < 15) {
            return RoutingDecision(
                primaryTarget = ModelExecutionTarget.CLOUD_FRONTIER_LLM,
                fallbackTarget = if (signal.onDeviceSLMAvailable) ModelExecutionTarget.ON_DEVICE_SLM else null,
                reason = ModelRoutingReason.THERMAL_OR_BATTERY_CLOUD_OFFLOAD
            )
        }

        val isComplex = request.requiresDeepReasoning ||
                request.estimatedTokens > maxOnDeviceTokenThreshold ||
                request.toolCount > maxOnDeviceToolThreshold

        if (isComplex || !signal.onDeviceSLMAvailable) {
            return RoutingDecision(
                primaryTarget = ModelExecutionTarget.CLOUD_FRONTIER_LLM,
                fallbackTarget = if (signal.onDeviceSLMAvailable) ModelExecutionTarget.ON_DEVICE_SLM else null,
                reason = ModelRoutingReason.COMPLEX_TASK_REQUIRES_CLOUD
            )
        }

        return RoutingDecision(
            primaryTarget = ModelExecutionTarget.ON_DEVICE_SLM,
            fallbackTarget = ModelExecutionTarget.CLOUD_FRONTIER_LLM,
            reason = ModelRoutingReason.LOW_LATENCY_LOCAL_FIT
        )
    }

    fun routeAndExecute(
        request: PromptRoutingRequest,
        signal: DeviceEnvironmentSignal = DeviceEnvironmentSignal()
    ): RoutedModelResponse {
        val decision = decideRoute(request, signal)
        return try {
            invoke(decision.primaryTarget, decision.reason, request.prompt)
        } catch (e: Exception) {
            val fallback = decision.fallbackTarget ?: throw e
            invoke(fallback, ModelRoutingReason.FALLBACK_AFTER_PRIMARY_FAILURE, request.prompt)
        }
    }

    private fun invoke(
        target: ModelExecutionTarget,
        reason: ModelRoutingReason,
        rawPrompt: String
    ): RoutedModelResponse {
        return when (target) {
            ModelExecutionTarget.ON_DEVICE_SLM -> {
                val answer = onDeviceBackend.generate(rawPrompt)
                RoutedModelResponse(
                    targetUsed = ModelExecutionTarget.ON_DEVICE_SLM,
                    reason = reason,
                    promptSentToModel = rawPrompt,
                    finalRehydratedAnswer = answer,
                    piiTokensRedacted = 0
                )
            }
            ModelExecutionTarget.CLOUD_FRONTIER_LLM -> {
                val bundle = piiVault.redact(rawPrompt)
                val rawAnswer = cloudBackend.generate(bundle.sanitizedText)
                val rehydrated = bundle.rehydrate(rawAnswer)
                RoutedModelResponse(
                    targetUsed = ModelExecutionTarget.CLOUD_FRONTIER_LLM,
                    reason = reason,
                    promptSentToModel = bundle.sanitizedText,
                    finalRehydratedAnswer = rehydrated,
                    piiTokensRedacted = bundle.tokenMap.size
                )
            }
        }
    }
}

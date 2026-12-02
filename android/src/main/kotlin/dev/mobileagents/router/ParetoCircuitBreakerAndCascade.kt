package dev.mobileagents.router

/**
 * Rolling latency and failure circuit-breaker tracker for each execution target.
 */
class EndpointCircuitBreaker(val failureThreshold: Int = 3) {
    private val consecutiveFailures = mutableMapOf<ModelExecutionTarget, Int>()
    private val ewmaLatencyMs = mutableMapOf<ModelExecutionTarget, Double>()

    fun recordSuccess(target: ModelExecutionTarget, latencyMs: Double) {
        consecutiveFailures[target] = 0
        val prev = ewmaLatencyMs[target] ?: latencyMs
        ewmaLatencyMs[target] = (prev * 0.7) + (latencyMs * 0.3)
    }

    fun recordFailure(target: ModelExecutionTarget) {
        consecutiveFailures[target] = (consecutiveFailures[target] ?: 0) + 1
    }

    fun isTripped(target: ModelExecutionTarget): Boolean =
        (consecutiveFailures[target] ?: 0) >= failureThreshold

    fun estimatedLatencyMs(target: ModelExecutionTarget): Double =
        ewmaLatencyMs[target] ?: 0.0
}

/**
 * Evaluates whether a fast local SLM draft response has sufficient confidence to return immediately,
 * or whether the router should cascade up to the cloud frontier model.
 */
class SpeculativeConfidenceCascade(val minimumLocalConfidence: Double = 0.78) {
    data class CascadeResolution(
        val finalTarget: ModelExecutionTarget,
        val usedLocalDraftDirectly: Boolean,
        val reason: String
    )

    fun evaluateDraft(
        localDraftConfidence: Double,
        strictLocalOnly: Boolean,
        isOnline: Boolean
    ): CascadeResolution {
        if (localDraftConfidence >= minimumLocalConfidence) {
            return CascadeResolution(
                finalTarget = ModelExecutionTarget.ON_DEVICE_SLM,
                usedLocalDraftDirectly = true,
                reason = "Local SLM draft confidence ($localDraftConfidence) met threshold ($minimumLocalConfidence)."
            )
        }
        if (strictLocalOnly) {
            return CascadeResolution(
                finalTarget = ModelExecutionTarget.ON_DEVICE_SLM,
                usedLocalDraftDirectly = true,
                reason = "Low confidence draft retained on-device due to strict PII boundary."
            )
        }
        if (!isOnline) {
            return CascadeResolution(
                finalTarget = ModelExecutionTarget.ON_DEVICE_SLM,
                usedLocalDraftDirectly = true,
                reason = "Device is offline; returning best-effort local SLM draft."
            )
        }
        return CascadeResolution(
            finalTarget = ModelExecutionTarget.CLOUD_FRONTIER_LLM,
            usedLocalDraftDirectly = false,
            reason = "Local draft confidence ($localDraftConfidence) below $minimumLocalConfidence; escalating to cloud frontier."
        )
    }
}

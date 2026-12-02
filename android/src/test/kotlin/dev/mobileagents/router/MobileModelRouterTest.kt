package dev.mobileagents.router

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class MobileModelRouterTest {

    @Test
    fun routesSimpleTaskToOnDeviceSLM() {
        val router = UnifiedMobileModelRouter()
        val response = router.routeAndExecute(
            request = PromptRoutingRequest(
                prompt = "Set an alarm for 7:00 AM",
                estimatedTokens = 64,
                toolCount = 1,
                requiresDeepReasoning = false
            ),
            signal = DeviceEnvironmentSignal(isOnline = true, batteryPercent = 90)
        )

        assertEquals(ModelExecutionTarget.ON_DEVICE_SLM, response.targetUsed)
        assertEquals(ModelRoutingReason.LOW_LATENCY_LOCAL_FIT, response.reason)
        assertEquals(0, response.piiTokensRedacted)
    }

    @Test
    fun redactsPIIForCloudAndRehydratesResponse() {
        val router = UnifiedMobileModelRouter()
        val response = router.routeAndExecute(
            request = PromptRoutingRequest(
                prompt = "Draft a multi-party contract for alex@contoso.com with SSN 123-45-6789",
                estimatedTokens = 4096,
                toolCount = 5,
                requiresDeepReasoning = true
            ),
            signal = DeviceEnvironmentSignal(isOnline = true, batteryPercent = 80)
        )

        assertEquals(ModelExecutionTarget.CLOUD_FRONTIER_LLM, response.targetUsed)
        assertEquals(ModelRoutingReason.COMPLEX_TASK_REQUIRES_CLOUD, response.reason)
        assertEquals(2, response.piiTokensRedacted)
        assertFalse(response.promptSentToModel.contains("alex@contoso.com"))
        assertFalse(response.promptSentToModel.contains("123-45-6789"))
        assertTrue(response.promptSentToModel.contains("[PII_EMAIL_1]"))
        assertTrue(response.promptSentToModel.contains("[PII_SSN_1]"))
        assertTrue(response.finalRehydratedAnswer.contains("alex@contoso.com"))
        assertTrue(response.finalRehydratedAnswer.contains("123-45-6789"))
    }

    @Test
    fun thermalOffloadAndFallbackCascade() {
        val routerWithFailingOnDevice = UnifiedMobileModelRouter(
            onDeviceBackend = DeterministicModelBackend(ModelExecutionTarget.ON_DEVICE_SLM, shouldFail = true),
            cloudBackend = DeterministicModelBackend(ModelExecutionTarget.CLOUD_FRONTIER_LLM, shouldFail = false)
        )

        val cascaded = routerWithFailingOnDevice.routeAndExecute(
            request = PromptRoutingRequest(prompt = "Quick note for sarah@example.org"),
            signal = DeviceEnvironmentSignal(isOnline = true, batteryPercent = 85)
        )
        assertEquals(ModelExecutionTarget.CLOUD_FRONTIER_LLM, cascaded.targetUsed)
        assertEquals(ModelRoutingReason.FALLBACK_AFTER_PRIMARY_FAILURE, cascaded.reason)
        assertEquals(1, cascaded.piiTokensRedacted)

        val decision = routerWithFailingOnDevice.decideRoute(
            request = PromptRoutingRequest(prompt = "Summarize note"),
            signal = DeviceEnvironmentSignal(isOnline = true, batteryPercent = 80, isThermalSeriousOrCritical = true)
        )
        assertEquals(ModelExecutionTarget.CLOUD_FRONTIER_LLM, decision.primaryTarget)
        assertEquals(ModelRoutingReason.THERMAL_OR_BATTERY_CLOUD_OFFLOAD, decision.reason)
    }

    @Test
    fun tracksCircuitBreakerAndSpeculativeCascade() {
        val breaker = EndpointCircuitBreaker(failureThreshold = 2)
        breaker.recordSuccess(ModelExecutionTarget.ON_DEVICE_SLM, latencyMs = 40.0)
        assertFalse(breaker.isTripped(ModelExecutionTarget.ON_DEVICE_SLM))

        breaker.recordFailure(ModelExecutionTarget.CLOUD_FRONTIER_LLM)
        breaker.recordFailure(ModelExecutionTarget.CLOUD_FRONTIER_LLM)
        assertTrue(breaker.isTripped(ModelExecutionTarget.CLOUD_FRONTIER_LLM))

        val cascade = SpeculativeConfidenceCascade(minimumLocalConfidence = 0.80)
        val highConf = cascade.evaluateDraft(localDraftConfidence = 0.91, strictLocalOnly = false, isOnline = true)
        assertEquals(ModelExecutionTarget.ON_DEVICE_SLM, highConf.finalTarget)
        assertTrue(highConf.usedLocalDraftDirectly)

        val lowConfEscalated = cascade.evaluateDraft(localDraftConfidence = 0.52, strictLocalOnly = false, isOnline = true)
        assertEquals(ModelExecutionTarget.CLOUD_FRONTIER_LLM, lowConfEscalated.finalTarget)
        assertFalse(lowConfEscalated.usedLocalDraftDirectly)
    }
}

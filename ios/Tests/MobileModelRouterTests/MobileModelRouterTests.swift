import Testing
@testable import MobileModelRouter

@Suite("MobileModelRouter Tests")
struct MobileModelRouterTests {

    @Test("Routes short low-complexity tasks to On-Device SLM with zero network egress")
    func routesSimpleTaskToOnDeviceSLM() async throws {
        let router = UnifiedMobileModelRouter()
        let response = try await router.routeAndExecute(
            request: PromptRoutingRequest(
                prompt: "Set an alarm for 7:00 AM",
                estimatedTokens: 64,
                toolCount: 1,
                requiresDeepReasoning: false
            ),
            signal: DeviceEnvironmentSignal(isOnline: true, batteryPercent: 90)
        )

        #expect(response.targetUsed == .onDeviceSLM)
        #expect(response.reason == .lowLatencyLocalFit)
        #expect(response.piiTokensRedacted == 0)
    }

    @Test("Redacts PII via ReversiblePIIVault before Cloud dispatch and rehydrates response")
    func redactsPIIForCloudAndRehydratesResponse() async throws {
        let router = UnifiedMobileModelRouter()
        let response = try await router.routeAndExecute(
            request: PromptRoutingRequest(
                prompt: "Draft a multi-party contract for alex@contoso.com with SSN 123-45-6789",
                estimatedTokens: 4096,
                toolCount: 5,
                requiresDeepReasoning: true
            ),
            signal: DeviceEnvironmentSignal(isOnline: true, batteryPercent: 80)
        )

        #expect(response.targetUsed == .cloudFrontierLLM)
        #expect(response.reason == .complexTaskRequiresCloud)
        #expect(response.piiTokensRedacted == 2)
        // Cloud never received raw email or SSN
        #expect(!response.promptSentToModel.contains("alex@contoso.com"))
        #expect(!response.promptSentToModel.contains("123-45-6789"))
        #expect(response.promptSentToModel.contains("[PII_EMAIL_1]"))
        #expect(response.promptSentToModel.contains("[PII_SSN_1]"))
        // Final response rehydrated original values locally
        #expect(response.finalRehydratedAnswer.contains("alex@contoso.com"))
        #expect(response.finalRehydratedAnswer.contains("123-45-6789"))
    }

    @Test("Offloads to Cloud under serious thermal state and cascades to fallback on primary failure")
    func thermalOffloadAndFallbackCascade() async throws {
        let routerWithFailingOnDevice = UnifiedMobileModelRouter(
            onDeviceBackend: DeterministicModelBackend(target: .onDeviceSLM, shouldFail: true),
            cloudBackend: DeterministicModelBackend(target: .cloudFrontierLLM, shouldFail: false)
        )

        let cascaded = try await routerWithFailingOnDevice.routeAndExecute(
            request: PromptRoutingRequest(prompt: "Quick note for sarah@example.org"),
            signal: DeviceEnvironmentSignal(isOnline: true, batteryPercent: 85)
        )
        #expect(cascaded.targetUsed == .cloudFrontierLLM)
        #expect(cascaded.reason == .fallbackAfterPrimaryFailure)
        #expect(cascaded.piiTokensRedacted == 1)

        // Thermal offload check
        let decision = try routerWithFailingOnDevice.decideRoute(
            request: PromptRoutingRequest(prompt: "Summarize note"),
            signal: DeviceEnvironmentSignal(isOnline: true, batteryPercent: 80, isThermalSeriousOrCritical: true)
        )
        #expect(decision.primaryTarget == .cloudFrontierLLM)
        #expect(decision.reason == .thermalOrBatteryCloudOffload)
    }

    @Test("Tracks EWMA circuit breaker state and evaluates speculative confidence cascade")
    func tracksCircuitBreakerAndSpeculativeCascade() async {
        let breaker = EndpointCircuitBreaker(failureThreshold: 2)
        await breaker.recordSuccess(target: .onDeviceSLM, latencyMs: 40.0)
        #expect(await breaker.isTripped(target: .onDeviceSLM) == false)

        await breaker.recordFailure(target: .cloudFrontierLLM)
        await breaker.recordFailure(target: .cloudFrontierLLM)
        #expect(await breaker.isTripped(target: .cloudFrontierLLM) == true)

        let cascade = SpeculativeConfidenceCascade(minimumLocalConfidence: 0.80)
        let highConf = cascade.evaluateDraft(localDraftConfidence: 0.91, strictLocalOnly: false, isOnline: true)
        #expect(highConf.finalTarget == .onDeviceSLM)
        #expect(highConf.usedLocalDraftDirectly == true)

        let lowConfEscalated = cascade.evaluateDraft(localDraftConfidence: 0.52, strictLocalOnly: false, isOnline: true)
        #expect(lowConfEscalated.finalTarget == .cloudFrontierLLM)
        #expect(lowConfEscalated.usedLocalDraftDirectly == false)
    }
}

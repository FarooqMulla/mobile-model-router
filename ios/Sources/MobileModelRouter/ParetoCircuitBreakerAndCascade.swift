import Foundation

/// Rolling latency and failure circuit-breaker tracker for each execution target.
public actor EndpointCircuitBreaker {
    private var consecutiveFailures: [ModelExecutionTarget: Int] = [:]
    private var ewmaLatencyMs: [ModelExecutionTarget: Double] = [:]
    public let failureThreshold: Int

    public init(failureThreshold: Int = 3) {
        self.failureThreshold = failureThreshold
    }

    public func recordSuccess(target: ModelExecutionTarget, latencyMs: Double) {
        consecutiveFailures[target] = 0
        let prev = ewmaLatencyMs[target] ?? latencyMs
        ewmaLatencyMs[target] = (prev * 0.7) + (latencyMs * 0.3)
    }

    public func recordFailure(target: ModelExecutionTarget) {
        consecutiveFailures[target, default: 0] += 1
    }

    public func isTripped(target: ModelExecutionTarget) -> Bool {
        (consecutiveFailures[target] ?? 0) >= failureThreshold
    }

    public func estimatedLatencyMs(for target: ModelExecutionTarget) -> Double {
        ewmaLatencyMs[target] ?? 0.0
    }
}

/// Evaluates whether a fast local SLM draft response has sufficient confidence to return immediately,
/// or whether the router should cascade up to the cloud frontier model.
public struct SpeculativeConfidenceCascade: Sendable {
    public let minimumLocalConfidence: Double

    public init(minimumLocalConfidence: Double = 0.78) {
        self.minimumLocalConfidence = minimumLocalConfidence
    }

    public struct CascadeResolution: Sendable, Equatable {
        public let finalTarget: ModelExecutionTarget
        public let usedLocalDraftDirectly: Bool
        public let reason: String
    }

    public func evaluateDraft(
        localDraftConfidence: Double,
        strictLocalOnly: Bool,
        isOnline: Bool
    ) -> CascadeResolution {
        if localDraftConfidence >= minimumLocalConfidence {
            return CascadeResolution(
                finalTarget: .onDeviceSLM,
                usedLocalDraftDirectly: true,
                reason: "Local SLM draft confidence (\(localDraftConfidence)) met threshold (\(minimumLocalConfidence))."
            )
        }
        if strictLocalOnly {
            return CascadeResolution(
                finalTarget: .onDeviceSLM,
                usedLocalDraftDirectly: true,
                reason: "Low confidence draft retained on-device due to strict PII boundary."
            )
        }
        guard isOnline else {
            return CascadeResolution(
                finalTarget: .onDeviceSLM,
                usedLocalDraftDirectly: true,
                reason: "Device is offline; returning best-effort local SLM draft."
            )
        }
        return CascadeResolution(
            finalTarget: .cloudFrontierLLM,
            usedLocalDraftDirectly: false,
            reason: "Local draft confidence (\(localDraftConfidence)) below \(minimumLocalConfidence); escalating to cloud frontier."
        )
    }
}

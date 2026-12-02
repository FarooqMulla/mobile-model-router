import Foundation

// MARK: - Routing Targets, Signals & Reasons

public enum ModelExecutionTarget: String, Sendable, Codable, Equatable {
    case onDeviceSLM = "on_device_slm"
    case cloudFrontierLLM = "cloud_frontier_llm"
}

public enum ModelRoutingReason: String, Sendable, Codable, Equatable {
    case strictPrivacyLocalOnly = "strict_privacy_local_only"
    case offlineMode = "offline_mode"
    case thermalOrBatteryCloudOffload = "thermal_or_battery_cloud_offload"
    case complexTaskRequiresCloud = "complex_task_requires_cloud"
    case lowLatencyLocalFit = "low_latency_local_fit"
    case fallbackAfterPrimaryFailure = "fallback_after_primary_failure"
}

public struct DeviceEnvironmentSignal: Sendable, Codable, Equatable {
    public let isOnline: Bool
    public let batteryPercent: Int
    public let isThermalSeriousOrCritical: Bool
    public let onDeviceSLMAvailable: Bool

    public init(
        isOnline: Bool = true,
        batteryPercent: Int = 80,
        isThermalSeriousOrCritical: Bool = false,
        onDeviceSLMAvailable: Bool = true
    ) {
        self.isOnline = isOnline
        self.batteryPercent = batteryPercent
        self.isThermalSeriousOrCritical = isThermalSeriousOrCritical
        self.onDeviceSLMAvailable = onDeviceSLMAvailable
    }
}

public struct PromptRoutingRequest: Sendable, Codable, Equatable {
    public let prompt: String
    public let estimatedTokens: Int
    public let toolCount: Int
    public let requiresDeepReasoning: Bool
    public let strictLocalOnly: Bool

    public init(
        prompt: String,
        estimatedTokens: Int = 256,
        toolCount: Int = 1,
        requiresDeepReasoning: Bool = false,
        strictLocalOnly: Bool = false
    ) {
        self.prompt = prompt
        self.estimatedTokens = estimatedTokens
        self.toolCount = toolCount
        self.requiresDeepReasoning = requiresDeepReasoning
        self.strictLocalOnly = strictLocalOnly
    }
}

public enum MobileModelRouterError: Error, Sendable, Equatable {
    case noAvailableExecutionTarget(reason: String)
    case bothPrimaryAndFallbackFailed
}

// MARK: - Reversible PII Vault (Zero-PII Cloud Dispatch)

public struct RedactedPromptBundle: Sendable, Equatable {
    public let sanitizedText: String
    public let tokenMap: [String: String]

    public func rehydrate(_ responseText: String) -> String {
        var output = responseText
        for (token, original) in tokenMap {
            output = output.replacingOccurrences(of: token, with: original)
        }
        return output
    }
}

public struct ReversiblePIIVault: Sendable {
    public init() {}

    public func redact(_ input: String) -> RedactedPromptBundle {
        var working = input
        var map: [String: String] = [:]

        let patterns: [(String, String)] = [
            ("EMAIL", "[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}"),
            ("SSN", "\\b\\d{3}-\\d{2}-\\d{4}\\b")
        ]

        for (label, pattern) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            var index = 1
            while true {
                let nsRange = NSRange(working.startIndex..<working.endIndex, in: working)
                guard let match = regex.firstMatch(in: working, range: nsRange),
                      let swiftRange = Range(match.range, in: working) else {
                    break
                }
                let matchedValue = String(working[swiftRange])
                let placeholder = "[PII_\(label)_\(index)]"
                map[placeholder] = matchedValue
                working.replaceSubrange(swiftRange, with: placeholder)
                index += 1
            }
        }
        return RedactedPromptBundle(sanitizedText: working, tokenMap: map)
    }
}

// MARK: - Unified On-Device + Cloud Model Router

public struct RoutingDecision: Sendable, Equatable {
    public let primaryTarget: ModelExecutionTarget
    public let fallbackTarget: ModelExecutionTarget?
    public let reason: ModelRoutingReason
}

public struct RoutedModelResponse: Sendable, Equatable {
    public let targetUsed: ModelExecutionTarget
    public let reason: ModelRoutingReason
    public let promptSentToModel: String
    public let finalRehydratedAnswer: String
    public let piiTokensRedacted: Int
}

public protocol RoutedModelBackend: Sendable {
    var target: ModelExecutionTarget { get }
    func generate(prompt: String) async throws -> String
}

public struct DeterministicModelBackend: RoutedModelBackend {
    public let target: ModelExecutionTarget
    public let shouldFail: Bool

    public init(target: ModelExecutionTarget, shouldFail: Bool = false) {
        self.target = target
        self.shouldFail = shouldFail
    }

    public func generate(prompt: String) async throws -> String {
        if shouldFail {
            throw MobileModelRouterError.bothPrimaryAndFallbackFailed
        }
        return "[\(target.rawValue)] Processed: \(prompt)"
    }
}

public final class UnifiedMobileModelRouter: Sendable {
    private let onDeviceBackend: any RoutedModelBackend
    private let cloudBackend: any RoutedModelBackend
    private let piiVault: ReversiblePIIVault
    public let maxOnDeviceTokenThreshold: Int
    public let maxOnDeviceToolThreshold: Int

    public init(
        onDeviceBackend: any RoutedModelBackend = DeterministicModelBackend(target: .onDeviceSLM),
        cloudBackend: any RoutedModelBackend = DeterministicModelBackend(target: .cloudFrontierLLM),
        piiVault: ReversiblePIIVault = ReversiblePIIVault(),
        maxOnDeviceTokenThreshold: Int = 2048,
        maxOnDeviceToolThreshold: Int = 3
    ) {
        self.onDeviceBackend = onDeviceBackend
        self.cloudBackend = cloudBackend
        self.piiVault = piiVault
        self.maxOnDeviceTokenThreshold = maxOnDeviceTokenThreshold
        self.maxOnDeviceToolThreshold = maxOnDeviceToolThreshold
    }

    public func decideRoute(
        request: PromptRoutingRequest,
        signal: DeviceEnvironmentSignal
    ) throws -> RoutingDecision {
        if request.strictLocalOnly {
            guard signal.onDeviceSLMAvailable else {
                throw MobileModelRouterError.noAvailableExecutionTarget(
                    reason: "strictLocalOnly requested but on-device SLM is unavailable"
                )
            }
            return RoutingDecision(
                primaryTarget: .onDeviceSLM,
                fallbackTarget: nil,
                reason: .strictPrivacyLocalOnly
            )
        }

        if !signal.isOnline {
            guard signal.onDeviceSLMAvailable else {
                throw MobileModelRouterError.noAvailableExecutionTarget(
                    reason: "Device is offline and on-device SLM is unavailable"
                )
            }
            return RoutingDecision(
                primaryTarget: .onDeviceSLM,
                fallbackTarget: nil,
                reason: .offlineMode
            )
        }

        if signal.isThermalSeriousOrCritical || signal.batteryPercent < 15 {
            return RoutingDecision(
                primaryTarget: .cloudFrontierLLM,
                fallbackTarget: signal.onDeviceSLMAvailable ? .onDeviceSLM : nil,
                reason: .thermalOrBatteryCloudOffload
            )
        }

        let isComplex = request.requiresDeepReasoning ||
                        request.estimatedTokens > maxOnDeviceTokenThreshold ||
                        request.toolCount > maxOnDeviceToolThreshold

        if isComplex || !signal.onDeviceSLMAvailable {
            return RoutingDecision(
                primaryTarget: .cloudFrontierLLM,
                fallbackTarget: signal.onDeviceSLMAvailable ? .onDeviceSLM : nil,
                reason: .complexTaskRequiresCloud
            )
        }

        return RoutingDecision(
            primaryTarget: .onDeviceSLM,
            fallbackTarget: .cloudFrontierLLM,
            reason: .lowLatencyLocalFit
        )
    }

    public func routeAndExecute(
        request: PromptRoutingRequest,
        signal: DeviceEnvironmentSignal = DeviceEnvironmentSignal()
    ) async throws -> RoutedModelResponse {
        let decision = try decideRoute(request: request, signal: signal)

        do {
            return try await invoke(
                target: decision.primaryTarget,
                reason: decision.reason,
                rawPrompt: request.prompt
            )
        } catch {
            guard let fallback = decision.fallbackTarget else {
                throw error
            }
            return try await invoke(
                target: fallback,
                reason: .fallbackAfterPrimaryFailure,
                rawPrompt: request.prompt
            )
        }
    }

    private func invoke(
        target: ModelExecutionTarget,
        reason: ModelRoutingReason,
        rawPrompt: String
    ) async throws -> RoutedModelResponse {
        switch target {
        case .onDeviceSLM:
            let answer = try await onDeviceBackend.generate(prompt: rawPrompt)
            return RoutedModelResponse(
                targetUsed: .onDeviceSLM,
                reason: reason,
                promptSentToModel: rawPrompt,
                finalRehydratedAnswer: answer,
                piiTokensRedacted: 0
            )
        case .cloudFrontierLLM:
            let bundle = piiVault.redact(rawPrompt)
            let rawAnswer = try await cloudBackend.generate(prompt: bundle.sanitizedText)
            let rehydrated = bundle.rehydrate(rawAnswer)
            return RoutedModelResponse(
                targetUsed: .cloudFrontierLLM,
                reason: reason,
                promptSentToModel: bundle.sanitizedText,
                finalRehydratedAnswer: rehydrated,
                piiTokensRedacted: bundle.tokenMap.count
            )
        }
    }
}

# MobileModelRouter (`mobile-model-router`)

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE) ![Swift 6](https://img.shields.io/badge/Swift-6-orange.svg) ![Kotlin 2.0](https://img.shields.io/badge/Kotlin-2.0-purple.svg) ![Platforms](https://img.shields.io/badge/platforms-iOS%20%7C%20Android-lightgrey.svg)

> **Unified On-Device + Cloud Model Router & Reversible PII Vault for iOS (Swift 6) & Android (Kotlin):**  
> Dynamically routes mobile agent prompts and tool calls across local SLMs (`FoundationModels`, `MLX`, `Gemini Nano AICore`, `ExecuTorch`) and frontier Cloud LLMs (`Azure OpenAI`, `Claude`, `Gemini`) using 5 live telemetry signals, speculative local-draft confidence cascading, EWMA circuit breaking, and **Reversible PII Token Vaulting** so raw personal identifiers never leave the phone.

> **Status: reference implementation (v0.1.0).** The core logic is plain Swift (Foundation) and plain Kotlin (JVM) with unit tests. Platform integrations such as the on-device model runtimes and the cloud LLM APIs are modeled as types and simulated in the tests; your app connects them to the real system APIs.
>
> **Free and open source:** released under the [MIT License](LICENSE), so you can use it in personal and commercial apps.

---

## Why Mobile Apps Need a Smart On-Device + Cloud Router

Hardcoding an app to use *only* an on-device SLM fails on deep multi-step reasoning or overheating phones; hardcoding it to use *only* a cloud LLM fails offline, leaks PII, and adds unnecessary latency and cost for simple local intents (`"Set an alarm for 7 AM"`).

`MobileModelRouter` evaluates every request against five live mobile signals:

1. **Strict Privacy Gate (`strictLocalOnly`):** Keeps sensitive health/financial/notes tasks 100% on-device.
2. **Connectivity Awareness (`isOnline`):** Automatically routes to the on-device SLM when offline.
3. **Thermal & Battery Offload (`isThermalSeriousOrCritical`, `batteryPercent < 15%`):** Protects the device from overheating or battery drain by offloading generation to the cloud when online.
4. **Complexity & Context Estimation (`estimatedTokens`, `toolCount`, `requiresDeepReasoning`):** Routes simple intents (`<= 2048` tokens, `<= 3` tools) to the on-device SLM and complex orchestration to the cloud frontier model.
5. **Reversible PII Vault (`ReversiblePIIVault`) + Automatic Fallback Cascade:** Before any prompt is sent to the cloud, emails and SSNs are replaced with deterministic placeholders (`[PII_EMAIL_1]`, `[PII_SSN_1]`) and rehydrated locally in the returned response. If the primary backend fails, the router transparently cascades to the fallback target.

---

## How & Why This Is Useful for Mobile (iOS & Android)

| Mobile Constraint / Challenge | Why Single-Model Mobile Apps Fail | How `mobile-model-router` Solves It on iOS & Android |
| :--- | :--- | :--- |
| **Simple Intents vs. Complex Reasoning** | Sending `"Set an alarm for 7 AM"` to a frontier cloud LLM wastes 600ms of cellular latency and cloud API credits; running a 5,000-token contract analysis on a 3B local SLM produces poor quality. | Dynamically routes simple tasks (`<= 2048` tokens, `<= 3` tools) to `on_device_slm` and complex tasks to `cloud_frontier_llm`. |
| **Phone Overheating or Low Battery (`<15%`)** | Running heavy local NPU/GPU inference when the phone is already hot or at 10% battery drains the last percent of charge. | Automatically offloads inference to `cloud_frontier_llm` (`thermal_or_battery_cloud_offload`) when online. |
| **PII Leakage When Escalating to Cloud** | Prompts containing customer emails or SSNs (`123-45-6789`) cannot be sent in cleartext to cloud endpoints. | `ReversiblePIIVault` replaces PII with deterministic placeholders (`[PII_EMAIL_1]`, `[PII_SSN_1]`) before cloud dispatch and rehydrates them locally in the response. |
| **Flaky Endpoints & Uncertain Local Drafts** | A cloud outage or a low-confidence local SLM response degrades UX. | `EndpointCircuitBreaker` tracks EWMA latency and consecutive failures, while `SpeculativeConfidenceCascade` runs a fast local draft and escalates to cloud only when confidence `< 0.78`. |

### Real-World Mobile Use Cases
- **Cost-Optimal Hybrid Assistant:** Resolves 70% of everyday mobile commands on-device for free (`0` cloud tokens, `<50ms` first token) and seamlessly escalates complex multi-tool requests to the cloud with automatic PII redaction.
- **Speculative Local-Draft Cascade:** Generates an instant local SLM draft; if `localDraftConfidence >= 0.78`, returns immediately—otherwise cascades to the frontier cloud model without exposing raw PII.

---

## 1. End-to-End Flow Diagram

```mermaid
%%{init: {'flowchart': {'curve': 'basis', 'nodeSpacing': 38, 'rankSpacing': 46}, 'theme': 'base', 'themeVariables': {'fontFamily': 'system-ui, -apple-system, sans-serif', 'lineColor': '#64748b'}}}%%
flowchart TD
    classDef entry fill:#0f172a,stroke:#38bdf8,stroke-width:2.5px,color:#f8fafc,rx:20,ry:20;
    classDef process fill:#1e293b,stroke:#818cf8,stroke-width:2px,color:#f8fafc,rx:14,ry:14;
    classDef guard fill:#1e1b4b,stroke:#f59e0b,stroke-width:2px,color:#fef3c7,rx:14,ry:14;
    classDef error fill:#3f1d2e,stroke:#f43f5e,stroke-width:2px,color:#ffe4e6,rx:14,ry:14;
    classDef success fill:#064e3b,stroke:#10b981,stroke-width:2.5px,color:#ecfdf5,rx:20,ry:20;

    Req(["📱 PromptRoutingRequest +<br/>DeviceEnvironmentSignal"]):::entry ==> Breaker("⚡ EndpointCircuitBreaker<br/>Check EWMA Latency & Consecutive Failures"):::process
    Breaker ==> Strict{"🔒 strictLocalOnly<br/>OR !isOnline?"}:::guard

    Strict ==>|"Yes"| LocalCheck{"onDeviceSLMAvailable?"}:::guard
    LocalCheck -.->|"No"| NoTarget(["🛑 Throw noAvailableExecutionTarget"]):::error
    LocalCheck ==>|"Yes"| LocalExec("🤖 Execute on On-Device SLM<br/>(Zero Network Egress • Raw Prompt)"):::process

    Strict ==>|"No"| Thermal{"🌡️ Thermal SERIOUS/CRITICAL<br/>OR Battery &lt; 15%?"}:::guard
    Thermal ==>|"Yes (Protect Device)"| Vault("🛡️ ReversiblePIIVault.redact()<br/>alex@contoso.com ──► [PII_EMAIL_1]<br/>123-45-6789 ──► [PII_SSN_1]"):::guard

    Thermal ==>|"No"| Complexity{"🧠 requiresDeepReasoning<br/>OR Tokens &gt; 2048 OR Tools &gt; 3?"}:::guard
    Complexity ==>|"Yes (Needs Frontier LLM)"| Vault
    Complexity ==>|"No (Low-Latency Local Fit)"| Cascade("🎯 SpeculativeConfidenceCascade<br/>Evaluate Fast Local SLM Draft Confidence"):::process

    Cascade ==>|"Draft Confidence &gt;= 0.78"| LocalExec
    Cascade -.->|"Draft Confidence &lt; 0.78<br/>or Primary Local Failure"| Vault

    Vault ==> CloudExec("☁️ Execute on Cloud Frontier LLM<br/>(Receives Only Sanitized Placeholders)"):::process
    CloudExec ==> Rehydrate("🔓 ReversiblePIIVault.rehydrate()<br/>Restore Original Emails & SSNs Locally"):::process
    LocalExec ==> Output(["✅ RoutedModelResponse"]):::success
    Rehydrate ==> Output
```

---

## 2. Chronological Sequence Diagram

```mermaid
sequenceDiagram
    autonumber
    actor User as Mobile User
    participant Router as UnifiedMobileModelRouter
    participant Cascade as SpeculativeConfidenceCascade + CircuitBreaker
    participant Local as On-Device SLM Backend
    participant Vault as ReversiblePIIVault (On-Device)
    participant Cloud as Cloud Frontier LLM Backend

    User->>Router: routeAndExecute("Set an alarm for 7:00 AM", tokens=64, tools=1)
    Router->>Cascade: evaluateDraft(confidence=0.91) & decideRoute()
    Cascade-->>Router: Primary = ON_DEVICE_SLM (reason = LOW_LATENCY_LOCAL_FIT)
    Router->>Local: generate("Set an alarm for 7:00 AM")
    Local-->>Router: "[on_device_slm] Processed: Set an alarm for 7:00 AM"
    Router-->>User: RoutedModelResponse(target=ON_DEVICE_SLM, piiTokensRedacted=0)

    User->>Router: routeAndExecute("Draft contract for alex@contoso.com SSN 123-45-6789", tokens=4096, deepReasoning=true)
    Router->>Router: decideRoute() -> Primary = CLOUD_FRONTIER_LLM (reason = COMPLEX_TASK_REQUIRES_CLOUD)
    Router->>Vault: redact(prompt)
    Vault-->>Router: sanitized="Draft contract for [PII_EMAIL_1] SSN [PII_SSN_1]", tokenMap={...}
    Router->>Cloud: generate("Draft contract for [PII_EMAIL_1] SSN [PII_SSN_1]")
    Note right of Cloud: Cloud NEVER sees "alex@contoso.com" or "123-45-6789"
    Cloud-->>Router: "[cloud_frontier_llm] Processed: Draft contract for [PII_EMAIL_1] SSN [PII_SSN_1]"
    Router->>Vault: rehydrate(cloudResponse)
    Vault-->>Router: "[cloud_frontier_llm] Processed: Draft contract for alex@contoso.com SSN 123-45-6789"
    Router-->>User: RoutedModelResponse(target=CLOUD_FRONTIER_LLM, piiTokensRedacted=2)
```

---

## 3. Video Walkthrough & Visualization Explanation

![MobileModelRouter Animated Walkthrough](assets/walkthrough.gif)

> 🎬 **Full HD Video Format:** [▶️ Watch / Download `assets/walkthrough.mp4` (1280×720 H.264 Video)](assets/walkthrough.mp4)

### Stage-by-Stage Video Walkthrough
1. **Stage 1 — Low-Latency On-Device Routing (`lowLatencyLocalFit`):** Routes short, low-complexity prompts (`"Set an alarm for 7:00 AM"`, 64 tokens, 1 tool) directly to `on_device_slm` with zero network egress.
2. **Stage 2 — Speculative Confidence Cascade (`SpeculativeConfidenceCascade`):** Accepts fast local SLM drafts when confidence `>= 0.78` and escalates uncertain or high-complexity tasks (`4096` tokens, `5` tools) to `cloud_frontier_llm`.
3. **Stage 3 — Zero-PII Cloud Redaction (`ReversiblePIIVault.redact`):** Before dispatching to the cloud, replaces `alex@contoso.com` and `123-45-6789` with `[PII_EMAIL_1]` and `[PII_SSN_1]` while keeping the token map strictly in device RAM.
4. **Stage 4 — On-Device Response Rehydration (`ReversiblePIIVault.rehydrate`):** Restores the original email and SSN values locally inside the returned cloud answer before displaying it to the user.
5. **Stage 5 — Thermal Offload & Circuit Breaker (`EndpointCircuitBreaker`):** Offloads inference to the cloud when the phone is overheating (`.serious`/`.critical`) or low on battery (`<15%`), and cascades to the fallback target whenever consecutive failures trip the circuit breaker.

---

## Repository Structure

```text
mobile-model-router/
├── README.md
├── Package.swift                                    # Swift Package Manager manifest (sources live in ios/)
├── .gitignore
├── validate.sh                                          # Runs both iOS & Android test suites
├── ios/
│   ├── Package.swift                                    # Swift 6.0 Package (iOS 17+ / macOS 14+)
│   ├── Sources/MobileModelRouter/
│   │   ├── MobileModelRouter.swift                      # 5-Signal Router + ReversiblePIIVault
│   │   └── ParetoCircuitBreakerAndCascade.swift         # EWMA Circuit Breaker & Speculative Confidence Cascade
│   └── Tests/MobileModelRouterTests/
│       └── MobileModelRouterTests.swift                 # Swift Testing (@Test) suite
└── android/
    ├── settings.gradle.kts
    ├── build.gradle.kts                                 # Kotlin 2.0.21 + JUnit 5
    ├── gradlew
    ├── src/main/kotlin/dev/mobileagents/router/
    │   ├── MobileModelRouter.kt                         # 5-Signal Router + ReversiblePIIVault
    │   └── ParetoCircuitBreakerAndCascade.kt            # EWMA Circuit Breaker & Speculative Confidence Cascade
    └── src/test/kotlin/dev/mobileagents/router/
        └── MobileModelRouterTest.kt                     # Kotlin unit test suite
```

---

## Installation

### iOS (Swift Package Manager)

In Xcode, choose **File > Add Package Dependencies** and enter `https://github.com/FarooqMulla/mobile-model-router.git`, or add it to `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/FarooqMulla/mobile-model-router.git", branch: "main")
],
targets: [
    .target(name: "YourApp", dependencies: [
        .product(name: "MobileModelRouter", package: "mobile-model-router")
    ])
]
```

### Android (Gradle)

The Kotlin module is a plain JVM library, so any Android or Kotlin project can use it. Until it is published to a Maven repository, clone this repo next to your project and include it as a composite build:

```kotlin
// settings.gradle.kts
includeBuild("../mobile-model-router/android")

// app/build.gradle.kts
dependencies {
    implementation("dev.mobileagents:mobile-model-router:0.1.0")
}
```

---

## Quick Start

### iOS (Swift)

```swift
import MobileModelRouter

let router = UnifiedMobileModelRouter()
let response = try await router.routeAndExecute(
    request: PromptRoutingRequest(
        prompt: "Draft a contract for alex@contoso.com with SSN 123-45-6789",
        estimatedTokens: 4096,
        toolCount: 5,
        requiresDeepReasoning: true
    ),
    signal: DeviceEnvironmentSignal(isOnline: true, batteryPercent: 80)
)

print(response.promptSentToModel)      // "... [PII_EMAIL_1] with SSN [PII_SSN_1]"
print(response.finalRehydratedAnswer)  // Rehydrated with "alex@contoso.com" and "123-45-6789"
```

### Android (Kotlin)

```kotlin
import dev.mobileagents.router.*

val router = UnifiedMobileModelRouter()
val response = router.routeAndExecute(
    request = PromptRoutingRequest(
        prompt = "Draft a contract for alex@contoso.com with SSN 123-45-6789",
        estimatedTokens = 4096,
        toolCount = 5,
        requiresDeepReasoning = true
    ),
    signal = DeviceEnvironmentSignal(isOnline = true, batteryPercent = 80)
)

println(response.promptSentToModel)
println(response.finalRehydratedAnswer)
```

---

## Validation

Run the unified validation script from the repository root:

```bash
./validate.sh
```

- **iOS:** `cd ios && xcrun swift test`
- **Android:** `cd android && ./gradlew test`

---

## License

This project is free and open source under the [MIT License](LICENSE). You may use, copy, modify, merge, publish, distribute, sublicense and sell copies of the software, including in commercial apps, as long as the copyright notice and license text are kept. The software is provided "as is", without warranty of any kind.

## Contributing

Issues and pull requests are welcome. Please run `./validate.sh` before opening a pull request so both the Swift and Kotlin test suites pass.

---
paths:
  - "**/*.swift"
  - "**/Package.swift"
---

# Swift Standards

Swift-specific supplement. For universal standards, see `CODE_STANDARDS.md`. Everything in that document applies — this adds Swift-specific conventions, patterns, and gotchas.

---

## Naming

Follow Apple's API Design Guidelines. Swift naming is more opinionated than most languages.

- **Types and protocols:** `UpperCamelCase` — `PolicyHolder`, `UnderwritingEngine`.
- **Everything else:** `lowerCamelCase` — `calculatePremium`, `isEligible`.
- **Acronyms:** Uniform case based on position — `utf8Bytes`, `UTF8.CodeUnit`, `userSMTPServer`.
- **Booleans:** Read as assertions — `isEligible`, `hasCondition`, `canEnroll`. Apple convention allows omitting prefix when context is clear (e.g., `UISwitch.setOn(_:animated:)`).

### Method Naming

Methods read as English phrases. The first argument label is part of the method name:

```swift
// Correct: reads as "insert newMember at index"
func insert(_ newMember: Element, at index: Int)

// Wrong: redundant label
func insertElement(_ element: Element, atIndex index: Int)
```

Name the first parameter when it clarifies the method's purpose. Use `_` when the method name already makes it clear:

```swift
// First parameter labeled — clarifies what we're removing
func remove(membersIn range: Range<Int>)

// First parameter unlabeled — method name is clear
func contains(_ element: Element) -> Bool
```

### Protocol Naming

- Protocols describing **what something is** are nouns: `Collection`, `Store`, `Engine`.
- Protocols describing **capability** use `-able`, `-ible`, or `-ing`: `Equatable`, `Codable`, `ProgressReporting`.
- No `Protocol` suffix. `Storable` not `StorageProtocol`.

---

## Protocol-Oriented Design

Swift favors protocols over class inheritance. This is the language's equivalent of the facade and interface rules from CODE_STANDARDS.md.

**Define behavior with protocols, not base classes:**

```swift
// Correct: protocol defines the contract
protocol PremiumCalculating {
    func calculatePremium(for applicant: Applicant) -> Decimal
}

// Wrong: base class forces inheritance hierarchy
class BasePremiumCalculator {
    func calculatePremium(for applicant: Applicant) -> Decimal { ... }
}
```

**Use protocol extensions for default implementations:**

```swift
protocol Loggable {
    var logPrefix: String { get }
}

extension Loggable {
    func log(_ message: String) {
        print("[\(logPrefix)] \(message)")
    }
}
```

**Constrain generics with protocols, not concrete types:**

```swift
// Correct: accepts anything that stores
func save<S: Store>(using store: S) throws

// Wrong: tied to concrete implementation
func save(using store: SQLiteStore) throws
```

---

## Struct vs Class

**Prefer structs by default.** Use classes only when you need:

- Reference semantics (shared mutable state)
- Inheritance (prefer protocol conformance instead)
- Objective-C interop
- Identity (`===`)

```swift
// Correct: value type, no shared mutation
struct Applicant {
    let name: String
    let age: Int
    let state: String
}

// Correct: reference type because it manages shared mutable state
class ConnectionPool {
    private var connections: [Connection] = []
    private let lock = NSLock()
}
```

---

## Error Handling

**Use Swift's typed error system. Never use optional returns for failures.**

```swift
// Correct: typed error with context
enum UnderwritingError: Error {
    case applicantTooYoung(age: Int, minimum: Int)
    case stateNotSupported(state: String)
    case conditionExcluded(condition: String, plan: String)
}

func evaluate(_ applicant: Applicant) throws(UnderwritingError) -> Decision {
    guard applicant.age >= 18 else {
        throw .applicantTooYoung(age: applicant.age, minimum: 18)
    }
    // ...
}
```

**Never force-unwrap in production code:**

```swift
// Wrong: crashes if nil
let user = users.first!

// Correct: handle the absence
guard let user = users.first else {
    throw AppError.noUsersFound
}
```

**Never use `try!` in production code:**

```swift
// Wrong: crashes on error
let data = try! JSONEncoder().encode(value)

// Correct: propagate or handle
let data = try JSONEncoder().encode(value)
```

**Use `Result` when errors need to cross async boundaries or be stored:**

```swift
func fetch(completion: @escaping (Result<User, APIError>) -> Void)
```

---

## Concurrency

**Use structured concurrency (async/await) over GCD and completion handlers:**

```swift
// Correct: structured concurrency
func fetchUser(id: String) async throws -> User {
    let data = try await apiClient.get("/users/\(id)")
    return try JSONDecoder().decode(User.self, from: data)
}

// Wrong: callback hell
func fetchUser(id: String, completion: @escaping (Result<User, Error>) -> Void) {
    apiClient.get("/users/\(id)") { result in
        // ...
    }
}
```

**Use `TaskGroup` for parallel work:**

```swift
func evaluateAllPlans(for applicant: Applicant) async throws -> [Decision] {
    try await withThrowingTaskGroup(of: Decision.self) { group in
        for plan in plans {
            group.addTask {
                try await evaluate(applicant, against: plan)
            }
        }
        return try await group.reduce(into: []) { $0.append($1) }
    }
}
```

**Mark mutable shared state with `@MainActor` or use actors:**

```swift
// Correct: actor protects mutable state
actor Cache<Key: Hashable, Value> {
    private var storage: [Key: Value] = [:]

    func get(_ key: Key) -> Value? {
        storage[key]
    }

    func set(_ key: Key, value: Value) {
        storage[key] = value
    }
}
```

**`Sendable` conformance is required for values crossing concurrency boundaries.** Don't suppress warnings with `@unchecked Sendable` unless you've verified thread safety.

---

## Access Control

**Default to the most restrictive access level:**

```swift
// Correct: private by default, expose only what's needed
struct PricingEngine {
    private let rates: RateTable
    private let rules: [Rule]

    func quote(for applicant: Applicant) -> Quote { ... }
}
```

- `private` — default for properties and helpers.
- `internal` — default for types within a module (implicit, don't write it).
- `public` — only for module boundaries that external code needs.
- `open` — only when subclassing by external code is intentional.

---

## SwiftUI Specifics

**Group SwiftUI dynamic properties together, separate from regular properties:**

```swift
struct PlanDetailView: View {
    // SwiftUI properties grouped first
    @Environment(\.dismiss) private var dismiss
    @State private var isExpanded = false

    // Regular properties after
    let plan: Plan
    let applicant: Applicant

    var body: some View { ... }
}
```

**Prefer `@Entry` macro for custom environment values** over manual `EnvironmentKey` implementations.

**Extract subviews when `body` exceeds ~30 lines.** A View's `body` is a function — the same file length rules apply.

**Use `.task` for async work, not `.onAppear` with `Task {}`:**

```swift
// Correct
.task {
    await loadData()
}

// Wrong: manual task management
.onAppear {
    Task {
        await loadData()
    }
}
```

---

## Testing

**Use Swift Testing framework (`@Test`) over XCTest for new code:**

```swift
@Test("Creating user with duplicate email returns conflict error")
func createUserDuplicateEmail() async throws {
    let store = MockUserStore(existing: [.fixture(email: "a@b.com")])
    let service = UserService(store: store)

    await #expect(throws: UserError.emailConflict) {
        try await service.create(email: "a@b.com")
    }
}
```

**Use `#expect` instead of `XCTAssert`:**

```swift
// Swift Testing
#expect(result.count == 3)
#expect(user.isEligible)

// XCTest (legacy)
XCTAssertEqual(result.count, 3)
XCTAssertTrue(user.isEligible)
```

**Mock via protocols, same pattern as CODE_STANDARDS.md:**

```swift
protocol UserStoring {
    func get(id: String) async throws -> User
    func save(_ user: User) async throws
}

struct MockUserStore: UserStoring {
    var users: [String: User] = [:]

    func get(id: String) async throws -> User {
        guard let user = users[id] else { throw StoreError.notFound }
        return user
    }

    func save(_ user: User) async throws {
        // no-op or capture for verification
    }
}
```

---

## Documentation

Use Swift's Markdown documentation format:

```swift
/// Evaluates an applicant against a specific insurance plan.
///
/// The evaluation checks age eligibility, state availability,
/// medical conditions, and medication interactions.
///
/// - Parameters:
///   - applicant: The person applying for coverage. Must have a valid date of birth.
///   - plan: The insurance plan to evaluate against.
/// - Returns: A decision indicating approval, denial, or referral.
/// - Throws: `UnderwritingError.stateNotSupported` if the applicant's state
///   is not in the plan's coverage area.
func evaluate(_ applicant: Applicant, against plan: Plan) throws -> Decision
```

Rules:

- Every `public` and `open` symbol gets a doc comment.
- First line is a summary — complete sentence, imperative mood.
- Document all parameters, return values, and thrown errors.
- Use `/// - Note:` for important caveats.
- Use `/// - Precondition:` for requirements.
- Use `/// - Complexity:` for non-obvious algorithmic complexity.

---

## Common Gotchas

**Retain cycles in closures:**

```swift
// Wrong: strong reference cycle
class ViewModel {
    var onUpdate: (() -> Void)?

    func setup() {
        onUpdate = {
            self.refresh() // strong capture of self
        }
    }
}

// Correct: weak capture
onUpdate = { [weak self] in
    self?.refresh()
}
```

**Value type mutation:**

```swift
// structs are value types — mutating methods are required
struct Counter {
    private(set) var count = 0

    mutating func increment() {
        count += 1
    }
}

// This means you can't call mutating methods on let constants
let counter = Counter()
counter.increment() // Compile error
```

**Optional chaining vs force unwrapping:**

```swift
// Correct: safe chain
let name = user?.profile?.displayName ?? "Unknown"

// Wrong: crash if any link is nil
let name = user!.profile!.displayName
```

**`Codable` with custom keys:**

```swift
struct Plan: Codable {
    let planName: String
    let faceValue: Decimal

    enum CodingKeys: String, CodingKey {
        case planName = "plan_name"
        case faceValue = "face_value"
    }
}
```

---

## Profiling

**Instruments** is the Swift profiling tool. Profile after code is correct and tests pass.

- **Time Profiler:** Identify hot functions and CPU bottlenecks. Run from Xcode → Product → Profile (⌘I).
- **Allocations:** Track memory allocations, find leaks, and identify retain cycles. Look for unexpected growth in specific allocation categories.
- **Leaks:** Detect memory leaks caused by strong reference cycles. If using closures with `self`, verify `[weak self]` is applied correctly.
- **Network:** Profile API call frequency and payload size. Identify redundant requests.
- **SwiftUI View Body:** In newer Xcode, Instruments can track view body evaluations. Use this to find views that redraw too frequently.

```swift
// Use os_signpost for custom performance instrumentation
import os

let log = OSLog(subsystem: "com.zyins.engine", category: "evaluation")

func evaluate(applicant: Applicant) -> Decision {
    let signpostID = OSSignpostID(log: log)
    os_signpost(.begin, log: log, name: "evaluate", signpostID: signpostID,
                "applicant: %{public}@", applicant.id)
    defer {
        os_signpost(.end, log: log, name: "evaluate", signpostID: signpostID)
    }
    // ... evaluation logic ...
}
```

---

## Swift Package Manager

All dependencies are managed through SPM. No CocoaPods, no Carthage.

```swift
// Package.swift
let package = Package(
    name: "ZyINSEngine",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "ZyINSEngine", targets: ["ZyINSEngine"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.3.0"),
    ],
    targets: [
        .target(name: "ZyINSEngine", dependencies: []),
        .testTarget(name: "ZyINSEngineTests", dependencies: ["ZyINSEngine"]),
    ]
)
```

Pin major versions. Review transitive dependencies before adding a new package (see dependency approval process in DEVOPS_STANDARDS.md).

---

## UI Testing (XCUITest)

For critical user flows, write UI tests that fail loudly:

```swift
final class QuoteFlowUITests: XCTestCase {
    let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
        app.launch()
    }

    func testQuoteFlowCompletesEndToEnd() throws {
        // Step 1: Enter applicant info
        let ageField = app.textFields["applicant-age"]
        XCTAssertTrue(ageField.waitForExistence(timeout: 5))
        ageField.tap()
        ageField.typeText("45")

        app.buttons["next-button"].tap()

        // Step 2: Plan selection should appear
        let planList = app.collectionViews["plan-list"]
        XCTAssertTrue(planList.waitForExistence(timeout: 10))
        // If the wizard stalls, this timeout catches it

        planList.cells.firstMatch.tap()

        // Step 3: Premium should display
        let premium = app.staticTexts["monthly-premium"]
        XCTAssertTrue(premium.waitForExistence(timeout: 5))
        XCTAssertTrue(premium.label.contains("$"))
    }
}
```

---

## Tooling

```bash
# Format
swift format .

# Lint
swiftlint lint

# Build
swift build

# Test
swift test

# Profile (from command line)
xctrace record --template "Time Profiler" --launch -- swift run MyApp
```

Configure SwiftLint rules in `.swiftlint.yml` — pulled as a managed file from the central config.

---

## Swift Review Checklist

- [ ] Structs preferred over classes unless reference semantics needed
- [ ] Protocols define contracts, not base classes
- [ ] `async/await` used over completion handlers
- [ ] Actors or `@MainActor` protect shared mutable state
- [ ] No force unwraps (`!`) in production code
- [ ] No `try!` in production code
- [ ] Errors are typed enums with associated values for context
- [ ] Access control is most restrictive possible
- [ ] SwiftUI dynamic properties grouped and private
- [ ] SwiftUI views extracted when body exceeds ~30 lines
- [ ] Doc comments on all public symbols with parameters and throws documented
- [ ] Closures use `[weak self]` when capturing `self` in reference types
- [ ] `Sendable` conformance verified, not suppressed with `@unchecked`
- [ ] SPM for all dependencies — no CocoaPods or Carthage
- [ ] Instruments profiling after major changes
- [ ] XCUITest for critical user flows
- [ ] SwiftLint passes
- [ ] All user-facing strings are constants (localization ready)

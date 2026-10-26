---
paths:
  - "**/*.go"
  - "**/go.mod"
---

# Go Standards

Go-specific supplement. For universal standards, see `CODE_STANDARDS.md`. Everything in that document applies — this adds Go-specific conventions, patterns, and gotchas.

---

## Naming

- **MixedCaps**, not underscores: `backupFile`, not `backup_file`.
- **Acronyms stay uppercase:** `HTTPServer`, `XMLParser`, `userID`.
- **Exported = Capitalized:** `PublicFunc`, `privateFunc`.

| Type         | Convention                       | Example                              |
| ------------ | -------------------------------- | ------------------------------------ |
| Interfaces   | `-er` suffix for single method   | `Reader`, `Writer`, `Closer`         |
| Interfaces   | Descriptive for multi-method     | `FileSystem`, `BackupEngine`         |
| Constructors | `New` prefix                     | `NewEngine()`, `NewClient()`         |
| Getters      | No `Get` prefix                  | `user.Name()`, not `user.GetName()`  |
| Packages     | Short, lowercase, no underscores | `backup`, `sync`, `repo`             |
| Files        | Lowercase with underscores       | `backup_engine.go`, `sync_worker.go` |

**Receiver names:** Short (1-2 chars), consistent across all methods on a type:

```go
// Correct: consistent short receiver
func (e *Engine) Backup() error { ... }
func (e *Engine) Restore() error { ... }

// Wrong: inconsistent or verbose
func (engine *Engine) Backup() error { ... }
func (eng *Engine) Restore() error { ... }
```

---

## Text Output

Leverage <https://github.com/zachbornheimer/evident-output> for producing all output.

---

## Module Layout

```text
cmd/appname/        # CLI entrypoint, main.go
internal/           # Private packages (not importable by other modules)
pkg/                # Public packages (if any)
go.mod
go.sum
```

---

## Interface Patterns

**Accept interfaces, return structs:**

```go
// Correct: accept interface
func ProcessData(r io.Reader) error { ... }

// Correct: return concrete type
func NewEngine() *Engine { ... }

// Wrong: return interface hides implementation
func NewEngine() Engine { ... }
```

**Define interfaces where used, not where implemented:**

```go
// package backup (consumer) — defines what it needs
type Storage interface {
    Save(key string, data []byte) error
}
func NewEngine(s Storage) *Engine { ... }

// package repo (implementer) — no interface needed here
type RepoStorage struct { ... }
func (r *RepoStorage) Save(key string, data []byte) error { ... }
```

---

## Struct Design

**Zero value usability.** Design structs so the zero value is valid and useful:

```go
// Correct: zero value works, nil slice is valid
type Buffer struct {
    buf []byte
}

// Wrong: requires initialization flag
type Buffer struct {
    buf         []byte
    initialized bool // red flag
}
```

**Functional options for configuration:**

```go
type Option func(*Engine)

func WithTimeout(d time.Duration) Option {
    return func(e *Engine) { e.timeout = d }
}

func NewEngine(opts ...Option) *Engine {
    e := &Engine{timeout: 30 * time.Second} // defaults
    for _, opt := range opts {
        opt(e)
    }
    return e
}
```

---

## Error Handling

**Wrap with `%w` to preserve the error chain:**

```go
if err != nil {
    return fmt.Errorf("backup failed for %q: %w", path, err)
}
```

**Sentinel errors for expected conditions:**

```go
var (
    ErrNotFound   = errors.New("not found")
    ErrPermission = errors.New("permission denied")
)

// Callers check with errors.Is
if errors.Is(err, ErrNotFound) { ... }
```

**Custom error types when you need additional context:**

```go
type ValidationError struct {
    Field   string
    Message string
}
func (e *ValidationError) Error() string {
    return fmt.Sprintf("validation failed on %s: %s", e.Field, e.Message)
}

// Callers check with errors.As
var valErr *ValidationError
if errors.As(err, &valErr) { ... }
```

**Don't log and return.** Either log OR return — never both.

---

## Defer Patterns

**Resource cleanup immediately after acquisition:**

```go
f, err := os.Open(path)
if err != nil {
    return err
}
defer f.Close()
```

**Mutex unlocking:**

```go
e.mu.Lock()
defer e.mu.Unlock()
```

**Defer evaluates arguments immediately, not at defer time:**

```go
// Wrong: i is captured by reference
for i := 0; i < 3; i++ {
    defer fmt.Println(i) // prints 2, 2, 2
}

// Correct (pre-Go 1.22): shadow the variable
for i := 0; i < 3; i++ {
    i := i
    defer fmt.Println(i) // prints 2, 1, 0
}
```

---

## Testing

**Table-driven tests with `t.Run`:**

```go
func TestParsePath(t *testing.T) {
    tests := []struct {
        name    string
        input   string
        want    string
        wantErr bool
    }{
        {"absolute path", "/tmp/file", "/tmp/file", false},
        {"empty path", "", "", true},
    }
    for _, tt := range tests {
        t.Run(tt.name, func(t *testing.T) {
            got, err := ParsePath(tt.input)
            if (err != nil) != tt.wantErr {
                t.Errorf("error = %v, wantErr %v", err, tt.wantErr)
                return
            }
            if got != tt.want {
                t.Errorf("got %q, want %q", got, tt.want)
            }
        })
    }
}
```

**Test helpers use `t.Helper()`:**

```go
func setupTestRepo(t *testing.T) *Repo {
    t.Helper()
    dir := t.TempDir()
    repo, err := NewRepo(dir)
    if err != nil {
        t.Fatalf("failed to create repo: %v", err)
    }
    return repo
}
```

**Use `t.Parallel()` for independent tests.**

**Mock via interfaces:**

```go
type mockStorage struct {
    saveFunc func(key string, data []byte) error
}
func (m *mockStorage) Save(key string, data []byte) error {
    if m.saveFunc != nil {
        return m.saveFunc(key, data)
    }
    return nil
}
```

### Benchmarks

Run benchmarks after major changes and before optimizing:

```go
func BenchmarkEvaluate(b *testing.B) {
    engine := NewEngine(defaultConfig())
    applicant := makeApplicant(45, "TX")

    b.ResetTimer()
    for i := 0; i < b.N; i++ {
        engine.Evaluate(applicant)
    }
}

// Run:
// go test -bench=BenchmarkEvaluate -benchmem ./...
```

`-benchmem` shows allocations per operation — high allocations signal GC pressure.

---

## Structured Logging

Use `log/slog` (Go 1.21+). Never use `log.Println` or `fmt.Printf` for operational logging.

```go
import "log/slog"

// Correct: structured, leveled, contextual
slog.Info("evaluation complete",
    "applicant_id", applicant.ID,
    "plan", plan.Name,
    "decision", decision.Outcome,
    "duration_ms", elapsed.Milliseconds(),
)

slog.Error("evaluation failed",
    "applicant_id", applicant.ID,
    "error", err,
)

// Wrong: unstructured
log.Printf("Evaluation complete for %s: %s", applicant.ID, decision.Outcome)
fmt.Println("something happened") // never in production code
```

Pass `slog.Logger` as a dependency when you need per-component loggers:

```go
type Engine struct {
    logger *slog.Logger
}

func NewEngine(logger *slog.Logger) *Engine {
    return &Engine{logger: logger.With("component", "engine")}
}
```

---

## Context Patterns

Always propagate `context.Context` as the first parameter. Use it for cancellation, deadlines, and request-scoped values.

```go
// Correct: context as first param, used for timeout
func (e *Engine) Evaluate(ctx context.Context, applicant *Applicant) (*Decision, error) {
    ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
    defer cancel()

    result, err := e.runRules(ctx, applicant)
    if err != nil {
        return nil, fmt.Errorf("evaluate applicant %s: %w", applicant.ID, err)
    }
    return result, nil
}

// Correct: check context in long-running loops
func (e *Engine) processAll(ctx context.Context, items []Item) error {
    for _, item := range items {
        select {
        case <-ctx.Done():
            return ctx.Err()
        default:
        }
        if err := e.process(ctx, item); err != nil {
            return err
        }
    }
    return nil
}
```

Never store `context.Context` in a struct. Never use `context.Background()` except at the top of `main()` or in tests.

---

## Concurrency with errgroup

`errgroup` manages groups of goroutines with shared error handling and context cancellation:

```go
import "golang.org/x/sync/errgroup"

func (e *Engine) EvaluateAll(ctx context.Context, applicants []*Applicant) ([]*Decision, error) {
    g, ctx := errgroup.WithContext(ctx)
    decisions := make([]*Decision, len(applicants))

    for i, applicant := range applicants {
        g.Go(func() error {
            d, err := e.Evaluate(ctx, applicant)
            if err != nil {
                return err
            }
            decisions[i] = d // safe: each goroutine writes to its own index
            return nil
        })
    }

    if err := g.Wait(); err != nil {
        return nil, fmt.Errorf("batch evaluation failed: %w", err)
    }
    return decisions, nil
}
```

---

## Generics

Use generics when the logic is truly type-independent. Don't use generics to be clever — use them to avoid duplication across types with identical behavior.

```go
// Good use: generic utility that works on any comparable type
func Contains[T comparable](slice []T, target T) bool {
    for _, item := range slice {
        if item == target {
            return true
        }
    }
    return false
}

// Good use: generic result type
type Result[T any] struct {
    Value T
    Err   error
}

// Bad use: generics where a concrete type or interface would be clearer
// If only one or two types will ever be used, skip generics.
```

---

## Profiling

Use `pprof` to profile CPU and memory. Profile after code is correct and tests pass.

```go
import _ "net/http/pprof"

// In main or a debug build:
go func() {
    log.Println(http.ListenAndServe("localhost:6060", nil))
}()
```

```bash
# CPU profile
go tool pprof http://localhost:6060/debug/pprof/profile?seconds=30

# Memory profile (heap)
go tool pprof http://localhost:6060/debug/pprof/heap

# Goroutine profile (detect leaks)
go tool pprof http://localhost:6060/debug/pprof/goroutine

# CLI profile for tests
go test -cpuprofile=cpu.prof -memprofile=mem.prof -bench=. ./...
go tool pprof cpu.prof
```

---

## Modernization

`go fix` is Go's built-in modernizer. Run after Go version upgrades:

```bash
go fix ./...
```

It updates code to use newer API patterns (e.g., deprecated function replacements). Also run `gofmt` and `goimports` which handle syntax-level modernization automatically.

### Package Documentation

Every package needs a doc comment in `doc.go` or the primary file:

```go
// Package backup provides the backup engine for processing files.
//
// # Overview
//
// The engine handles file discovery, chunking, and event generation.
//
// # Usage
//
// engine := backup.NewEngine(opts...)
// err := engine.BackupPath(ctx, "/path/to/file")
//
// # Concurrency
//
// Engine is safe for concurrent use by multiple goroutines.
//
// # Error Handling
//
// Returns ErrNotFound when the path does not exist.
package backup
```

### Function Documentation

```go
// BackupPath backs up a single file or directory at the given path.
//
// It returns ErrNotFound if the path does not exist.
// It returns ErrPermission if the process lacks read access.
//
// BackupPath is safe for concurrent use.
func (e *Engine) BackupPath(ctx context.Context, path string) error {
```

Rules:

- Start with the function name.
- First sentence is the summary — complete, ending with a period.
- Document all error conditions by name.
- State concurrency safety explicitly.
- Describe parameter constraints ("must not be nil", "must be positive").

### Struct Field Documentation

```go
// Config holds configuration options for the Client.
//
// All fields are optional; zero values produce sensible defaults.
// Config values must not be modified after the Client has been created.
type Config struct {
    // Timeout is the maximum duration for a single request.
    // A zero value means no timeout.
    Timeout time.Duration

    // MaxRetries is the number of times a failed request is retried.
    // It must be non-negative. Defaults to 3.
    MaxRetries int
}
```

Every exported field gets a comment stating valid ranges, defaults, and zero-value behavior.

### Interface Documentation

```go
// Store defines the persistence layer for user records.
//
// Implementations must be safe for concurrent use by multiple goroutines.
type Store interface {
    // Get retrieves the user with the given ID.
    // It returns ErrNotFound if no user exists with that ID.
    Get(ctx context.Context, id string) (*User, error)

    // Save persists u, creating or updating as needed.
    Save(ctx context.Context, u *User) error
}
```

### Error Documentation

```go
// ErrNotFound is returned when a requested resource does not exist.
var ErrNotFound = errors.New("not found")

// ValidationError describes a failure to validate a user-supplied value.
type ValidationError struct {
    // Field is the name of the field that failed validation.
    Field string
    // Reason describes why validation failed.
    Reason string
}
```

### Constants

Group related constants and document both the group and each member:

```go
// Status values returned by Job.Status.
const (
    // StatusPending indicates the job has been created but not yet started.
    StatusPending Status = "pending"

    // StatusRunning indicates the job is actively executing.
    StatusRunning Status = "running"
)
```

### Deprecation

Use the standard `Deprecated:` marker:

```go
// OldFunc computes the hash using the legacy algorithm.
//
// Deprecated: Use NewFunc instead, which uses constant-time comparison.
func OldFunc(data []byte) string { ... }
```

### Runnable Examples

Add `Example*` functions in `*_test.go` for major types and functions:

```go
func ExampleClient_Do() {
    c := mypackage.NewClient(mypackage.Config{})
    resp, err := c.Do(context.Background(), "hello")
    if err != nil {
        log.Fatal(err)
    }
    fmt.Println(resp)
    // Output:
    // hello
}
```

### Godoc Formatting

| Element         | Syntax                                    |
| --------------- | ----------------------------------------- |
| Paragraph break | Blank comment line `//`                   |
| Heading (1.19+) | `// # Heading`                            |
| Code block      | Indent with a tab: `//\t code here`       |
| Link            | `[text]: https://example.com` or bare URL |
| List            | Lines starting with `//  - item`          |

Always use tabs (not spaces) to indent code examples so godoc renders them as preformatted blocks.

---

## Common Gotchas

**Nil slice vs empty slice:**

```go
var s []int    // nil slice — works with append, range, len
s := []int{}   // empty slice — same behavior but non-nil
// Prefer nil slice unless you need non-nil for JSON ([] vs null)
```

**Map initialization:**

```go
var m map[string]int   // nil map — reads return zero, WRITES PANIC
m := make(map[string]int)  // initialized — safe to write
// Always initialize before writing
```

**Loop variable capture (pre-Go 1.22):**

```go
// Wrong: all goroutines share same variable
for _, item := range items {
    go func() { process(item) }()  // captures loop variable
}

// Correct: pass as parameter
for _, item := range items {
    go func(item Item) { process(item) }(item)
}
// Note: Go 1.22+ fixes this, but be explicit for clarity
```

**Interface nil check:**

```go
var r io.Reader  // nil interface
var f *os.File   // nil pointer
r = f            // r is NOT nil — it holds (type=*os.File, value=nil)
if r != nil {    // This is TRUE — r.Read() will panic
}
// Check the underlying value, not the interface
```

---

## Tooling

```bash
# Format
go fmt ./...
goimports -w .

# Modernize (after Go version upgrades)
go fix ./...

# Lint
go vet ./...
golangci-lint run ./...

# Test
go test ./...
go test -race ./...       # detect race conditions

# Benchmark
go test -bench=. -benchmem ./...

# Profile
go test -cpuprofile=cpu.prof -memprofile=mem.prof -bench=. ./...
go tool pprof cpu.prof
```

CI documentation coverage check:

```bash
staticcheck -checks=ST1020,ST1021,ST1022 ./...
```

---

## Go Review Checklist

- [ ] `go fmt` applied
- [ ] `go vet` passes
- [ ] `golangci-lint` passes
- [ ] Naming follows MixedCaps, short receivers
- [ ] Interfaces small (1-3 methods), defined where used
- [ ] Zero values are usable
- [ ] Errors wrapped with `%w`
- [ ] `defer` used immediately after acquisition
- [ ] Maps initialized before write
- [ ] Loop variables handled correctly in goroutines
- [ ] `context.Context` as first param, propagated everywhere
- [ ] `slog` for structured logging, not `log.Println` or `fmt.Printf`
- [ ] `errgroup` for concurrent operations with shared error handling
- [ ] Table-driven tests with `t.Run`
- [ ] Test helpers use `t.Helper()`
- [ ] Benchmarks for performance-critical code
- [ ] `pprof` profiling after major changes
- [ ] `go fix` run after Go version upgrades
- [ ] Package has doc comment
- [ ] All exported symbols have doc comments
- [ ] Runnable examples for major types
- [ ] All user-facing strings are constants (localization ready)

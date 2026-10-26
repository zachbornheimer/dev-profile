---
paths:
  - "**/*.php"
---

# PHP Standards

PHP-specific supplement. For universal standards, see `CODE_STANDARDS.md`. Everything in that document applies — this adds PHP-specific conventions, patterns, and framework-idiomatic guidance.

**PHP has decades of bad code in the wild.** AI models are trained on all of it. Without explicit guidance, AI writes PHP 5-era code: no type hints, no strict types, mixed HTML and logic, `array()` syntax, suppressed errors. Every rule here exists to prevent that. The code you produce must look like it was written by a senior developer at a Laravel or Symfony shop in 2025, not a WordPress tutorial from 2008.

---

## Universal PHP Rules

### Every File Starts With

```php
<?php

declare(strict_types=1);
```

No exceptions. `strict_types` catches type coercion bugs at the boundary where they happen, not three function calls deeper. The `<?php` tag is never closed in pure PHP files — closing tags risk whitespace injection.

### Type Everything

```php
// Correct: fully typed
function calculatePremium(Applicant $applicant, Plan $plan): Money
{
    // ...
}

// Wrong: no types, returns mixed
function calculatePremium($applicant, $plan)
{
    // ...
}
```

- Every function parameter has a type.
- Every function has a return type.
- Every class property has a type (PHP 8.0+).
- Use union types (`string|int`) and nullable (`?string`) where appropriate.
- Use `mixed` only when genuinely accepting anything — not as a shortcut for "I didn't type this."

### Modern Syntax

```php
// Correct: short array syntax
$plans = ['whole_life', 'term_10', 'term_20'];

// Wrong: legacy syntax
$plans = array('whole_life', 'term_10', 'term_20');

// Correct: match expression (PHP 8.0+)
$label = match($status) {
    'active' => 'Currently Active',
    'pending' => 'Awaiting Review',
    'expired' => 'No Longer Available',
    default => 'Unknown',
};

// Wrong: switch with breaks
switch ($status) {
    case 'active':
        $label = 'Currently Active';
        break;
    // ...
}

// Correct: null coalescing
$name = $input['name'] ?? 'Unknown';

// Wrong: isset ternary
$name = isset($input['name']) ? $input['name'] : 'Unknown';

// Correct: named arguments (PHP 8.0+)
$policy = new Policy(
    holder: $applicant,
    plan: $plan,
    faceValue: 25000,
    state: 'TX',
);

// Correct: constructor promotion (PHP 8.0+)
class Policy
{
    public function __construct(
        private readonly Applicant $holder,
        private readonly Plan $plan,
        private readonly int $faceValue,
        private readonly string $state,
    ) {}
}

// Correct: readonly properties (PHP 8.1+)
// Correct: enums (PHP 8.1+)
enum PolicyStatus: string
{
    case Active = 'active';
    case Pending = 'pending';
    case Expired = 'expired';
}

// Correct: fibers for async (PHP 8.1+) where appropriate
// Correct: intersection types (PHP 8.1+)
// Correct: DNF types (PHP 8.2+)
```

### Error Handling

**Never suppress errors with `@`.** Ever.

```php
// Wrong: suppressed error — hides the problem
$data = @file_get_contents($path);

// Correct: explicit error handling
$data = file_get_contents($path);
if ($data === false) {
    throw new FileReadException("Failed to read file: {$path}");
}
```

**Use exceptions, not return codes:**

```php
// Correct: typed exception with context
class UnderwritingException extends RuntimeException
{
    public function __construct(
        string $message,
        public readonly string $planName,
        public readonly string $reason,
        ?\Throwable $previous = null,
    ) {
        parent::__construct($message, 0, $previous);
    }
}

throw new UnderwritingException(
    message: "Plan not available in state",
    planName: 'mutual-of-omaha-living-promise',
    reason: "State TX is excluded",
);
```

**Never catch `\Exception` or `\Throwable` broadly unless at an application boundary:**

```php
// Wrong: catches everything, hides bugs
try {
    $result = $engine->evaluate($applicant);
} catch (\Exception $e) {
    return null; // swallowed
}

// Correct: catch specific, add context
try {
    $result = $engine->evaluate($applicant);
} catch (PlanNotFoundException $e) {
    throw new EvaluationException(
        "Evaluation failed for applicant {$applicant->id}: {$e->getMessage()}",
        previous: $e,
    );
}
```

### Naming

- **Classes:** `PascalCase` — `PolicyHolder`, `UnderwritingEngine`.
- **Methods and functions:** `camelCase` — `calculatePremium()`, `getActivePlans()`.
- **Variables:** `camelCase` — `$policyHolder`, `$faceValue`.
- **Constants:** `UPPER_SNAKE_CASE` — `MAX_RETRIES`, `DEFAULT_TIMEOUT`.
- **Interfaces:** suffix with `Interface` — `StorageInterface`, `CacheInterface`. This is the PHP community convention (PSR).
- **Abstract classes:** prefix with `Abstract` — `AbstractPlanEvaluator`.
- **Traits:** suffix with `Trait` — `LoggableTrait`, `TimestampableTrait`.

### Dependency Injection

**Always inject dependencies. Never instantiate them inside the class.**

```php
// Correct: injected via constructor
class PricingEngine
{
    public function __construct(
        private readonly RateTableInterface $rateTable,
        private readonly CacheInterface $cache,
        private readonly LoggerInterface $logger,
    ) {}
}

// Wrong: hard dependency inside class
class PricingEngine
{
    private RateTable $rateTable;

    public function __construct()
    {
        $this->rateTable = new SqliteRateTable(); // untestable
    }
}
```

---

## WordPress Plugin Development

WordPress has its own conventions that differ from modern PHP. Follow them — a WordPress plugin that uses Laravel patterns looks foreign and breaks expectations.

### WordPress Coding Standards

- **Functions:** `snake_case` with plugin prefix — `zyins_calculate_premium()`, `zyins_get_plan()`.
- **Hooks:** prefixed with plugin slug — `zyins_before_evaluation`, `zyins_plan_loaded`.
- **Options:** prefixed — `zyins_settings`, `zyins_api_key`.
- **Database tables:** prefixed with `$wpdb->prefix` — `{$wpdb->prefix}zyins_policies`.
- **Text domain:** matches plugin slug — `__('Save Changes', 'zyins')`.

### Hook Architecture

WordPress plugins are event-driven. Embrace hooks, don't fight them.

```php
// Correct: organized hook registration
class ZyinsPlugin
{
    public function register(): void
    {
        add_action('init', [$this, 'registerPostTypes']);
        add_action('admin_menu', [$this, 'registerAdminPages']);
        add_filter('the_content', [$this, 'filterContent']);
        add_action('wp_enqueue_scripts', [$this, 'enqueueAssets']);
    }
}

// Hook priority matters — document non-default priorities
add_filter('the_content', [$this, 'filterContent'], 20); // After shortcodes (priority 10)
```

### Data Handling

```php
// ALWAYS use $wpdb->prepare for database queries
$results = $wpdb->get_results(
    $wpdb->prepare(
        "SELECT * FROM {$wpdb->prefix}zyins_policies WHERE holder_id = %d AND status = %s",
        $holderId,
        $status
    )
);

// NEVER concatenate SQL
// Wrong:
$wpdb->query("DELETE FROM {$table} WHERE id = {$id}"); // SQL injection

// ALWAYS sanitize input
$name = sanitize_text_field($_POST['name'] ?? '');
$email = sanitize_email($_POST['email'] ?? '');
$html = wp_kses_post($_POST['description'] ?? '');

// ALWAYS escape output
echo esc_html($name);
echo esc_attr($value);
echo esc_url($link);
echo wp_kses_post($htmlContent);

// ALWAYS use nonces for form actions
wp_nonce_field('zyins_save_settings', 'zyins_nonce');
// And verify
if (!wp_verify_nonce($_POST['zyins_nonce'] ?? '', 'zyins_save_settings')) {
    wp_die('Security check failed');
}
```

### WordPress Plugin Structure

```text
zyins-plugin/
├── zyins-plugin.php          # Main plugin file with header
├── uninstall.php             # Cleanup on uninstall
├── composer.json
├── src/
│   ├── Plugin.php            # Main plugin class
│   ├── Admin/                # Admin-facing functionality
│   ├── Frontend/             # Public-facing functionality
│   ├── Api/                  # REST API endpoints
│   ├── Models/               # Data models
│   └── Services/             # Business logic
├── assets/
│   ├── css/
│   └── js/
├── templates/                # PHP template files
├── languages/                # Translation files
└── tests/
```

### Localization

All user-facing strings go through WordPress translation functions:

```php
// Correct: translatable
$title = __('Policy Details', 'zyins');
$message = sprintf(
    __('Found %d plans for %s', 'zyins'),
    $count,
    esc_html($state)
);

// Wrong: hardcoded
$title = 'Policy Details';
```

---

## Laravel Development

Laravel has strong opinions. Follow them. A Laravel app that ignores Laravel conventions is harder to maintain than one that embraces them.

### Use Framework Features

```php
// Correct: Form Request for validation
class StorePolicyRequest extends FormRequest
{
    public function rules(): array
    {
        return [
            'holder_id' => ['required', 'exists:holders,id'],
            'plan_id' => ['required', 'exists:plans,id'],
            'face_value' => ['required', 'integer', 'min:1000', 'max:500000'],
            'state' => ['required', 'string', 'size:2'],
        ];
    }
}

// Wrong: inline validation in controller
public function store(Request $request)
{
    $request->validate([...]); // Use Form Request instead
}
```

```php
// Correct: Eloquent relationships
class Policy extends Model
{
    public function holder(): BelongsTo
    {
        return $this->belongsTo(Holder::class);
    }

    public function plan(): BelongsTo
    {
        return $this->belongsTo(Plan::class);
    }

    // Scope for readability
    public function scopeActive(Builder $query): Builder
    {
        return $query->where('status', PolicyStatus::Active);
    }
}

// Usage reads like English
$activePolicies = Policy::active()
    ->where('state', 'TX')
    ->with(['holder', 'plan'])
    ->get();
```

### Laravel Project Structure

Use the default Laravel structure. Don't reorganize it unless you have a domain-driven reason.

```php
// Correct: action classes for complex operations
// app/Actions/EvaluateApplicant.php
class EvaluateApplicant
{
    public function __construct(
        private readonly UnderwritingEngine $engine,
        private readonly PricingService $pricing,
    ) {}

    public function execute(Applicant $applicant): EvaluationResult
    {
        $decision = $this->engine->evaluate($applicant);
        $quotes = $this->pricing->quote($decision);

        return new EvaluationResult($decision, $quotes);
    }
}
```

### Jobs and Queues

For the persistent queue pattern from UX_STANDARDS.md:

```php
// Correct: queued job for writes that must not be lost
class ProcessQuoteRequest implements ShouldQueue
{
    use Dispatchable, InteractsWithQueue, Queueable, SerializesModels;

    public int $tries = 3;
    public int $backoff = 60;

    public function __construct(
        public readonly int $applicantId,
        public readonly string $idempotencyKey,
    ) {}

    public function handle(UnderwritingEngine $engine): void
    {
        // Idempotency check
        if (ProcessedRequest::where('key', $this->idempotencyKey)->exists()) {
            return;
        }

        $applicant = Applicant::findOrFail($this->applicantId);
        $result = $engine->evaluate($applicant);

        ProcessedRequest::create(['key' => $this->idempotencyKey]);
    }
}
```

### Testing in Laravel

```php
// Correct: feature test reads like a spec
class PolicyCreationTest extends TestCase
{
    use RefreshDatabase;

    public function test_creating_policy_with_valid_data_returns_201(): void
    {
        $holder = Holder::factory()->create();
        $plan = Plan::factory()->active()->create();

        $response = $this->postJson('/api/v1/policies', [
            'holder_id' => $holder->id,
            'plan_id' => $plan->id,
            'face_value' => 25000,
            'state' => 'TX',
        ]);

        $response->assertStatus(201)
            ->assertJsonStructure(['data' => ['id', 'holder_id', 'plan_id', 'premium']]);

        $this->assertDatabaseHas('policies', [
            'holder_id' => $holder->id,
            'plan_id' => $plan->id,
        ]);
    }

    public function test_creating_policy_with_excluded_state_returns_422(): void
    {
        $holder = Holder::factory()->create();
        $plan = Plan::factory()->excludingState('NY')->create();

        $response = $this->postJson('/api/v1/policies', [
            'holder_id' => $holder->id,
            'plan_id' => $plan->id,
            'face_value' => 25000,
            'state' => 'NY',
        ]);

        $response->assertStatus(422)
            ->assertJsonValidationErrors(['state']);
    }
}
```

---

## Plain PHP (No Framework)

When writing PHP without a framework — CLI tools, libraries, Composer packages:

- Follow PSR-12 coding style.
- Follow PSR-4 autoloading.
- Use Composer for dependency management and autoloading.
- Use interfaces at boundaries, same as CODE_STANDARDS.md.
- Use the `php-di/php-di` or similar container for dependency injection if the project is complex enough.

---

## Modernization

**Rector** is the PHP modernizer. It auto-upgrades PHP 5.3 → 8.5 code, plus framework-specific migrations (Laravel, Symfony, PHPUnit, Doctrine).

```php
// rector.php
use Rector\Config\RectorConfig;

return RectorConfig::configure()
    ->withPaths([__DIR__ . '/src', __DIR__ . '/tests'])
    ->withPhpSets()           // Auto-detect from composer.json
    ->withTypeCoverageLevel(10)
    ->withDeadCodeLevel(10)
    ->withCodeQualityLevel(10);
```

Run `rector --dry-run` before any major version upgrade. Then `rector` to apply.

Rector runs through Trunk/Lefthook on staged files and in CI.

---

## Tooling

```bash
# Format
php-cs-fixer fix

# Modernize
vendor/bin/rector

# Lint
vendor/bin/phpstan analyse --level=max
vendor/bin/phpcs

# Test
vendor/bin/phpunit
# or for Laravel:
php artisan test

# Profile
# Use Xdebug profiler or Blackfire
php -d xdebug.mode=profile script.php
```

### Profiling

- **Xdebug** for development profiling (cachegrind format, view in KCacheGrind or QCacheGrind).
- **Blackfire** for production-safe profiling with comparison.
- Profile after code is correct and tests pass. Never before.
- Focus on N+1 queries (use Laravel Debugbar or Clockwork), memory in loops, and serialization overhead.

---

## PHP Review Checklist

- [ ] `declare(strict_types=1)` in every file
- [ ] All parameters, return types, and properties are typed
- [ ] No `@` error suppression
- [ ] No `array()` syntax — use `[]`
- [ ] Enums used instead of string constants (PHP 8.1+)
- [ ] Constructor promotion used where appropriate (PHP 8.0+)
- [ ] `readonly` on immutable properties (PHP 8.1+)
- [ ] Named arguments for clarity on complex calls (PHP 8.0+)
- [ ] `match` instead of `switch` where appropriate (PHP 8.0+)
- [ ] Dependencies injected, never instantiated internally
- [ ] WordPress: all output escaped, all input sanitized, all queries prepared
- [ ] WordPress: all strings translatable with text domain
- [ ] Laravel: Form Requests for validation, not inline
- [ ] Laravel: Eloquent scopes for query readability
- [ ] Rector passes with no suggestions
- [ ] PHPStan passes at max level
- [ ] All user-facing strings are constants/translatable (localization ready)

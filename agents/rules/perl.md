---
paths:
  - "**/*.pl"
  - "**/*.pm"
  - "**/*.t"
---

# Perl Standards

Perl-specific supplement. For universal standards, see `CODE_STANDARDS.md`. Everything in that document applies — this adds Perl-specific conventions, patterns, and gotchas.

**Context:** Perl gives you many ways to do the same thing. This document picks one way for each concern. Consistency across the codebase matters more than any individual preference.

---

## Pragmas

Every file starts with:

```perl
use strict;
use warnings;
```

No exceptions. Code that runs without `strict` and `warnings` is untested code. For Perl 5.36+, `use v5.36;` implies both.

### No Subroutine Prototypes

```perl
# Wrong: prototype — does NOT do what you think
sub calculate_premium ($$) { ... }

# Correct: no prototype
sub calculate_premium { ... }
```

Perl prototypes are not type signatures. They change how arguments are parsed at the call site, causing bizarre bugs. Never use them. If you need parameter validation, do it explicitly in the subroutine body.

### CPAN Utility Preference

Reach for well-tested CPAN modules over hand-rolled implementations:

```perl
# Correct: CPAN utility
use List::Util qw(first any all max min sum reduce);
use List::MoreUtils qw(uniq zip);
use Scalar::Util qw(blessed reftype looks_like_number);

my $max_age = max map { $_->{age} } @applicants;
my $has_diabetes = any { $_->{name} eq 'diabetes' } @conditions;

# Wrong: hand-rolled loop for something List::Util does
my $max_age = 0;
for my $a (@applicants) {
    $max_age = $a->{age} if $a->{age} > $max_age;
}
```

### String Delimiters

Use `q{}` and `qq{}` to avoid escaping:

```perl
# Correct: no escaping needed
my $message = qq{Plan "$plan_name" is not available in $state};
my $sql     = q{SELECT * FROM plans WHERE state = ? AND active = 1};

# Wrong: escaped quotes
my $message = "Plan \"$plan_name\" is not available in $state";
```

---

## Naming

- **Variables:** `$snake_case`, `@snake_case`, `%snake_case`.
- **Subroutines:** `snake_case` — `calculate_premium()`, `get_active_policies()`.
- **Packages/Modules:** `CamelCase` — `Acme::Insurance::Condition`, `PolicyHolder`.
- **Constants:** `UPPER_SNAKE_CASE` — `MAX_RETRIES`, `DEFAULT_TIMEOUT`.
- **File names:** `snake_case.pl` for scripts, `CamelCase.pm` for modules matching the package name.
- **Private subroutines:** prefix with `_` — `_validate_input()`, `_build_query()`.

```perl
# Correct
my $policy_holder = get_policy_holder($id);
my @active_plans  = get_active_plans($holder);
my %rate_table    = load_rate_table($plan_name);

# Wrong
my $ph    = getPH($id);         # abbreviation, camelCase
my @Plans = GetActivePlans($h);  # capitalized variable, capitalized sub
```

### Sigil Consistency

Use the correct sigil for the access pattern:

```perl
my @items = (1, 2, 3);    # array
my $first = $items[0];     # scalar access into array
my %lookup = (a => 1);    # hash
my $value = $lookup{a};    # scalar access into hash
my @slice = @items[0, 2];  # array slice
```

---

## Module Structure

Every `.pm` file follows this structure:

```perl
package Acme::Insurance::Condition;

use strict;
use warnings;

# External modules (CPAN)
use Carp qw(croak confess);
use Scalar::Util qw(blessed);

# Internal modules
use Acme::Insurance::Constants;

# Constants
use constant {
    MAX_CONDITIONS => 50,
    SEVERITY_HIGH  => 'high',
};

# Constructor
sub new {
    my ($class, %args) = @_;
    croak "Missing required argument: name" unless defined $args{name};

    my $self = bless {
        name     => $args{name},
        severity => $args{severity} // 'low',
        _cache   => {},
    }, $class;

    return $self;
}

# Public methods
sub name     { return $_[0]->{name} }
sub severity { return $_[0]->{severity} }

# Private methods
sub _validate { ... }

1;  # Module must return true

__END__

=head1 NAME

Acme::Insurance::Condition - Represents a medical condition for underwriting

=head1 SYNOPSIS

    my $cond = Acme::Insurance::Condition->new(
        name     => 'diabetes',
        severity => 'high',
    );

=head1 DESCRIPTION

Encapsulates a medical condition with its metadata, used during the
plan evaluation pipeline.

=cut
```

---

## Subroutines

### Parameter Handling

Always unpack `@_` explicitly at the top of the subroutine. Never access `$_[0]` directly in the body (exception: trivial accessors).

```perl
# Correct: explicit unpacking
sub evaluate_plan {
    my ($self, $plan, %opts) = @_;
    my $strict = $opts{strict} // 0;
    # ...
}

# Correct: trivial accessor (exception)
sub name { return $_[0]->{name} }

# Wrong: positional access buried in logic
sub evaluate_plan {
    if ($_[1]->is_active && $_[2]->{strict}) {  # unreadable
        # ...
    }
}
```

### Return Values

Be explicit about what you return. Never rely on Perl's implicit return of the last expression.

```perl
# Correct: explicit return
sub is_eligible {
    my ($self) = @_;
    return 0 unless $self->{age} >= 18;
    return 0 unless $self->{age} <= 85;
    return 1;
}

# Wrong: implicit return
sub is_eligible {
    my ($self) = @_;
    $self->{age} >= 18 && $self->{age} <= 85;  # works but unclear
}
```

### Named Parameters for 3+ Arguments

```perl
# Correct: named parameters when there are many
sub create_policy {
    my ($self, %args) = @_;
    my $holder   = $args{holder}   // croak "holder required";
    my $plan     = $args{plan}     // croak "plan required";
    my $state    = $args{state}    // croak "state required";
    my $face_val = $args{face_value} // 0;
    # ...
}

# Wrong: positional with 5 arguments
sub create_policy {
    my ($self, $holder, $plan, $state, $face_val, $modal) = @_;
    # caller has to remember order
}
```

---

## Error Handling

**Use `croak` for caller errors, `confess` for debugging, never `die` with a bare string in library code:**

```perl
use Carp qw(croak confess);

# Correct: croak reports from caller's perspective
sub load_plan {
    my ($self, $name) = @_;
    croak "Plan name must not be empty" unless defined $name && length $name;

    my $plan = $self->_fetch_plan($name)
        or croak "Plan '$name' not found";

    return $plan;
}

# Wrong: die reports from inside the module (useless stack location)
sub load_plan {
    my ($self, $name) = @_;
    die "bad plan" unless $name;  # no context, wrong location reported
}
```

**Eval/die pattern for exception handling:**

```perl
# Correct: eval block with error checking
my $result = eval {
    $engine->evaluate($applicant);
};
if (my $err = $@) {
    log_error("Evaluation failed for applicant $id: $err");
    return;
}
```

**Never ignore eval errors:**

```perl
# Wrong: swallowed error
eval { risky_operation() };
# continues silently if it failed

# Correct: check and handle
eval { risky_operation() };
if ($@) {
    croak "risky_operation failed: $@";
}
```

---

## Data Structures

### Hash References Over Hashes for Complex Data

```perl
# Correct: hashref for structured data
my $applicant = {
    name       => 'John Smith',
    age        => 67,
    conditions => ['diabetes', 'hypertension'],
    state      => 'TX',
};

# Access
my $age = $applicant->{age};
```

### Avoid Ambiguity Between Arrays and Lists

```perl
# Correct: explicit arrayref in data structures
my $plan = {
    name       => 'Whole Life',
    conditions => ['diabetes', 'cancer'],  # arrayref, not list
};

# Correct: dereference clearly
for my $cond (@{ $plan->{conditions} }) {
    # ...
}
```

---

## Regular Expressions

Perl's strength, but also its biggest readability risk.

**Always use the `/x` flag for non-trivial regexes:**

```perl
# Correct: readable with /x and comments
my $is_valid = $input =~ m{
    \A              # start of string
    [a-zA-Z]        # must start with letter
    [a-zA-Z0-9_-]*  # followed by word chars
    \z              # end of string
}x;

# Wrong: wall of characters
my $is_valid = $input =~ /^[a-zA-Z][a-zA-Z0-9_-]*$/;
```

**Use named captures for complex patterns:**

```perl
if ($line =~ m{
    \A
    (?<product> [^|]+ ) \|
    (?<state>   [A-Z]{2} ) \|
    (?<rate>    [\d.]+ )
    \z
}x) {
    my $product = $+{product};
    my $state   = $+{state};
    my $rate    = $+{rate};
}
```

**Never modify `$_` implicitly in complex code.** Be explicit about what you're matching against:

```perl
# Correct: explicit variable
for my $line (@lines) {
    if ($line =~ /pattern/) { ... }
}

# Risky: implicit $_ in nested context
for (@lines) {
    if (/pattern/) { ... }  # fine for simple cases
    some_function();         # might modify $_
    if (/other/) { ... }    # $_  may have changed
}
```

---

## OOP Patterns

### Encapsulation

Perl has no enforced access control. Convention is the enforcement.

```perl
# Public method — part of the interface
sub calculate_premium { ... }

# Private method — underscore prefix, not part of the interface
sub _apply_rate_modifier { ... }

# Accessor — read-only by default
sub plan_name { return $_[0]->{plan_name} }

# Accessor — read-write only when explicitly needed
sub status {
    my ($self, $new_status) = @_;
    if (defined $new_status) {
        croak "Invalid status '$new_status'"
            unless $new_status =~ /^(active|inactive|pending)$/;
        $self->{status} = $new_status;
    }
    return $self->{status};
}
```

### Prefer Composition Over Inheritance

```perl
# Correct: compose behavior
package UnderwritingEngine;

sub new {
    my ($class, %args) = @_;
    return bless {
        pricing   => $args{pricing}   // croak("pricing required"),
        evaluator => $args{evaluator} // croak("evaluator required"),
    }, $class;
}

sub quote {
    my ($self, $applicant) = @_;
    my $decision = $self->{evaluator}->evaluate($applicant);
    return $self->{pricing}->price($decision);
}
```

### Duck Typing for Facades

Perl doesn't have interfaces, but you can enforce contracts at runtime:

```perl
sub new {
    my ($class, %args) = @_;
    my $storage = $args{storage} // croak "storage required";

    # Verify the facade contract
    for my $method (qw(read write delete)) {
        croak "storage must implement '$method'"
            unless $storage->can($method);
    }

    return bless { storage => $storage }, $class;
}
```

---

## Testing

Use `Test::More` or `Test2::V0`. Tests live in `t/` directory.

```perl
use strict;
use warnings;
use Test::More;

# Test names describe behavior
subtest 'evaluate rejects applicant under minimum age' => sub {
    my $engine = UnderwritingEngine->new(pricing => mock_pricing());
    my $applicant = make_applicant(age => 15);

    my $decision = $engine->evaluate($applicant);

    is($decision->outcome, 'rejected', 'under-age applicant rejected');
    like($decision->reason, qr/minimum age/, 'reason mentions age');
};

subtest 'evaluate approves applicant with no conditions' => sub {
    my $engine = UnderwritingEngine->new(pricing => mock_pricing());
    my $applicant = make_applicant(age => 45, conditions => []);

    my $decision = $engine->evaluate($applicant);

    is($decision->outcome, 'approved', 'healthy applicant approved');
};

done_testing;
```

**Test helper functions go in `t/lib/` and are loaded via `use lib 't/lib'`.**

**Run tests with `prove`:**

```bash
prove -lr t/          # recursive, lib path
prove -lr t/005*.t    # specific test file
```

---

## Documentation

Use POD (Plain Old Documentation). Every module gets it.

```perl
=head1 NAME

Acme::Insurance::Plan - Represents an insurance plan with its rules and pricing

=head1 SYNOPSIS

    use Acme::Insurance::Plan;

    my $plan = Acme::Insurance::Plan->new(
        name  => 'mutual-of-omaha-living-promise',
        state => 'TX',
    );

    my $price = $plan->calculate_price(
        age        => 67,
        face_value => 10000,
    );

=head1 DESCRIPTION

Plan encapsulates the rules, restrictions, and pricing logic for a
single insurance product. It is loaded from ZDRM plan files during
precompilation.

=head1 METHODS

=head2 new(%args)

Creates a new Plan instance. Required arguments: C<name>, C<state>.

=head2 calculate_price(%args)

Returns the monthly premium for the given applicant parameters.
Throws if the plan is not available in the applicant's state.

=cut
```

---

## Common Gotchas

**Hash vs hashref in subroutine calls:**

```perl
# These are DIFFERENT
my %hash = (a => 1, b => 2);
do_thing(%hash);         # flattened into list: 'a', 1, 'b', 2
do_thing(\%hash);        # single hashref argument

sub do_thing {
    my (%args) = @_;     # expects flattened list
    # vs
    my ($hashref) = @_;  # expects reference
}
```

**Array in boolean context:**

```perl
my @items = ();
if (@items) { ... }      # false (correct — checks count)
if (\@items) { ... }     # ALWAYS true (reference is truthy)
```

**String vs numeric comparison:**

```perl
# These are DIFFERENT
if ($a == $b)  { ... }   # numeric comparison
if ($a eq $b)  { ... }   # string comparison

# This is a bug:
if ($name == 'admin') { ... }  # compares numerically, both become 0
```

**Scope of `my` in conditionals:**

```perl
# Wrong: $fh scoped to if block, unusable after
if (open my $fh, '<', $file) {
    # $fh works here
}
# $fh is gone here

# Correct: scope $fh where you need it
open my $fh, '<', $file or croak "Cannot open $file: $!";
# $fh available for the rest of the scope
```

**Forgetting to check open/close:**

```perl
# Wrong: silent failure
open my $fh, '<', $file;

# Correct: always check
open my $fh, '<', $file
    or croak "Cannot open '$file': $!";
```

**Modifying a hash while iterating:**

```perl
# Wrong: undefined behavior
while (my ($key, $val) = each %hash) {
    delete $hash{$key} if $val > threshold;
}

# Correct: iterate keys, then modify
for my $key (keys %hash) {
    delete $hash{$key} if $hash{$key} > threshold;
}
```

---

## Profiling

**`Devel::NYTProf`** is THE Perl profiler. Use it after code is correct and tests pass.

```bash
# Profile a script
perl -d:NYTProf script.pl

# Generate HTML report
nytprofhtml --open

# Profile a specific test
perl -d:NYTProf -Ilib t/050_pricing.t
nytprofhtml
```

Focus on: hot loops, repeated database calls, unnecessary regex compilation inside loops, and string concatenation in tight loops (use `join` instead).

### Benchmarking

```perl
use Benchmark qw(cmpthese timethis);

# Compare two approaches
cmpthese(100_000, {
    'hashref_lookup' => sub { my $v = $lookup->{$key} },
    'array_scan'     => sub { my ($v) = grep { $_->{id} eq $key } @items },
});

# Time a single operation
timethis(10_000, sub { $engine->evaluate($applicant) });
```

---

## Modernization on Touch

Perl has no `go fix` equivalent. **The agent IS the modernizer.** When touching old Perl code:

- Replace `die "message"` with `croak "message"` in library code.
- Add `use strict; use warnings;` if missing.
- Replace positional `$_[0]` access with explicit `my ($self, ...) = @_`.
- Replace `unless` with negative conditions only when it reads more clearly. Avoid `unless` with `else` — always confusing.
- Replace `array()` style with modern idioms.
- Add named parameters to functions with 3+ positional args.
- Add POD documentation to undocumented public subs.
- Add error checking to unchecked `open` calls.
- Replace `each %hash` with `keys %hash` iteration.

**Don't rewrite the entire file.** Modernize what you touch, commit separately from the functional change.

---

## Tooling

```bash
# Format
perltidy -b script.pl

# Lint
perlcritic script.pl

# Static analysis
perl -c script.pl        # syntax check
perl -w script.pl        # warnings check

# Test
prove -lr t/

# Profile
perl -d:NYTProf script.pl
nytprofhtml --open

# Benchmark
perl -e 'use Benchmark; timethis(10000, sub { ... })'
```

Configure Perl::Critic severity in `.perlcriticrc` — pulled as a managed file from the central config.

Recommended minimum severity: `3` (harsh). Severity `1` (brutal) is aspirational.

---

## Perl-Specific File Patterns

| Pattern       | File                                             |
| ------------- | ------------------------------------------------ |
| Module        | `lib/Package/Name.pm`                            |
| Script        | `bin/script-name.pl` or `script-name.pl` at root |
| Test          | `t/NNN_descriptive_name.t`                       |
| Test helpers  | `t/lib/TestHelper.pm`                            |
| Configuration | `configs/name.yaml` or `configs/name.conf`       |

Test files are numbered for ordering: `001_basic.t`, `050_edge_cases.t`, `100_integration.t`.

---

## Perl Review Checklist

- [ ] `use strict; use warnings;` present (or `use v5.36;`)
- [ ] No subroutine prototypes
- [ ] `@_` unpacked explicitly at top of subroutines
- [ ] Named parameters (`%args`) for 3+ arguments
- [ ] `croak` for caller errors, not bare `die`
- [ ] `eval` errors checked (`if ($@)`)
- [ ] `open` and file operations checked for errors
- [ ] Complex regexes use `/x` flag with comments
- [ ] `q{}`/`qq{}` used to avoid escaped quotes
- [ ] `List::Util`, `Scalar::Util` used over hand-rolled equivalents
- [ ] Private subs prefixed with `_`
- [ ] POD documentation on all public methods
- [ ] Module returns `1;` at end
- [ ] No implicit `$_` in complex nested loops
- [ ] Hash/array dereferencing is unambiguous
- [ ] `eq`/`ne` for strings, `==`/`!=` for numbers
- [ ] `perltidy` applied
- [ ] `perlcritic` passes at severity 3
- [ ] Old patterns modernized when touched
- [ ] All user-facing strings are constants (localization ready)

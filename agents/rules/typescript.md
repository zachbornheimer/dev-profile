---
paths:
  - "**/*.ts"
  - "**/*.tsx"
  - "**/*.js"
  - "**/*.jsx"
  - "**/*.vue"
---

# TypeScript Standards

TypeScript/React/Vue-specific supplement. For universal standards, see `CODE_STANDARDS.md`. Everything in that document applies — this adds JS/TS-specific conventions, patterns, and gotchas.

**TypeScript AI output looks fine until you look closely.** It compiles, but it's full of `any`, missing error boundaries, using `useEffect` for things that should be derived state, importing entire libraries for one function, and ignoring bundle size. The code here must look like it was written by a senior frontend engineer at Vercel or Stripe — not "it works in dev."

---

## Strict TypeScript

```json
// tsconfig.json — non-negotiable
{
  "compilerOptions": {
    "strict": true,
    "noUncheckedIndexedAccess": true,
    "noImplicitReturns": true,
    "noFallthroughCasesInSwitch": true,
    "exactOptionalPropertyTypes": true
  }
}
```

**No `any`.** If you write `any`, you've turned off the type system for that value and everything downstream of it. Use `unknown` and narrow.

```typescript
// Wrong: any disables type checking
function process(data: any) {
  return data.name.toUpperCase(); // no error, crashes at runtime
}

// Correct: unknown forces narrowing
function process(data: unknown): string {
  if (typeof data === "object" && data !== null && "name" in data) {
    return String((data as { name: unknown }).name).toUpperCase();
  }
  throw new Error("Invalid data: missing name field");
}
```

---

## Type and Interface Conventions

Use `T` prefix for types and `I` prefix for interfaces:

```typescript
type TBook = { title: string; author: string };
type TBannerType = "info" | "success" | "warning" | "error";

interface IBookService {
  getBook(id: string): Promise<TBook>;
}

interface IBannerMessageProps {
  type: TBannerType;
  children: React.ReactNode;
  onDismiss?: () => void;
}
```

Prefer `type` for data shapes and unions. Prefer `interface` for contracts that will be implemented by classes or used as dependency injection boundaries. Interfaces are extendable; types are composable.

---

## Module Exports

### No Default Exports

Default exports create inconsistent import names — one file imports as `Foo`, another as `Bar`. Named exports enforce consistency and enable tree-shaking.

```typescript
// Wrong
export default function MyComponent() {}

// Correct
export const MyComponent = () => {};
```

### Barrel Files

```typescript
// index.ts
export { ComponentA } from "./ComponentA";
export type { TComponentAProps } from "./ComponentA";
export { ComponentB } from "./ComponentB";
```

### Component Directory Structure

```text
MainComponent/
├── index.ts                # barrel re-exports
├── MainComponent.tsx       # component implementation
├── MainComponent.test.tsx  # tests colocated
├── useMainComponent.ts     # hook if component has complex state
└── SubComponent/
    ├── index.ts
    └── SubComponent.tsx
```

---

## React Hooks (Critical)

**Never violate the rules of hooks.** Before refactoring React code, consider why it's structured the way it is — nested functions in effects may exist to satisfy hook rules.

- Hooks must be called at the top level (not inside loops, conditions, or nested functions).
- Hooks must be called in the same order every render.
- Only call hooks from React function components or custom hooks.

### Derived State Over Effects

```typescript
// Wrong: useEffect to derive state
const [filteredPlans, setFilteredPlans] = useState<TPlan[]>([]);
useEffect(() => {
  setFilteredPlans(plans.filter(p => p.state === selectedState));
}, [plans, selectedState]);

// Correct: useMemo for derived values
const filteredPlans = useMemo(
  () => plans.filter(p => p.state === selectedState),
  [plans, selectedState],
);

// Even better if cheap: just compute it
const filteredPlans = plans.filter(p => p.state === selectedState);
```

**`useEffect` is for synchronizing with external systems** (APIs, subscriptions, DOM manipulation). If you're using it to transform data, you're doing it wrong.

### Memoization

```typescript
// useMemo: memoize expensive computations
const sortedPlans = useMemo(
  () => [...plans].sort((a, b) => a.premium - b.premium),
  [plans],
);

// useCallback: memoize function references for child components
const handleSelect = useCallback(
  (planId: string) => {
    dispatch(selectPlan(planId));
  },
  [dispatch],
);

// React.memo: prevent re-renders when props haven't changed
export const PlanCard = React.memo<IPlanCardProps>(({ plan, onSelect }) => {
  // Only re-renders if plan or onSelect changes
  return <div onClick={() => onSelect(plan.id)}>{plan.name}</div>;
});
```

**Don't memoize everything.** Memoize when: the computation is expensive, the component re-renders frequently with the same props, or the value is passed to memoized children. Profile first with React DevTools.

---

## State Management

### Local State

`useState` for component-local state. No state management library needed.

### Shared Atomic State — Jotai

Jotai is the preferred state management solution. Atoms are small, composable, and avoid the top-down re-render problem of context-based solutions.

```typescript
import { atom, useAtom, useAtomValue, useSetAtom } from "jotai";

// Primitive atom
const selectedStateAtom = atom<string>("TX");

// Derived atom (read-only, computed from other atoms)
const availablePlansAtom = atom((get) => {
  const state = get(selectedStateAtom);
  const allPlans = get(allPlansAtom);
  return allPlans.filter(p => p.availableStates.includes(state));
});

// Async atom (fetches data)
const plansAtom = atom(async () => {
  const response = await fetch("/api/v1/plans");
  return response.json() as Promise<TPlan[]>;
});

// Write-only atom (action)
const resetFiltersAtom = atom(null, (_get, set) => {
  set(selectedStateAtom, "TX");
  set(selectedPlanAtom, null);
});

// Usage in components — minimal re-renders
const PlanFilter = () => {
  const [state, setState] = useAtom(selectedStateAtom);
  // Only re-renders when selectedStateAtom changes
  return <select value={state} onChange={e => setState(e.target.value)} />;
};

const PlanList = () => {
  const plans = useAtomValue(availablePlansAtom);
  // Only re-renders when the derived value changes
  return plans.map(p => <PlanCard key={p.id} plan={p} />);
};
```

**Why Jotai over Redux/Zustand/Context:**

- Atoms are bottom-up: components subscribe to exactly what they need. No wasted re-renders.
- Derived atoms are like computed properties — automatic dependency tracking.
- Async atoms handle data fetching without middleware.
- No boilerplate. No actions, reducers, or selectors.

### When NOT to Use Jotai

- Server state (cache + refetch): use TanStack Query (React Query). It handles caching, deduplication, background refetch, and optimistic updates. Jotai is for client state.
- Form state: use React Hook Form. It handles validation, dirty tracking, and submission. Don't reinvent it with atoms.

---

## Error Handling

### Error Boundaries

Every application needs error boundaries at key UI boundaries. A crash in the plan details component should not take down the entire page.

```typescript
// ErrorBoundary.tsx
import { Component, type ReactNode } from "react";

interface IErrorBoundaryProps {
  fallback: ReactNode;
  children: ReactNode;
  onError?: (error: Error, errorInfo: React.ErrorInfo) => void;
}

interface IErrorBoundaryState {
  hasError: boolean;
}

export class ErrorBoundary
  extends Component<IErrorBoundaryProps, IErrorBoundaryState>
{
  state: IErrorBoundaryState = { hasError: false };

  static getDerivedStateFromError(): IErrorBoundaryState {
    return { hasError: true };
  }

  componentDidCatch(error: Error, errorInfo: React.ErrorInfo) {
    this.props.onError?.(error, errorInfo);
  }

  render() {
    if (this.state.hasError) {
      return this.props.fallback;
    }
    return this.props.children;
  }
}

// Usage: wrap at feature boundaries
<ErrorBoundary fallback={<PlanListError />}>
  <PlanList />
</ErrorBoundary>;
```

### Result Type for Operations That Can Fail

```typescript
type TResult<T, E = Error> =
  | { ok: true; value: T }
  | { ok: false; error: E };

async function fetchPlan(id: string): Promise<TResult<TPlan, TApiError>> {
  try {
    const response = await api.get(`/plans/${id}`);
    return { ok: true, value: response.data };
  } catch (error) {
    return { ok: false, error: toApiError(error) };
  }
}

// Usage — forces handling both cases
const result = await fetchPlan(planId);
if (!result.ok) {
  showError(result.error.message);
  return;
}
const plan = result.value; // TypeScript knows this is TPlan
```

### API Error Handling

```typescript
// Typed API errors
type TApiError = {
  code: string;
  message: string;
  field?: string;
  requestId: string;
};

// Centralized error handler
function handleApiError(error: TApiError): void {
  switch (error.code) {
    case "validation_error":
      // Show field-specific error
      break;
    case "not_found":
      // Navigate to 404
      break;
    case "rate_limited":
      // Show retry message
      break;
    default:
      // Generic error toast
      break;
  }
}
```

---

## Critical Path Failure Design

**Critical UI paths must fail loudly so automated tests catch them.** Non-critical paths degrade gracefully.

```typescript
// Critical path: form wizard progression
// Use a while loop or state machine that STALLS on error
// so Playwright/Cypress tests timeout and fail loudly
const FormWizard = () => {
  const [step, setStep] = useState<TFormStep>("username");
  const [error, setError] = useState<string | null>(null);

  // If step resolution fails, the wizard stalls.
  // Automated tests waiting for the next step will timeout — loud failure.
  const resolveNextStep = (
    currentStep: TFormStep,
    data: TFormData,
  ): TFormStep => {
    const next = STEP_TRANSITIONS[currentStep]?.(data);
    if (!next) {
      // Don't silently skip to a default — stall.
      // This is intentional: the test catches it.
      throw new Error(`No transition defined from step '${currentStep}'`);
    }
    return next;
  };
};

// Non-critical path: analytics tracking
// Fails silently — user doesn't care if analytics broke
const trackEvent = (event: TAnalyticsEvent): void => {
  try {
    analytics.track(event);
  } catch {
    // Swallow intentionally — analytics failure is not user-facing
    console.warn("Analytics tracking failed:", event.name);
  }
};
```

---

## Testing

### Vitest for Unit Tests

```typescript
import { act, renderHook } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { useQuoteCalculator } from "./useQuoteCalculator";

describe("useQuoteCalculator", () => {
  it("calculates monthly premium for standard applicant", () => {
    const { result } = renderHook(() =>
      useQuoteCalculator({ age: 45, state: "TX", faceValue: 25000 })
    );

    expect(result.current.monthlyPremium).toBe(45.2);
    expect(result.current.isEligible).toBe(true);
  });

  it("returns ineligible for excluded state", () => {
    const { result } = renderHook(() =>
      useQuoteCalculator({ age: 45, state: "NY", faceValue: 25000 })
    );

    expect(result.current.isEligible).toBe(false);
    expect(result.current.reason).toContain("not available in NY");
  });
});
```

### React Testing Library for Component Tests

```typescript
import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { PlanSelector } from "./PlanSelector";

describe("PlanSelector", () => {
  it("shows available plans for selected state", async () => {
    render(<PlanSelector initialState="TX" />);

    await waitFor(() => {
      expect(screen.getByText("Whole Life")).toBeInTheDocument();
      expect(screen.getByText("Term 20")).toBeInTheDocument();
    });
  });

  it("shows empty state when no plans available", async () => {
    render(<PlanSelector initialState="XX" />);

    await waitFor(() => {
      expect(screen.getByText("No plans available")).toBeInTheDocument();
    });
  });

  it("calls onSelect when plan is clicked", async () => {
    const onSelect = vi.fn();
    render(<PlanSelector initialState="TX" onSelect={onSelect} />);

    await waitFor(() => screen.getByText("Whole Life"));
    fireEvent.click(screen.getByText("Whole Life"));

    expect(onSelect).toHaveBeenCalledWith(expect.objectContaining({
      name: "Whole Life",
    }));
  });
});
```

### Playwright for E2E / Critical Path Tests

```typescript
import { expect, test } from "@playwright/test";

test("quote flow completes end-to-end", async ({ page }) => {
  await page.goto("/quote");

  // Step 1: Enter applicant info
  await page.fill("[data-testid=\"age-input\"]", "45");
  await page.selectOption("[data-testid=\"state-select\"]", "TX");
  await page.click("[data-testid=\"next-button\"]");

  // Step 2: Should show available plans
  await expect(page.getByText("Available Plans")).toBeVisible({
    timeout: 5000,
  });
  await page.click("[data-testid=\"plan-whole-life\"]");

  // Step 3: Should show premium
  await expect(page.getByTestId("monthly-premium")).toContainText("$");
});

test("form wizard stalls on invalid step transition", async ({ page }) => {
  // This test SHOULD timeout if the wizard silently skips a step
  await page.goto("/quote");
  // ... navigate to a step with intentionally broken data
  // If the wizard skips instead of stalling, this timeout catches it
  await expect(page.getByTestId("step-3-content")).toBeVisible({
    timeout: 10000,
  });
});
```

---

## Performance

### Bundle Size

- **Import only what you use.** `import { atom } from 'jotai'` not `import * as jotai from 'jotai'`.
- **Lazy load routes and heavy components:**

```typescript
const PlanDetails = lazy(() => import("./PlanDetails"));

// In router
<Suspense fallback={<PlanDetailsSkeleton />}>
  <PlanDetails />
</Suspense>;
```

- **Analyze bundle size regularly:** `npx vite-bundle-visualizer` or `next build --analyze`.
- **No lodash full import.** `import groupBy from 'lodash/groupBy'` or use native methods.

### Render Performance

- Profile with React DevTools Profiler before optimizing.
- `React.memo` for components that receive stable props but re-render frequently.
- `useMemo` / `useCallback` only when profiling shows a problem — premature memoization adds complexity without benefit.
- Jotai atoms inherently prevent unnecessary re-renders — components only subscribe to atoms they read.

### Profiling

```bash
# Bundle analysis
npx vite-bundle-visualizer
# or for Next.js
ANALYZE=true next build

# Runtime profiling
# React DevTools → Profiler tab → Record
# Chrome DevTools → Performance tab → Record

# Lighthouse for overall performance score
npx lighthouse http://localhost:3000 --view
```

---

## Async Patterns

```typescript
// Correct: async/await with proper error handling
async function loadPlans(state: string): Promise<TPlan[]> {
  const response = await fetch(
    `/api/v1/plans?state=${encodeURIComponent(state)}`,
  );
  if (!response.ok) {
    throw new ApiError(response.status, await response.text());
  }
  return response.json();
}

// Correct: parallel async operations
const [plans, rates, conditions] = await Promise.all([
  loadPlans(state),
  loadRates(planId),
  loadConditions(applicantId),
]);

// Correct: race with timeout
const result = await Promise.race([
  fetchData(),
  new Promise<never>((_, reject) =>
    setTimeout(() => reject(new Error("Request timeout")), 5000)
  ),
]);
```

**Never use `.then()` chains in new code.** async/await is always more readable.

---

## Accessibility in Components

```typescript
// Correct: semantic HTML + ARIA
export const PlanCard: React.FC<IPlanCardProps> = ({ plan, onSelect }) => (
  <article
    role="button"
    tabIndex={0}
    aria-label={`Select ${plan.name} plan, $${plan.premium} per month`}
    onClick={() => onSelect(plan.id)}
    onKeyDown={(e) => {
      if (e.key === 'Enter' || e.key === ' ') {
        e.preventDefault();
        onSelect(plan.id);
      }
    }}
  >
    <h3>{plan.name}</h3>
    <p aria-live="polite">${plan.premium}/mo</p>
  </article>
);

// Correct: form with proper labels and error announcements
<label htmlFor="applicant-age">Age</label>
<input
  id="applicant-age"
  type="number"
  aria-invalid={!!errors.age}
  aria-describedby={errors.age ? 'age-error' : undefined}
/>
{errors.age && (
  <span id="age-error" role="alert">{errors.age}</span>
)}
```

---

## Project Structure

```text
src/
├── app/                    # Routes / pages (Next.js App Router or equivalent)
│   ├── layout.tsx
│   ├── page.tsx
│   └── quotes/
│       └── page.tsx
├── components/             # Shared UI components
│   ├── ui/                 # Primitive components (Button, Input, Card)
│   └── features/           # Feature-specific components (PlanCard, QuoteWizard)
├── hooks/                  # Shared custom hooks
├── atoms/                  # Jotai atoms organized by domain
│   ├── plans.ts
│   ├── applicant.ts
│   └── ui.ts
├── lib/                    # Utilities, API client, helpers
│   ├── api.ts
│   └── formatting.ts
├── types/                  # Shared type definitions
│   └── index.ts
└── constants/              # Application constants
    └── index.ts
```

---

## Documentation

### Component JSDoc

```typescript
/**
 * @component PlanSelector
 * @fileoverview
 * Displays available insurance plans filtered by state and allows selection.
 *
 * Responsibilities:
 * - Fetches and displays plans based on selected state
 * - Handles plan selection with callback
 * - Shows loading skeleton during fetch
 * - Shows empty state when no plans available
 *
 * @example
 * <PlanSelector initialState="TX" onSelect={(plan) => console.log(plan)} />
 *
 * @returns {JSX.Element} Rendered plan selector
 *
 * @see usePlans
 * @see PlanCard
 */
```

### Hook Documentation

```typescript
/**
 * usePlans — Fetches and filters insurance plans by state.
 *
 * Handles:
 * - API data fetching with TanStack Query
 * - Filtering by selected state atom
 * - Loading and error states
 *
 * @returns {{ plans: TPlan[], isLoading: boolean, error: TApiError | null }}
 * @see plansAtom
 * @see PlanSelector
 */
```

### Prop Documentation

Only document when not self-evident from types:

```typescript
interface IPlanSelectorProps {
  /** Two-letter state code to filter plans. Example: "TX" */
  initialState: string;
  /** Called when user selects a plan. Receives the full plan object. */
  onSelect: (plan: TPlan) => void;
  /** If true, disabled plans are shown but not selectable. Defaults to false. */
  showDisabled?: boolean;
}
```

---

## CSS Standards

AI writes 2015-era CSS by default: Flexbox for everything, no custom properties, no modern layout. These rules ensure CSS output matches what a senior frontend engineer would write.

### Grid for Layout, Flexbox for Alignment

```css
/* Correct: Grid for page/section layout */
.dashboard {
  display: grid;
  grid-template-columns: 250px 1fr;
  grid-template-rows: auto 1fr auto;
  grid-template-areas:
    "sidebar header"
    "sidebar main"
    "sidebar footer";
  min-height: 100vh;
}

/* Correct: Flexbox for alignment within a component */
.card-header {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 0.5rem;
}

/* Wrong: Flexbox for page layout (AI default) */
.dashboard {
  display: flex;
  flex-wrap: wrap;
}
.sidebar {
  flex: 0 0 250px;
}
.main {
  flex: 1;
}
```

**Rule of thumb:** If you're placing items on a two-dimensional grid (rows AND columns), use Grid. If you're aligning items along a single axis, use Flexbox.

### Custom Properties (CSS Variables)

```css
/* Correct: design tokens as custom properties */
:root {
  --color-primary: #2563eb;
  --color-primary-hover: #1d4ed8;
  --color-error: #dc2626;
  --color-text: #1f2937;
  --color-text-muted: #6b7280;
  --color-surface: #ffffff;
  --color-border: #e5e7eb;

  --spacing-xs: 0.25rem;
  --spacing-sm: 0.5rem;
  --spacing-md: 1rem;
  --spacing-lg: 1.5rem;
  --spacing-xl: 2rem;

  --radius-sm: 0.25rem;
  --radius-md: 0.5rem;
  --radius-lg: 0.75rem;

  --font-sans: system-ui, -apple-system, sans-serif;
  --font-mono: ui-monospace, "Cascadia Code", monospace;
}

/* Dark mode via custom properties — not duplicating every rule */
@media (prefers-color-scheme: dark) {
  :root {
    --color-text: #f3f4f6;
    --color-text-muted: #9ca3af;
    --color-surface: #111827;
    --color-border: #374151;
  }
}

/* Usage */
.button-primary {
  background-color: var(--color-primary);
  color: var(--color-surface);
  border-radius: var(--radius-md);
  padding: var(--spacing-sm) var(--spacing-md);
}
```

Every color, spacing, and font in the system is a custom property. No hardcoded hex values in component styles.

### Modern Layout Patterns

```css
/* Container queries (where supported) for truly responsive components */
.card-container {
  container-type: inline-size;
}

@container (min-width: 400px) {
  .card {
    grid-template-columns: auto 1fr;
  }
}

/* Logical properties for RTL/LTR support */
.card {
  margin-inline-start: var(--spacing-md); /* not margin-left */
  padding-block: var(--spacing-sm); /* not padding-top/bottom */
  border-inline-end: 1px solid var(--color-border); /* not border-right */
}

/* Gap instead of margin hacks */
.stack {
  display: flex;
  flex-direction: column;
  gap: var(--spacing-md); /* not margin-bottom on children */
}
```

### What NOT to Use

- **No floats for layout.** Floats are for wrapping text around images. Period.
- **No `!important`** unless overriding third-party styles you can't control.
- **No fixed pixel widths on containers.** Use `max-width`, `min-width`, `clamp()`, or grid/flex.
- **No `z-index` wars.** If you need z-index > 10, the stacking context architecture is wrong.
- **No vendor prefixes manually.** Use PostCSS Autoprefixer.

### CSS Review Checklist

- [ ] Grid for layout, Flexbox for alignment
- [ ] All design tokens are custom properties — no hardcoded hex/spacing
- [ ] Dark mode supported via custom properties
- [ ] Logical properties used (`margin-inline-start` not `margin-left`)
- [ ] `gap` used instead of margin hacks for spacing
- [ ] No floats for layout
- [ ] No `!important` without justification
- [ ] `stylelint` passes

---

## Vue Specifics

- File header JSDoc must be inside the `<script>` tag, not before it.
- Use Composition API (`<script setup>`) over Options API.
- Use `defineProps` with TypeScript generics for typed props.
- Jotai equivalent in Vue: Pinia with `defineStore` (Composition API style).

---

## Modernization

ESLint with auto-fix is the TypeScript modernizer. Configure with flat config:

```javascript
// eslint.config.js
import eslint from "@eslint/js";
import reactPlugin from "eslint-plugin-react";
import reactHooksPlugin from "eslint-plugin-react-hooks";
import tseslint from "typescript-eslint";

export default tseslint.config(
  eslint.configs.recommended,
  ...tseslint.configs.strictTypeChecked,
  {
    rules: {
      "@typescript-eslint/no-explicit-any": "error",
      "@typescript-eslint/no-unused-vars": "error",
      "@typescript-eslint/prefer-nullish-coalescing": "error",
      "@typescript-eslint/prefer-optional-chain": "error",
    },
  },
);
```

---

## Tooling

```bash
# Format
prettier --write .

# Lint + modernize
eslint --fix .

# Type check
tsc --noEmit

# Test
vitest run

# Test with coverage
vitest run --coverage

# E2E tests
npx playwright test

# Bundle analysis
npx vite-bundle-visualizer

# Lighthouse
npx lighthouse http://localhost:3000 --view
```

---

## TypeScript Review Checklist

- [ ] `strict: true` in tsconfig with `noUncheckedIndexedAccess`
- [ ] No `any` — use `unknown` and narrow
- [ ] No React hooks violations
- [ ] No default exports (named exports only)
- [ ] Barrel files use `export { x } from './x'`
- [ ] Types use `T` prefix, interfaces use `I` prefix
- [ ] No `useEffect` for derived state — use `useMemo` or compute inline
- [ ] Jotai atoms for shared state, TanStack Query for server state
- [ ] Error boundaries at feature boundaries
- [ ] Critical paths fail loudly (stall, don't skip)
- [ ] Non-critical paths degrade gracefully
- [ ] `const` preferred over `let`
- [ ] Promises properly awaited, no `.then()` chains
- [ ] No unhandled promise rejections
- [ ] Lazy loading for routes and heavy components
- [ ] Bundle size analyzed — no full library imports
- [ ] Accessibility: semantic HTML, keyboard nav, ARIA labels, error announcements
- [ ] JSDoc on components and hooks
- [ ] Props documented only when not self-evident from types
- [ ] Vitest for unit/integration, Playwright for E2E
- [ ] All user-facing strings are constants (localization ready)
- [ ] ESLint passes with strict TypeScript rules
- [ ] Prettier applied

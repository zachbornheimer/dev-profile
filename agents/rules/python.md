---
paths:
  - "**/*.py"
  - "**/pyproject.toml"
---

# Python Standards

Python-specific supplement. For universal standards, see `CODE_STANDARDS.md`. Everything in that document applies — this adds Python-specific conventions, patterns, and tooling.

**Python AI output is deceptively acceptable.** It runs, it looks reasonable, but it's missing type hints, using outdated patterns, importing from `os.path` instead of `pathlib`, using `dict` where `dataclass` belongs, and ignoring async where it matters. The goal here is Python that a senior engineer at Stripe or Dropbox would approve — not "it works."

---

## Type Everything

Python is dynamically typed. Your code is not. Type hints are mandatory on all function signatures, class attributes, and non-trivial variables.

```python
# Correct: fully typed
def calculate_premium(applicant: Applicant, plan: Plan) -> Money: ...


def get_active_plans(state: str, *, include_expired: bool = False) -> list[Plan]: ...


# Wrong: no types
def calculate_premium(applicant, plan): ...
```

Use modern type syntax (Python 3.10+):

```python
# Correct: modern union syntax
def process(value: str | int | None) -> str: ...


# Wrong: legacy typing
from typing import Optional, Union


def process(value: Union[str, int, Optional[str]]) -> str: ...


# Correct: built-in generics (3.9+)
def get_plans() -> list[Plan]: ...


scores: dict[str, float] = {}

# Wrong: typing module generics
from typing import List, Dict


def get_plans() -> List[Plan]: ...
```

**Run `mypy --strict` in CI.** Type errors are bugs, not warnings.

---

## Data Modeling

### Dataclasses Over Dicts

```python
# Correct: structured, typed, documented
from dataclasses import dataclass


@dataclass(frozen=True, slots=True)
class Applicant:
    name: str
    age: int
    state: str
    conditions: tuple[str, ...]


# Wrong: stringly-typed dictionary
applicant = {
    "name": "John Smith",
    "age": 67,
    "state": "TX",
    "conditions": ["diabetes"],
}
```

- `frozen=True` for immutability by default. Mutable only when explicitly needed.
- `slots=True` for memory efficiency and faster attribute access (Python 3.10+).
- Use `tuple` for immutable sequences in frozen dataclasses, not `list`.

### Pydantic for External Data

When parsing data from APIs, files, or user input — use Pydantic, not manual validation:

```python
from pydantic import BaseModel, Field, field_validator


class QuoteRequest(BaseModel):
    applicant_age: int = Field(ge=18, le=100)
    state: str = Field(min_length=2, max_length=2)
    face_value: int = Field(ge=1000, le=500_000)
    conditions: list[str] = Field(default_factory=list)

    @field_validator("state")
    @classmethod
    def validate_state(cls, v: str) -> str:
        return v.upper()
```

Pydantic validates at the boundary. Dataclasses model the domain internally. Don't mix them.

### Enums

```python
from enum import StrEnum


class PolicyStatus(StrEnum):
    ACTIVE = "active"
    PENDING = "pending"
    EXPIRED = "expired"


# Use StrEnum (3.11+) so values serialize naturally
# Use IntEnum only for numeric values
```

---

## Modern Patterns

### Pathlib Over os.path

```python
# Correct: pathlib
from pathlib import Path

config_path = Path.home() / ".config" / "app" / "settings.yaml"
if config_path.exists():
    content = config_path.read_text()

# Wrong: os.path
import os

config_path = os.path.join(os.path.expanduser("~"), ".config", "app", "settings.yaml")
if os.path.exists(config_path):
    with open(config_path, "r") as f:
        content = f.read()
```

### F-Strings

```python
# Correct: f-string
message = f"Plan '{plan.name}' not available in {state}"

# Wrong: format method
message = "Plan '{}' not available in {}".format(plan.name, state)

# Wrong: percent formatting
message = "Plan '%s' not available in %s" % (plan.name, state)

# Correct: debug format (3.8+)
logger.debug(f"{applicant.age=}, {applicant.state=}")
# outputs: applicant.age=67, applicant.state='TX'
```

### Structural Pattern Matching (3.10+)

```python
# Correct: match statement for complex dispatch
match response.status_code:
    case 200:
        return parse_success(response)
    case 404:
        raise PlanNotFoundException(plan_name)
    case 429:
        retry_after = int(response.headers.get("Retry-After", 60))
        raise RateLimitError(retry_after=retry_after)
    case status if 500 <= status < 600:
        raise ServerError(f"Upstream returned {status}")
    case _:
        raise UnexpectedResponseError(response.status_code)
```

### Context Managers

```python
# Correct: context manager for resource cleanup
from contextlib import contextmanager


@contextmanager
def database_transaction(db: Database):
    tx = db.begin()
    try:
        yield tx
        tx.commit()
    except Exception:
        tx.rollback()
        raise


with database_transaction(db) as tx:
    tx.execute(...)
```

---

## Async

Use `asyncio` for I/O-bound concurrency. Use `multiprocessing` for CPU-bound parallelism. Never use `threading` for I/O.

```python
# Correct: async for concurrent I/O
import asyncio
import httpx


async def fetch_all_plans(plan_names: list[str]) -> list[Plan]:
    async with httpx.AsyncClient() as client:
        tasks = [fetch_plan(client, name) for name in plan_names]
        return await asyncio.gather(*tasks)


async def fetch_plan(client: httpx.AsyncClient, name: str) -> Plan:
    response = await client.get(f"/api/v1/plans/{name}")
    response.raise_for_status()
    return Plan.model_validate(response.json())
```

**Never block the event loop:**

```python
# Wrong: blocking call in async context
async def process():
    data = requests.get(url)  # blocks the entire event loop


# Correct: use async client
async def process():
    async with httpx.AsyncClient() as client:
        response = await client.get(url)
```

---

## Error Handling

```python
# Correct: custom exception with context
class EvaluationError(Exception):
    def __init__(self, applicant_id: int, plan_name: str, reason: str):
        self.applicant_id = applicant_id
        self.plan_name = plan_name
        self.reason = reason
        super().__init__(
            f"Evaluation failed for applicant {applicant_id} "
            f"on plan '{plan_name}': {reason}"
        )


# Correct: exception chaining
try:
    result = engine.evaluate(applicant)
except PlanNotFoundError as e:
    raise EvaluationError(
        applicant_id=applicant.id,
        plan_name=plan_name,
        reason="Plan not found",
    ) from e
```

**Never use bare `except:`:**

```python
# Wrong: catches SystemExit, KeyboardInterrupt, everything
try:
    process()
except:
    pass

# Wrong: too broad
try:
    process()
except Exception:
    pass  # swallowed

# Correct: specific exceptions
try:
    process()
except (ConnectionError, TimeoutError) as e:
    logger.warning(f"Transient failure, retrying: {e}")
    retry()
```

---

## Testing

Use `pytest`. Not `unittest`. Pytest is the Python community standard.

```python
# Correct: pytest with descriptive names
import pytest


class TestPremiumCalculation:
    def test_returns_monthly_premium_for_standard_plan(
        self, pricing_engine: PricingEngine
    ) -> None:
        applicant = make_applicant(age=45, state="TX")
        plan = make_plan(name="whole-life-standard")

        premium = pricing_engine.calculate(applicant, plan)

        assert premium.monthly == Decimal("45.20")
        assert premium.currency == "USD"

    def test_raises_for_applicant_in_excluded_state(
        self, pricing_engine: PricingEngine
    ) -> None:
        applicant = make_applicant(age=45, state="NY")
        plan = make_plan(name="whole-life-standard", excluded_states=["NY"])

        with pytest.raises(StateExcludedError, match="NY"):
            pricing_engine.calculate(applicant, plan)
```

### Fixtures

```python
# conftest.py
import pytest


@pytest.fixture
def pricing_engine(mock_rate_table: RateTableInterface) -> PricingEngine:
    return PricingEngine(rate_table=mock_rate_table)


@pytest.fixture
def mock_rate_table() -> RateTableInterface:
    return MockRateTable(default_rate=Decimal("0.50"))
```

### Parametrize for Table-Driven Tests

```python
@pytest.mark.parametrize(
    "age,state,expected_eligible",
    [
        (17, "TX", False),  # under minimum age
        (18, "TX", True),  # at minimum age
        (85, "TX", True),  # at maximum age
        (86, "TX", False),  # over maximum age
        (45, "NY", False),  # excluded state
        (45, "TX", True),  # standard case
    ],
)
def test_eligibility(age: int, state: str, expected_eligible: bool) -> None:
    applicant = make_applicant(age=age, state=state)
    assert applicant.is_eligible() == expected_eligible
```

---

## Project Structure

```text
project/
├── src/
│   └── project_name/
│       ├── __init__.py
│       ├── engine/
│       │   ├── __init__.py
│       │   ├── evaluator.py
│       │   └── pricing.py
│       ├── models/
│       │   ├── __init__.py
│       │   ├── applicant.py
│       │   └── plan.py
│       └── api/
│           ├── __init__.py
│           └── routes.py
├── tests/
│   ├── conftest.py
│   ├── test_evaluator.py
│   └── test_pricing.py
├── pyproject.toml
├── Makefile
└── README.md
```

Use `pyproject.toml` for all configuration — not `setup.py`, not `setup.cfg`. Those are legacy.

---

## Documentation

Use Google-style docstrings:

```python
def evaluate_applicant(
    applicant: Applicant,
    plans: list[Plan],
    *,
    strict: bool = False,
) -> EvaluationResult:
    """Evaluate an applicant against all available plans.

    Checks eligibility, medical conditions, and medication interactions
    for each plan. Returns decisions for all plans, not just approved ones.

    Args:
        applicant: The person applying for coverage.
        plans: Insurance plans to evaluate against.
        strict: If True, reject on any warning. Defaults to False.

    Returns:
        EvaluationResult containing decisions for each plan.

    Raises:
        InvalidApplicantError: If applicant data is incomplete.
        EvaluationTimeout: If evaluation exceeds 30 seconds.
    """
```

---

## Modernization and Tooling

**Ruff replaces everything.** Format, lint, modernize — one tool.

```toml
# pyproject.toml
[tool.ruff]
target-version = "py312"
line-length = 88

[tool.ruff.lint]
select = [
  "E", # pycodestyle errors
  "W", # pycodestyle warnings
  "F", # pyflakes
  "UP", # pyupgrade (modernizer)
  "B", # flake8-bugbear
  "SIM", # flake8-simplify
  "I", # isort
  "N", # pep8-naming
  "S", # flake8-bandit (security)
  "C4", # flake8-comprehensions
  "DTZ", # flake8-datetimez
  "RUF", # ruff-specific rules
]
fixable = ["ALL"]

[tool.ruff.format]
quote-style = "double"

[tool.mypy]
strict = true
```

```bash
# Format
ruff format

# Lint + modernize + fix
ruff check --fix

# Type check
mypy --strict

# Test
pytest -x --tb=short

# Test with coverage
pytest --cov=src --cov-report=term-missing

# Profile
python -m cProfile -o profile.prof script.py
# Then analyze:
python -m pstats profile.prof
# Or use snakeviz for visual:
snakeviz profile.prof
```

### Memory Profiling

```bash
# Install
pip install memray

# Profile
memray run script.py
memray flamegraph memray-output.bin
```

---

## Python Review Checklist

- [ ] Type hints on all function signatures, return types, and class attributes
- [ ] `mypy --strict` passes
- [ ] `dataclass(frozen=True, slots=True)` for domain models
- [ ] Pydantic for external data validation at boundaries
- [ ] `pathlib.Path` instead of `os.path`
- [ ] f-strings for all string formatting
- [ ] `StrEnum` / `IntEnum` instead of string constants
- [ ] `asyncio` + `httpx` for concurrent I/O, not `threading` + `requests`
- [ ] No bare `except:` — specific exception types only
- [ ] Exception chaining with `from e`
- [ ] `pytest` with descriptive test names and parametrize
- [ ] `pyproject.toml` for all config — no `setup.py`
- [ ] Ruff passes with UP (pyupgrade) rules enabled
- [ ] All user-facing strings are constants (localization ready)

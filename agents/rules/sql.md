---
paths:
  - "**/*.sql"
  - "**/migrations/**"
---

# SQL & PostgreSQL Standards

SQL-specific supplement. For universal standards, see `CODE_STANDARDS.md`. Everything in that document applies — this adds SQL-specific conventions, patterns, and gotchas.

**AI writes dangerous SQL.** Unparameterized queries, missing indexes, `SELECT *` everywhere, `DELETE` without `WHERE` guards, no transaction safety, no `EXPLAIN ANALYZE`. Every rule here exists to prevent data loss and performance disasters.

---

## Query Safety

### Always Parameterize

```sql
-- Wrong: SQL injection vulnerability
SELECT * FROM policies WHERE holder_id = ' || user_input || '

-- Wrong: string interpolation (in any language)
query = f"SELECT * FROM policies WHERE holder_id = '{holder_id}'"

-- Correct: parameterized (language-specific)
-- Go:    db.QueryRow("SELECT ... WHERE holder_id = $1", holderID)
-- PHP:   $wpdb->prepare("SELECT ... WHERE holder_id = %d", $holderId)
-- Python: cursor.execute("SELECT ... WHERE holder_id = %s", (holder_id,))
-- Perl:  $sth = $dbh->prepare("SELECT ... WHERE holder_id = ?");
```

No exceptions. Not even for "internal" queries. Not even for "trusted" input.

### Never SELECT *

```sql
-- Wrong: returns all columns, breaks when schema changes
SELECT * FROM policies WHERE state = 'TX';

-- Correct: explicit columns, immune to schema changes
SELECT id, holder_id, plan_id, premium, state, status
FROM policies
WHERE state = 'TX';
```

`SELECT *` in application code is a bug waiting to happen. New columns appear, column order changes, unnecessary data transfers waste bandwidth. The only acceptable use is in one-off exploratory queries.

### Destructive Operations Need Guards

```sql
-- Wrong: deletes the entire table if WHERE is accidentally omitted
DELETE FROM policies;

-- Correct: always include WHERE and LIMIT for safety
DELETE FROM policies
WHERE status = 'expired'
  AND updated_at < NOW() - INTERVAL '90 days'
LIMIT 1000;

-- Correct: verify count before executing
BEGIN;
SELECT count(*) FROM policies WHERE status = 'expired' AND updated_at < NOW() - INTERVAL '90 days';
-- Check the count is reasonable, then:
DELETE FROM policies WHERE status = 'expired' AND updated_at < NOW() - INTERVAL '90 days';
COMMIT;
```

Large deletes should be batched. Never delete millions of rows in a single transaction — it holds locks and bloats WAL.

---

## Naming

```sql
-- Tables: plural snake_case
CREATE TABLE policies (...);
CREATE TABLE plan_conditions (...);

-- Columns: singular snake_case
holder_id, plan_name, face_value, created_at, updated_at

-- Indexes: descriptive
CREATE INDEX idx_policies_state_status ON policies (state, status);
CREATE UNIQUE INDEX idx_holders_email ON holders (email);

-- Constraints: descriptive
CONSTRAINT fk_policies_holder FOREIGN KEY (holder_id) REFERENCES holders (id)
CONSTRAINT chk_face_value_positive CHECK (face_value > 0)

-- Functions: verb_noun
CREATE FUNCTION calculate_premium(...) RETURNS ...
CREATE FUNCTION get_active_plans(...) RETURNS ...
```

**Reserved words as identifiers require quoting and cause confusion. Avoid them.** Don't name a column `user`, `order`, `table`, `type`, `status` (status is borderline but ubiquitous enough to be OK). Use `account`, `sort_order`, `policy_type` instead.

---

## Schema Design

### Use Appropriate Types

```sql
-- Correct: proper types
CREATE TABLE policies (
    id          BIGSERIAL PRIMARY KEY,
    holder_id   BIGINT NOT NULL REFERENCES holders (id),
    plan_id     BIGINT NOT NULL REFERENCES plans (id),
    face_value  NUMERIC(12, 2) NOT NULL,     -- money: use NUMERIC, not FLOAT
    state       CHAR(2) NOT NULL,             -- fixed-length state code
    status      TEXT NOT NULL DEFAULT 'pending',
    metadata    JSONB,                        -- JSONB not JSON (indexable, binary)
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
```

- **Money:** `NUMERIC(precision, scale)`, never `FLOAT` or `DOUBLE PRECISION`. Floating point arithmetic creates rounding errors that compound in financial calculations.
- **Timestamps:** Always `TIMESTAMPTZ` (with time zone), never `TIMESTAMP`. Without timezone, you're storing ambiguous data that breaks when servers move or DST changes.
- **JSON:** Always `JSONB`, not `JSON`. JSONB is parsed once on insert, stored in binary, and can be indexed. JSON stores raw text and must be re-parsed on every read.
- **UUIDs:** Use `UUID` type, not `VARCHAR(36)`. The native type is 16 bytes vs 36 bytes and has comparison optimized at the engine level.
- **Booleans:** Use `BOOLEAN`, not `INT` with 0/1.
- **IDs:** Use `BIGSERIAL` or `BIGINT` for auto-increment. Regular `SERIAL`/`INT` maxes out at 2.1 billion — sounds like a lot until a high-write table hits it.

### Every Table Gets Timestamps

```sql
created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
```

Non-negotiable. Every table, every time. You will need these for debugging, auditing, and data reconciliation.

### Index Strategy

```sql
-- Index columns that appear in WHERE, JOIN, and ORDER BY
CREATE INDEX idx_policies_state ON policies (state);

-- Composite index: left-to-right ordering matters
-- This serves WHERE state = 'TX' AND status = 'active'
-- AND serves WHERE state = 'TX' (without status)
-- But does NOT serve WHERE status = 'active' (without state)
CREATE INDEX idx_policies_state_status ON policies (state, status);

-- Partial index: index only the rows that matter
CREATE INDEX idx_policies_active ON policies (holder_id)
    WHERE status = 'active';

-- Covering index: include columns to avoid table lookup
CREATE INDEX idx_policies_state_covering ON policies (state)
    INCLUDE (holder_id, premium);

-- GIN index for JSONB queries
CREATE INDEX idx_policies_metadata ON policies USING GIN (metadata);
```

**Don't over-index.** Every index slows INSERT/UPDATE/DELETE and consumes disk. Index what your queries actually use. Verify with `EXPLAIN ANALYZE`.

---

## Query Patterns

### Use CTEs for Readability

```sql
-- Correct: CTE makes intent clear
WITH active_policies AS (
    SELECT holder_id, plan_id, premium
    FROM policies
    WHERE status = 'active'
      AND state = 'TX'
),
holder_totals AS (
    SELECT holder_id, SUM(premium) AS total_premium
    FROM active_policies
    GROUP BY holder_id
)
SELECT h.name, ht.total_premium
FROM holder_totals ht
JOIN holders h ON h.id = ht.holder_id
ORDER BY ht.total_premium DESC;
```

### Explicit JOIN Syntax

```sql
-- Wrong: implicit join (ANSI-89)
SELECT p.*, h.name
FROM policies p, holders h
WHERE p.holder_id = h.id;

-- Correct: explicit JOIN (ANSI-92)
SELECT p.id, p.premium, h.name
FROM policies p
JOIN holders h ON h.id = p.holder_id;
```

### Pagination

```sql
-- Correct: keyset pagination (fast, stable)
SELECT id, holder_id, premium
FROM policies
WHERE id > :last_seen_id
ORDER BY id
LIMIT 20;

-- Acceptable but slow for deep pages: offset pagination
SELECT id, holder_id, premium
FROM policies
ORDER BY id
LIMIT 20 OFFSET 1000;
-- OFFSET 1000000 is a performance disaster — it scans and discards a million rows
```

---

## Migrations

### Migration Safety

- **Every migration must be reversible.** Include both `up` and `down`. If a migration cannot be reversed (data-destroying), document this explicitly and require manual approval.
- **Never drop columns in the same deploy as code changes.** First: deploy code that doesn't use the column. Second: after the deploy is stable, migrate to drop the column.
- **Add columns as nullable first.** Then backfill. Then add the NOT NULL constraint. Adding a NOT NULL column to a large table locks it.
- **Large table migrations must not lock.** Use `CREATE INDEX CONCURRENTLY` instead of `CREATE INDEX`. Add constraints with `NOT VALID` then `VALIDATE CONSTRAINT` separately.

```sql
-- Wrong: locks the table for the entire index build
CREATE INDEX idx_policies_state ON policies (state);

-- Correct: allows concurrent reads/writes during build
CREATE INDEX CONCURRENTLY idx_policies_state ON policies (state);
```

### Migration Naming

```text
YYYYMMDDHHMMSS_descriptive_name.sql
20250315120000_add_state_to_policies.sql
20250316090000_create_plan_conditions_table.sql
```

---

## Transactions

```sql
-- Correct: explicit transaction boundaries for multi-step operations
BEGIN;

UPDATE policies SET status = 'expired'
WHERE status = 'active'
  AND expiry_date < NOW();

INSERT INTO audit_log (action, table_name, affected_count)
VALUES ('expire_policies', 'policies', (SELECT count(*) FROM policies WHERE status = 'expired'));

COMMIT;
```

Keep transactions short. Long-running transactions hold locks and block other queries. If a batch operation touches many rows, break it into smaller transactions.

---

## Performance

### EXPLAIN ANALYZE Everything

Before any query goes to production, run it with `EXPLAIN ANALYZE`:

```sql
EXPLAIN ANALYZE
SELECT p.id, p.premium, h.name
FROM policies p
JOIN holders h ON h.id = p.holder_id
WHERE p.state = 'TX'
  AND p.status = 'active';
```

**Red flags in EXPLAIN output:**

- `Seq Scan` on a large table (missing index)
- `Nested Loop` with high row counts (consider hash or merge join)
- `Sort` with `external merge` (insufficient `work_mem`)
- High `actual time` vs `estimated time` (stale statistics, run `ANALYZE`)

### Think at 1 Billion Rows

Design every query as if the table has a billion rows. This means: indexed lookups, not full scans. Paginated results, not unbounded selects. Batched operations, not single massive transactions.

### N+1 Queries

```text
-- Wrong: query per row (from application code)
for holder in holders:
    policies = db.query("SELECT * FROM policies WHERE holder_id = ?", holder.id)

-- Correct: single query with join or IN clause
SELECT p.*, h.name
FROM policies p
JOIN holders h ON h.id = p.holder_id
WHERE h.id IN (1, 2, 3, 4, 5);
```

This is the most common performance disaster in application code. Use eager loading, joins, or batch queries.

---

## PostgreSQL-Specific

### Row-Level Security

For multi-tenant data:

```sql
ALTER TABLE policies ENABLE ROW LEVEL SECURITY;

CREATE POLICY tenant_isolation ON policies
    USING (tenant_id = current_setting('app.current_tenant')::BIGINT);
```

### Advisory Locks

For distributed coordination without table-level locking:

```sql
-- Acquire advisory lock (blocks until available)
SELECT pg_advisory_lock(hashtext('evaluate_plan_' || plan_id::TEXT));

-- Do work...

-- Release
SELECT pg_advisory_unlock(hashtext('evaluate_plan_' || plan_id::TEXT));
```

### LISTEN/NOTIFY for Real-Time

```sql
-- Publisher
NOTIFY plan_updated, '{"plan_id": 42, "action": "activated"}';

-- Subscriber (in application code)
LISTEN plan_updated;
```

---

## Formatting

SQL keywords uppercase, identifiers lowercase. Indentation with 4 spaces.

```sql
SELECT
    p.id,
    p.holder_id,
    p.premium,
    h.name AS holder_name
FROM policies p
JOIN holders h ON h.id = p.holder_id
WHERE p.state = 'TX'
  AND p.status = 'active'
ORDER BY p.premium DESC
LIMIT 20;
```

---

## Tooling

```bash
# Format + lint
sqlfluff fix --dialect postgres .

# Lint only
sqlfluff lint --dialect postgres .

# Performance analysis
EXPLAIN ANALYZE <query>;

# Statistics update
ANALYZE <table>;
```

SQLFluff config (`.sqlfluff`):

```ini
[sqlfluff]
dialect = postgres
rules = core
max_line_length = 120

[sqlfluff:rules:capitalisation.keywords]
capitalisation_policy = upper

[sqlfluff:rules:capitalisation.identifiers]
extended_capitalisation_policy = lower
```

---

## SQL Review Checklist

- [ ] All queries parameterized — no string concatenation
- [ ] No `SELECT *` in application code
- [ ] Destructive operations have WHERE clauses and are batched
- [ ] Money stored as `NUMERIC`, not `FLOAT`
- [ ] Timestamps use `TIMESTAMPTZ`, not `TIMESTAMP`
- [ ] JSON stored as `JSONB`, not `JSON`
- [ ] `created_at` and `updated_at` on every table
- [ ] Indexes serve actual query patterns (verified with `EXPLAIN ANALYZE`)
- [ ] Composite indexes ordered for query selectivity
- [ ] Migrations are reversible and don't lock tables
- [ ] Column additions are nullable-first, then backfill, then constrain
- [ ] `CREATE INDEX CONCURRENTLY` for production tables
- [ ] No N+1 queries in application code
- [ ] Transactions are short and explicit
- [ ] `sqlfluff` passes with postgres dialect
- [ ] Keywords uppercase, identifiers lowercase

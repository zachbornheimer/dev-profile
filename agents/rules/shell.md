---
paths:
  - "**/*.sh"
  - "**/*.bash"
  - "**/*.zsh"
---

# Shell & Scripting Standards

Standards for bash, PowerShell, and batch scripts. For universal standards, see `CODE_STANDARDS.md`.

**Shell scripts are the most dangerous code in your codebase.** They run with your permissions, they fail silently by default, they break on spaces in filenames, and AI writes them like it's never been burned. Every rule here exists because the default behavior of shell scripting is wrong.

---

## Bash

### Every Script Starts With

```bash
#!/usr/bin/env bash
set -euo pipefail
```

No exceptions. Here's what each flag does and why you need it:

- `set -e` — Exit on any command failure. Without this, the script continues after errors, executing commands in a corrupted state. This is the single most important line.
- `set -u` — Treat unset variables as errors. Without this, `$UNSET_VAR` silently expands to empty string, causing commands like `rm -rf /$UNSET_VAR` to delete your root filesystem.
- `set -o pipefail` — A pipeline fails if ANY command in it fails, not just the last one. Without this, `failing_command | grep something` succeeds because `grep` succeeded, hiding the failure.

### Cleanup on Exit

Use `trap` for any script that creates temporary files, starts processes, or acquires resources:

```bash
#!/usr/bin/env bash
set -euo pipefail

TMPDIR=""

cleanup() {
    if [[ -n "${TMPDIR}" && -d "${TMPDIR}" ]]; then
        rm -rf "${TMPDIR}"
    fi
}
trap cleanup EXIT

TMPDIR=$(mktemp -d)
# ... use TMPDIR ...
# cleanup runs automatically on exit, error, or interrupt
```

### Quote Everything

```bash
# Correct: quoted variables
cp "${source_file}" "${dest_dir}/"
if [[ -f "${config_path}" ]]; then
    # ...
fi

# Wrong: unquoted — breaks on spaces, glob expansion
cp $source_file $dest_dir/
if [ -f $config_path ]; then
    # ...
fi
```

**The only exception:** Inside `[[ ]]`, word splitting doesn't occur, but quote anyway for consistency and readability.

### Use `[[ ]]` Not `[ ]`

```bash
# Correct: bash conditional
if [[ -f "${file}" && "${status}" == "active" ]]; then
    # ...
fi

# Wrong: POSIX test — no && inside, word splitting issues
if [ -f "$file" ] && [ "$status" = "active" ]; then
    # ...
fi
```

`[[ ]]` is a bash built-in. It handles spaces, pattern matching, and regex without word splitting surprises.

### Variables

```bash
# Correct: uppercase for exported/environment, lowercase for local
export DATABASE_URL="postgres://..."
readonly MAX_RETRIES=3

local file_path="${1}"
local retry_count=0

# Correct: declare local variables
my_function() {
    local result=""
    local -r config_file="${1}"  # readonly local
    # ...
}

# Wrong: global variables everywhere
FILE_PATH=$1
RETRY_COUNT=0
```

### Functions

```bash
# Correct: function with local variables and error handling
get_plan_status() {
    local -r plan_name="${1:?Plan name is required}"
    local status

    status=$(curl --silent --fail "https://api.example.com/plans/${plan_name}/status") \
        || { echo "Failed to fetch status for plan: ${plan_name}" >&2; return 1; }

    echo "${status}"
}

# Usage with error checking
if ! plan_status=$(get_plan_status "whole-life"); then
    echo "Could not determine plan status" >&2
    exit 1
fi
```

### Prefer Built-in Over External

```bash
# Correct: bash string manipulation
filename="${path##*/}"           # basename
dirname="${path%/*}"             # dirname
extension="${filename##*.}"      # file extension
name="${filename%.*}"            # name without extension

# Acceptable but slower: external commands
filename=$(basename "${path}")
dirname=$(dirname "${path}")
```

### Arrays

```bash
# Correct: proper array usage
declare -a files=()
while IFS= read -r -d '' file; do
    files+=("${file}")
done < <(find . -name "*.tf" -print0)

# Process array
for file in "${files[@]}"; do
    echo "Processing: ${file}"
done

# Wrong: parsing ls output
for file in $(ls *.tf); do  # breaks on spaces, glob issues
    # ...
done
```

### Logging

```bash
# Correct: structured logging to stderr
log_info()  { echo "[INFO]  $(date -Iseconds) $*" >&2; }
log_warn()  { echo "[WARN]  $(date -Iseconds) $*" >&2; }
log_error() { echo "[ERROR] $(date -Iseconds) $*" >&2; }

log_info "Starting deployment for ${ENVIRONMENT}"
log_error "Failed to connect to database: ${DB_HOST}"

# stdout is for output/data. stderr is for logging.
# This allows: ./script.sh 2>script.log | process_output
```

### Script Structure

```bash
#!/usr/bin/env bash
set -euo pipefail

# Constants
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly MAX_RETRIES=3

# Functions (defined before use)
usage() {
    cat <<EOF
Usage: $(basename "$0") [options] <environment>

Options:
    -h, --help      Show this help
    -v, --verbose   Enable verbose output
    -d, --dry-run   Show what would be done

Arguments:
    environment     Target environment (dev|staging|prod)
EOF
}

main() {
    local environment="${1:?Environment is required. Use -h for help.}"
    local verbose=false
    local dry_run=false

    # Parse options...

    log_info "Deploying to ${environment}"
    # ... main logic ...
}

# Entry point
main "$@"
```

---

## PowerShell

For Windows automation. Use PowerShell 7+ (pwsh), not Windows PowerShell 5.1.

### Every PowerShell Script Starts With

```powershell
#Requires -Version 7.0
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
```

- `Set-StrictMode -Version Latest` — equivalent to bash `set -u`. Catches uninitialized variables.
- `$ErrorActionPreference = 'Stop'` — equivalent to bash `set -e`. Stops on errors instead of continuing.

### Use Approved Verbs

PowerShell has a standard verb list. Use it.

```powershell
# Correct: approved verbs
function Get-PlanStatus { ... }
function Set-Configuration { ... }
function New-DeploymentPackage { ... }
function Remove-TempFiles { ... }

# Wrong: non-standard verbs
function Fetch-PlanStatus { ... }
function Create-Package { ... }
function Delete-Files { ... }
```

Run `Get-Verb` to see the full approved list.

### Parameter Validation

```powershell
function Deploy-Application {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('dev', 'staging', 'prod')]
        [string]$Environment,

        [Parameter()]
        [ValidateRange(1, 10)]
        [int]$MaxRetries = 3,

        [switch]$DryRun
    )

    if ($DryRun) {
        Write-Information "Would deploy to $Environment"
        return
    }

    # ... deployment logic ...
}
```

### Error Handling

```powershell
# Correct: try/catch with context
try {
    $result = Invoke-RestMethod -Uri $apiUrl -Method Get
}
catch [System.Net.Http.HttpRequestException] {
    Write-Error "API request failed for $planName : $_"
    throw
}

# Correct: cleanup in finally
try {
    $tempDir = New-TemporaryFile | ForEach-Object {
        Remove-Item $_; New-Item -ItemType Directory -Path $_
    }
    # ... use temp dir ...
}
finally {
    if (Test-Path $tempDir) {
        Remove-Item -Recurse -Force $tempDir
    }
}
```

---

## Batch Files (.bat / .cmd)

Batch scripting is legacy. Use PowerShell for new Windows automation. When you must maintain existing batch files:

### Every Batch Script Starts With

```batch
@echo off
setlocal enabledelayedexpansion
```

- `@echo off` — Don't echo every command.
- `setlocal` — Scope variable changes to this script. Without this, variables leak into the parent shell.
- `enabledelayedexpansion` — Required for variables inside loops to work correctly. Use `!var!` instead of `%var%` inside blocks.

### Error Checking

```batch
@echo off
setlocal enabledelayedexpansion

:: Check for required tools
where /q docker || (
    echo ERROR: docker is not installed or not in PATH
    exit /b 1
)

:: Check error after each critical command
call :build_app
if errorlevel 1 (
    echo ERROR: Build failed
    exit /b 1
)

:: Use exit /b to return error codes, not just exit
exit /b 0

:build_app
    docker build -t myapp . || exit /b 1
    exit /b 0
```

### Batch Variables

```batch
:: Correct: use setlocal to scope variables
setlocal
set "PROJECT_DIR=%~dp0"
set "BUILD_DIR=%PROJECT_DIR%build"

:: Wrong: unquoted set — trailing spaces become part of value
set PROJECT_DIR=%~dp0
:: This has a trailing space if the line has one!

:: Correct: delayed expansion in loops
for %%f in (*.txt) do (
    set "current=%%f"
    echo Processing: !current!
)

:: Wrong: immediate expansion in loops (always gets first value)
for %%f in (*.txt) do (
    set "current=%%f"
    echo Processing: %current%
)
```

---

## Common Gotchas (All Shell Languages)

**Exit codes are fragile:**

```bash
# This SILENTLY succeeds even if grep finds nothing (with set -e)
count=$(grep -c "pattern" file.txt || true)
# Add || true only when you genuinely want to continue on failure

# This exits the script (with set -e) if grep finds nothing
count=$(grep -c "pattern" file.txt)
```

**Subshells don't propagate variables:**

```bash
# Wrong: variable set in pipeline subshell is lost
echo "hello" | while read -r line; do
    result="${line}"  # this variable disappears
done
echo "${result}"  # empty!

# Correct: process substitution avoids subshell
while read -r line; do
    result="${line}"
done < <(echo "hello")
echo "${result}"  # "hello"
```

**Heredocs for multi-line strings:**

```bash
# Correct: heredoc for multi-line
cat <<'EOF'
This is a multi-line string.
Variables like $HOME are NOT expanded (single-quoted heredoc).
EOF

cat <<EOF
This expands variables: $HOME
EOF
```

---

## Tooling

```bash
# Bash: format
shfmt -w script.sh

# Bash: lint
shellcheck script.sh

# PowerShell: lint
Invoke-ScriptAnalyzer -Path script.ps1 -Severity Warning

# Both: run in CI
```

### shellcheck Integration

shellcheck catches the most dangerous bash mistakes. It should run through Trunk, Lefthook, and CI. Common directives when you genuinely need to suppress:

```bash
# shellcheck disable=SC2086  # Word splitting is intentional here
docker run $DOCKER_ARGS image
```

But like nolint in Go — suppressions are almost never acceptable. Fix the code.

---

## Shell Review Checklist

- [ ] `set -euo pipefail` at top of every bash script
- [ ] `Set-StrictMode -Version Latest` and `$ErrorActionPreference = 'Stop'` in PowerShell
- [ ] All variables quoted in bash
- [ ] `[[ ]]` not `[ ]` for bash conditionals
- [ ] `trap cleanup EXIT` for any script that creates temporary resources
- [ ] Local variables declared with `local` in bash functions
- [ ] Error checking after every critical command
- [ ] `shellcheck` passes with no warnings
- [ ] No parsing of `ls` output — use `find` with `-print0` or globs
- [ ] stdout for data, stderr for logging
- [ ] Script has `usage()` function and `--help` flag
- [ ] New Windows automation uses PowerShell 7+, not batch

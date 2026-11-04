#!/usr/bin/env bash
# Real scanners and Git fixtures; --original exercises the old commands.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
mode="${1:---corrected}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL gate inputs: $*" >&2; cat "$work/output" >&2; exit 1; }
for tool in git hk betterleaks; do
	command -v "$tool" >/dev/null || { echo "Required fixture tool missing: $tool" >&2; exit 1; }
done
unset BETTERLEAKS_CONFIG GITLEAKS_CONFIG BETTERLEAKS_CONFIG_TOML GITLEAKS_CONFIG_TOML
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=Fixture GIT_COMMITTER_NAME=Fixture
export GIT_AUTHOR_EMAIL=fixture@example.invalid GIT_COMMITTER_EMAIL=fixture@example.invalid
scan() {
	if [[ "$mode" == --original ]]; then
		betterleaks dir --redact --verbose --no-banner "$@" >"$work/output" 2>&1
	else
		"$root/bin/dev-profile-secret-policy" "$@" >"$work/output" 2>&1
	fi
}
size() {
	if [[ "$mode" == --original-size ]]; then
		hk util check-added-large-files existing.bin >"$work/output" 2>&1
	else
		"$root/bin/dev-profile-introduced-files" >"$work/output" 2>&1
	fi
}
git init -q -b main "$work/repo"
cd "$work/repo"
printf 'safe\n' >.chezmoiroot
secret="ghp_$(printf '7f3c9a1e5b2d8f4a6c0e9b3d7a1f5c8e2b4d')"
printf 'token = "%s"\n' "$secret" >checksum.txt
betterleaks dir --redact --no-banner checksum.txt >"$work/output" 2>&1 && fail 'control secret was not detected'
cat >.gitleaks.toml <<EOF
[extend]
useDefault = true
[[allowlists]]
description = "Fixture exact checksum false positive"
regexTarget = "secret"
regexes = ['''$secret''']
EOF
scan .chezmoiroot checksum.txt || fail 'first file must not hide repository policy'
printf '[extend]\nuseDefault = true\n' >"$work/strict.toml"
for variable in BETTERLEAKS_CONFIG GITLEAKS_CONFIG; do
	export "$variable=$work/strict.toml"
	if scan checksum.txt; then fail "$variable must override root allowlist"; fi
	unset "$variable"
done
for variable in BETTERLEAKS_CONFIG_TOML GITLEAKS_CONFIG_TOML; do
	export "$variable=$(cat "$work/strict.toml")"
	if scan checksum.txt; then fail "$variable must override root allowlist"; fi
	unset "$variable"
done
if scan -c "$work/strict.toml" checksum.txt; then fail 'explicit config must win'; fi
cp "$work/strict.toml" .betterleaks.toml
if scan checksum.txt; then fail '.betterleaks.toml must precede .gitleaks.toml'; fi
rm .betterleaks.toml
printf 'token = "ghp_%s"\n' '9a5d7b3e1f8c6a2d4b0e9f7a5c3d1b8e6f4a' >real-secret.txt
if scan .chezmoiroot real-secret.txt; then fail 'nonallowlisted synthetic secret must fail'; fi
rm real-secret.txt checksum.txt .gitleaks.toml
scan .chezmoiroot || fail 'default policy must accept clean input without root config'
mkdir "$work/empty-path"
if PATH="$work/empty-path" /bin/bash "$root/bin/dev-profile-secret-policy" .chezmoiroot >"$work/output" 2>&1; then
	fail 'missing scanner must fail closed'
fi
head -c 600000 /dev/zero >existing.bin
printf 'small\n' >small.txt
git add .
git commit -qm baseline
git update-ref refs/remotes/origin/main HEAD
size || fail 'existing remote large file must pass'
head -c 700000 /dev/zero >existing.bin
head -c 600000 /dev/zero >small.txt
size || fail 'modified remote paths retain added-only semantics'
for state in untracked staged committed; do
	name="new $state.bin"
	head -c 600000 /dev/zero >"$name"
	if [[ "$state" != untracked ]]; then git add "$name"; fi
	if [[ "$state" == committed ]]; then git commit -qm addition; fi
	if size; then fail "large $state addition must fail"; fi
	grep -F "$name" "$work/output" >/dev/null || fail 'failure must identify introduced file'
	if [[ "$state" == untracked ]]; then rm "$name"; else git rm -q -f "$name"; fi
done
git commit -qm removal
size || fail 'removed introduced paths must not veto'
git update-ref -d refs/remotes/origin/main
if size; then fail 'unknown remote baseline must fail closed'; fi
echo 'gate input fixtures ok'

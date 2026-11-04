#!/usr/bin/env bash
# Exercise both public hk check paths using real ShellCheck and native zsh.
set -euo pipefail
owner="$(cd "${1:?usage: shell-routing-fixture.sh OWNER}" && pwd -P)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export PATH="$owner/bin:$PATH"
# A project HK_FILE outside this repository scopes its steps outside the input
# tree. Copy the unchanged owner policy into the consumer, as deployment does.
cp "$owner/hk/hk.pkl" "$work/hk.pkl"
export HK_FILE="$work/hk.pkl"
export HK_CONFIG_DIR="$work/user-hk"
mkdir -p "$HK_CONFIG_DIR"
fail() {
	echo "FAIL shell routing: $*" >&2
	[[ ! -f "$work/output" ]] || cat "$work/output" >&2
	exit 1
}
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=Fixture GIT_COMMITTER_NAME=Fixture
export GIT_AUTHOR_EMAIL=fixture@example.invalid GIT_COMMITTER_EMAIL=fixture@example.invalid
cd "$work"
git init -q
# Even explicit pre-push file selection resolves HEAD before running its step.
git commit --allow-empty -qm baseline
git init -q --bare -b main "$work/remote.git"
git remote add origin "$work/remote.git"
git push -q -u origin HEAD:main
git remote set-head origin main
cat >valid.zsh <<'SCRIPT'
#!/usr/bin/env zsh
items=(one two)
print -r -- ${^items}
SCRIPT
cp valid.zsh 'zsh shebang.sh'
printf 'items=(one two)\nprint -r -- ${^items}\n' >suffix-only.zsh
cp valid.zsh extensionless-zsh
cat >env-s.sh <<'SCRIPT'
#!/usr/bin/env -S zsh -f
items=(one two)
print -r -- ${^items}
SCRIPT
printf 'if true; then\n' >invalid.zsh
cat >defect.bash <<'SCRIPT'
#!/usr/bin/env bash
unused=1
SCRIPT
cp defect.bash extensionless-bash
# A bash shebang also wins over a zsh suffix.
cp defect.bash bash-shebang.zsh
cat >info.sh <<'SCRIPT'
#!/usr/bin/env bash
node -e 'console.log(`${process.env.HOME}`)'
SCRIPT
printf 'printf "%%s\\n" ok\n' >posix.sh
cat >python.sh <<'SCRIPT'
#!/usr/bin/env python3
print("not shell")
SCRIPT
printf 'const value = `${notShell()}`;\n' >ordinary.ts
# Every fixture remains unexecuted. zsh -n must not source or execute scripts.
printf '\ntouch "%s/executed"\n' "$work" >>valid.zsh

for hook in check pre-push; do
	run_hook() {
		if [[ "$hook" == check ]]; then
			hk --slow check --step shellcheck "$@"
		else
			# pre-push positional arguments are REMOTE and URL, not file paths.
			printf '%s\0' "$@" >"$work/selected-files"
			hk run pre-push --step shellcheck --files0-from "$work/selected-files" origin "$work/remote.git"
		fi >"$work/output" 2>&1
	}
	for accepted in valid.zsh suffix-only.zsh 'zsh shebang.sh' extensionless-zsh env-s.sh info.sh posix.sh python.sh ordinary.ts; do
		run_hook "$accepted" || fail "$hook rejected $accepted"
	done
	for rejected in invalid.zsh defect.bash extensionless-bash bash-shebang.zsh; do
		if run_hook "$rejected"; then fail "$hook accepted $rejected"; fi
		if [[ "$rejected" != invalid.zsh ]]; then
			grep -Fq SC2034 "$work/output" || fail "$hook did not report the bash defect"
		fi
	done
	run_hook valid.zsh posix.sh ordinary.ts || fail "$hook rejected mixed-language batch"
	if run_hook valid.zsh defect.bash; then fail "$hook hid a defect in a mixed batch"; fi
done
[[ ! -e executed ]] || fail 'zsh validation executed the source'

# The fixer must use the same classification, never edit a misleading suffix,
# and reject a mixed non-shell batch before applying any patch.
fixer="$owner/bin/dev-profile-shellcheck-fix"
cp 'zsh shebang.sh' zsh.before
"$fixer" 'zsh shebang.sh' || fail 'fixer rejected valid zsh'
cmp -s zsh.before 'zsh shebang.sh' || fail 'fixer rewrote zsh'
if "$fixer" invalid.zsh >"$work/output" 2>&1; then fail 'fixer accepted invalid zsh'; fi
cat >fixable.sh <<'SCRIPT'
#!/usr/bin/env bash
chmod +x $1
SCRIPT
cp fixable.sh fixable.before
if "$fixer" fixable.sh python.sh >"$work/output" 2>&1; then fail 'fixer accepted a non-shell shebang'; fi
cmp -s fixable.sh fixable.before || fail 'fixer partially changed a refused batch'
"$fixer" fixable.sh || fail 'fixer failed to apply a safe bash fix'
grep -Fq 'chmod +x "$1"' fixable.sh || fail 'safe bash fix was not applied'
"$fixer" --check || fail 'empty check should be a no-op'
echo 'shell routing fixture ok'

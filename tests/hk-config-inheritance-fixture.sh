#!/usr/bin/env bash
# Real wrapper -> hk -> yamllint must retain the existing global fallback policy.
set -euo pipefail
owner="$(cd "${1:?usage: hk-config-inheritance-fixture.sh OWNER}" && pwd -P)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() {
	echo "FAIL hk config inheritance: $*" >&2
	[[ ! -f "$work/output" ]] || cat "$work/output" >&2
	exit 1
}
mkdir -p "$work/profile/bin" "$work/profile/hk" "$work/profile/xdg/hk" "$work/user/yamllint" "$work/installed/bin"
cp "$owner/bin/dev-profile-hk" "$work/profile/bin/"
# Install only this helper: the installed parent has no hk directory or policy.
ln -s "$work/profile/bin/dev-profile-hk" "$work/installed/bin/dev-profile-hk"
cp "$owner/hk/hk.pkl" "$work/profile/hk/"
if [[ -f "$owner/hk/config.pkl" ]]; then cp "$owner/hk/config.pkl" "$work/profile/hk/"; fi
# The original wrapper's generated config was present. Its defect is not a
# missing hk config: it shadows unrelated tool config with the generated XDG dir.
cp "$owner/hk/hk.pkl" "$work/profile/xdg/hk/config.pkl"
cp "$owner/config/yamllint.yaml" "$work/user/yamllint/config"
export XDG_CONFIG_HOME="$work/user"
unset HK_FILE HK_CONFIG_DIR YAMLLINT_CONFIG_FILE
for deployment in profile installed; do
	mkdir "$work/repo-$deployment"
	cd "$work/repo-$deployment"
	git init -q
	wrapper="$work/$deployment/bin/dev-profile-hk"
	printf 'description: %0120d\n' 0 >source.yml
	"$wrapper" --slow check --step yamllint source.yml >"$work/output" 2>&1 ||
		fail "$deployment wrapper lost the owner fallback (document-start and line-length disabled)"
	printf 'duplicate: one\nduplicate: two\n' >source.yml
	if "$wrapper" --slow check --step yamllint source.yml >"$work/output" 2>&1; then
		fail "$deployment wrapper failed to block duplicate YAML keys"
	fi
	grep -Fq 'key-duplicates' "$work/output" || fail 'failure did not come from YAML key validation'

	# A repository still owns stricter per-project rules; do not replace discovery
	# with a forced shared HK_FILE or an explicit yamllint --config.
	cat >.yamllint <<'YAML'
extends: default
rules:
  document-start: disable
  line-length:
    max: 40
YAML
	printf 'description: %0120d\n' 0 >source.yml
	if "$wrapper" --slow check --step yamllint source.yml >"$work/output" 2>&1; then
		fail "$deployment wrapper ignored the repository YAML config"
	fi
	grep -Fq 'line-length' "$work/output" || fail 'repository line-length rule did not run'
	cat >hk.pkl <<'PKL'
amends "package://github.com/jdx/hk/releases/download/v2.5.0/hk@2.5.0#/Config.pkl"
steps {
  ["consumer-policy"] {
    check = "printf consumer-policy > consumer-proof"
  }
}
PKL
	"$wrapper" check --step consumer-policy source.yml >"$work/output" 2>&1 || fail "$deployment wrapper ignored consumer hk policy"
	[[ -f consumer-proof ]] || fail 'consumer hk step did not execute'
done
echo 'hk config inheritance fixture ok'

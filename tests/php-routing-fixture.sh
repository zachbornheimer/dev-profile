#!/usr/bin/env bash
# Exercise real checkers through the shared consumer entrypoints, not argv-only stubs.
# An optional owner root lets the same regression run against the original scripts.
set -euo pipefail
repo="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
work="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "${work}"' EXIT
fmt="${repo}/bin/dev-profile-php-fmt"
lint="${repo}/bin/dev-profile-php-lint"

fail() {
	echo "FAIL php-routing fixture: $*" >&2
	[[ ! -f "${work}/output" ]] || cat "${work}/output" >&2
	exit 1
}

# Missing dependencies are failures, never a skipped regression.
for tool in php-cs-fixer phpcs phpcbf; do
	command -v "${tool}" >/dev/null || fail "${tool} is required"
done
export PHP_ROUTING_PHPCS PHP_ROUTING_PHPCBF PHP_ROUTING_TOOL_HOME="${HOME}"
PHP_ROUTING_PHPCS="$(command -v phpcs)"
PHP_ROUTING_PHPCBF="$(command -v phpcbf)"
mkdir -p "${work}/tools" "${work}/home/.config/php-cs-fixer" "${work}/generic" "${work}/cwd"

# Reproduce a machine default of WordPress without mutating its installed config.
# Explicit standards are forwarded untouched; otherwise the real checker gets WPCS.
for tool in phpcs phpcbf; do
	cat >"${work}/tools/${tool}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "${0##*/}" in
phpcs) real="${PHP_ROUTING_PHPCS}" ;;
phpcbf) real="${PHP_ROUTING_PHPCBF}" ;;
esac
# Composer launchers resolve their installation under HOME; isolate consumer
# config discovery without relocating the real checker installation.
export HOME="${PHP_ROUTING_TOOL_HOME}"
for arg in "$@"; do
	case "${arg}" in
	--standard=*) exec "${real}" "$@" ;;
	esac
done
exec "${real}" --standard=WordPress "$@"
EOF
	chmod +x "${work}/tools/${tool}"
done
export HOME="${work}/home" PATH="${work}/tools:${PATH}"
cd "${work}/cwd"
cat >"${HOME}/.config/php-cs-fixer/.php-cs-fixer.dist.php" <<'EOF'
<?php

return (new PhpCsFixer\Config())->setRules(['@PSR12' => true]);
EOF
cat >"${work}/generic/good.php" <<'EOF'
<?php

function fixture_value(): int
{
    return 1;
}
EOF
cp "${work}/generic/good.php" "${work}/original"

# Control proves that the machine default really conflicts with generic PSR12.
status=0
phpcs --standard=WordPress "${work}/generic/good.php" >"${work}/output" 2>&1 || status=$?
case "${status}" in
1 | 2) ;;
*) fail "WordPress control must report coding violations, got exit ${status}" ;;
esac
"${lint}" "${work}/generic/good.php" >"${work}/output" 2>&1 || fail "generic PSR12 must ignore machine WordPress default"
cmp -s "${work}/original" "${work}/generic/good.php" || fail "lint changed a good file"
# The original consumer failure involved a PHP config file, not just application code.
cp "${HOME}/.config/php-cs-fixer/.php-cs-fixer.dist.php" "${work}/generic/config.php"
"${lint}" "${work}/generic/config.php" >"${work}/output" 2>&1 || fail "generic PHP config file rejected"

printf '<?php\nfunction fixture_value( ){return 1;}\n' >"${work}/generic/bad.php"
cp "${work}/generic/bad.php" "${work}/original"
if "${lint}" "${work}/generic/bad.php" >"${work}/output" 2>&1; then
	fail "actual generic formatting violation passed"
fi
cmp -s "${work}/original" "${work}/generic/bad.php" || fail "lint repaired a violation instead of rejecting it"
"${fmt}" "${work}/generic/bad.php" >"${work}/output" 2>&1 || fail "generic formatter failed"
"${lint}" "${work}/generic/bad.php" >"${work}/output" 2>&1 || fail "generic formatter and checker disagree"

# Local fixer config wins over shared config, independent of cwd and stdin temp path.
mkdir -p "${work}/local fixer/sub"
cp "${HOME}/.config/php-cs-fixer/.php-cs-fixer.dist.php" "${work}/local fixer/.php-cs-fixer.dist.php"
cat >"${work}/local fixer/.php-cs-fixer.php" <<'EOF'
<?php

return (new PhpCsFixer\Config())->setRules(['@PSR12' => true, 'single_quote' => true]);
EOF
printf '<?php\n\necho "local";\n' >"${work}/local fixer/sub/input.php"
if "${lint}" "${work}/local fixer/sub/input.php" >"${work}/output" 2>&1; then
	fail "local fixer config did not override shared and dist configs"
fi
"${fmt}" --stdin-path "${work}/local fixer/sub/input.php" <"${work}/local fixer/sub/input.php" \
	>"${work}/formatted.php" 2>"${work}/output" || fail "stdin formatter lost repository context"
grep -Fq "echo 'local';" "${work}/formatted.php" || fail "stdin formatter ignored local rules"
cp "${work}/formatted.php" "${work}/local fixer/sub/input.php"
"${lint}" "${work}/local fixer/sub/input.php" >"${work}/output" 2>&1 || fail "local fixer formatter and checker disagree"

# All recognized explicit PHPCS configs retain full checks, not just formatting.
for config in phpcs.xml phpcs.xml.dist .phpcs.xml .phpcs.xml.dist; do
	root="${work}/phpcs-${config}"
	mkdir -p "${root}/sub"
	cat >"${root}/${config}" <<'EOF'
<?xml version="1.0"?>
<ruleset name="Local"><rule ref="PSR12"/><rule ref="Generic.PHP.ForbiddenFunctions"/></ruleset>
EOF
	# Even a competing fixer config must not disable explicit full PHPCS checks.
	cp "${HOME}/.config/php-cs-fixer/.php-cs-fixer.dist.php" "${root}/.php-cs-fixer.php"
	cp "${work}/generic/good.php" "${root}/sub/good.php"
	"${lint}" "${root}/sub/good.php" >"${work}/output" 2>&1 || fail "${config} was not selected from outside the repo"
	printf '<?php\nfunction local_value( ){return 1;}\n' >"${root}/sub/messy.php"
	"${fmt}" "${root}/sub/messy.php" >"${work}/output" 2>&1 || fail "${config} formatter failed"
	"${lint}" "${root}/sub/messy.php" >"${work}/output" 2>&1 || fail "${config} formatter and checker disagree"
	printf '<?php\n\nsizeof([]);\n' >"${root}/sub/forbidden.php"
	if "${lint}" "${root}/sub/forbidden.php" >"${work}/output" 2>&1; then
		fail "${config} lost full PHPCS checks"
	fi
	grep -qi 'sizeof' "${work}/output" || fail "${config} did not report the forbidden function"
done

# A primary PHPCS config wins over distributed/hidden configs.
root="${work}/phpcs-phpcs.xml"
printf '<ruleset name="Wrong"><rule ref="WordPress"/></ruleset>\n' >"${root}/phpcs.xml.dist"
printf '<ruleset name="Wrong"><rule ref="WordPress"/></ruleset>\n' >"${root}/.phpcs.xml"
"${lint}" "${root}/sub/good.php" >"${work}/output" 2>&1 || fail "lower-precedence PHPCS config overrode phpcs.xml"

# Both an explicit WP ruleset and a WP marker must still enforce WPCS security.
for mode in config marker; do
	root="${work}/wordpress-${mode}"
	mkdir -p "${root}"
	if [[ "${mode}" == config ]]; then
		printf '<ruleset name="WP"><rule ref="WordPress"/></ruleset>\n' >"${root}/.phpcs.xml.dist"
	else
		mkdir "${root}/wp-content"
	fi
	printf '<?php\necho $_GET["value"];\n' >"${root}/unsafe.php"
	"${fmt}" "${root}/unsafe.php" >"${work}/output" 2>&1 || fail "WordPress ${mode} formatter failed"
	if "${lint}" "${root}/unsafe.php" >"${work}/output" 2>&1; then
		fail "WordPress ${mode} lost full WPCS checks"
	fi
	grep -qi 'escap' "${work}/output" || fail "WordPress ${mode} did not check output escaping"
done

# A single hook invocation may contain files owned by different configs.
if "${lint}" "${work}/generic/good.php" "${work}/wordpress-config/unsafe.php" >"${work}/output" 2>&1; then
	fail "lint applied only the first file's generic context"
fi
grep -qi 'escap' "${work}/output" || fail "mixed input did not reach WPCS"
"${lint}" "${work}/generic/good.php" "${work}/local fixer/sub/input.php" >"${work}/output" 2>&1 || fail "mixed valid contexts failed"

# No shared fixer config: a generic repository gets explicit PSR12, not global WP.
mkdir "${work}/empty-home"
HOME="${work}/empty-home" "${lint}" "${work}/generic/good.php" >"${work}/output" 2>&1 || fail "generic PHPCS fallback inherited WordPress"
printf '<?php\nfunction fallback_value( ){return 1;}\n' >"${work}/generic/fallback.php"
HOME="${work}/empty-home" "${fmt}" "${work}/generic/fallback.php" >"${work}/output" 2>&1 || fail "generic PHPCBF fallback failed"
HOME="${work}/empty-home" "${lint}" "${work}/generic/fallback.php" >"${work}/output" 2>&1 || fail "generic PHPCBF and PHPCS disagree"

# Missing configured checkers/formatters must fail closed, not skip or reroute.
# A private PATH contains only the shell and context detector's dependencies.
mkdir "${work}/bare"
for tool in bash dirname grep; do
	ln -s "$(command -v "${tool}")" "${work}/bare/${tool}"
done
for entrypoint in "${lint}" "${fmt}"; do
	for file in "${work}/generic/good.php" "${work}/local fixer/sub/input.php" "${work}/wordpress-config/unsafe.php"; do
		if PATH="${work}/bare" "${entrypoint}" "${file}" >"${work}/output" 2>&1; then
			fail "${entrypoint##*/} silently accepted a missing configured tool"
		fi
		grep -q 'command not found' "${work}/output" || fail "missing-tool control failed for an unrelated reason"
	done
done

echo "php-routing fixture ok"

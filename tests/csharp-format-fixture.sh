#!/usr/bin/env bash
# C# is a dprint exec formatter: the profile config maps cs and csx to
# dev-profile-csharp-format, which pipes stdin to CSharpier for dprint and
# formats files in place for hk. Usage: csharp-format-fixture.sh <generated-dir>
set -euo pipefail

out="${1:?usage: csharp-format-fixture.sh <generated-dir>}"
work="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "${work}"' EXIT
fmt="${out}/bin/dev-profile-csharp-format"

fail() {
	echo "FAIL csharp-format fixture: $*" >&2
	exit 1
}

grep -Fq '"command": "dev-profile-csharp-format --stdin-path {{file_path}}"' "${out}/config/dprint.jsonc" ||
	fail "config/dprint.jsonc must route C# through dev-profile-csharp-format"

# A CSharpier that records argv and the file content, so the wrapper's modes are
# proved without a real .NET SDK in the fixture.
cat >"${work}/csharpier" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" >"${STUB_ARGS:?}"
for arg in "$@"; do
	if [ "${arg}" = "--write-stdout" ]; then
		cat
		exit 0
	fi
done
for arg in "$@"; do
	case "${arg}" in
	format | --write-stdout | --stdin-path | -*) ;;
	*)
		printf 'formatted: %s\n' "${arg}" >"${arg}"
		;;
	esac
done
EOF
chmod +x "${work}/csharpier"

export STUB_ARGS="${work}/args"

# dprint's mode: stdin to stdout, with the file path for CSharpier config lookup.
printf 'class  Foo{public int  X=1;}\n' |
	PATH="${work}:${PATH}" "${fmt}" --stdin-path "${work}/Foo.cs" >"${work}/out" 2>"${work}/err" ||
	fail "stdin-path failed: $(cat "${work}/err")"
grep -qx -- 'format' "${work}/args" || fail "stdin-path must call the format command"
grep -qx -- '--write-stdout' "${work}/args" || fail "stdin-path must request stdout"
grep -qx -- '--stdin-path' "${work}/args" || fail "stdin-path must pass --stdin-path"
grep -qx -- "${work}/Foo.cs" "${work}/args" || fail "stdin-path must name the file"
cmp -s <(printf 'class  Foo{public int  X=1;}\n') "${work}/out" ||
	fail "stdin-path did not return stdin on stdout"

# hk's mode: file arguments are rewritten in place.
printf 'class  Foo{public int  X=1;}\n' >"${work}/Foo.cs"
PATH="${work}:${PATH}" "${fmt}" "${work}/Foo.cs" >"${work}/out" 2>"${work}/err" ||
	fail "in-place failed: $(cat "${work}/err")"
grep -qx -- 'format' "${work}/args" || fail "in-place must call the format command"
grep -qx -- "${work}/Foo.cs" "${work}/args" || fail "in-place must pass the file"
grep -qx -- '--write-stdout' "${work}/args" && fail "in-place must not request stdout"
[[ "$(<"${work}/Foo.cs")" == "formatted: ${work}/Foo.cs" ]] || fail "in-place did not rewrite the file"

# dprint and hk run through mise's shims, so a missing PATH entry is not a missing formatter.
mise_data="${work}/mise-data"
mkdir -p "${mise_data}/shims"
cp "${work}/csharpier" "${mise_data}/shims/csharpier"
printf 'class  Foo{public int  X=1;}\n' |
	PATH="/usr/bin:/bin" MISE_DATA_DIR="${mise_data}" STUB_ARGS="${work}/args" \
		"${fmt}" --stdin-path "${work}/Foo.cs" >"${work}/out" 2>"${work}/err" ||
	fail "shim fallback failed: $(cat "${work}/err")"
grep -qx -- "${work}/Foo.cs" "${work}/args" || fail "shim fallback must name the file"

# A box without CSharpier must not fail dprint: stdin comes back unchanged.
mkdir -p "${work}/empty"
printf 'class  Foo{public int  X=1;}\n' |
	PATH="${work}/empty:/usr/bin:/bin" MISE_DATA_DIR="${work}/no-mise" "${fmt}" --stdin-path "${work}/Foo.cs" \
		>"${work}/out" 2>"${work}/err" ||
	fail "missing formatter failed: $(cat "${work}/err")"
cmp -s <(printf 'class  Foo{public int  X=1;}\n') "${work}/out" ||
	fail "missing formatter must copy stdin"

# Real CSharpier, when this machine has it: dprint formats a messy .cs file.
if command -v csharpier >/dev/null 2>&1 && csharpier --version >/dev/null 2>&1; then
	printf 'class  Foo{public int  X=1;}\n' >"${work}/Real.cs"
	(cd "${work}" && PATH="${out}/bin:${PATH}" dprint fmt --config "${out}/config/dprint.jsonc" Real.cs) \
		>"${work}/dprint.out" 2>"${work}/dprint.err" ||
		fail "real dprint fmt failed: $(cat "${work}/dprint.err")"
	grep -q 'public int X = 1;' "${work}/Real.cs" || fail "real dprint did not format Real.cs"
	(cd "${work}" && PATH="${out}/bin:${PATH}" dprint check --config "${out}/config/dprint.jsonc" Real.cs) \
		>/dev/null 2>&1 ||
		fail "real dprint check failed after formatting"
fi

echo "ok csharp-format"

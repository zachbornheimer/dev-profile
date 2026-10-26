#!/usr/bin/env bash
# A Neovim save on a fresh Mac. A scratch HOME gets the dev-profile fragment applied; the deployed
# conform.lua sends every dprint filetype to dprint, runs the pinned build the deployed wrapper
# names (not what a stale PATH holds, not mise on the save path), and a new pin reaches the next
# save of a running Neovim. One headless nvim loads the deployed conform.lua; the dprint builds
# are stubs that name themselves. The live HOME is never touched.
# Usage: conform-resolve-fixture.sh
set -euo pipefail
fail() {
	echo "FAIL conform-resolve fixture: $*" >&2
	exit 1
}

nvim_bin=$(command -v nvim) || {
	echo "conform-resolve fixture skipped: nvim not installed"
	exit 0
}
live_home="$HOME"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT

pin="$(sed -n 's/^dprint = "\(.*\)"$/\1/p' "${root}/languages/common/tools.toml")"
[[ -n "${pin}" ]] || fail "languages/common/tools.toml pins no dprint"
grep -q "installs/dprint/${pin}/dprint" "${root}/bin/dev-profile-dprint" || fail "bin/dev-profile-dprint does not run the pinned dprint ${pin}"

# Deploy the fragment into a scratch HOME the way a fresh Mac gets it.
export HOME="${work}/home"
export XDG_CONFIG_HOME="${HOME}/.config"
export XDG_STATE_HOME="${HOME}/.local/state"
export XDG_CACHE_HOME="${HOME}/.cache"
export MISE_DATA_DIR="${work}/data"
export MISE_STATE_DIR="${work}/mise-state"
export MISE_CACHE_DIR="${work}/mise-cache"
export GIT_CONFIG_NOSYSTEM=1
unset MISE_GLOBAL_CONFIG_FILE MISE_TRUSTED_CONFIG_PATHS GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM DEV_PROFILE_OUT
[ "${HOME}" != "${live_home}" ] || fail "scratch HOME is the live HOME"
checkout="${HOME}/Developer/Personal/dev-profile"
mkdir -p "${checkout}" "${HOME}/.config/mise/conf.d"
tar -C "${root}" --exclude=.git -cf - . | tar -C "${checkout}" -xf -
ln -s "${checkout}/profile" "${HOME}/.config/mise/conf.d/dev-profile"
(cd "${HOME}" && mise dot apply --yes) >"${work}/apply.out" 2>&1 || {
	cat "${work}/apply.out" >&2
	fail "mise dot apply --yes exited nonzero"
}
conform="${HOME}/.config/nvim/lua/zach/plugins/coding/conform.lua"
[[ -f "${conform}" ]] || fail "conform.lua is not deployed at ${conform}"
deployed_bin="${HOME}/.local/share/dev-profile/bin"
[[ -x "${deployed_bin}/dev-profile-dprint" ]] || fail "${deployed_bin}/dev-profile-dprint is not deployed and executable"

# A dprint that prints its name and logs `<name> <arguments>` to $DP_CALLS.
stub() { # <path> <name>
	mkdir -p "$(dirname "$1")"
	printf '#!/bin/sh\necho "%s $*" >>"${DP_CALLS:-/dev/null}"\necho %s\n' "$2" "$2" >"$1"
	chmod +x "$1"
}

mkdir -p "${work}/path"
stub "${work}/data/installs/dprint/${pin}/dprint" pinned
stub "${work}/data/shims/dprint" shim
stub "${work}/path/dprint" path # first on PATH, like a versioned install dir from before a pin change
# A mise that works but leaves a mark: a save that runs it has the wrong design, even when the answer is right.
printf '#!/bin/sh\necho called >"%s/mise-called"\necho "%s"\n' "${work}" "${work}/data/installs/dprint/${pin}/dprint" >"${work}/path/mise"
chmod +x "${work}/path/mise"

cat >"${work}/check.lua" <<'EOF'
local work = os.getenv("WORK")
package.loaded["conform.util"] = {
  root_file = function()
    return function() end
  end,
}
local spec = dofile(os.getenv("CONFORM_LUA"))
local dprint = spec.opts.formatters.dprint.command

local function expect(label, got, want)
  if got ~= want then
    io.stderr:write(string.format("FAIL conform-resolve fixture: %s: got %s, want %s\n", label, vim.inspect(got), vim.inspect(want)))
    os.exit(1)
  end
end

-- What a save runs: dprint formatting stdin.
local function save()
  local result = vim.system({ dprint, "fmt", "--stdin", work .. "/a.md" }, { text = true, stdin = "" }):wait(5000)
  return vim.trim(result.stdout or "")
end

local function logged(line)
  return vim.iter(io.lines(work .. "/calls")):any(function(l)
    return l == line
  end)
end

expect("the save command is one fixed path", type(dprint), "string")
expect("the save command is the deployed wrapper", dprint, os.getenv("HOME") .. "/.local/share/dev-profile/bin/dev-profile-dprint")

-- No generated manifest feeds conform: every dprint filetype is wired in the file itself.
local by_ft = spec.opts.formatters_by_ft
for _, ft in ipairs({ "markdown", "go", "python", "typescript", "yaml", "json", "toml", "sh", "php", "rust", "lua" }) do
  expect("filetype " .. ft .. " goes to dprint", vim.inspect(by_ft[ft]), vim.inspect({ "dprint" }))
end
local function save_for(ft)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].filetype = ft
  return spec.opts.format_on_save(buf)
end
expect("a markdown buffer formats on save", type(save_for("markdown")), "table")
expect("an unknown filetype is left alone", save_for("zzz-not-a-filetype"), nil)
expect("a stale PATH does not pick the build", save(), "pinned")

expect("conform.lua warms the plugin cache at startup", type(spec.init), "function")
spec.init()
vim.api.nvim_exec_autocmds("VimEnter", { group = "dev_profile_dprint_warm" })
expect("startup warms the plugin cache through the pinned build", vim.wait(5000, function()
  return logged("pinned fmt --stdin dev-profile-warm.md")
end), true)

-- A pin bump rewrites the wrapper for the new pin; `mise install` adds the build. The deployed
-- link resolves into the scratch checkout, so this never touches the real one.
local wrapper = vim.uv.fs_realpath(dprint)
local from, to = "/installs/dprint/" .. os.getenv("PIN") .. "/", "/installs/dprint/9.9.9/"
vim.fn.writefile(vim.tbl_map(function(line)
  return (line:gsub(vim.pesc(from), to))
end, vim.fn.readfile(wrapper)), wrapper)
expect("a pin that is not installed yet runs mise's shim", save(), "shim")
local new_build = work .. "/data" .. to .. "dprint"
vim.fn.mkdir(vim.fs.dirname(new_build), "p")
vim.fn.writefile({ "#!/bin/sh", "echo newpin" }, new_build)
vim.fn.setfperm(new_build, "rwxr-xr-x")
expect("the next save of the running Neovim runs the new pin", save(), "newpin")

os.remove(work .. "/data/installs/dprint/9.9.9/dprint")
os.remove(work .. "/data/shims/dprint")
expect("without the build or the shim, dprint on PATH", save(), "path")
EOF

: >"${work}/calls"
WORK="${work}" PIN="${pin}" CONFORM_LUA="${conform}" \
	MISE_DATA_DIR="${work}/data" DP_CALLS="${work}/calls" PATH="${work}/path:/usr/bin:/bin" \
	"${nvim_bin}" --headless --clean -l "${work}/check.lua" || fail "nvim run (see above)"
[[ ! -e "${work}/mise-called" ]] || fail "a save must never run mise"

# Without MISE_DATA_DIR the wrapper finds mise's default data directory. The nvim run rewrote the
# scratch copy's pin; put the real wrapper back first.
cat "${root}/bin/dev-profile-dprint" >"${checkout}/bin/dev-profile-dprint"
stub "${work}/home/.local/share/mise/installs/dprint/${pin}/dprint" default
got="$(env -u MISE_DATA_DIR -u XDG_DATA_HOME HOME="${work}/home" PATH="${work}/path:/usr/bin:/bin" "${deployed_bin}/dev-profile-dprint" fmt)"
[[ "${got}" == default ]] || fail "the default mise data directory: got ${got}"
echo "conform-resolve fixture ok"

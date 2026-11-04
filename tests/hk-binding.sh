#!/usr/bin/env bash
# Sourced by fixtures that run hk. hk 2.5.0 reads its user config only from
# $XDG_CONFIG_HOME/hk, so a fixture that exercises the render must bind that to
# the render (`dev-profile-hk`, or XDG_CONFIG_HOME="${out}/xdg"). This plants a
# decoy config that fails every hook as the ambient config home: a run that
# reaches it instead of the render fails, so a pass cannot come from the
# developer's live ~/.config/hk.

# plant_decoy_hk_config <work-dir>
plant_decoy_hk_config() {
	local decoy="${1:?plant_decoy_hk_config <work-dir>}/decoy-config"
	mkdir -p "${decoy}/hk"
	cat >"${decoy}/hk/config.pkl" <<'PKL'
amends "package://github.com/jdx/hk/releases/download/v2.5.0/hk@2.5.0#/Config.pkl"
hooks {
  ["check"] { steps { ["decoy-live-config"] { check = "false" } } }
  ["pre-commit"] { steps { ["decoy-live-config"] { check = "false" } } }
  ["commit-msg"] { steps { ["decoy-live-config"] { check = "false" } } }
  ["pre-push"] { steps { ["decoy-live-config"] { check = "false" } } }
}
PKL
	# mise keeps reading its real config; only hk's lookup moves to the decoy.
	export MISE_CONFIG_DIR="${MISE_CONFIG_DIR:-${XDG_CONFIG_HOME:-${HOME}/.config}/mise}"
	export XDG_CONFIG_HOME="${decoy}"
}

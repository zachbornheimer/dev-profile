# wt.zsh — worktrunk shell integration: defines the `wt` function so `wt switch` can change the
# shell's directory. mise deploys it to ~/.local/share/dev-profile/wt.zsh; source it from ~/.zshrc.

if ((${+commands[wt]})); then
	if ((${+functions[_zsh_eval_cached]})); then
		_zsh_eval_cached wt -- wt config shell init zsh
	else
		eval "$(command wt config shell init zsh)"
	fi
fi

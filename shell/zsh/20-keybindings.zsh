# 20-keybindings.zsh — line-editor bindings.

# Emacs line editing (Ctrl-A/E/K/U/W, Alt-B/F, Ctrl-Y, …). Without this, zsh
# picks VI keybindings because $EDITOR ("nvim") matches *vi*, which leaves
# Ctrl-A / Ctrl-E doing nothing (they fall back to self-insert).
bindkey -e
bindkey '\e[1;3D' backward-word
bindkey '\e[1;3C' forward-word
bindkey '\e[1;5D' backward-word
bindkey '\e[1;5C' forward-word
bindkey '^[[3~' delete-char
bindkey '^[[3;1~' delete-char
bindkey '^[[3u' delete-char
bindkey '^[[3;1u' delete-char
bindkey '^[[3;5~' kill-word
# Removing "/" makes Option+Arrows, Alt+Backspace and zsh-autosuggestions partial accept (forward-word) move one path segment at a time.
WORDCHARS=${WORDCHARS//\//}

# Track directory history for this shell session.
typeset -ga _cd_history=("$PWD")
typeset -gi _cd_pos=1 _cd_navigating=0

# Record directory changes, discarding forward history on a new branch.
_cd_record() {
	((_cd_navigating)) && return
	[[ $PWD == "${_cd_history[_cd_pos]}" ]] && return

	_cd_history=("${(@)_cd_history[1,_cd_pos]}" "$PWD")
	_cd_pos=${#_cd_history}
}

autoload -Uz add-zsh-hook
add-zsh-hook chpwd _cd_record

# Navigate without recording the movement as a new directory.
_cd_move() {
	local next=$((_cd_pos + $1))
	((next >= 1 && next <= ${#_cd_history})) || return 0

	_cd_navigating=1
	builtin cd -- "${_cd_history[next]}"
	local rc=$?
	_cd_navigating=0

	((rc == 0)) || return "$rc"
	_cd_pos=$next
	zle reset-prompt
}

# Preserve existing key behaviors before replacing their bindings.
zle -A "${${(z)$(bindkey '^O')}[-1]}" _cd_original_ctrl_o
zle -A "${${(z)$(bindkey '^I')}[-1]}" _cd_original_tab

# Navigate only when the command line is empty.
_cd_back_widget() {
	if [[ -z $BUFFER ]]; then
		_cd_move -1
	else
		zle _cd_original_ctrl_o
	fi
}

_cd_forward_widget() {
	if [[ -z $BUFFER ]]; then
		_cd_move 1
	else
		zle _cd_original_tab
	fi
}

# Register and bind the widgets.
zle -N _cd_back_widget
zle -N _cd_forward_widget

bindkey '^O' _cd_back_widget
bindkey '^I' _cd_forward_widget

# Only top-level interactive pane shells: nested shells are not a process audit.
[[ -o interactive && -n $TMUX && -n $TMUX_PANE ]] || return 0
[[ ${_dotfiles_activity_loaded-} == 1 ]] && return 0
zmodload zsh/datetime
_dotfiles_activity_server=$(command tmux show-options -gqv @activity_server)
[[ -n $_dotfiles_activity_server ]] || return 0
typeset -g _dotfiles_activity_loaded=1
# Children inherit this guard, but not hook functions.
[[ -n ${DOTFILES_ACTIVITY_SHELL-} ]] && return 0
export DOTFILES_ACTIVITY_SHELL=$$
typeset -g _dotfiles_activity_sequence=0 _dotfiles_activity_command= _dotfiles_activity_active=0

_dotfiles_activity_emit() {
    local ret=$? event=$1 result=${2-}
    # Detach a short-lived writer; never wait for Python or tmux at the prompt.
    command python3 "$DOTPATH/bin/tmux-bin/tmux-activity" shell \
        "${TMUX%,*,*}" "$_dotfiles_activity_server" "$TMUX_PANE" "$event" \
        "$EPOCHREALTIME" "$PWD" "$_dotfiles_activity_command" "$$" \
        "$_dotfiles_activity_sequence" "$result" </dev/null >/dev/null &!
    return $ret
}
_dotfiles_activity_preexec() {
    local -a words
    words=( ${(z)1} )
    # Retain only a simple first word; assignments/expansions/compound syntax
    # are deliberately unknown. Never send the original command line to a child.
    _dotfiles_activity_command=
    if [[ -n ${words[1]} && ${words[1]} != *[^a-zA-Z0-9_./-]* ]]; then
        _dotfiles_activity_command=${words[1]:t}
    fi
    _dotfiles_activity_active=1
    (( ++_dotfiles_activity_sequence ))
    _dotfiles_activity_emit command-start
}
_dotfiles_activity_precmd() {
    local ret=$?
    if [[ $_dotfiles_activity_active == 1 ]]; then
        _dotfiles_activity_emit command-finish "$ret"
        _dotfiles_activity_command=
        _dotfiles_activity_active=0
    fi
    return $ret
}
_dotfiles_activity_chpwd() { _dotfiles_activity_emit cwd-changed; }
_dotfiles_activity_exit() { _dotfiles_activity_emit shell-exit "$?"; }
autoload -Uz add-zsh-hook
add-zsh-hook preexec _dotfiles_activity_preexec
add-zsh-hook precmd _dotfiles_activity_precmd
add-zsh-hook chpwd _dotfiles_activity_chpwd
add-zsh-hook zshexit _dotfiles_activity_exit

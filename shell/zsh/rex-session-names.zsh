# Rex session naming: offer existing sessions when the app opens, and name a
# session after the first directory its first pane changes to.
# See lua/session_names/init.lua.
() {
    [[ -o interactive && -n ${REX_BLOCK:-} && -z ${ZSH_EXECUTION_STRING:-} ]] || return
    (( $+commands[rex] )) || return

    typeset -g __rex_session_names_pending="${XDG_STATE_HOME:-$HOME/.local/state}/rex/session-autoname/${REX_BLOCK#block:}"

    __rex_session_names_chpwd() {
        [[ -e $__rex_session_names_pending ]] || return
        rex --autostart=false do autoname_session block="$REX_BLOCK" dir="$PWD" >/dev/null 2>&1 &!
    }

    __rex_session_names_first_prompt() {
        add-zsh-hook -d precmd __rex_session_names_first_prompt
        [[ -e $__rex_session_names_pending ]] && return
        rex --autostart=false do --timeout 10m launch_session_picker block="$REX_BLOCK" >/dev/null 2>&1 &!
    }

    autoload -Uz add-zsh-hook
    add-zsh-hook chpwd __rex_session_names_chpwd
    add-zsh-hook precmd __rex_session_names_first_prompt
}

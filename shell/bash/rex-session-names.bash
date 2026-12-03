# Rex session naming: offer existing sessions when the app opens, and name a
# session after the first directory its first pane changes to.
# See lua/session_names/init.lua. Works with bash 3.2 (macOS /bin/bash) and later.
# Source this from ~/.bashrc.
if [[ $- == *i* && -n ${REX_BLOCK:-} ]] && command -v rex >/dev/null 2>&1; then
    __rex_session_names_pending="${XDG_STATE_HOME:-$HOME/.local/state}/rex/session-autoname/${REX_BLOCK#block:}"
    __rex_session_names_pwd=$PWD
    __rex_session_names_started=

    __rex_session_names_prompt() {
        if [[ -z $__rex_session_names_started ]]; then
            # First prompt: let Rex decide whether to show the launch picker.
            __rex_session_names_started=1
            if [[ ! -e $__rex_session_names_pending ]]; then
                ( rex --autostart=false do --timeout 10m launch_session_picker block="$REX_BLOCK" >/dev/null 2>&1 & )
            fi
        elif [[ $PWD != "$__rex_session_names_pwd" && -e $__rex_session_names_pending ]]; then
            ( rex --autostart=false do autoname_session block="$REX_BLOCK" dir="$PWD" >/dev/null 2>&1 & )
        fi
        __rex_session_names_pwd=$PWD
    }

    # bash 5.1+ may hold PROMPT_COMMAND as an array; add to it either way.
    if [[ "$(declare -p PROMPT_COMMAND 2>/dev/null)" == "declare -a"* ]]; then
        PROMPT_COMMAND+=(__rex_session_names_prompt)
    else
        PROMPT_COMMAND="__rex_session_names_prompt${PROMPT_COMMAND:+; $PROMPT_COMMAND}"
    fi
fi

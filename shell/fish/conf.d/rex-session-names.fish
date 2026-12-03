# Rex session naming: offer existing sessions when the app opens, and name a
# session after the first directory its first pane changes to.
# See lua/session_names/init.lua.
status is-interactive; or return
set -q REX_BLOCK[1]; or return
command -q rex; or return

set -l state_home "$HOME/.local/state"
if set -q XDG_STATE_HOME[1]; and test -n "$XDG_STATE_HOME"
    set state_home "$XDG_STATE_HOME"
end
set -g __rex_session_names_pending "$state_home/rex/session-autoname/"(string replace 'block:' '' -- $REX_BLOCK)

function __rex_session_names_cd --on-variable PWD
    test -e "$__rex_session_names_pending"; or return
    command rex --autostart=false do autoname_session block="$REX_BLOCK" dir="$PWD" >/dev/null 2>&1 &
    disown 2>/dev/null
end

function __rex_session_names_first_prompt --on-event fish_prompt
    functions -e __rex_session_names_first_prompt
    test -e "$__rex_session_names_pending"; or return
    command rex --autostart=false do --timeout 10m launch_session_picker block="$REX_BLOCK" >/dev/null 2>&1 &
    disown 2>/dev/null
end

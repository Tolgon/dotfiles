#!/bin/sh
# Flags the tmux window of an AI agent so the status bar can blink it.
# Called from:  Claude Code hooks  (~/.claude/settings.json)          -> agent-alert.sh claude
#               agy hooks          (~/.gemini/config/hooks.json)      -> agent-alert.sh agy
#               agy title command  (~/.gemini/antigravity-cli/settings.json) -> agent-alert.sh agy-title
# State:  @agent_ask  (pane)    waiting for an answer; kept until answered or dismissed
#         @agent_done (window)  turn finished; cleared by .tmux.conf when the window is viewed
# Agents inside herdr (which clears TMUX_PANE) flag the tmux window named "herdr" instead.
# They all share its one pane, so each keeps its own @herdr_ask_<herdr pane> there and
# @agent_ask stays set while any of them still waits.
input=$(cat)
pane=$TMUX_PANE
herdr=
if [ -z "$pane" ] && [ "${HERDR_ENV:-}" = 1 ] && [ -n "${HERDR_PANE_ID:-}" ]; then
    pane=$(tmux list-panes -a -f '#{==:#{window_name},herdr}' -F '#{pane_id}' 2>/dev/null | head -n 1)
    herdr=@herdr_ask_$(printf '%s' "$HERDR_PANE_ID" | tr -c 'A-Za-z0-9_' '_')
fi

field() { printf '%s' "$input" | jq -r "$1" 2>/dev/null; }
ask() {
    [ -n "$pane" ] || return 1
    if [ -n "$herdr" ]; then
        tmux set -p -t "$pane" "$herdr" "$1" 2>/dev/null && tmux set -p -t "$pane" @agent_ask herdr 2>/dev/null
    else
        tmux set -p -t "$pane" @agent_ask "$1" 2>/dev/null
    fi
}
asking() { [ -n "$pane" ] && tmux show -pqv -t "$pane" "${herdr:-@agent_ask}" 2>/dev/null; }
clear_ask() {
    [ -n "$pane" ] || return 0
    if [ -n "$herdr" ]; then
        tmux set -pu -t "$pane" "$herdr" 2>/dev/null
        tmux show -p -t "$pane" 2>/dev/null | grep -q '^@herdr_ask_' ||
            tmux set -pu -t "$pane" @agent_ask 2>/dev/null
    else
        tmux set -pu -t "$pane" @agent_ask 2>/dev/null
    fi
}
# herdr agents share the window, so one agent's new prompt must not hide another's finished turn;
# viewing the herdr window still clears it (.tmux.conf)
clear_done() { [ -n "$pane" ] && [ -z "$herdr" ] && tmux set -wu -t "$pane" @agent_done 2>/dev/null; }
finished() {
    clear_ask
    # no need to flag a window that is on screen
    [ -n "$pane" ] && [ "$(tmux display -p -t "$pane" '#{window_active_clients}' 2>/dev/null)" = 0 ] &&
        tmux set -w -t "$pane" @agent_done 1 2>/dev/null
}

case $1 in
claude)
    case $(field .hook_event_name) in
    PermissionRequest | Elicitation)
        # No hook fires when a prompt is approved or dismissed, so follow Claude's own status instead.
        setsid "$0" claude-watch "$(field .session_id)" </dev/null >/dev/null 2>&1 &
        ;;
    Stop | StopFailure) finished ;;
    UserPromptSubmit | SessionStart | SessionEnd) clear_ask; clear_done ;;
    esac
    ;;
claude-watch)
    # Red only while the session is really "waiting"; quit after ~10s without a prompt.
    file=$(grep -lF "\"sessionId\":\"$2\"" "$HOME"/.claude/sessions/*.json 2>/dev/null | head -n 1)
    [ -n "$file" ] && [ -n "$pane" ] || exit 0
    quiet=0 shown=
    while [ $quiet -lt 20 ] && kill -0 "$(basename "$file" .json)" 2>/dev/null; do
        if [ "$(jq -r .status "$file" 2>/dev/null)" = waiting ]; then
            quiet=0
            [ -z "$shown" ] && { ask prompt || exit 0; shown=1; }
        else
            quiet=$((quiet + 1))
            [ -n "$shown" ] && { clear_ask; shown=; }
        fi
        sleep 0.5
    done
    [ -n "$shown" ] && clear_ask
    ;;
agy)
    case $(field .hookEventName) in
    PreToolUse)
        ask question
        echo '{"decision":"allow"}' # agy treats an empty {} here as a denial
        exit 0
        ;;
    PostToolUse) [ "$(asking)" = question ] && clear_ask ;;
    Stop) [ "$(field '(.rootConversationId // "") as $r | $r == "" or $r == .conversationId')" = true ] && finished ;;
    esac
    echo '{}'
    ;;
agy-title)
    if [ "$(field '.tool_confirmation_pending // false')" = true ]; then
        [ -z "$(asking)" ] && ask confirm
    elif [ "$(asking)" = confirm ]; then
        clear_ask
    fi
    field '.conversation_title // "agy"'
    ;;
esac
exit 0

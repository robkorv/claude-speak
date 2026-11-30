#!/usr/bin/env bash
# Turn watcher: started by the UserPromptSubmit hook (claude-speak stop --hook),
# it follows the session's transcript while Claude works, and runs
# speak-reply.sh each time the transcript grows. So a line Claude writes is
# spoken right away, not when its tool call starts or when the turn ends.
# The Stop hook ends it (stop_watch in state.sh); it also ends by itself when
# <session>.watch no longer holds its pid, or after 3 hours.
#   watch-turn.sh <session> <transcript>
session=$1 transcript=$2
# shellcheck source=state.sh
. "$(dirname "$0")/state.sh"
watchfile="$piddir/$session.watch"
speak="$(dirname "$0")/speak-reply.sh"

# The hook created the file; when it is gone, the turn already ended.
[ -e "$watchfile" ] || exit 0
echo $$ > "$watchfile"

input=$(jq -nc --arg s "$session" --arg t "$transcript" \
    '{hook_event_name: "Watch", session_id: $s, transcript_path: $t}')
size=""
end=$((SECONDS + 3 * 3600))
while [ "$SECONDS" -lt "$end" ] && [ "$(cat "$watchfile" 2>/dev/null)" = "$$" ]; do
    now=$(stat -c %s "$transcript" 2>/dev/null)
    if [ -n "$now" ] && [ "$now" != "$size" ]; then
        size=$now
        printf '%s' "$input" | bash "$speak"
    fi
    sleep 0.3
done
[ "$(cat "$watchfile" 2>/dev/null)" = "$$" ] && rm -f "$watchfile"
exit 0

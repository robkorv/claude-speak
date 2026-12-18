# shellcheck shell=bash disable=SC2034  # the .bats files use the variables
# Loaded by every .bats file: a sandbox with fake audio programs, so the
# scripts run without a sound card and every call they make is logged.
#
# Each fake appends one line per call to $LOG:
#   piper <args> | <text>            (and writes <text> to stdout as "audio")
#   aplay start <text> | latency=<PIPEWIRE_LATENCY> <args>
#   aplay end <text>                 (after $FAKE_APLAY_SLEEP seconds)
#   spd-say <args>
#   pw-metadata <args>
# pw-metadata prints $FAKE_PW_OUTPUT, or hangs when FAKE_PW_HANG is set.

bats_require_minimum_version 1.7.0  # BATS_TEST_TMPDIR; older bats stop here

SCRIPTS="$BATS_TEST_DIRNAME/../scripts"

# shellcheck disable=SC2016  # the fakes' bodies expand when they run
setup() {
    T=$BATS_TEST_TMPDIR
    export HOME="$T/home" SPEAK_DATA="$T/data" XDG_RUNTIME_DIR="$T/run"
    export LOG="$T/log" PATH="$T/bin:$PATH"
    unset CLAUDE_SPEAK_OFF SPEAK_SESSION CLAUDE_PLUGIN_DATA \
        CLAUDE_PLUGIN_OPTION_VOICE_EN CLAUDE_PLUGIN_OPTION_VOICE_NL \
        CLAUDE_PLUGIN_OPTION_SPEAK_PROGRESS CLAUDE_PLUGIN_OPTION_SPEAK_LAST_LINE
    # The scripts' own paths and helpers ($piddir, voice_path, stop_reply),
    # in the sandbox above.
    # shellcheck source=../scripts/state.sh
    source "$SCRIPTS/state.sh"
    # What the fakes log for the default voices and aplay settings.
    PIPER_EN="piper -m $(voice_path en) --output-raw"
    PIPER_NL="piper -m $(voice_path nl) --output-raw"
    APLAY_ARGS="latency=1024/48000 -q -r 22050 -f S16_LE -t raw -c 1"
    # The fakes' settings, exported here so a test only assigns them.
    export FAKE_APLAY_SLEEP=0 FAKE_PW_HANG=""
    export FAKE_PW_OUTPUT="update: id:0 key:'clock.rate' value:'48000' type:''
update: id:0 key:'clock.allowed-rates' value:'[ 48000 ]' type:''
update: id:0 key:'clock.quantum' value:'1024' type:''"
    mkdir -p "$T/bin" "$HOME/.local/bin" "$XDG_RUNTIME_DIR"
    : > "$LOG"

    # Piper is called by absolute path (~/.local/bin/piper), the rest from PATH.
    fake "$HOME/.local/bin/piper" 'read -r text; echo "piper $* | $text" >> "$LOG"; echo "$text"'
    fake "$T/bin/aplay" 'read -r text
echo "aplay start $text | latency=$PIPEWIRE_LATENCY $*" >> "$LOG"
sleep "$FAKE_APLAY_SLEEP"
echo "aplay end $text" >> "$LOG"'
    fake "$T/bin/spd-say" 'echo "spd-say $*" >> "$LOG"'
    fake "$T/bin/pw-metadata" 'echo "pw-metadata $*" >> "$LOG"
[ -n "$FAKE_PW_HANG" ] && exec sleep 30
printf "%s\n" "$FAKE_PW_OUTPUT"'

    voice en
    voice nl
}

teardown() {
    # Stop watchers and speech a test left running, the way the scripts do,
    # so no child outlives its sandbox.
    local f
    for f in "$piddir"/*.watch; do f=${f##*/}; stop_watch "${f%.watch}"; done
    for f in "$piddir"/*.pid; do stop_reply "$f"; done
    return 0
}

# fake <path> <body>: an executable bash script.
fake() {
    printf '#!/usr/bin/env bash\n%s\n' "$2" > "$1"
    chmod +x "$1"
}

# voice <en|nl>: the language's default Piper voice and its config.
voice() {
    local v; v=$(voice_path "$1")
    mkdir -p "${v%/*}"
    : > "$v"
    echo '{"audio": {"sample_rate": 22050}}' > "$v.json"
}

# The scripts start background children. bats waits for fd 3 to close, so
# every call closes it for the children.
speak_reply() { bash "$SCRIPTS/speak-reply.sh" 3>&-; }
claude_speak() { bash "$SCRIPTS/claude-speak" "$@" 3>&-; }

# stop_event <session> <message>: the JSON of a Stop hook.
stop_event() {
    jq -nc --arg s "$1" --arg m "$2" \
        '{hook_event_name: "Stop", session_id: $s, last_assistant_message: $m, stop_hook_active: false}'
}

# prompt_event <event> <session> [prompt]: the JSON of UserPromptSubmit or SessionEnd.
prompt_event() {
    jq -nc --arg e "$1" --arg s "$2" --arg p "${3:-hello}" \
        '{hook_event_name: $e, session_id: $s, prompt: $p}'
}

# start_reply <session> <text>: a Stop event, then wait until its speech starts.
start_reply() {
    stop_event "$1" "$2" | speak_reply
    wait_log "^aplay start ${2//./\\.}"
}

# wait_for <s> <command...>: run the command until it succeeds, up to <s> seconds.
wait_for() {
    local end=$((SECONDS + $1)); shift
    until "$@"; do
        [ "$SECONDS" -lt "$end" ] || { echo "timed out waiting for: $*" >&2; return 1; }
        sleep 0.05
    done
}

# no_files [glob]: no file in the pid folder matches the glob (default *.pid).
no_files() { ! compgen -G "$piddir/${1:-*.pid}" >/dev/null; }
group_gone() { ! kill -0 -- -"$1" 2>/dev/null; }

# Wait until no reply is being read or waiting (no pid files left), up to $1 s.
# Then take the lock, so the last reply has also dropped its .spd marker.
wait_quiet() {
    wait_for "${1:-5}" no_files || return 1
    [ ! -e "$piddir/.lock" ] || flock -w 5 "$piddir/.lock" true
}

# Wait until $LOG has a line matching the regex $1, up to $2 s.
wait_log() { wait_for "${2:-5}" grep -qE "$1" "$LOG" || { cat "$LOG" >&2; return 1; }; }

# The log lines of one fake ($1), without the rest.
log_of() { grep "^$1 " "$LOG" || true; }

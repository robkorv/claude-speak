#!/usr/bin/env bats
# The control script (scripts/claude-speak): settings and stopping speech.

load test_helper

@test "global off mutes every session" {
    claude_speak global off
    stop_event s1 'Hello there.' | speak_reply
    wait_quiet

    [ -z "$(log_of piper)" ]
}

@test "on in a session wins over global off" {
    claude_speak global off
    SPEAK_SESSION=s1 claude_speak on
    stop_event s1 'Hello there.' | speak_reply
    stop_event s2 'Other session.' | speak_reply
    wait_quiet

    run log_of piper
    [ "$output" = "$PIPER_EN | Hello there." ]
}

@test "off in a session wins over global on" {
    SPEAK_SESSION=s1 claude_speak off
    stop_event s1 'Hello there.' | speak_reply
    wait_quiet

    [ -z "$(log_of piper)" ]
}

@test "status shows the session and the global setting" {
    claude_speak global off
    SPEAK_SESSION=s1 run claude_speak on
    [ "${lines[0]}" = "spoken replies, this session: on (set in this session); global: off" ]
    [ "${lines[1]}" = "lines while Claude works, this session: on (default)" ]
    [ "${lines[2]}" = "last line read, this session: always (default)" ]
    [ "${lines[3]}" = "volume: 100%" ]
}

@test "status shows the speak_last_line option a hook saved" {
    prompt_event UserPromptSubmit s1 'hi' | CLAUDE_PLUGIN_OPTION_SPEAK_LAST_LINE=next claude_speak stop --hook
    SPEAK_SESSION=s1 run claude_speak status
    [ "${lines[2]}" = "last line read, this session: next (plugin option)" ]
}

@test "SessionEnd without the options keeps the saved copies" {
    prompt_event UserPromptSubmit s1 'hi' | CLAUDE_PLUGIN_OPTION_SPEAK_LAST_LINE=next claude_speak stop --hook
    prompt_event SessionEnd s2 | claude_speak stop --hook
    SPEAK_SESSION=s1 run claude_speak status
    [ "${lines[2]}" = "last line read, this session: next (plugin option)" ]
}

@test "last in a session wins over the option, and only there" {
    export CLAUDE_PLUGIN_OPTION_SPEAK_LAST_LINE=next
    SPEAK_SESSION=s1 run claude_speak last off
    [ "${lines[2]}" = "last line read, this session: off (set in this session)" ]
    SPEAK_SESSION=s2 run claude_speak status
    [ "${lines[2]}" = "last line read, this session: next (plugin option)" ]
}

@test "last refuses a missing or unknown value and changes nothing" {
    SPEAK_SESSION=s1 claude_speak last next
    local v
    for v in "" on sometimes; do
        SPEAK_SESSION=s1 run claude_speak last $v
        [ "$status" -eq 2 ]
        [ "$output" = "usage: claude-speak last always|next|off" ]
    done
    SPEAK_SESSION=s1 run claude_speak status
    [ "${lines[2]}" = "last line read, this session: next (set in this session)" ]
}

@test "last needs a session" {
    run claude_speak last off
    [ "$status" -eq 2 ]
    [[ $output == "no session id here"* ]]
}

@test "status without a session shows the last line setting" {
    run claude_speak status
    [ "${lines[1]}" = "last line read: always (default)" ]
}

@test "on and off need a session" {
    run claude_speak off
    [ "$status" -eq 2 ]
    [[ $output == "no session id here"* ]]
}

@test "volume takes 0 to 100 and refuses anything else" {
    run claude_speak volume 40%
    [ "$output" = "volume: 40% (from the next line read)" ]
    run claude_speak volume 101
    [ "$status" -eq 2 ]
    run claude_speak volume
    [ "$output" = "volume: 40%" ]
}

@test "stop --hook stops the session's speech and removes its pid file" {
    FAKE_APLAY_SLEEP=5
    start_reply s1 'A long reply.'

    pgid=$(cat "$piddir"/s1.*.pid)

    prompt_event UserPromptSubmit s1 | claude_speak stop --hook
    no_files 's1.*.pid'
    # The reply's process group is killed, not left to play on.
    wait_for 2 group_gone "$pgid"
}

@test "stop --hook leaves other sessions' speech alone" {
    FAKE_APLAY_SLEEP=0.3
    start_reply s1 'A long reply.'

    prompt_event UserPromptSubmit s2 | claude_speak stop --hook
    wait_quiet
    grep -q '^aplay end A long reply\.' "$LOG"
}

@test "a background agent's result queues instead of stopping the speech" {
    FAKE_APLAY_SLEEP=0.3
    start_reply s1 'A long reply.'

    prompt_event UserPromptSubmit s1 '<task-notification>done</task-notification>' | claude_speak stop --hook
    wait_quiet
    grep -q '^aplay end A long reply\.' "$LOG"
}

@test "SessionEnd stops the speech and drops the session's files" {
    FAKE_APLAY_SLEEP=5
    start_reply s1 'A long reply.'
    touch "$piddir/s1.pos" "$piddir/s1.last"

    prompt_event SessionEnd s1 | claude_speak stop --hook
    no_files 's1.*'
}

@test "stop without --hook stops every session and cancels spd-say" {
    FAKE_APLAY_SLEEP=5
    start_reply s1 'A long reply.'

    run claude_speak stop
    [ "$output" = "spoken replies: stopped" ]
    no_files
    grep -q '^spd-say -C$' "$LOG"
}

@test "only the user can start the /speak command, and its texts are quoted" {
    # $ARGUMENTS goes into bash as is, so Claude must not fill it in.
    local f="$BATS_TEST_DIRNAME/../commands/speak.md" key
    grep -qx 'disable-model-invocation: true' "$f"
    # Unquoted, a ": " in the text makes the frontmatter invalid YAML.
    for key in description argument-hint; do
        sed -n "s/^$key: //p" "$f" | jq -e 'type == "string"'
    done
}

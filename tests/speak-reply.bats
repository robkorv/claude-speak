#!/usr/bin/env bats
# The Stop hook (scripts/speak-reply.sh), with a made-up hook event on stdin.

load test_helper

@test "a Stop event plays the first line and the Next: line" {
    stop_event s1 $'\n**First** line, see [the docs](https://example.com).\n\nMore text.\nNext: run the tests' | speak_reply
    wait_quiet

    run log_of piper
    [ "${lines[0]}" = "$PIPER_EN | First line, see the docs." ]
    [ "${lines[1]}" = "$PIPER_EN | Next: run the tests" ]
    [ "${#lines[@]}" -eq 2 ]
    run log_of aplay
    [ "${lines[0]}" = "aplay start First line, see the docs. | $APLAY_ARGS" ]
}

@test "a Dutch line gets the Dutch voice" {
    stop_event s1 'Dit is een test van de stem.' | speak_reply
    wait_quiet

    run log_of piper
    [ "$output" = "$PIPER_NL | Dit is een test van de stem." ]
}

@test "the hook returns before the speech ends" {
    FAKE_APLAY_SLEEP=3
    start=$SECONDS
    stop_event s1 'A long reply.' | speak_reply
    [ $((SECONDS - start)) -lt 2 ]
    wait_log '^aplay start A long reply\.'
}

@test "two replies of one session play one after the other" {
    FAKE_APLAY_SLEEP=0.2
    stop_event s1 'The first reply.' | speak_reply
    stop_event s1 'The second reply.' | speak_reply
    wait_quiet

    run log_of aplay
    [ "${lines[0]}" = "aplay start The first reply. | $APLAY_ARGS" ]
    [ "${lines[1]}" = "aplay end The first reply." ]
    [ "${lines[2]}" = "aplay start The second reply. | $APLAY_ARGS" ]
    [ "${lines[3]}" = "aplay end The second reply." ]
}

@test "a reply from another session cuts off the one being read" {
    FAKE_APLAY_SLEEP=5
    start_reply s1 'The first session talks.'
    FAKE_APLAY_SLEEP=0
    stop_event s2 'The second session talks.' | speak_reply
    wait_quiet

    run log_of aplay
    [ "${lines[1]}" = "aplay start The second session talks. | $APLAY_ARGS" ]
    ! grep -q '^aplay end The first session' "$LOG"
}

@test "pw_latency uses the lowest allowed rate" {
    FAKE_PW_OUTPUT="update: id:0 key:'clock.rate' value:'48000' type:''
update: id:0 key:'clock.allowed-rates' value:'[ 44100, 48000, 96000 ]' type:''
update: id:0 key:'clock.quantum' value:'512' type:''"
    stop_event s1 'Hello there.' | speak_reply
    wait_quiet

    grep -q '^aplay start Hello there\. | latency=512/44100 ' "$LOG"
}

@test "pw_latency defaults to 1024/48000 without PipeWire" {
    FAKE_PW_OUTPUT=""
    stop_event s1 'Hello there.' | speak_reply
    wait_quiet

    grep -q '^aplay start Hello there\. | latency=1024/48000 ' "$LOG"
}

@test "pw_latency gives up after 1 s when pw-metadata hangs" {
    FAKE_PW_HANG=1
    start=$SECONDS
    stop_event s1 'Hello there.' | speak_reply
    wait_log '^aplay start Hello there\. \| latency=1024/48000 ' 4
    [ $((SECONDS - start)) -lt 4 ]
}

@test "without Piper it falls back to spd-say, per line in its own language" {
    rm "$HOME/.local/bin/piper"
    stop_event s1 $'Klaar met de test van het script.\nNext: open the file' | speak_reply
    wait_quiet

    run log_of spd-say
    [ "${lines[0]}" = "spd-say -w -l nl -- Klaar met de test van het script." ]
    [ "${lines[1]}" = "spd-say -w -l en -- Next: open the file" ]
    [ -z "$(log_of aplay)" ]
    [ ! -e "$piddir/s1.spd" ]
}

@test "a missing voice sends the reply to spd-say" {
    rm "$(voice_path nl)"
    stop_event s1 'Dit is een test van de stem.' | speak_reply
    wait_quiet

    run log_of spd-say
    [ "$output" = "spd-say -w -l nl -- Dit is een test van de stem." ]
    [ -z "$(log_of piper)" ]
}

@test "volume below 100% goes to Piper as a factor" {
    claude_speak volume 40
    stop_event s1 'Hello there.' | speak_reply
    wait_quiet

    run log_of piper
    [ "$output" = "$PIPER_EN --volume 0.40 | Hello there." ]
}

@test "volume below 100% goes to spd-say as -100 to 100" {
    rm "$HOME/.local/bin/piper"
    claude_speak volume 40
    stop_event s1 'Hello there.' | speak_reply
    wait_quiet

    run log_of spd-say
    [ "$output" = "spd-say -w -i -20 -l en -- Hello there." ]
}

@test "CLAUDE_SPEAK_OFF keeps it quiet" {
    export CLAUDE_SPEAK_OFF=1
    stop_event s1 'Hello there.' | speak_reply
    wait_quiet

    [ ! -s "$LOG" ]
}

@test "the reply to a /speak command is not read" {
    prompt_event UserPromptSubmit s1 '/speak-reply:speak status' | claude_speak stop --hook
    stop_event s1 'spoken replies: on' | speak_reply
    wait_quiet

    [ -z "$(log_of piper)" ]
    [ ! -e "$piddir/s1.skip" ]
}

@test "speak_last_line next reads no last line without Next:" {
    export CLAUDE_PLUGIN_OPTION_SPEAK_LAST_LINE=next
    stop_event s1 $'The first line.\n\nThe last line.' | speak_reply
    wait_quiet

    run log_of piper
    [ "$output" = "$PIPER_EN | The first line." ]
}

@test "speak_last_line always (default) reads the last line of prose" {
    stop_event s1 $'The first line.\n\n- **The last** point\n\n| a | b |\n|---|---|\n\n```bash\nnpm test\n```\n\n---' | speak_reply
    wait_quiet

    run log_of piper
    [ "${lines[0]}" = "$PIPER_EN | The first line." ]
    [ "${lines[1]}" = "$PIPER_EN | The last point" ]
    [ "${#lines[@]}" -eq 2 ]
}

@test "speak_last_line always prefers the Next: line" {
    export CLAUDE_PLUGIN_OPTION_SPEAK_LAST_LINE=Always
    stop_event s1 $'The first line.\nNext: run the tests\n\nA closing line.' | speak_reply
    wait_quiet

    run log_of piper
    [ "${lines[1]}" = "$PIPER_EN | Next: run the tests" ]
    [ "${#lines[@]}" -eq 2 ]
}

@test "speak_last_line always reads one line once when it is also the first" {
    export CLAUDE_PLUGIN_OPTION_SPEAK_LAST_LINE=always
    stop_event s1 $'Only line.\n\n```\ncode\n```' | speak_reply
    wait_quiet

    run log_of piper
    [ "$output" = "$PIPER_EN | Only line." ]
}

@test "speak_last_line always skips a last line the first line already holds" {
    export CLAUDE_PLUGIN_OPTION_SPEAK_LAST_LINE=always
    stop_event s1 $'Verification is done. Which rows should I fix?\n\nWhich rows should I fix?' | speak_reply
    wait_quiet

    run log_of piper
    [ "$output" = "$PIPER_EN | Verification is done. Which rows should I fix?" ]
}

@test "speak_last_line off reads only the first line" {
    export CLAUDE_PLUGIN_OPTION_SPEAK_LAST_LINE=off
    stop_event s1 $'The first line.\nNext: run the tests' | speak_reply
    wait_quiet

    run log_of piper
    [ "$output" = "$PIPER_EN | The first line." ]
}

@test "a list marker is not read" {
    stop_event s1 $'1. Fixed the bug\n* Next: run the tests' | speak_reply
    wait_quiet

    run log_of piper
    [ "${lines[0]}" = "$PIPER_EN | Fixed the bug" ]
    [ "${lines[1]}" = "$PIPER_EN | Next: run the tests" ]
}

@test "speak_last_line always passes over a last line that is only a URL" {
    export CLAUDE_PLUGIN_OPTION_SPEAK_LAST_LINE=always
    stop_event s1 $'Opened the PR.\n\nAll tests pass.\n\nhttps://github.com/a/b/pull/12' | speak_reply
    wait_quiet

    run log_of piper
    [ "${lines[1]}" = "$PIPER_EN | All tests pass." ]
    [ "${#lines[@]}" -eq 2 ]
}

@test "speak_last_line always: a code block ends only at its own fence" {
    export CLAUDE_PLUGIN_OPTION_SPEAK_LAST_LINE=always
    stop_event s1 $'First.\n\n```\n~~~\ncode\n```\nDone.\n\n````md\n```js\nx\n```\nmore code\n````' | speak_reply
    wait_quiet

    run log_of piper
    [ "${lines[1]}" = "$PIPER_EN | Done." ]
    [ "${#lines[@]}" -eq 2 ]
}

@test "speak_last_line always skips a table without leading pipes" {
    export CLAUDE_PLUGIN_OPTION_SPEAK_LAST_LINE=always
    stop_event s1 $'First.\n\nClosing words.\n\na | b\n--|--\nx | y' | speak_reply
    wait_quiet

    run log_of piper
    [ "${lines[1]}" = "$PIPER_EN | Closing words." ]
    [ "${#lines[@]}" -eq 2 ]
}

@test "a Next: line in a code block is not read" {
    stop_event s1 $'First.\n\n```\nNext: step 3\n```\n\nClosing words.' | speak_reply
    wait_quiet

    run log_of piper
    [ "${lines[1]}" = "$PIPER_EN | Closing words." ]
    [ "${#lines[@]}" -eq 2 ]
}

@test "a Next: line as a list item is read" {
    stop_event s1 $'Done.\n- **Next:** run the tests' | speak_reply
    wait_quiet

    run log_of piper
    [ "${lines[1]}" = "$PIPER_EN | Next: run the tests" ]
}

@test "speak_last_line always passes over a last line that is only a file:// link" {
    stop_event s1 $'First.\n\nClosing words.\n\nfile:///home/u/out/report.png' | speak_reply
    wait_quiet

    run log_of piper
    [ "${lines[1]}" = "$PIPER_EN | Closing words." ]
    [ "${#lines[@]}" -eq 2 ]
}

@test "a line starting with inline triple-backtick code opens no code block" {
    stop_event s1 $'First.\n\n```x``` is the command\n\nClosing words.' | speak_reply
    wait_quiet

    run log_of piper
    [ "${lines[1]}" = "$PIPER_EN | Closing words." ]
    [ "${#lines[@]}" -eq 2 ]
}

@test "speak_last_line always passes over a last line that is only a path" {
    stop_event s1 $'First.\n\nClosing words.\n\n`~/out/report.png`' | speak_reply
    wait_quiet

    run log_of piper
    [ "${lines[1]}" = "$PIPER_EN | Closing words." ]
    [ "${#lines[@]}" -eq 2 ]
}

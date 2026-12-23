#!/usr/bin/env bash
# Stop hook: speak the first line of prose of Claude's last reply, and its
# last "Next:" line (or last line, see speak_last_line), with Piper.
# Watch mode (run by watch-turn.sh while Claude works): speak the first line
# of each text Claude wrote since the last run ("Writing the spec files now."),
# right when it shows up.
# Reads the hook JSON on stdin; never blocks or fails the turn.

# Absolute path: /usr/bin/piper on Ubuntu is the libratbag mouse tool, not Piper TTS.
piper="$HOME/.local/bin/piper"
# shellcheck source=state.sh
. "$(dirname "$0")/state.sh"
voice_en=$(voice_path en)
voice_nl=$(voice_path nl)

# The URLs clean drops (it also drops www. ones).
url_re='(https?|ftp|file)://'

# Make one line speakable: drop a list marker, URLs (a markdown link keeps its
# text) and markdown symbols, squeeze spaces.
clean() {
    sed -E \
        -e 's/^[[:space:]>]*([-+*]|[0-9]+[.)])[[:space:]]+//' \
        -e 's/\[([^]]*)\]\([^)]*\)/\1/g' \
        -e "s#<${url_re}[^>]*>##g" \
        -e "s#${url_re}[^[:space:])]*##g" \
        -e 's#www\.[^[:space:])]*##g' \
        -e 's/\(\s*\)//g' \
        | tr -d '*`#>_' \
        | sed -E 's/[[:space:]]+/ /g; s/^ //; s/ $//'
}

input=$(cat)
msg=$(printf '%s' "$input" | jq -r '.last_assistant_message // empty' 2>/dev/null)
# stop_hook_active goes first: it is never empty, so read keeps the fields apart.
read -r stop_active session < <(printf '%s' "$input" \
    | jq -r '[.stop_hook_active // false, .session_id // ""] | @tsv' 2>/dev/null)
session=$(safe_id "$session")
transcript=$(printf '%s' "$input" | jq -r '.transcript_path // empty' 2>/dev/null)
event=$(printf '%s' "$input" | jq -r '.hook_event_name // empty' 2>/dev/null)
pre=0
if [ "$event" = Watch ]; then
    # Turned off since the watcher started.
    progress_on "$session" || exit 0
    pre=1
    msg=""
elif [ -n "$session" ]; then
    # The turn is over: end its watcher. A run it already started finishes
    # first (it holds the lock taken below).
    stop_watch "$session"
fi

# One run at a time from here (see state.sh), so no text is read twice.
lock_piddir

# Text Claude wrote earlier in this turn, before a tool call ("Writing the spec
# files now."), is not in last_assistant_message. Take each such text block
# (in base64, one per line) from the transcript: everything after the line the previous
# hook of this session got to (<session>.pos), or, the first time, after the
# last prompt the user typed. The watcher normally speaks these already, so
# Stop finds only what it missed. Skip the final message itself, and the
# previous turn's final message in case it reached the transcript after its
# Stop ran.
earlier=""
posfile="$piddir/${session:-unknown}.pos"
lastfile="$piddir/${session:-unknown}.last"
# The last text the watcher spoke, so Stop doesn't read the reply's first line
# a second time.
blockfile="$piddir/${session:-unknown}.block"
spoken=""
if [ -n "$session" ] && [ -f "$transcript" ]; then
    mkdir -p "$piddir"
    total=$(wc -l < "$transcript")
    pos=$(cat "$posfile" 2>/dev/null)
    case "$pos" in '' | *[!0-9]*) pos="" ;; esac
    # A shorter transcript is not the one the position was for.
    [ -n "$pos" ] && [ "$pos" -gt "$total" ] && pos=""
    if [ -z "$pos" ]; then
        pos=$(jq -r 'select(.type == "user" and .isMeta != true and .isSidechain != true
                and ((.message.content | type) == "string"
                     or ([.message.content[]?.type] | index("tool_result") | not)))
            | input_line_number' "$transcript" 2>/dev/null | tail -n1)
        pos=${pos:-0}
    fi
    prev=$(cat "$lastfile" 2>/dev/null)
    earlier=$(tail -n +"$((pos + 1))" "$transcript" | head -n "$((total - pos))" \
        | jq -r --arg msg "$msg" --arg prev "$prev" '
            def trim: gsub("^\\s+|\\s+$"; "");
            select(.type == "assistant" and .isSidechain != true)
            | .message.content[]? | select(.type == "text") | .text
            | select(trim != ($msg | trim) and trim != ($prev | trim))
            | select(test("\\S")) | @base64' 2>/dev/null)
    if [ "$pre" = 1 ]; then
        block=$(tail -n +"$((pos + 1))" "$transcript" | head -n "$((total - pos))" \
            | jq -rs --arg prev "$prev" '
                def trim: gsub("^\\s+|\\s+$"; "");
                [.[] | select(.type == "assistant" and .isSidechain != true)
                 | .message.content[]? | select(.type == "text") | .text
                 | select(trim != "" and trim != ($prev | trim))] | last // empty' 2>/dev/null)
        [ -n "$block" ] && printf '%s' "$block" > "$blockfile"
    else
        printf '%s' "$msg" > "$lastfile"
        spoken=$(cat "$blockfile" 2>/dev/null)
        rm -f "$blockfile"
    fi
    echo "$total" > "$posfile"
fi
# Lines while Claude works are off (see progress_state in state.sh): only the reply itself.
[ "$pre" = 1 ] || progress_on "$session" || earlier=""
# Watch mode, and Claude wrote nothing new: done.
[ "$pre" = 1 ] && [ -z "$earlier" ] && exit 0

# The prompt was a /speak command (flagged by the UserPromptSubmit hook): stay quiet.
skipfile="$piddir/${session:-unknown}.skip"
if [ -e "$skipfile" ]; then
    # Only the Stop at the end of the turn clears the flag.
    [ "$pre" = 0 ] && rm -f "$skipfile"
    exit 0
fi

# Muted for this session, by `CLAUDE_SPEAK_OFF=1`, or globally (see state.sh).
[ "$(effective_state "$session" | cut -d' ' -f1)" = off ] && exit 0

# A "Next:" line, also as a heading, list item or in bold (an awk regex).
next_re='^[[:space:]#*_]*(([-+]|[0-9]+[.)])[[:space:]]+)?[*_]*Next[*_]*:'

# A reply without its fenced code blocks and quote markers (>). A block ends only at a fence of the
# same character (` or ~), at least as long as the one that opened it, with
# nothing after it, so a ~~~ or ``` line inside a block stays code. A ``` with
# a backtick later on its line (```x``` is inline code) opens no block. A block
# may open right after a list marker (1. ```bash) or in a quote (> ```bash), and
# one in a quote also ends where the quote ends. A block leaves a \001 line (see
# next_lines). A block that never closes (a ```markdown file that holds a ```bash
# block) still gives its last "Next:" line and what follows it.
no_code() {
    awk -v next_re="$next_re" '
    {
        in_quote = /^[[:space:]]*>/
        if (code && quoted && !in_quote) code = 0
        line = $0
        sub(/^[[:space:]>]*/, "", line)
        # Inside a block outside a quote, a > is code: no fence after it counts.
        s = code && !quoted && in_quote ? "" : line
        if (!code) sub(/^([-+*]|[0-9]+[.)])[[:space:]]+/, "", s)
        c = substr(s, 1, 1)
        if ((c == "`" || c == "~") && substr(s, 1, 3) == c c c) {
            n = 0
            while (substr(s, n + 1, 1) == c) n++
            if (!code && !(c == "`" && index(substr(s, n + 1), "`"))) {
                code = 1; fc = c; fn = n; quoted = in_quote; tail = ""
                print "\001"
                next
            }
            if (c == fc && n >= fn && substr(s, n + 1) ~ /^[[:space:]]*$/) { code = 0; next }
        }
        if (!code) { print line; next }
        if (line ~ next_re) tail = line "\n"
        else if (tail != "") tail = tail line "\n"
    }
    END { if (code) printf "%s", tail }'
}

# The prose of a reply without its code blocks (no_code): drops tables (with
# or without leading pipes) and lone HTML tags. Lines of only markup (a rule
# like ---) are dropped after clean, by their lack of letters. A table leaves a
# \001 line too.
prose() {
    awk -v autolink="<$url_re" -v next_re="$next_re" '
    # A table separator row (|---|:--:| or --|--): drop it and the header above it.
    /\|/ && /^[[:space:]]*\|?[[:space:]]*:?-+:?[[:space:]]*(\|[[:space:]]*:?-+:?[[:space:]]*)*\|?[[:space:]]*$/ {
        if (held != "" && held !~ /\|/) print held
        held = "\001"
        table = 1
        next
    }
    # A "Next:" line right below a table is no row, also with a | in it.
    table && /\|/ && $0 !~ next_re { next }
    { table = 0 }
    # Not an autolink (<https://...>): next_lines marks that as a URL.
    /^[[:space:]]*<[^>]*>[[:space:]]*$/ && $0 !~ autolink { next }
    # Held back one line, in case it is a table header. A row with a leading
    # pipe is dropped; the line before it is no header.
    { if (held != "") print held; held = /^[[:space:]]*\|/ ? "" : $0 }
    END { if (held != "") print held }'
}

# The lines of a text worth reading, cleaned: a list marker or **Next:** becomes
# "Next:", and a line that is only a URL or markup is dropped.
speakable() { no_code | prose | clean | grep '[[:alnum:]]'; }

# The first line of prose of text $1, or its first line when it has none. A bare
# "Next:" (a heading) gets its action from next_lines, so a reply with
# one "Next:" reads it once.
first_line() {
    local l; l=$(printf '%s\n' "$1" | speakable | head -n1)
    [ -n "$l" ] || l=$(printf '%s\n' "$1" | grep -m1 -v '^[[:space:]]*$' | clean)
    [ "$l" = "Next:" ] && l=$(next_lines "$1" next | head -n1)
    printf '%s\n' "$l"
}

# A line that is only a file path: one word with a / in it (a/b, ~/a, /a/b, but
# not a slash command like /compact), or a path with spaces in its folders
# (/a/My Files/b.png). There, a word after a space starts with a capital or
# digit (not: /etc/hosts is fine, see a/b.sh), and a path from / has a folder
# before the first space (not: /code-review Tests/a.sh). A \001 may follow, from
# a URL dropped after the path.
path_re='^([^ ]+/[^ ]*|(~|\.{1,2}|/[^/ ]+)/([^ /.~]+( [[:upper:][:digit:]][^ /.~]*)*/)+[^/ ]+\.[[:alnum:]]+)( \x01)?$'

# The "Next:" lines of text $1, in order. When it has none, for mode $2 always
# (not next): the last line of prose that is not a path.
# A Next: with nothing after it (a "## Next:" heading) gets the line below it:
# "Next: run the tests". With no line below it, or one that is not read out (a
# code block, table, URL or path), it stays "Next:", a hint to look at the
# screen, rather than taking an unrelated line further down.
# \001 marks what is not read: no_code and prose leave it, the seds add it. It
# has no letters, so speakable drops it.
next_lines() {
    printf '%s\n' "$1" | no_code | prose \
        | sed -E "\#$url_re|www\.# s/\$/ \x01/" | clean | sed -E "s@$path_re@\x01@" \
        | awk -v mode="$2" '
    function say(l) { print l; said = 1 }
    { hidden = gsub(/ ?\001/, ""); text = /[[:alnum:]]/ }
    text { last = $0 }
    /^Next:/ {
        bare = 0
        if (/^Next:.*[[:alnum:]]/) say($0)
        else if (hidden) say("Next:")
        else bare = 1
        next
    }
    bare && (text || hidden) { say(text ? "Next: " $0 : "Next:"); bare = 0 }
    END {
        if (!said && bare) say("Next:")
        if (!said && mode == "always" && last != "") print last
    }'
}

# The last line to read of text $1, for mode $2 (see next_lines).
last_line() { next_lines "$1" "$2" | tail -n1; }

# The first line, plus a last line, unless it is the first line or the last
# sentence of it (a reply that ends on the question its first line asked).
# Which last line, by the speak_last_line option (see state.sh):
#   always (default)  the "Next:" line, else the last line of prose
#   next              the last "Next:" line (the ADHD plugin's next action)
#   off               none
first=$(first_line "$msg")
read -r last_mode _ <<< "$(last_line_state)"
last=""
# Watch mode has no message.
[ -z "$msg" ] || [ "$last_mode" = off ] || last=$(last_line "$msg" "$last_mode")

# The text to guess the reply's language from. Watch mode has no message: there
# it is what Claude wrote since the last run.
lang_text="$msg"
[ -n "$msg" ] || lang_text=$(printf '%s\n' "$earlier" | jq -Rr '@base64d')

line="$first"
# The watcher already read the reply's first line.
[ -n "$msg" ] && [ "$(trim_ws "$spoken")" = "$(trim_ws "$msg")" ] && line=""
# Earlier lines of this turn go first, in the order Claude wrote them.
if [ -n "$earlier" ]; then
    earlier=$(printf '%s\n' "$earlier" | while IFS= read -r block; do
        first_line "$(printf '%s' "$block" | base64 -d)"
    done)
    [ -n "$line" ] && earlier=$(printf '%s\n%s' "$earlier" "$line")
    line="$earlier"
fi
[[ -z "$last" || "$first" == "$last" || "$first" == *[.!?:]" $last" ]] \
    || line+=$'\n'"$last"

[ -z "$(printf '%s' "$line" | tr -d '[:space:]')" ] && exit 0

# Guess Dutch or English from common words: Dutch wins
# only when it has more hits than English; a tie prints the fallback ($1).
guess_lang() {
    awk -v fallback="$1" '
    {
        n = split(tolower($0), w, /[^a-zà-ÿ]+/)
        for (i = 1; i <= n; i++) {
            if (w[i] ~ /^(de|het|een|niet|van|dat|dit|deze|je|jij|zijn|wordt|worden|ook|nog|wel|maar|voor|met|naar|bij|moet|kan|heb|hebt|wat|er|om|te|uit|nu|en|ik|zo|als|dan)$/) nl++
            if (w[i] ~ /^(the|a|an|not|of|that|this|these|you|is|are|be|will|also|still|but|for|with|to|at|must|can|have|what|there|it|and|on|in|so|if|then)$/) en++
        }
    }
    END { print (nl > en ? "nl" : (en > nl ? "en" : fallback)) }'
}

# Each spoken line gets its own language, so an English line before a quoted
# Dutch text is still read in English. A line that ties falls back to the
# language of the whole reply.
# Code blocks are left out of that guess.
reply_lang=$(printf '%s\n' "$lang_text" | no_code | guess_lang en)

# Arguments for the player: voice, sample rate, language, text, per line.
segments=()
use_piper=1
[ -x "$piper" ] || use_piper=0
while IFS= read -r l; do
    [ -z "$(printf '%s' "$l" | tr -d '[:space:]')" ] && continue
    lang=$(printf '%s\n' "$l" | guess_lang "$reply_lang")
    voice="$voice_en"
    [ "$lang" = nl ] && voice="$voice_nl"
    # A missing voice sends the whole reply to spd-say, which reads each line
    # in its own language (rather than Dutch in the English Piper voice).
    [ -f "$voice" ] || use_piper=0
    rate=$(jq -r '.audio.sample_rate // 22050' "$voice.json" 2>/dev/null)
    [ -n "$rate" ] || rate=22050
    segments+=("$voice" "$rate" "$lang" "$l")
done <<< "$line"

id="${session:-unknown}"

# One pid file per reply, named <session>.<time>.pid, so `claude-speak stop
# --hook` (UserPromptSubmit and SessionEnd) only stops its own session's speech.
# The lock (taken above, see state.sh) makes picking the reply to wait for,
# writing this reply's pid file and marker, a finished reply's cleanup and
# `claude-speak stop` happen one at a time, so no one reads a half-written pid
# file or misses a new one.

# This session's own speech is not cut off: the next line of the same turn, or
# a new reply that comes without a prompt (a background agent's result), waits
# for it, in order. A new prompt
# already stopped it (UserPromptSubmit hook), so a normal reply starts at once.
# Cut it off anyway when Claude goes on because a Stop hook blocked (this reply
# replaces the one before it), or when there is no session id to tell sessions
# apart. $own is the session whose speech is kept.
own="$id"
{ [ -z "$session" ] || [ "$stop_active" = true ]; } && own=""

# Stop what other sessions are still reading (and this session's, see above),
# so two voices never overlap. Killing an spd-say client does not stop the line
# it already sent, so cancel speech-dispatcher too when a stopped reply went
# there.
for f in "$piddir"/*.pid; do
    case "${f##*/}" in "$own".*) continue ;; esac
    stop_reply "$f"
done
cancel_spd=0
for f in "$piddir"/*.spd; do
    [ -e "$f" ] || continue
    case "${f##*/}" in "$own".*) continue ;; esac
    cancel_spd=1
    rm -f "$f"
done
[ "$cancel_spd" = 1 ] && spd-say -C 2>/dev/null

# The newest pid file of this session is the reply to wait for; the names have
# the same length and glob in time order.
prevfile=""
if [ -n "$own" ]; then
    prevs=("$piddir/$id".*.pid)
    [ -e "${prevs[-1]}" ] && prevfile="${prevs[-1]}"
fi
pidfile="$piddir/$id.${EPOCHREALTIME//[!0-9]/}.pid"
# Exists before the child starts, so the child doesn't take it for a stop.
: > "$pidfile"

# Fall back to spd-say (an empty $piper) when Piper or a voice is missing.
# spd-say has no process to kill, so a marker tells `claude-speak stop --hook`
# to cancel it. spd-say reads one line at a time (-w): a new spd-say line cuts
# off the one being read.
if [ "$use_piper" = 0 ]; then
    piper=""
    touch "$piddir/$id.spd"
fi

# Speech volume (see volume_get in state.sh) as flags for the program that
# speaks: a factor for Piper, -100 to 100 for spd-say (speech-dispatcher's
# DefaultVolume is usually 100). None at 100%, so speech-dispatcher keeps its
# own default and a Piper without --volume (before 1.3.0) still speaks.
volume_get
volume_args=""
if [ "$volume" -lt 100 ]; then
    if [ -n "$piper" ]; then
        printf -v volume_args -- '--volume 0.%02d' "$volume"
    else
        volume_args="-i $((volume * 2 - 100))"
    fi
fi

# PipeWire's default buffer as aplay's latency (e.g. 1024/48000), so starting
# or stopping speech does not make PipeWire resize its buffer and cut other
# audio (assuming that audio uses the default buffer too). Uses the lowest
# allowed rate: PipeWire converts the latency to samples at its current rate
# and rounds down to a power of two, so this still gives the default buffer
# when it runs at a higher rate.
# shellcheck disable=SC2317,SC2329  # called in the child below (export -f)
pw_latency() {
    timeout 1 pw-metadata -n settings 2>/dev/null | awk -F"'" '
        $2 == "clock.quantum" { q = $4 }
        $2 == "clock.rate" || $2 == "clock.allowed-rates" {
            n = split($4, v, /[^0-9]+/)
            for (i = 1; i <= n; i++) if (v[i] != "" && (r == "" || v[i] + 0 < r + 0)) r = v[i]
        }
        END { print (q != "" ? q : 1024) "/" (r != "" ? r : 48000) }'
}

# Run detached in its own process group so the turn ends right away.
# The pid file is written here, not by the child, so a stop that comes right
# after the reply finds it; a missing pid file tells the child to stop. A stop
# kills the whole group, so the wait below ends with it.
# ($! is the group: setsid does not fork, as a background job leads no group.)
export -f is_reply pw_latency
# shellcheck disable=SC2016  # the child's script: it expands its own variables
setsid bash -c '
    pidfile=$1 prevfile=$2 piper=$3 volume_args=$4
    shift 4
    # In the child, with a 1 s limit, so a stuck PipeWire never holds up the hook.
    [ -n "$piper" ] && latency=$(pw_latency)
    # Wait for the reply before this one to finish (or be stopped).
    if [ -n "$prevfile" ]; then
        prev=$(cat "$prevfile" 2>/dev/null)
        is_reply "$prevfile" "$prev" && tail --pid="$prev" -f /dev/null
    fi
    while [ $# -ge 4 ] && [ -e "$pidfile" ]; do
        if [ -z "$piper" ]; then
            spd-say -w $volume_args -l "$3" -- "$4" 2>/dev/null
        else
            printf "%s\n" "$4" \
                | "$piper" -m "$1" --output-raw $volume_args 2>/dev/null \
                | PIPEWIRE_LATENCY=$latency aplay -q -r "$2" -f S16_LE -t raw -c 1 2>/dev/null
        fi
        shift 4
    done
    # The last reply of the session removes the spd-say marker, so a later
    # stop leaves other speech-dispatcher programs (a screen reader) alone.
    base=${pidfile%.*.pid}
    {
        flock -w 5 9 2>/dev/null
        rm -f "$pidfile"
        compgen -G "$base.*.pid" >/dev/null || rm -f "$base.spd"
    } 9>"${pidfile%/*}/.lock"
' _ "$pidfile" "$prevfile" "$piper" "$volume_args" "${segments[@]}" \
    </dev/null >/dev/null 2>&1 9>&- &
echo $! > "$pidfile"

exit 0

# shellcheck shell=bash
# Shared by speak-reply.sh and claude-speak (sourced, not run).
# Works out whether spoken replies are on for a session.
#
# Order, first match wins:
#   1. the session setting, made with `/speak-reply:speak on|off` in that session
#   2. CLAUDE_SPEAK_OFF=1 in the environment `claude` was started with
#   3. the global setting (`/speak-reply:speak global on|off`)

# Global mute flag (kept at this path since 0.1.0).
muteflag="$HOME/.claude/.speak-reply-off"
# Plugin data dir: passed in by the hook or command; fallback for a terminal alias.
datadir="${SPEAK_DATA:-${CLAUDE_PLUGIN_DATA:-$HOME/.claude/plugins/data/speak-reply-speak-reply}}"
sessiondir="$datadir/sessions"

# Keep only safe characters, so a session id can be used as a file name.
safe_id() { printf '%s' "$1" | tr -cd 'A-Za-z0-9-'; }

global_state() { [ -e "$muteflag" ] && echo off || echo on; }

# session_state <session> <setting> <value>...: the session's own setting,
# nothing when it has none. The setting is the file's suffix: empty for spoken
# replies, .progress for lines while Claude works, .last for the last line. A
# file with none of the given values (damaged) counts as no setting.
session_state() {
    local id f v ok; id=$(safe_id "$1"); f="$sessiondir/$id$2"
    [ -n "$id" ] && [ -f "$f" ] || return 0
    v=$(head -n1 "$f"); shift 2
    for ok in "$@"; do [ "$v" = "$ok" ] && echo "$v"; done
    return 0
}

# Prints "on" or "off", plus why, as "<state> <source>".
effective_state() {
    local s; s=$(session_state "$1" "" on off)
    if [ -n "$s" ]; then echo "$s session"
    elif [ -n "$CLAUDE_SPEAK_OFF" ]; then echo "off env"
    else echo "$(global_state) global"
    fi
}

# Voice for a language (en|nl): the plugin option (voice_en / voice_nl), else
# the default. An absolute path (or one starting with ~/ or $HOME/) is used as
# is; anything else, a bare name or a relative path, is looked up in the voices
# folder. The ".onnx" ending is optional, in any case. Surrounding whitespace
# is ignored.
voice_path() {
    local v
    case "$1" in
        nl) v="${CLAUDE_PLUGIN_OPTION_VOICE_NL:-}" ;;
        *) v="${CLAUDE_PLUGIN_OPTION_VOICE_EN:-}" ;;
    esac
    v="${v#"${v%%[![:space:]]*}"}"
    v="${v%"${v##*[![:space:]]}"}"
    if [ -z "$v" ]; then
        case "$1" in nl) v=nl_NL-pim-medium ;; *) v=en_US-lessac-medium ;; esac
    fi
    case "$v" in *.[oO][nN][nN][xX]) v="${v%.*}" ;; esac
    # shellcheck disable=SC2016,SC2088  # a literal ~/ or $HOME typed into the option
    case "$v" in
        "~/"*) v="$HOME/${v#"~/"}" ;;
        '$HOME/'*) v="$HOME/${v#'$HOME/'}" ;;
        '${HOME}/'*) v="$HOME/${v#'${HOME}/'}" ;;
        /*) ;;
        *) v="$HOME/.local/share/piper-voices/$v" ;;
    esac
    printf '%s.onnx\n' "$v"
}

# Pid files of the replies being read or waiting (<session>.<time>.pid), the
# spd-say markers (<session>.spd) and skip flags. One lock guards them.
piddir="${XDG_RUNTIME_DIR:-/tmp}/claude-speak-reply"

# Take the pid file lock on fd 9, held until the script exits. Children that
# outlive the script must close fd 9 (9>&-).
lock_piddir() {
    mkdir -p "$piddir" && exec 9>"$piddir/.lock" && flock -w 5 9 2>/dev/null
}

# True when process $2 is the reply that wrote pid file $1: the pid file is in
# its command line, so a pid reused by another program doesn't count.
is_reply() { [ -n "$2" ] && grep -qzxF -- "$1" "/proc/$2/cmdline" 2>/dev/null; }

# Stop one reply by its pid file and remove the file.
stop_reply() {
    [ -f "$1" ] || return 0
    local pid; pid=$(cat "$1" 2>/dev/null)
    is_reply "$1" "$pid" && kill -- -"$pid" 2>/dev/null
    rm -f "$1"
}

# The turn watcher of a session (watch-turn.sh) keeps its pid in
# <session>.watch. Removing the file tells it to stop; the kill ends it now.
# A speak-reply.sh it already started runs to its end.
stop_watch() {
    local f="$piddir/$1.watch" pid
    [ -f "$f" ] || return 0
    pid=$(cat "$f" 2>/dev/null)
    rm -f "$f"
    [ -n "$pid" ] && grep -qzF watch-turn.sh "/proc/$pid/cmdline" 2>/dev/null \
        && kill "$pid" 2>/dev/null
    return 0
}

# Strip leading and trailing whitespace.
trim_ws() {
    local s=$1
    s="${s#"${s%%[![:space:]]*}"}"
    printf '%s' "${s%"${s##*[![:space:]]}"}"
}

# Plugin options. Hooks get them as CLAUDE_PLUGIN_OPTION_*, the /speak
# command's bash does not, so each hook saves them (save_options) and the
# command reads that copy. Their defaults are in plugin.json; the functions
# below fall back to the same values when an option is unset.
plugin_options="speak_progress speak_last_line"

# option_value <name>: the option's value, trimmed and in lower case.
option_value() {
    local var="CLAUDE_PLUGIN_OPTION_${1^^}" v=""
    if [ -n "${!var+x}" ]; then
        v=${!var}
    else
        IFS= read -r v 2>/dev/null < "$datadir/$1"
    fi
    v=$(trim_ws "$v")
    printf '%s' "${v,,}"
}

# Run from hooks: keep the saved copies in step with the options (none when unset).
save_options() {
    local name var
    [ -d "$datadir" ] || mkdir -p "$datadir" || return
    for name in $plugin_options; do
        var="CLAUDE_PLUGIN_OPTION_${name^^}"
        if [ -n "${!var+x}" ]; then
            printf '%s\n' "${!var}" > "$datadir/$name"
        else
            rm -f "$datadir/$name"
        fi
    done
}

# Which last line of a reply speak-reply.sh reads after its first line, for
# session $1. next is based on how the i-have-adhd plugin works: it ends a reply
# with a "Next:" line (https://github.com/ayghri/i-have-adhd).
# Prints "<always|next|off> <source>"; first match wins:
#   1. the session setting, made with `/speak-reply:speak last always|next|off`
#   2. the speak_last_line plugin option
#   3. always, also for an unknown value
last_line_state() {
    local v
    v=$(session_state "$1" .last always next off)
    [ -n "$v" ] && { echo "$v session"; return; }
    v=$(option_value speak_last_line)
    case "$v" in
        always | next | off) echo "$v option" ;;
        *) echo "always default" ;;
    esac
}

# Whether to also read the lines Claude writes while it works (watch-turn.sh),
# for session $1. Prints "<on|off> <source>"; first match wins:
#   1. off when spoken replies are off (effective_state)
#   2. the session setting, made with `/speak-reply:speak progress on|off`
#   3. the speak_progress plugin option
#   4. on
progress_state() {
    local v
    [[ $(effective_state "$1") == off\ * ]] && { echo "off muted"; return; }
    v=$(session_state "$1" .progress on off)
    [ -n "$v" ] && { echo "$v session"; return; }
    v=$(option_value speak_progress)
    case "$v" in
        false | 0 | off | no) echo "off option" ;;
        '') echo "on default" ;;
        *) echo "on option" ;;
    esac
}

progress_on() { [[ $(progress_state "$1") == on\ * ]]; }

# Speech volume in percent (0-100, default 100) for all sessions, kept in the
# plugin data folder. volume_get sets $volume (no subshell: it runs on every
# reply); volume_set takes 0-100, with or without %, and fails on anything else.
volumefile="$datadir/volume"
# shellcheck disable=SC2034  # $volume is read by the script that sources this
volume_get() {
    local v
    { read -r v < "$volumefile"; } 2>/dev/null
    volume=100
    [[ $v =~ ^[0-9]+$ ]] && volume=$(( 10#$v > 100 ? 100 : 10#$v ))
    return 0
}
volume_set() {
    local v=${1%\%}
    [[ $v =~ ^[0-9]+$ ]] && (( 10#$v <= 100 )) || return 1
    mkdir -p "$datadir" && echo "$((10#$v))" > "$volumefile"
}

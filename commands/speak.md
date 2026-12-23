---
description: "Stop spoken replies, turn them on/off for this session or globally, turn lines read while Claude works on/off for this session, pick which last line of a reply is read in this session (always, off, or next: only the \"Next:\" line of the i-have-adhd plugin, https://github.com/ayghri/i-have-adhd), or set the speech volume"
argument-hint: "[stop|on|off|global on|global off|progress on|progress off|last always|last next|last off|volume <0-100>|status]"
allowed-tools: Bash
disable-model-invocation: true
---
!`SPEAK_SESSION="${CLAUDE_SESSION_ID}" SPEAK_DATA="${CLAUDE_PLUGIN_DATA}" bash "${CLAUDE_PLUGIN_ROOT}/scripts/claude-speak" $ARGUMENTS 2>&1 || true`

Reply with only the output line above, nothing else.

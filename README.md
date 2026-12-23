# claude-speak

A Claude Code plugin (named `speak-reply`) that reads the first line of each Claude reply out loud, plus its last line (a line starting with `Next:`, the next action from the [i-have-adhd](https://github.com/ayghri/i-have-adhd) plugin, comes first; see [The last line](#the-last-line)), and the first line of what Claude writes while it works. It uses [Piper](https://github.com/OHF-Voice/piper1-gpl), an offline neural voice, and falls back to `spd-say` (speech-dispatcher, preinstalled on Ubuntu) when Piper is missing.

- Text Claude writes while it works, before a tool call (like "Writing the spec files now."), is read too: its first line, as soon as it shows up. A small watcher follows the session's transcript from your prompt until the reply is done. Lines of one turn are read one after another, never over each other, so a line can wait for the one before it. Turn this off for one session with `/speak-reply:speak progress off`, or everywhere with the `speak_progress` option (see [Lines while Claude works](#lines-while-claude-works)).
- URLs are skipped; a markdown link keeps its link text.
- Each spoken line is read in Dutch or English: the hook counts common Dutch and English words in that line and uses the Dutch voice only when Dutch words win. When a line has as many of each (say, "Klaar."), it uses the language of the whole reply (code blocks skipped). So an English line before a quoted Dutch text is still read in English.
- Sending your next prompt, or ending the session (`/exit`, `/clear`, Ctrl+D), stops the speech of that session. Replies that come without a prompt, like the results of background agents, are read one after another instead of cutting each other off. A new reply in any session cuts off speech from the other sessions, so two voices never overlap.

Built and tested on Ubuntu.

## Install

1. Install the tools:

   ```bash
   sudo apt install pipx jq
   pipx install piper-tts
   ```

2. Download the English and Dutch voices (63 MB each):

   ```bash
   mkdir -p ~/.local/share/piper-voices
   ~/.local/share/pipx/venvs/piper-tts/bin/python -m piper.download_voices --data-dir ~/.local/share/piper-voices en_US-lessac-medium nl_NL-pim-medium
   ```

3. Check the voice works:

   ```bash
   echo "Hello" | ~/.local/bin/piper -m ~/.local/share/piper-voices/en_US-lessac-medium.onnx --output-raw | aplay -q -r 22050 -f S16_LE -t raw -c 1
   ```

4. Install the plugin, inside Claude Code:

   ```
   /plugin marketplace add robkorv/claude-speak
   /plugin install speak-reply@speak-reply
   ```

5. Restart `claude`. The first line of the next reply is spoken. When Piper or a voice is missing, a warning shows at session start.

The plugin calls Piper as `~/.local/bin/piper` on purpose: `/usr/bin/piper` on Ubuntu is the libratbag mouse-configuration app (package `piper`), not Piper TTS.

## Choose the voices

Two options pick the voices: `voice_en` (default `en_US-lessac-medium`) and `voice_nl` (default `nl_NL-pim-medium`). Each takes a voice name in `~/.local/share/piper-voices`, or the full path to an `.onnx` file. Listen to the voices at <https://rhasspy.github.io/piper-samples/>.

1. Download the voice, for example the larger English one (109 MB):

   ```bash
   ~/.local/share/pipx/venvs/piper-tts/bin/python -m piper.download_voices --data-dir ~/.local/share/piper-voices en_US-lessac-high
   ```

2. Set it, inside Claude Code with `/plugin configure speak-reply@speak-reply`, or from a terminal:

   ```bash
   echo '{"voice_en": "en_US-lessac-high"}' | claude plugin configure speak-reply@speak-reply --values-stdin
   ```

3. Restart `claude`. When a chosen voice file is missing, a warning shows at session start.

## Lines while Claude works

The `speak_progress` option (default on) reads the lines Claude writes while it works, in every session. Turn it off to hear only the reply's first line and its [last line](#the-last-line):

1. Set it, inside Claude Code with `/plugin configure speak-reply@speak-reply`, or from a terminal:

   ```bash
   echo '{"speak_progress": "false"}' | claude plugin configure speak-reply@speak-reply --values-stdin
   ```

2. Restart `claude`, or run `/reload-plugins`.

For one session only, use `/speak-reply:speak progress off` or `progress on` (see [Control it](#control-it)). That setting wins over the option.

## The last line

The `speak_last_line` option picks which last line of a reply is read after its first line:

| Value | What it reads | Who it's for |
|---|---|---|
| `always` (default) | the `Next:` line if there is one, else the last line of prose | people who want the end of every reply read out |
| `next` | only the last line starting with `Next:` | people using the [i-have-adhd](https://github.com/ayghri/i-have-adhd) plugin |
| `off` | nothing: only the first line | people who want less speech |

The `next` value is based on how the [i-have-adhd](https://github.com/ayghri/i-have-adhd) plugin works: it makes Claude end a reply with one concrete next action, like `Next: run the tests`. Without that plugin, replies rarely have such a line, so `next` then mostly reads only the first line.

With `always`, code blocks, table rows and lines of only markup (like `---`), a URL or a file path are skipped, and a list item is read without its marker. Nothing extra is read when the last line is the same as the first line. A closing line like "Let me know if you want X" is read too: without the ADHD plugin that is often how a reply ends.

1. Set it, inside Claude Code with `/plugin configure speak-reply@speak-reply`, or from a terminal:

   ```bash
   echo '{"speak_last_line": "next"}' | claude plugin configure speak-reply@speak-reply --values-stdin
   ```

2. Restart `claude`, or run `/reload-plugins`.

For one session only, use `/speak-reply:speak last always`, `last next` or `last off` (see [Control it](#control-it)). That setting wins over the option, and works from the next reply on, without a restart.

## Volume

Speech plays at the volume of your audio output, like everything else. When you turn your output up for a quiet video, lower the speech with `/speak-reply:speak volume 40` (0 to 100). It applies from the next line read, in every session, until you set it back with `/speak-reply:speak volume 100`.

## Control it

Inside Claude Code:

| Command | What it does |
|---|---|
| `/speak-reply:speak` or `/speak-reply:speak stop` | stop the reply being read now, in every session |
| `/speak-reply:speak off` | mute **this session** |
| `/speak-reply:speak on` | unmute **this session**, even when global is off |
| `/speak-reply:speak global off` | mute all sessions; creates `~/.claude/.speak-reply-off`, so it survives restarts |
| `/speak-reply:speak global on` | unmute all sessions |
| `/speak-reply:speak progress off` | stop reading the lines Claude writes while it works, in **this session** |
| `/speak-reply:speak progress on` | read them again in **this session**, even when the `speak_progress` option is off |
| `/speak-reply:speak last always` | read the `Next:` line of a reply, else its last line, in **this session** |
| `/speak-reply:speak last next` | read only a `Next:` line, as the [i-have-adhd](https://github.com/ayghri/i-have-adhd) plugin writes, in **this session** |
| `/speak-reply:speak last off` | read no last line, in **this session** |
| `/speak-reply:speak volume 40` | read at 40% volume, in **all sessions** (0 to 100, default 100); survives restarts. Without a number it shows the volume |
| `/speak-reply:speak status` | show this session's and the global setting, whether lines while Claude works are read, which last line is read, and the volume |

The reply to a `/speak-reply:speak` command is never read out loud.

Which setting wins, first match:

1. the session setting, made with `on` or `off` in that session
2. `CLAUDE_SPEAK_OFF=1` in the environment `claude` was started with (mutes that session from the start)
3. the global setting

So "global off, but on in this one session" works, and so does the reverse.

Session settings are kept in the plugin's data folder (`~/.claude/plugins/data/speak-reply-speak-reply/sessions/`), so they survive a reboot and `claude --resume`. Settings older than 30 days are deleted at session start.

From a terminal, the same control script is in the plugin cache. It has no session there, so only `stop`, `status`, `volume`, `global on` and `global off` work. An alias for `~/.zshrc` or `~/.bashrc`:

```bash
alias claude-speak='bash "$(ls -d ~/.claude/plugins/cache/speak-reply/speak-reply/*/ | sort -V | tail -n1)scripts/claude-speak"'
```

## Upgrading from 0.1.0

`off` and `on` now switch only the current session. Use `global off` and `global on` for what `off` and `on` did before. An existing global mute stays in place.

## Moving from the hand-made hooks

If you set this up before by hand (`~/.claude/hooks/speak-reply.sh` and `~/.local/bin/claude-speak`), remove the old Stop and UserPromptSubmit hooks, or every reply is spoken twice:

```bash
jq 'del(.hooks.Stop, .hooks.UserPromptSubmit) | if .hooks == {} then del(.hooks) else . end' ~/.claude/settings.json > ~/.claude/settings.json.tmp && mv ~/.claude/settings.json.tmp ~/.claude/settings.json
rm ~/.claude/hooks/speak-reply.sh ~/.local/bin/claude-speak
```

This removes all Stop and UserPromptSubmit hooks in that file, so check `jq .hooks ~/.claude/settings.json` first if you have others.

## Remove

```
/plugin uninstall speak-reply@speak-reply
```

## Run the tests

Every pull request runs shellcheck, `claude plugin validate --strict` and the [bats](https://github.com/bats-core/bats-core) tests (`.github/workflows/test.yml`). The tests need bats 1.7 or newer; where apt has an older one (Ubuntu 22.04), use `npx bats@1.13.0 tests`. To run them locally, from the repo root:

```bash
sudo apt install shellcheck bats jq
shellcheck scripts/*.sh scripts/claude-speak tests/test_helper.bash
claude plugin validate --strict .
bats tests
```

The tests pipe made-up hook events into the scripts, with fake `piper`, `aplay`, `spd-say` and `pw-metadata` that log what they are asked to play. Nothing is played and no sound card is needed; `HOME`, `SPEAK_DATA` and `XDG_RUNTIME_DIR` point into a temp folder, so your own settings are left alone.

## License

MIT

# tellyou

A voice companion for macOS that sees your screen. Hold a hotkey or say "tellyou", ask a question out loud, and it answers by voice while pointing at things on the screen. It can also click and type the steps itself.

Personal project, built for my own use. Native Swift, no Electron.

## What it does

- **Listens two ways** - hold `ctrl + option` and talk, or say "tellyou, ..." hands-free.
- **Sees the screen** - every question goes to Claude together with a screenshot of the display under the cursor.
- **Answers by voice** - the answer is streamed and spoken sentence by sentence, with captions at the bottom of the screen.
- **Points at things** - boxes, pointers and labels are drawn over the real UI while it talks. A click on a marked element counts as that step done.
- **Notes** - shortcuts and step lists land in a small card in the corner, with a copy button.
- **Does the steps itself** - clicks, keys and app quitting, when you ask it to act. `esc` stops it.
- **Keeps the talk open** - after an answer it listens for 25 seconds without the name, and you can interrupt it by name while it speaks.
- **Lets the microphone go** - after 15 minutes without use the name listener turns off; the hotkey turns it back on.
- **Runs terminal commands** - plain read-only ones run at once and without a shell, the rest ask for a confirmation in the notch panel, and a blocklist (sudo, disk erasing, key files, `curl | sh` and the like) is never run.
- **Asks before it changes things** - sending, creating or deleting in a connected app, typing into a terminal, opening a program or a link that carries data all wait for a yes in the notch panel.
- **Uses your apps** - mail, calendar, tasks and others through Composio.
- **Remembers** - what you ask it to keep goes to a plain file, `~/.config/tellyou/memory.md`.
- **Notch panel** - chat history, memory, connections and settings live in a panel under the notch.

## Stop it

- `esc` - stops talking, thinking or acting, and closes the follow-up listening
- the stop button in the notch panel
- "tellyou, stop" (also "стоп", "хватит", "отбой")

## How it works

```
hotkey or name -> Inworld STT + screenshot -> Claude (streamed, with tools) -> Inworld TTS -> marks and steps on screen
```

- The name is caught by the on-device speech recogniser, then checked against an Inworld transcript of the last seconds, so loose look-alikes don't wake it.
- Echo cancellation is on, so it does not hear its own voice.
- Claude runs with web search, web fetch, Composio tools and `run_command`.

## Requirements

- macOS 14.2 or later, Swift toolchain (Xcode or Command Line Tools)
- API keys: [Anthropic](https://console.anthropic.com), [Inworld](https://inworld.ai) (speech to text and text to speech); [Composio](https://composio.dev) is optional

## Setup

Create `~/.config/tellyou/config.json`:

```json
{
  "anthropicApiKey": "...",
  "inworldApiKey": "...",
  "voiceId": "...",
  "composioApiKey": "..."
}
```

`composioApiKey` is optional. Keep the file private:

```bash
chmod 600 ~/.config/tellyou/config.json
```

Build and run:

```bash
./build.sh
open build/tellyou.app
```

On first launch macOS asks for the microphone, speech recognition, screen recording and accessibility. The build is signed ad hoc with a fixed identifier, so the permissions survive rebuilds.

The log is at `~/Library/Logs/tellyou.log`.

## Status

Works for me, on one machine, mostly tested in DaVinci Resolve. The UI is in Russian. No tests, no releases.

## Credits

The companion overlay (cursor following, flight, waveform) is adapted from [farzaa/clicky](https://github.com/farzaa/clicky), MIT. See [THIRD_PARTY.md](THIRD_PARTY.md).

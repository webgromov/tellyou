<p align="center">
  <img src="assets/logo.png" width="128" alt="tellyou logo">
</p>

# tellyou

An open-source voice companion for macOS that sees your screen. Hold a hotkey or say "tellyou", ask out loud, and it answers by voice while pointing at things on the screen. Ask it to act and it clicks and types the steps itself.

You choose the model: Claude, OpenAI, Gemini, OpenRouter and other hosted APIs, or a model running on your own Mac through Ollama or LM Studio. Your keys stay in one file on your machine.

Native Swift, no Electron. macOS 14.2 or later.

## Contents

- [What it does](#what-it-does)
- [Quick start](#quick-start)
- [Choosing a model](#choosing-a-model)
- [Using it](#using-it)
- [What leaves your Mac](#what-leaves-your-mac)
- [Safety](#safety)
- [Configuration reference](#configuration-reference)
- [Limitations](#limitations)
- [Roadmap](#roadmap)
- [License](#license)

## What it does

- **Listens two ways** - hold `ctrl + option` and talk, or say "tellyou, ..." hands-free.
- **Sees the screen** - every question goes to the model together with a screenshot of the display under the cursor.
- **Answers by voice** - the answer is streamed and spoken sentence by sentence, with captions at the bottom of the screen.
- **Points at things** - boxes, pointers and labels are drawn over the real UI while it talks. A click on a marked element counts as that step done.
- **Does the steps itself** - clicks, keys, drags and app quitting, when you ask it to act. `esc` stops it.
- **Keeps the talk open** - after an answer it listens for 2 minutes without the name, and you can interrupt it by name while it speaks.
- **Notes** - shortcuts and step lists land in a small card in the corner, with a copy button.
- **Remembers** - what you ask it to keep goes to a plain file, `~/.config/tellyou/memory.md`.
- **Notch panel** - chat, memory, connections, model and settings live in a panel under the notch.

With Claude as the model it also:

- **Looks things up** - web search and web fetch.
- **Uses your apps** - mail, calendar, tasks and others through Composio, and your own MCP servers.
- **Runs terminal commands** - read-only ones at once, the rest after a confirmation.
- **Works in the background** - long jobs ("sort my inbox") run while you do something else.

## Quick start

You need the Swift toolchain (Xcode or Command Line Tools) and an [Inworld](https://inworld.ai) key for speech.

```bash
git clone https://github.com/webgromov/tellyou.git
cd tellyou
mkdir -p ~/.config/tellyou
cat > ~/.config/tellyou/config.json <<'EOF'
{
  "inworldApiKey": "YOUR_INWORLD_KEY",
  "voiceId": "YOUR_INWORLD_VOICE_ID",
  "anthropicApiKey": "YOUR_ANTHROPIC_KEY"
}
EOF
chmod 600 ~/.config/tellyou/config.json
./build.sh
open build/tellyou.app
```

On first launch macOS asks for the microphone, speech recognition, screen recording and accessibility. Grant them in the notch panel (hover the notch, open the settings tab), then relaunch once after screen recording.

No Anthropic key? Leave `anthropicApiKey` out, launch, and pick another model in the panel: see below.

## Choosing a model

Hover the notch and open the **Model** tab (the chip icon). Pick a provider, paste its key, press **Список** to load its models, choose one, press **Применить**. The change takes effect on the next question, no restart.

| Provider | Key | Notes |
| --- | --- | --- |
| Claude | [console.anthropic.com](https://console.anthropic.com) | Default. The only one with web search, connected apps, terminal and background jobs |
| OpenAI | [platform.openai.com](https://platform.openai.com) | |
| Gemini | [aistudio.google.com](https://aistudio.google.com) | Through Google's OpenAI-compatible endpoint |
| OpenRouter | [openrouter.ai](https://openrouter.ai) | One key for many models |
| xAI, Groq, Mistral, DeepSeek | their consoles | |
| Ollama | none | Runs on your Mac. Models can be downloaded from the panel by name |
| LM Studio | none | Runs on your Mac. Start its local server first |
| Custom address | optional | Any server that speaks the OpenAI chat completions API |

Pick a model that accepts images: tellyou sends a screenshot with every question, and a text-only model will fail or answer blind.

Local models with Ollama:

1. Install [Ollama](https://ollama.com) and start it.
2. In the Model tab choose **Ollama**, type a vision model's name (for example `gemma3`) and press **Скачать**.
3. When the download ends, press **Применить**.

Small local models are noticeably worse at naming exact places on the screen, so marks may land off target.

## Using it

| Action | How |
| --- | --- |
| Ask by voice | Hold `ctrl + option`, talk, release |
| Ask hands-free | Say "tellyou, ..." |
| Ask in writing | Press `ctrl` twice, type |
| Erase the drawings | Tap `ctrl + option` briefly |
| Stop everything | `esc`, the stop button in the panel, or "tellyou, stop" |

While it drives the computer the cursor turns into a small computer in a ring. Moving the mouse yourself takes control back.

After 15 minutes without use the name listener lets the microphone go. The hotkey turns it back on.

## What leaves your Mac

- **To the model provider you chose** - your question as text, a screenshot of the display under the cursor, the names of on-screen controls, and the recent conversation. With Ollama or LM Studio this stays on your Mac.
- **To Inworld** - the audio of your question for speech to text, and the answer text for text to speech. This is not optional yet.
- **To Composio and your MCP servers** - only when the model uses a connected app.
- **Nowhere** - listening for the name is done by the on-device speech recogniser. A few seconds of audio go to Inworld only to confirm a name that sounded close.

Keys live in `~/.config/tellyou/config.json` with mode 600. There is no telemetry and no tellyou server.

## Safety

tellyou can act on your computer, so a few things always wait for your yes in the notch panel:

- sending, creating or deleting something in a connected app
- any terminal command that is not plainly read-only
- typing into a terminal, Spotlight or a launcher
- opening a program, or a link that carries data

Some things are never done: `sudo`, disk erasing, reading key files, `curl | sh` and the like, and typing into a password prompt.

This is a personal project, not an audited product. Read [Shell.swift](Sources/tellyou/Shell.swift) and [Pipeline.swift](Sources/tellyou/Pipeline.swift) before trusting it with anything important.

## Configuration reference

`~/.config/tellyou/config.json`:

| Key | Required | Meaning |
| --- | --- | --- |
| `inworldApiKey` | yes | Speech to text and text to speech |
| `voiceId` | yes | The Inworld voice that speaks |
| `anthropicApiKey` | for Claude | Written by the Model tab too |
| `provider`, `model`, `baseURL`, `keys` | no | Written by the Model tab: the chosen provider, model, custom address and other providers' keys |
| `composioApiKey` | no | Your apps through [Composio](https://composio.dev) |
| `captions` | no | `false` hides the captions |
| `gopnikVoiceId` | no | A second voice for the alternative speaking style |

Other files: `memory.md` (what it remembers) and `connections.json` (your MCP servers) in the same folder, and the log at `~/Library/Logs/tellyou.log`.

Environment switches for debugging: `TELLYOU_WAKELOG=1` (log everything the name listener hears), `TELLYOU_SETTINGS=1` (open the panel at launch), `TELLYOU_ASK="question"` (ask at launch).

## How it works

```
hotkey or name -> Inworld STT + screenshot -> model (streamed) -> Inworld TTS -> marks and steps on screen
```

- The name is caught by the on-device recogniser, then checked against a transcript of the last seconds, so look-alikes don't wake it.
- On speakers echo cancellation is on, so it does not hear its own voice. With Bluetooth headphones it listens through the Mac's own microphone.
- The model answers in text with inline tags such as `[BOX:x1,y1,x2,y2:label]`; tellyou draws them and, when asked to act, performs them.

## Limitations

- The interface is in Russian. Questions can be asked in any language the speech service recognises.
- Speech needs Inworld. There is no local speech to text or text to speech yet.
- Models other than Claude get no tools: no web, no connected apps, no terminal, no background jobs.
- Built and tested on one machine, mostly in DaVinci Resolve. No tests, no signed releases: the build is signed ad hoc.
- It works in a loop of screenshot, answer, action. It is not a live video agent and will not be as fast as one.

## Roadmap

- Speech providers of your choice, including on-device speech to text and text to speech
- Interface in English and other languages
- Tools for OpenAI-compatible models
- Sign in with a provider account where the provider allows it
- A signed build with updates

## Contributing

Issues and pull requests are welcome. The code has no dependencies beyond the system frameworks: `swift build` is all it takes. Please describe how you checked your change on a real Mac, since there are no automated tests.

## License

[Apache License 2.0](LICENSE). The name "tellyou" and the logo are not covered by the license: forks should use their own name and mark.

The companion overlay (cursor following, flight, waveform) is adapted from [farzaa/clicky](https://github.com/farzaa/clicky), MIT. See [THIRD_PARTY.md](THIRD_PARTY.md).

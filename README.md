<p align="center">
  <img src="assets/brand/icon-256.png" width="112" alt="tellyou logo">
</p>

<h1 align="center">tellyou</h1>

<p align="center">
  <b>An open-source voice companion for macOS that sees your screen.</b><br>
  Ask out loud. It answers by voice, points at things on the screen, and does the steps for you.
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache%202.0-a370ff" alt="Apache 2.0"></a>
  <img src="https://img.shields.io/badge/macOS-14.2%2B-black" alt="macOS 14.2+">
  <img src="https://img.shields.io/badge/Swift-native-orange" alt="Swift">
  <img src="https://img.shields.io/badge/languages-15-blue" alt="15 languages">
</p>

<p align="center">
  <a href="https://github.com/webgromov/tellyou/releases/latest/download/tellyou.dmg"><img src="https://img.shields.io/badge/Download%20for%20macOS-tellyou.dmg-a370ff?style=for-the-badge&logo=apple&logoColor=white" alt="Download tellyou for macOS"></a>
</p>

<p align="center">
  <img src="docs/panel-home.png" width="430" alt="The ask panel under the notch">
</p>

You choose every part of it: the model that answers, the service that hears you and the voice that speaks. Hosted APIs, or everything on your own Mac. Your keys stay in one file on your machine. There is no tellyou server and no telemetry.

## 📖 Contents

- [✨ What it does](#-what-it-does)
- [🚀 Quick start](#-quick-start)
- [🎛 Make it yours](#-make-it-yours)
- [🎙 Using it](#-using-it)
- [🔄 Updates](#-updates)
- [🌍 Languages](#-languages)
- [🔒 What leaves your Mac](#-what-leaves-your-mac)
- [🛡 Safety](#-safety)
- [⚙️ Configuration reference](#️-configuration-reference)
- [🧩 How it works](#-how-it-works)
- [🚧 Limitations](#-limitations)
- [🗺 Roadmap](#-roadmap)
- [🤝 Contributing](#-contributing)
- [👤 Author](#-author)
- [📄 License](#-license)

## ✨ What it does

| | |
| --- | --- |
| 🎙 **Listens two ways** | Hold `ctrl + option` and talk, or say "tellyou, ..." hands-free |
| 👀 **Sees the screen** | Every question goes to the model with a screenshot of the display under the cursor |
| 🔊 **Answers by voice** | Streamed and spoken sentence by sentence, with captions at the bottom of the screen |
| 👉 **Points at things** | Boxes, pointers and labels are drawn over the real UI while it talks |
| 🖱 **Does the steps itself** | Clicks, keys and drags when you ask it to act. `esc` stops it |
| 💬 **Keeps the talk open** | After an answer it listens for 2 minutes without the name |
| 📝 **Leaves notes** | Shortcuts and step lists land in a small card with a copy button |
| 🧠 **Remembers** | What you ask it to keep goes to a plain file, `~/.config/tellyou/memory.md` |

With any model that can call tools it also:

| | |
| --- | --- |
| 🌐 **Looks things up** | Web search and web fetch |
| 📬 **Uses your apps** | Mail, calendar, tasks and others through Composio, plus your own MCP servers |
| 💻 **Runs terminal commands** | Read-only ones at once, the rest after a confirmation |
| ⏳ **Works in the background** | Long jobs ("sort my inbox") run while you do something else |

## 🚀 Quick start

**Download.** Get [tellyou.dmg](https://github.com/webgromov/tellyou/releases/latest/download/tellyou.dmg), open it and drag tellyou to Applications. You need macOS 14.2 or later.

<p align="center">
  <img src="docs/installer.png" width="520" alt="The installer window: drag tellyou to Applications">
</p>

The build is not notarised by Apple yet, so the first launch is stopped by macOS: open **System Settings, Privacy & Security**, scroll down and press **Open Anyway**. After that it updates itself.

**Or build it yourself.** With the Swift toolchain (Xcode or Command Line Tools):

```bash
git clone https://github.com/webgromov/tellyou.git
cd tellyou
./build.sh
open build/tellyou.app
```

Then:

1. **Follow the welcome tour.** On the first launch it walks you through the language, the three macOS permissions (microphone, screen recording, accessibility) and the model. Relaunch once after granting screen recording.
2. **Pick a model.** Open **Settings** (the gear), section **Answers**: choose a provider, paste its key, press **List**, choose a model, press **Apply**.
3. **Ask.** Hold `ctrl + option`, say "what is on my screen?", release.

<p align="center">
  <img src="docs/welcome.png" width="520" alt="The welcome tour on first launch">
</p>

Out of the box speech runs on the Mac itself: no speech key is needed. For a better voice and better recognition add a speech service in the same place.

## 🎛 Make it yours

Everything is set behind the gear in the notch panel, in five sections: General, Answers, Hearing, Voice and Apps. A change takes effect on the next question, no restart.

<p align="center">
  <img src="docs/panel-engine.png" width="400" alt="Settings: the answering model">
  <img src="docs/panel-voice.png" width="400" alt="Settings: the voice">
</p>

### 🧠 Answers: the model

| Provider | Key | Notes |
| --- | --- | --- |
| Claude | [console.anthropic.com](https://console.anthropic.com) | The default. Its web search and MCP calls run on Anthropic's side |
| OpenAI | [platform.openai.com](https://platform.openai.com) | |
| Gemini | [aistudio.google.com](https://aistudio.google.com) | Through Google's OpenAI-compatible endpoint |
| OpenRouter | [openrouter.ai](https://openrouter.ai) | One key for many models |
| xAI, Groq, Mistral, DeepSeek | their consoles | |
| Ollama | none | Runs on your Mac. Models can be downloaded from the panel by name |
| LM Studio | none | Runs on your Mac. Start its local server first |
| Custom address | optional | Any server that speaks the OpenAI chat completions API |

Also here:

- **Fast** - a second, quicker model that watches what you do after an answer. Claude Haiku by default with Claude, otherwise the main model.
- **Depth** - how much Claude thinks before answering: Quick, Medium or Deep.

Pick a model that accepts images: tellyou sends a screenshot with every question, and a text-only model will fail or answer blind.

Local models with Ollama:

1. Install [Ollama](https://ollama.com) and start it.
2. In Settings, Answers, choose **Ollama**, type a vision model's name (for example `gemma3`) and press **Download**.
3. When the download ends, press **Apply**.

Small local models are noticeably worse at naming exact places on the screen, so marks may land off target.

### 👂 Hearing: speech to text

| Option | Key | Notes |
| --- | --- | --- |
| This Mac | none | Apple's recogniser, on the device where the language allows it. The default without a speech key |
| Inworld | [inworld.ai](https://inworld.ai) | The service the project was built with |
| OpenAI API | optional | Any server with `/audio/transcriptions`: OpenAI, Groq, your own Whisper |

### 🔊 Voice: text to speech

| Option | Key | Notes |
| --- | --- | --- |
| This Mac | none | Voices of macOS, picked from a list |
| Inworld | [inworld.ai](https://inworld.ai) | Stock voices for all 15 languages, cloned voices work too |
| OpenAI API | optional | Any server with `/audio/speech` |

In Settings you pick a **Male** or **Female** voice. A separate switch, **Uncensored speech**, turns the assistant into a laid-back, sarcastic friend who swears. It is off by default.

Each voice has a stock choice per language and can be replaced with any voice of your service, and uncensored speech can have a voice of its own. **Listen** plays the voice before you save it. Pace is set in the same place.

### 🔌 Apps and behaviour

- **Apps** - a [Composio](https://composio.dev) key for mail, calendar, tasks and other apps. Your own MCP servers are added on the Connections tab.
- **General** - language, voice, uncensored speech, captions, how long it keeps listening after an answer, when the microphone is released, and the "tellyou" name listener.

<p align="center">
  <img src="docs/panel-settings.png" width="400" alt="Settings: general">
</p>

## 🎙 Using it

| Action | How |
| --- | --- |
| Ask by voice | Hold `ctrl + option`, talk, release |
| Ask hands-free | Say "tellyou, ..." |
| Ask in writing | Press `ctrl` twice, type |
| Erase the drawings | Tap `ctrl + option` briefly |
| Stop everything | `esc`, the stop button in the panel, or "tellyou, stop" |

While it drives the computer the cursor turns into a small computer in a ring. Moving the mouse yourself takes control back.

## 🔄 Updates

tellyou follows the [releases](https://github.com/webgromov/tellyou/releases) of this repository.

- **Get updates automatically** (Settings, General; on by default) - it looks for a new release a little after launch and four times a day, downloads it, checks it against the checksum GitHub publishes, puts it in place and starts again. It waits for a quiet moment: never in the middle of an answer, a talk or a background job.
- **Check now** - the same by hand. With the switch off nothing is installed until you press **Install**.

An update is only taken if it is signed with the project's release key, is the same app, a higher version and intact. The key's private half is not on GitHub, so a release that someone else uploads is refused. The builds are not signed with an Apple Developer ID yet, so see [Limitations](#-limitations).

## 🌍 Languages

English first, plus 14 more: Spanish, German, French, Portuguese, Italian, Dutch, Polish, Turkish, Ukrainian, Russian, Japanese, Korean, Chinese and Hindi.

One setting switches the panel, the language of the answers and the stock voice. If you ask in another language, it answers in that one.

Translations live in [`Languages/`](Languages): one JSON file per language, keyed by the English text. To add a language, copy `en.json`, translate the values, and add one line to [`Lang.swift`](Sources/tellyou/Lang.swift). The translations were machine-made: fixes from native speakers are very welcome.

## 🔒 What leaves your Mac

- **To the model provider you chose** - your question as text, a screenshot of the display under the cursor, the names of on-screen controls, and the recent conversation. With Ollama or LM Studio this stays on your Mac.
- **To the speech service you chose** - the audio of your question and the text of the answer. With "This Mac" for hearing and voice, speech is handled by macOS.
- **To Composio and your MCP servers** - only when the model uses a connected app.
- **Nowhere** - listening for the name is done by the on-device speech recogniser. A few seconds of audio go to your speech service only to confirm a name that sounded close.

- **To DuckDuckGo and the pages it finds** - only with a model other than Claude, when it searches the web or opens a page: the app makes those requests itself.
- **To GitHub** - a request for the latest release of this repository, a little after launch and four times a day, unless you turn automatic updates off. It carries nothing about you.

Keys live in `~/.config/tellyou/config.json` with mode 600. There is no telemetry and no tellyou server.

## 🛡 Safety

tellyou can act on your computer, so a few things always wait for your yes in the notch panel:

- sending, creating or deleting something in a connected app
- any terminal command that is not plainly read-only
- typing into a terminal, Spotlight or a launcher
- opening a program, or a link that carries data

Some things are never done: `sudo`, disk erasing, reading key files, `curl | sh` and the like, and typing into a password prompt.

This is a personal project, not an audited product. Read [Shell.swift](Sources/tellyou/Shell.swift) and [Pipeline.swift](Sources/tellyou/Pipeline.swift) before trusting it with anything important.

## ⚙️ Configuration reference

The panel writes everything to `~/.config/tellyou/config.json`. You can edit it by hand too: it is read on every use.

| Key | Meaning |
| --- | --- |
| `provider`, `model`, `baseURL` | The answering model and, for a custom provider, its address |
| `anthropicApiKey`, `keys` | The Claude key and the keys of other model providers |
| `fastModel` | The quick model that watches what you do after an answer |
| `effort` | `low`, `medium` or `high`: how much Claude thinks |
| `stt` | Hearing: `provider` (`apple`, `inworld`, `openai`), `base`, `key`, `model`, `language` |
| `tts` | Voice: `provider`, `base`, `key`, `model`, `speed`, and `voices` by language and kind (`male`, `female`, `unfiltered`) |
| `inworldApiKey` | The Inworld key, shared by hearing and voice |
| `composioApiKey` | Your apps through Composio |

Other files in the same folder: `memory.md` (what it remembers) and `connections.json` (your MCP servers). The log is at `~/Library/Logs/tellyou.log`.

Environment switches for debugging: `TELLYOU_WAKELOG=1` (log everything the name listener hears), `TELLYOU_SETTINGS=1` (open the panel at launch), `TELLYOU_ASK="question"` (ask at launch).

## 🧩 How it works

```
hotkey or name -> speech to text + screenshot -> model (streamed) -> text to speech -> marks and steps on screen
```

- The name is caught by the on-device recogniser, then checked against a transcript of the last seconds, so look-alikes don't wake it.
- On speakers echo cancellation is on, so it does not hear its own voice. With Bluetooth headphones it listens through the Mac's own microphone.
- The model answers in text with inline tags such as `[BOX:x1,y1,x2,y2:label]`; tellyou draws them and, when asked to act, performs them.

| File | What is in it |
| --- | --- |
| [`Pipeline.swift`](Sources/tellyou/Pipeline.swift) | The loop: question, screenshot, answer, voice, marks, actions |
| [`Claude.swift`](Sources/tellyou/Claude.swift) | The prompt, the Claude request with tools, the parser of the answer's tags |
| [`Model.swift`](Sources/tellyou/Model.swift) | Model providers and the OpenAI-style request |
| [`Tools.swift`](Sources/tellyou/Tools.swift) | Tools for models other than Claude: web search, page reading, MCP servers, the tool loop |
| [`Speech.swift`](Sources/tellyou/Speech.swift) | Hearing and voice providers |
| [`Wake.swift`](Sources/tellyou/Wake.swift) | The "tellyou" name listener and the open talk |
| [`Overlay.swift`](Sources/tellyou/Overlay.swift) | The companion cursor and everything drawn on the screen |
| [`SettingsPanel.swift`](Sources/tellyou/SettingsPanel.swift) | The notch panel |
| [`Shell.swift`](Sources/tellyou/Shell.swift) | Terminal commands and what is never run |

## 🚧 Limitations

- Tools need a model that can call them. One that cannot (some small local models) still sees the screen and answers, without the web, apps or the terminal.
- For models other than Claude the web search is a keyless one through DuckDuckGo's plain page. It is simpler than Claude's own and can break if that page changes.
- The name "tellyou" is listened for by an English recogniser, whatever language you speak after it.
- The on-device speech options are less accurate and less natural than a cloud service.
- Built and tested on one machine, mostly in DaVinci Resolve. No automated tests, no signed releases: the build is signed ad hoc.
- A release downloaded in a browser is not notarised by Apple, so macOS will ask you to allow it the first time. Updates the app installs itself do not go through that.
- It works in a loop of screenshot, answer, action. It is not a live video agent and will not be as fast as one.

## 🗺 Roadmap

- Sign in with a provider account where the provider allows it
- A signed and notarised build
- More speech providers

## 🤝 Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md). The code has no dependencies beyond the system frameworks: `./build.sh` is all it takes.

## 👤 Author

Made by **Alex Gromov**.

- GitHub: [@webgromov](https://github.com/webgromov)
- Site: [gromov.live](https://gromov.live)

If tellyou is useful to you, a star on the repository helps other people find it.

## 📄 License

[Apache License 2.0](LICENSE). The name "tellyou" and the logo are not covered by the license: forks should use their own name and mark.

The companion overlay (cursor following, flight, waveform) is adapted from [farzaa/clicky](https://github.com/farzaa/clicky), MIT. See [THIRD_PARTY.md](THIRD_PARTY.md).

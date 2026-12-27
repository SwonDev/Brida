<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/marca-oscuro.svg">
  <img alt="Brida" src=".github/imagenes/marca-claro.svg" width="220">
</picture>

**AI models that run on your Mac: chat, create images, video, voice, music and 3D, and use them from other apps.**

**[Download Brida](https://github.com/SwonDev/Brida/releases/latest)** · Mac with Apple silicon · macOS 27 or later · free and open source (Apache-2.0)<br>
Not notarized by Apple yet: [one-time setup on first launch](#install)

**English** · [Español](README.es.md) · [简体中文](README.zh-Hans.md)

</div>

<picture>
  <source media="(prefers-reduced-motion: reduce) and (prefers-color-scheme: dark)" srcset=".github/imagenes/inventario-en-oscuro.webp">
  <source media="(prefers-reduced-motion: reduce)" srcset=".github/imagenes/inventario-en-claro.webp">
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/recorrido-en-oscuro.webp">
  <img alt="A tour of Brida: the model inventory, the Hugging Face search, the Gallery, documents and engines" src=".github/imagenes/recorrido-en-claro.webp" width="100%">
</picture>

Brida picks the version of a model that fits in your memory and installs the engine that runs it. Your conversations,
documents and results stay on your Mac, and you don’t need an account.

## What you can do

### Know what fits before you download

Search Hugging Face and Civitai. Each result tells you its size and whether it fits in your Mac’s memory; its details
add the license it is published under and the files it includes. Downloads resume after an interruption and are checked
against their SHA-256 when the publisher provides one.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/explorador-en-oscuro.webp">
  <img alt="Hugging Face search: seven models with their size and whether they fit on this Mac" src=".github/imagenes/explorador-en-claro.webp" width="100%">
</picture>

### 41 engines, 32 installable from Brida

An engine is the program that runs a model. Brida knows 41 engines for text, image, video, voice, music, 3D and semantic
search. It can install 32, including llama.cpp, Ollama, oMLX and vllm-mlx for text, ComfyUI, MFLUX and
stable-diffusion.cpp for images, and MLX-Audio for voice. If you already have one, it reuses it. Each new version is tested first and, if it fails, Brida rolls back to the previous one. Some are experimental, such as llama.blood: you can install it, but its current version can’t chat yet.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/motores-en-oscuro.webp">
  <img alt="Engine catalog showing what each one does, its status and its version" src=".github/imagenes/motores-en-claro.webp" width="100%">
</picture>

Brida measures each model with each engine on your Mac: how long the first response takes, how fast it generates and how much memory it uses. It picks one based on those numbers, and shows you why.

### Work with your files

Choose a folder and one of your models, say what you want and watch it happen, without leaving Brida. It asks
before changing a file or running anything, and keeps going even if you quit the app: come back and it’s where it was.

### Several tasks at once

Ask for several things in the same folder and each one works in its own copy: your folder doesn’t change until you decide.
Brida queues them according to your Mac’s memory, runs the tests when each one finishes and has another model review the
changes or, if it doesn’t fit alongside, the same model in another conversation. You review them line by line, comment on what you want changed and bring to your folder only what you approve,
with the option to undo it. If you already have Claude Code or Codex installed and signed in, you can also give the task to
one of them: that work goes online with your account and uses your plan. And if the request is a big one, Brida
suggests how to split it into several tasks.

### Create images, video, voice, music and 3D

The Studio generates on your Mac, with a job queue. The Gallery keeps each result with the model, seed and settings that
produced it, and finds it by what it shows, not just by its name.

Creating video needs a Mac with 48 GB of memory or more. The rest depends on how much memory yours has: Brida tells you
what works on it before you download anything.

In 3D, your text models can also build objects from pieces, starting from a description or, if they can see images, from
up to five photos. Brida reviews each version, keeps the best one, changes it when you ask and exports it as GLB, USDZ,
STL or STEP, among others.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/galeria-en-oscuro.webp">
  <img alt="Gallery with nine images, each with its model and date" src=".github/imagenes/galeria-en-claro.webp" width="100%">
</picture>

### Ask your documents

Ask about folders, files and web pages. Each answer cites the file and line it comes from.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/documentos-en-oscuro.webp">
  <img alt="A question about a washer’s warranty, with the answer and the two files it cites" src=".github/imagenes/documentos-en-claro.webp" width="100%">
</picture>

### Have the Assistant do it

The Assistant controls Brida for you: it checks which models are loaded, creates an image or diagnoses a problem. It asks
before changing or deleting your things, going online or spending money.

Click **Talk** and ask out loud: it listens and answers on your Mac, with the same tools, and asks before anything
sensitive. The full SherryOmni voice needs a Mac with 48 GB of memory or more; with less, it listens through dictation and
your model answers.

### Use your models from other apps

Brida connects the chat and coding apps you already have, such as Claude Code or Codex, to your models. It also offers a
local address compatible with OpenAI, Anthropic and Ollama, and an MCP server.

To use it from your own code, turn on **Unified local API** in **Engines → Servers**. The first command lists your models’
names; put one in place of `MODEL` in the second:

```sh
curl http://127.0.0.1:8920/v1/models
curl http://127.0.0.1:8920/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"model": "MODEL", "messages": [{"role": "user", "content": "2 + 2"}]}'
```

If port 8920 is taken, Brida uses the next free one and that panel tells you which.

### Look after your Mac from the menu bar

Brida’s menu bar icon holds sixteen utilities: clipboard, windows, volume for each app, screen recording, cleanup, a system
monitor and more. They’re off to begin with; you turn on the ones you’ll use, and the rest use nothing.

### Make it yours

Fifteen styles, light and dark, with adjustable glass. Type, icons and background can be mixed separately.

<picture>
  <source media="(prefers-reduced-motion: reduce) and (prefers-color-scheme: dark)" srcset=".github/imagenes/estilo_tinta-en-oscuro.webp">
  <source media="(prefers-reduced-motion: reduce)" srcset=".github/imagenes/estilo_tinta-en-claro.webp">
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/estilos-en-oscuro.webp">
  <img alt="Brida’s inventory in four styles: Glass, E-ink, Tiles and Greenhouse" src=".github/imagenes/estilos-en-claro.webp" width="100%">
</picture>

The screenshots use demonstration data, and the images in the Gallery were not made by the models named next to them.

## Install

| You need | |
| --- | --- |
| Mac | With Apple silicon. Intel Macs are not supported |
| System | macOS 27 or later: the only one it’s built and tested on |
| Memory | 16 GB to chat, create images and use voice; 48 GB to talk to the Assistant with the full SherryOmni voice (with less, it listens through dictation and your model answers); 24 GB for 3D from an image, 32 GB for music and 48 GB for video |
| Languages | English, Spanish and Simplified Chinese |

1. Download `Brida-<version>.dmg` from [Releases](https://github.com/SwonDev/Brida/releases/latest).
2. Open it and drag **Brida** to **Applications**.
3. Open **Brida**. An alert says “Brida” Not Opened. Click **Done**, not **Move to Trash**.
4. Go to **System Settings → Privacy & Security** and scroll down to **Security**. Next to “Brida” was blocked to protect your
   Mac, click **Open Anyway**. The button stays there for about an hour.
5. Enter your password if asked, and confirm in the last alert with **Open** or **Open Anyway**.

The alert appears because Apple hasn’t checked this version, not because it found anything wrong with it: that check, which Apple calls
notarization, requires a paid developer account the project doesn’t have. These are
[Apple’s own steps](https://support.apple.com/102445), and you only do them once. If you’d like to make sure of what you downloaded first,
[verify the download](docs/INSTALL.md#verifying-the-download). From then on, Brida only updates to versions signed with the project’s
key, which your copy already carries.

On first launch, **Getting started** walks you through three steps: what you’ll use it for, downloads and permissions. No model is downloaded
until you confirm it. The [installation guide](docs/INSTALL.md) covers everything in more detail.

## What goes online, and when

Models run on your Mac. Brida has no servers of its own and collects no usage data.

| When | Who it talks to | What it sends |
| --- | --- | --- |
| When you search for or download a model | Hugging Face or Civitai | What you search for. Your key, only if you link the account |
| On its own, in the background | GitHub, PyPI, Hugging Face, Civitai, OSV and the official sites of a few tools | The names and versions of what you have installed, to look for new versions and security advisories and refresh the recommendations |
| If you check **Internet** in the chat, which is off by default | A search engine: DuckDuckGo or, if it doesn’t answer, Exa, Parallel or Wikipedia; and, depending on the subject, GitHub, Hugging Face, Hacker News, Stack Overflow or arXiv. If they say little, the first pages found are opened too. If you paste a link, only that page | The text of your question and, if it’s very short, the previous one if that was searched too |
| If a task uses Claude Code or Codex | That account’s provider | What the task asks for and the files it reads; the work goes online and uses your plan |
| If a task asks for internet | The domains you allow it | Only what the task sends to that domain, after you allow it |

Two things it does on its own that are worth knowing: it connects the compatible apps it finds to your models, and it adds
to Spotlight the names of your models, LoRAs and generations and the titles of your conversations, never what you write in them.
You can disconnect an app in **Apps** and remove conversations in **Settings → Spotlight**; the rest leaves the index when you
delete it from Brida. [Privacy](docs/PRIVACY.md) lists every destination.

## Where it keeps things, and how to remove it

| What | Where |
| --- | --- |
| Models and results | The folder you choose in **Getting started**; change it in **Settings → Storage** |
| Conversations, projects and settings | `~/Library/Application Support/Brida` and `~/.config/brida/` |
| Engines installed by Brida | `~/AI/runtimes` |
| What works while the window is closed | `~/Library/LaunchAgents` and `~/Applications/Acceso almacenamiento.app` |
| Task copies in **Work** | In the `agentes/` folder of Brida’s service state; discarded ones are removed after 30 days and, for those already brought to your folder, their files are removed after 30 days and the saves 30 days later |
| Hugging Face and Civitai keys | The macOS Keychain |

To remove it, first click **Prepare to uninstall** in **Settings → Background tasks**: it removes what Brida
registered in macOS. Then move the app to the Trash. Your models are not deleted with it. The full list of what you can
delete is in [Uninstalling completely](docs/INSTALL.md#uninstalling-completely).

## Known limits

- The 16 and 32 GB configurations have only been tested in simulation, not on real machines.
- Without an Apple certificate, this version doesn’t offer its actions in **Shortcuts**, and Spotlight may miss
  some results.
- We haven’t verified on a brand-new Mac that macOS registers the widget and the Share extension, or that the menu bar helper
  opens at login. **Settings → Background tasks** says whether it’s set up.
- Some engines have security advisories with no fixed version. They are listed in [Security](SECURITY.md), with what
  Brida uses from each one. While uzu or Magnitude is running, a malicious web page could make it do work.
- The local addresses for other apps don’t ask for a key inside your Mac: any program on it can use the models while they
  are loaded.
- llama.blood is experimental: you can install it, but its current version can’t chat yet: it has no server and only opens Llama 3.2 1B and 3B. Brida will tell you when a new version works with your models.

## How it fits together

```mermaid
flowchart LR
  App["App, menu bar and widget"] --> Backend["Local service"]
  Others["Editors and agents"] -->|"OpenAI, Anthropic or Ollama API"| Api["API on 127.0.0.1"]
  Others -->|MCP| Backend
  Api --> Engines
  Backend --> Engines["Engines: llama.cpp, MLX, ComfyUI…"]
  Engines --> Models["Your model library"]
  Backend -.->|"when searching, downloading or updating"| Network["Hugging Face, Civitai, GitHub and OSV"]
```

By default, the API only accepts connections from this Mac.

## Build from source

You need macOS 27, Xcode 27, Rust installed through [rustup](https://rustup.rs) and an Internet connection. The first time,
it downloads Python and the dependencies that ship inside the app, checked against their SHA-256:

```sh
git clone https://github.com/SwonDev/Brida.git
cd Brida
env CONFIG=release FIRMA=adhoc BUNDLE_ID=dev.swon.brida sh App/empaquetar.sh
open builds/Brida.app
```

## Documentation

| Document | What it is for |
| --- | --- |
| [Manual](docs/MANUAL.md) | Using the app, section by section |
| [Installation](docs/INSTALL.md) | Installing, updating and uninstalling |
| [Privacy](docs/PRIVACY.md) | What is stored and what goes online |
| [Security](SECURITY.md) | Reporting a security issue and how updates are verified |
| [Contributing](CONTRIBUTING.md) | Building, testing and proposing changes |
| [Changelog](CHANGELOG.md) | What each version brings |

Something not working? [Tell us here](https://github.com/SwonDev/Brida/issues/new/choose), in English, Spanish or Chinese. Pull requests are welcome;
for a large change, [open a proposal first](https://github.com/SwonDev/Brida/issues/new/choose) so we can talk it over.

## License

Brida is distributed under [Apache-2.0](LICENSE). The components it includes keep their own licenses: you can read them in
**About Brida** and in the `LICENCIAS-DE-TERCEROS.txt` file (third-party licenses) inside the app. The models and engines you download have their
own terms, which Brida shows before downloading them. Some, such as ComfyUI and Sculta, are under the GPL: they don’t ship
with the app; Brida downloads them separately, from their official releases. They’re listed in [NOTICE](NOTICE).

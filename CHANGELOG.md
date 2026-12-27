# Changelog

**English** · [Español](CHANGELOG.es.md) · [简体中文](CHANGELOG.zh-Hans.md)

Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

## [0.2.1] - 2026-12-27

X bookmarks, where X shows them now.

### Changed

- **X**: the browser fills the whole section. Its controls fit in one row, and **Save what I copy or bookmark in X** and **Sign out of X** are under **More**.

### Fixed

- **X**: **Import my bookmarks** works again now that X shows them under “History”. Brida opened the page, didn’t recognize it and said you had left it.
- **X**: on a slow connection, Brida waits for your bookmarks to load instead of stopping.

## [0.2.0] - 2026-12-27

X inside Brida, and a more complete Assistant.

### Added

- **X**: import all your bookmarks with one button or by asking the Assistant, and save copied links.
- **X**: categories that fill themselves (Blood and Rune are included), and a view with the repositories, models, papers and videos they mention.
- **X**: the Assistant’s chat next to what you saved.
- **X**: **Discover**, with news on the topics you follow and an X search: words, accounts and conversations with their replies. News is off until you turn it on. The Assistant can read X too.
- **X**: favorites, notes and tags; the model tags and you have the last word. Filters, multiple selection, export, search by meaning and ⌘Z.
- **X**: what you bookmark or copy in the X browser is saved right away, new bookmarks arrive on their own, and a bare link gets its text and thread.
- **X**: it tells you about news on your topics and when X asks you to sign in again, and marks what is no longer in your X bookmarks.
- **X news** no longer needs `agent-reach` while Brida is open.
- **Assistant**: delete conversations, one or several at once, and get them back if you change your mind.
- **Assistant**: editing or regenerating loses nothing: you can move between versions. **Continue** picks up an answer that was cut off.
- **Assistant**: paste images, keep unsent text in each conversation, search with ⌘F and get short titles.
- **Internet**: Brida reads pages from your Mac, with no quota and no reading service in between. To search, it asks several search engines and tries another if one fails.
- **Search Brida** (⌘K) also finds conversations and what you saved from X.

### Fixed

- **X**: the save button is back in the browser; it had stopped showing when X changed its page.
- Free space on the internal drive now also says how much macOS is using that it would release if needed: that’s what Finder counts on top.
- **Internet**: the Assistant could no longer search once Exa reached its limit.
- **Engines**: pending updates now install on their own; the installer was rejecting one of its own options. If one fails or the engine is in use, Brida tries again.
- **Assistant**: if you switched conversations while the model was loading, the message or the answer could end up in the other one.

## [0.1.2] - 2026-12-26

Talking to the Assistant is clearer.

### Fixed

- If your Mac has no microphone, like a Mac mini, **Talk** says so right away, before loading the voice.
- Talking to the Assistant now also fits with two large models running. If there isn’t enough memory, Brida tells you which one to turn off.
- The first time, Brida waits for the voice to finish loading instead of stopping it after 30 seconds.

## [0.1.1] - 2026-12-26

First fix for the public version.

### Fixed

- Brida no longer warns that something is missing from voice models, image models and separate parts that are complete.
- Models that transcribe speech, such as Cohere Transcribe, now show their type instead of appearing as unknown.
- Brida can be built with Rust from a package manager, as well as from rustup.rs.

## [0.1.0] - 2026-12-26

First public version.

### Models

- Search on **Hugging Face and Civitai**. Each result shows its size and whether it fits in your Mac’s memory.
- Downloads that resume after an interruption, pinned to a revision and checked against their SHA-256.
- **Inventory** with what each model uses, how fast it runs and which new versions exist. It groups versions of the same
  model and tells you when another one is clearly better on your Mac.
- **Recommended** models for your memory, refreshed every 12 hours, without repeating what you already have.
- Several models at once if they fit. To make room, the least recently used one is unloaded, never one that is responding. If
  you stop one that an app is using, Brida tells you which app and waits for your go-ahead.
- Vision or draft-model support that a model is missing can be turned on with one click, after a test, and off with another.
- You can read and accept Hugging Face and Civitai licenses inside Brida.
- **Figures in plain language:** Home shows which model is ready and how your Mac is doing; Usage, when your models work and
  which ones; Storage, what takes up space and what you can free, model by model. Technical data is under “More details”.

### Engines

- 41 known engines, 32 of them installable, such as llama.cpp, MLX-Serve, Ollama, ComfyUI, stable-diffusion.cpp and
  MLX-Audio.
- **Experimental engines:** llama.blood can be installed, but its current version can’t chat yet: it has no
  server and only opens Llama 3.2 1B and 3B. It’s built on this Mac, inside a sandbox and with no network, with the Blood
  version its page pins, and it doesn’t install by itself. Brida follows its versions and will tell you when it works with
  your models.
- They update themselves while your Mac is idle: each version is tested and, if it fails, Brida rolls back to the previous one. What
  you pin or turn off is respected, and an engine you installed yourself is never changed or deleted.
- Benchmarks of each model with each engine on your Mac, and speed-curve comparisons.
- Uninstalling an engine keeps your models and settings, and nothing reinstalls it automatically.

### Creating

- **Studio** for images, video, voice, music, sound effects, ambience and 3D, with a job queue. Versions of an image can be
  compared and brought back with one click.
- Video: 2× and 4× motion smoothing, continuing from the last frame and generating between two images.
- **Build from pieces:** in Studio › 3D, a text model builds an object from a description or, if it can see images, from up to
  five. You watch it grow, Brida reviews it and keeps the best version, you ask for changes in writing and save it as GLB,
  USDZ, OBJ, STL, 3MF, STEP or PLY. The pieces are put together by Sculta, a GPL program that Brida downloads separately.
- **Gallery** with the model, engine, settings and inputs of each result. “Use in Studio” brings them back.
- Training a LoRA with your own images, which you can pause and resume.

### Work

- **Work:** one of your models does things with the files in a folder, inside Brida. It asks before changing anything, each
  conversation is a tab and it keeps going even if you close the app. What you wrote without starting is kept too.
- **Ways to get there:** a model’s menu in Inventory, its details, ⌘K, the menu bar, Apps, Finder, Shortcuts and the
  Assistant, which also knows which sessions there are. None of them starts anything by itself.
- **The terminal is Brida’s:** it follows your style, your text size and your motion setting, and speaks your language. You
  can search in it, drop files and paste images.
- **What’s going on and for how long:** whether it’s waiting its turn, starting the model, reading your instructions or working on
  the answer. The model starts up while you write, if it fits without turning another one off.
- **Write it again:** if a session can’t be opened, your text goes back to the start so you can take it to another folder.
- **Notifications** when a session you aren’t looking at finishes or needs you.
- **The agent can run Brida too**, with the Assistant’s tools: it looks things up without asking, and you decide each change on a card.
- **“Ask before” is your call:** settings that come with a folder can’t turn it off. And if a program stops responding, Brida says so and
  lets you end it completely.
- **Tasks:** each task works in its own copy of your folder, without touching the original or going online unless you allow it
  (it asks by domain). Brida shares them out according to your Mac’s memory and queues them; when each one finishes it runs
  the tests and another model reviews the changes or, if it doesn’t fit alongside, the same model in another conversation. Each task shows
  what it does step by step, its memory, time and tokens, and finished ones can be removed from the list without deleting anything.
- **Review changes:** every file in one read or one at a time, line by line, **Side by side** or **Unified**, with code
  colors, search and comments that are sent
  together with **Ask for fixes…**. **Check before accepting** warns about what runs by itself, possible keys, links and
  invisible characters. **Bring to my folder** only brings what you’ve seen, and **Undo** reverts it; discarded copies are
  removed after 30 days and, for brought copies, their files are removed after 30 days and the saves 30 days later.
- **Tasks with Claude Code or Codex:** if you already have them installed and signed in, you can give them the task. Brida
  launches the official app unmodified, doesn’t sign in or read your credentials; with your account nothing runs in the
  background without your permission, because that work goes online and uses your plan. You can also open them in your
  folder, like any other model.
- **Splitting a request:** **Split it…** asks a model on your Mac to divide it into tasks; you change what you like before
  creating them. Tasks in the same folder can send each other messages.

### Chatting

- An **Assistant** that controls Brida for you and asks before touching your things. If it can’t use its tools, it keeps chatting
  and says why.
- **Documents:** questions about folders, files and web pages, citing where each answer comes from.
- Web search from the chat, off by default. It says what it sends and to whom, and shows the sources.
- Model comparison and real-time voice.
- **Talk to the Assistant:** click **Talk**, ask out loud and it answers out loud, with the same tools and history;
  what you say is transcribed and answered on your Mac. You can interrupt it, and it asks before anything sensitive out loud, with twenty seconds to approve;
  anything unclear or with outside text is approved on screen. The microphone stays open for as long as the conversation lasts and closes when you close, minimize or hide the
  window, when the screen locks or turns off, when the screen saver starts, when the Mac goes to sleep, when another person takes over or after five minutes without anyone speaking, and the audio isn’t saved.
  While it’s open, the menu bar says so and one click ends it. If you switch headsets, the conversation goes on with whichever microphone is left. With 48 GB or more and all
  its pieces, SherryOmni listens and answers (about 36 GB); if not, dictation listens, your model answers and SherryOmni
  provides the voice (about 9 GB including dictation).

### Other apps

- **Apps** connects the chat and coding tools it finds to your models. What you disconnect stays disconnected.
- OMP, to chat and code with your models, opens inside Brida. If you prefer Tern or the macOS terminal, choose it in Settings ›
  Terminal.
- Local API on `127.0.0.1`, compatible with OpenAI, Anthropic and Ollama, and an MCP server over `stdio`.
- Access from other computers on your network, closed by default and protected with a key.

### The app

- English, Spanish and Simplified Chinese.
- **Fifteen styles**, light and dark, with adjustable glass. Type, icons and background can be mixed separately.
- **Search Brida** (⌘K) finds sections, models, creations and actions, and loads, unloads or uses a model without leaving it.
- A menu bar panel with the memory used by models and by the whole Mac, and a widget.
- **Storage** spread across the disks you choose. If one is disconnected, Brida waits for it to come back and doesn’t write
  to another.
- **Optimize space:** a list of what can be freed, with what you lose in each case. Anything in use isn’t listed.
- **Activity** in plain language: what happened, what it affected and how it ended.
- Saved X posts, sorted by topic and showing the model or engine each one mentions.
- A privacy center with the network log. Your account keys go to the macOS Keychain.
- Brida updates itself when you’re not using it, after checking the project’s signature. If the new version doesn’t open, it rolls back to the previous one. You can turn this off.

### Mac utilities

In the menu bar, sixteen of them. They’re off to begin with, each one says what it wants its
permission for before asking and, when you turn it off, what it stored is deleted, except the videos you recorded. You can also find them from Brida, with ⌘K and
in Settings.

- **For your work:** an encrypted, searchable clipboard, keeping the Mac awake, arranging windows, fully quitting apps with their
  last window, and seeing which program uses each port.
- **Screen and sound:** copying the text in an area of the screen, recording with the Mac’s sound and your voice, a color picker,
  the volume of each app and brightness.
- **Looking after your Mac:** a system monitor, the space on each disk, cleanup, uninstalling apps with what they leave behind,
  updating what comes from Homebrew, and alerts for disk, memory, heat and battery.
- What gets deleted is shown first, with its size, and goes to the Trash. macOS files, anything in use and your models are left alone.

### Known limits

- It isn’t notarized by Apple: you have to [allow the first launch](docs/INSTALL.md#first-launch).
- **Shortcuts** actions aren’t available without an Apple certificate, and Spotlight may miss some results.
- The 16 and 32 GB configurations have only been tested in simulation.
- We haven’t verified on a brand-new Mac that the widget and the Share extension are registered, or that the menu bar helper
  opens at login.
- Creating video needs a Mac with 48 GB of memory or more.
- llama.blood is experimental: it’s installed by building its code on this Mac, but its current version can’t chat yet.
- The full SherryOmni voice needs a Mac with 48 GB of memory or more; with less, the Assistant listens through dictation and your model answers.
- Tasks with Claude Code or Codex need those apps installed and signed in; that work goes online and uses your plan.

# Privacy

**English** · [Español](PRIVACY.es.md) · [简体中文](PRIVACY.zh-Hans.md)

Brida runs models in local engines, on your Mac. It has no analytics or usage telemetry of its own.

| Stays on your Mac | Goes online |
| --- | --- |
| Your chats, favorites, projects, generations, models and logs | The connections in the table below |
| Your Hugging Face and Civitai keys, in the macOS Keychain; if they aren’t there, in your secrets file, which Brida only reads | A third-party tool you launch may open other connections |

If you keep your keys in `~/.config/brida/claves.env`, Brida reads `HF_TOKEN`, `HUGGINGFACEHUB_API_TOKEN` or
`CIVITAI_API_KEY` from there when the Keychain doesn’t have the key. It only reads that file: it never writes to it or
deletes it. You must own the file, and its permissions must be `0600`. If you already keep them somewhere else, say so in
`~/.config/brida/claves-respaldo.json`: `{"archivo": "/path/to/your/keys.env"}`.

## Network connections

These are the destinations Brida contacts itself. A third-party engine or app may have its own.

| Destination | What for | When |
| --- | --- | --- |
| `huggingface.co` | Finding models, downloading files, checking whether an installed model has a new revision and choosing which models to recommend | When you browse or ask for a download. The revision check, once a day in the background while Brida is idle, or when you ask. The recommended list, every 12 hours in the background, or when you ask: it only reads public pages |
| The Hugging Face CDN a download points to | Serving the file after an HTTPS redirect to a signed URL | Only when downloading from Hugging Face. Brida removes the `Authorization` header when the redirect changes host, port or scheme: the CDN gets the signed URL, not your token |
| `cdn-avatars.huggingface.co` | Showing author avatars | When showing a Hugging Face model |
| `civitai.com` | Reading galleries, model details, files and new versions of what you have installed | When you browse or ask for a download. The version check works like the Hugging Face one |
| The storage Civitai redirects a download to | Serving the file after an HTTPS redirect to a signed address | Only when downloading from Civitai. The key isn’t sent to that destination |
| `image.civitai.com`, `imagecache.civitai.com` | Showing thumbnails and samples | When you view Civitai content |
| `blobs-b2.civitai.com` | Serving an image redirect | Only as a redirect destination |
| `huggingface.co`, `hf.co`, `auth.huggingface.co`; `civitai.com`, `auth.civitai.com`; and, when signing in with another account, `accounts.google.com`, `github.com`, `discord.com`, `discordapp.com` | Showing a model’s license page inside Brida and, if needed, signing in to the provider | Only when you open a model’s license page from its details or its download plan. It uses a separate web profile per provider, apart from your browser, and only allows those hosts over HTTPS. Links to other hosts ask for confirmation and open in your browser |
| A Hugging Face mirror or proxy | Routing Hugging Face traffic through it | Only if you set one up in **Downloads**. Without it, `huggingface.co` is used |
| `api.github.com`, `github.com`, `codeload.github.com` and their download servers | Checking engine versions, tags, commits and issues, and downloading their code or package. It also fetches the chain that builds llama.blood, with its pinned checksum; its dependencies are downloaded over HTTPS from the servers its project points to | When you look for, check or install an engine, and in the background while Brida is idle to keep the ones you have up to date, except those you pin or turn off. When installing or updating llama.blood: the chain is fetched, its dependencies are downloaded inside the sandbox over HTTPS, the build runs on your Mac without a network and the chain is deleted when it finishes. Also when installing the Apple silicon acceleration node for ComfyUI, after you confirm it |
| `raw.githubusercontent.com`, `github.com` | Downloading the ad and tracker blocking lists (EasyList and EasyPrivacy), and the program that converts them (SafariConverterLib), used by the license browser | When you open a license page in Brida, at most once every 24 hours |
| `api.github.com` | Discovering new engines and following Splash news | When you open the engines section or ask for a refresh. The result is kept for 24 hours; you can refresh it manually at most once an hour. Splash is checked once a day |
| `api.github.com`, `github.com` and their download servers | Looking for new versions of Brida and downloading them. Only the request is sent, without your data or credentials | If your copy comes from a release or you entered a repository in **Settings → Update Brida**: when Brida opens, once a day, when you click **Check now** and, with the app closed, every ten minutes while a version is half installed or every hour if something is holding it back. A copy you built yourself doesn’t check anything |
| The address of the package that release publishes | Downloading the package, its checksum and its signature | In the background when a new version comes out, except in Low Data Mode or on a Personal Hotspot. With **Update Brida automatically** turned off, only when you click **Prepare the new version**. Brida only follows `https` addresses, redirects included |
| `pypi.org`, `files.pythonhosted.org` | Checking versions and downloading packages | If the engine uses a PyPI package. The Apple silicon acceleration node also downloads two pinned wheels, checked with SHA-256, from `files.pythonhosted.org` |
| `argos-net.com`, `raw.githubusercontent.com`, `huggingface.co` | Downloading an Argos translation package, its pinned index and the Stanza segmentation resources it needs | Only when you install a package with the `modelos-control traduccion instalar` command, which is inside the app, and accept its license; after that, translation works offline |
| `ffmpeg.org`, `git-scm.com`, `www.python.org` | Reading the latest version of FFmpeg, Git and Python. Only the page request is sent, without your data | When checking Brida’s components |
| `ziglang.org` | Downloading the Zig compiler, with a pinned SHA-256 | Only when installing or updating nanoattention, which is built on your Mac |
| `api.osv.dev` | Checking whether a component has security advisories. Only its name and version are sent, without your data | When checking Brida’s components, and when installing or updating an engine |
| `ffmpeg.martin-riedl.de` | Downloading `ffmpeg`, with a pinned SHA-256 | When installing the base components, if your Mac doesn’t have it |
| `nodejs.org`, `github.com` | Checking and updating shared runtimes, such as Node or uv | When checking or updating runtimes, manually or with the periodic maintenance task |
| `api.github.com`, `github.com` and their download servers | Downloading Sculta, the program that puts together 3D objects from pieces. Only the request is sent, without your data | The first time you install it from the 3D Studio, and when checking for or installing a new version. It doesn’t use the Internet to put an object together |
| `registry.npmjs.org` | Checking the latest stable version of the Cua Driver, the program the Assistant uses to control other apps, in its npm channel. Only the version request is sent, without your data or credentials | Only when checking, installing or updating the Cua Driver, with the driver’s telemetry turned off |
| `api.github.com`, `github.com` and their download servers | Checking the latest version of Tern and OMP and downloading them. Only the request is sent, without your data or credentials | When installing them: after you confirm in **Getting started**, or with their button in **Apps** or **Settings → Terminal**. After that they update themselves, with their own connections. Brida leaves crash reporting off in the Tern it installs |
| `github.com` | Downloading the Cua Driver and its signature from its public release. Only the download request is sent, without your data or credentials | Only when checking, installing or updating the Cua Driver, with the driver’s telemetry turned off |
| `rekor.sigstore.dev` | Reading the transparency log entry that recorded the Cua Driver’s signature. Only the index lookup is sent, without your data or credentials | Only when checking, installing or updating the Cua Driver, with the driver’s telemetry turned off |
| `tuf-repo-cdn.sigstore.dev` | Downloading the Sigstore root of trust (TUF) to verify the Cua Driver’s signature. Only the metadata request is sent, without your data or credentials | Only when verifying the Cua Driver’s signature while installing or updating it |
| The registries used by `pnpm` (npm), Homebrew and `uv` (PyPI) | Installing an app | Only if you install it from **Apps** and confirm the message that says what will run |
| `formulae.brew.sh`, `ghcr.io` and the servers Homebrew downloads each app from | Checking which of the things you installed with Homebrew have a new version, how much it takes, and downloading it. The names of what is pending are sent, without your data and with Homebrew’s analytics turned off | Only if you turn on **Update Apps** in the menu bar, and only when you click **Check for updates**, when installing or when opening an installer |
| The Git remote of each installed ComfyUI node, on any host | Checking and updating the node | When checking or updating nodes |
| `html.duckduckgo.com`, `mcp.exa.ai`, `mcp.parallel.ai`, `es.wikipedia.org`, `en.wikipedia.org`, `zh.wikipedia.org`, `api.github.com`, `huggingface.co`, `hn.algolia.com`, `api.stackexchange.com` and `export.arxiv.org` | Searching the web from the chat. DuckDuckGo first: its results page is opened in a WebKit on your Mac, without cookies and without running its code. If it doesn’t answer, Exa, Parallel and Wikipedia in order, and one that failed recently goes last; of Wikipedia, only the one in your language. GitHub, Hugging Face, Hacker News, Stack Overflow and arXiv only get words from the question when it’s about what they cover. If the question has a link, that page is opened and no search engine is asked. It sends the text of your question. If it’s very short and the previous question also used web search, it sends that one too; never the files, the memory or the rest of the conversation. It goes without an account, without a key and without anything that says who is asking; each search engine asked sees your connection’s IP address. If you accepted web search when Exa was the only one, only Exa is used until you accept the new notice, which appears if Exa fails or when you turn it on again | Only if you turn on **Internet** in the chat box, which is off by default, once per message and again each time you regenerate the answer. If the conversation belongs to a project or has files, memory or a long text of yours, Brida shows you what it’s about to send and asks first. With Brida’s tools, the Assistant can also suggest a search of its own, and it always asks, with the exact text |
| The page the Assistant reads | Reading its text and links. Your Mac asks that site for it directly, with no go-between, no cookies and no account; the site, and any it redirects to, see your connection’s IP address. Only public addresses are opened. The text stays on your Mac so reading can go on without going out again: it’s good for 15 minutes, four pages at most are kept, and it’s deleted when you turn **Internet** off | Only with **Internet** on, and it asks every time with the exact address |
| The first pages found when searching the web, up to three | Reading their text when the search engine says little. Only the request for the page is sent, without cookies or anything that says who is asking; that site sees your connection’s IP address. Brida checks every redirect and rejects private, loopback and reserved addresses | When searching the web from the chat, if you’ve accepted the notice and don’t use a proxy |
| The domains you allow a **Work** task | Downloading what the task needs once you let it use the Internet. Brida doesn’t let it reach the local network or this Mac itself | Only if a task asks for the Internet and you answer **Allow for this task** or **Allow for the whole project**; if you don’t answer, it’s told no. What you allowed is remembered for that task or for the whole project |
| The provider of your Claude Code or Codex account | Handling the work you ask that program to do. Brida doesn’t sign in, doesn’t read or copy your credentials and doesn’t switch accounts | Only if you choose that program when creating a task or opening a program in Work. That work goes out to the Internet with your account and uses your plan |
| The `http` or `https` pages you add to a document collection | Downloading their text for the chat with documents | When creating or updating that collection. Brida validates each redirect and rejects private, loopback and reserved addresses |
| `x.com`, through `agent-reach` | Reading public posts about new models and engines while Brida is closed; when it’s open, it reads them with its own browser | Only if you already have `agent-reach` installed and set up, a separate program that reads X with its own session; Brida doesn’t install it or set it up. On request, at most once an hour. In the background, every 6 hours while Brida is idle |
| `x.com`, in the built-in browser | Loading the pages you open. With your session, and only to read: going through your bookmarks, opening a saved post to complete its text or thread, and searching X for what you ask. Nothing in your account changes. X may limit accounts that read automatically, so Brida goes slowly and makes at most 60 reads an hour, including those that complete what you saved and not counting the pass through your bookmarks | When you use the **X** section; when you ask the Assistant; once you have imported your bookmarks, every 6 hours to add new ones (turn it off in the section’s menu); and when reading X news |
| `api.github.com`, `huggingface.co`, `hn.algolia.com`, `export.arxiv.org` and `x.com` | Looking for news on the topics you follow, in **X → Discover**. Only the name of each topic is sent. Topics come from what you save and are worked out on your Mac | Off by default: it starts when you click **Look for news**. After that, at most every 12 hours while Brida is idle, or when you click **Look for news now**. Turn it off in **Change topics…** |
| `pbs.twimg.com` | Showing the image of the X posts you save. No cookies and no session | When viewing the post in **X → Saved**. It’s kept in the thumbnail cache and deleted when you remove the post |
| `huggingface.co`, `api.github.com`, `civitai.com` and `export.arxiv.org` | Checking that the model, program or paper linked in a saved post exists. Only its identifier is sent | Once when you save it. If they don’t respond, Brida tries again after ten minutes |
| Pages you open from Brida: release notes, model pages, licenses (except a model’s acceptance page, which opens inside Brida; see the license browser row) and links to support an author | Showing their content | Only when you click the link; your browser opens them. Brida limits which hosts those links can use. An app’s official guide is shown as text, for you to copy: Brida doesn’t open it |
| `127.0.0.1:1234`, or the port you use in LM Studio | Checking LM Studio’s local server | When checking the service or its list of models |
| `127.0.0.1:8737` | Optional local embeddings service used by the chat with documents, semantic search and similar images | When you use those features. If the service doesn’t respond, the feature isn’t available |
| `127.0.0.1:8829` | Optional local multimodal embeddings service, for the chat with documents | Only if you use that embeddings model and it’s running |
| `127.0.0.1:8792`, or the one OMP’s manager uses | Local comparison gateway: it lists the models it serves and handles the comparison chat | When you open the model comparison or send one |
| `127.0.0.1:8740` to `8759` | Local voice and image chat services. The service itself assigns the port, which comes in the address it returns | While that service is running. The real-time voice one uses a WebSocket on `127.0.0.1` |
| `127.0.0.1:8920`, or the first free port up to `8929` | Brida’s unified local API | Only if you turn it on in **Engines → Servers** |
| `127.0.0.1:8790`, or a free one from `8930` to `8949` if another program is using it | Local model server the unified API forwards requests to | While the unified API is on |
| Your local network, port `8929`, `8928` or `8927` | Receiving requests from other computers on your network to your models, with a key and unencrypted. Brida only answers incoming requests; it doesn’t make any of its own | Only if you open it in **Settings → Local network**, and until you close it |
| `127.0.0.1`, other ports | Servers Brida starts or checks: shared models from `8810`, image models from `8830`, a free port from `20000` to `60999` for ComfyUI and `10100` for Magnitude | While that server is running |
| MCP over `stdio` | Exchanging tools with a local app you set up | When that app starts the MCP server |
| Your data disk’s server, if it’s a network disk | Checking that it responds before touching it: a TCP connection to its file-sharing port | When using that disk. Only the destination you have mounted, with a short timeout |
| The servers of the network disks you chose | Checking that they respond and mounting them again with the password in your Keychain | Every 15 seconds while they are disconnected: a TCP connection with a 1-second timeout. They are only mounted on networks where you already connected them |

Connections to `127.0.0.1` don’t leave your Mac. The MCP server uses standard input and output and doesn’t open any port.
The direct chat with a model and real-time voice only use addresses on `127.0.0.1`. LM Studio’s official address is shown
as information, for you to copy; Brida doesn’t open that page.

Reading X with `agent-reach` uses the dedicated session you set up for that channel. Brida doesn’t read or store its
cookies. It only keeps public text, trimmed and cleaned up, together with the link. The built-in browser keeps its own X
session, separate from Safari and other browsers. Brida only checks whether the session cookie exists, to know whether you
need to sign in again.

The license browser keeps its own session and cookies in a web profile per provider, also separate from Safari and from
the X browser. If you click **Sign out and delete site data** on the license page, that provider’s cookies and web data are
deleted; the account linked to the downloader and its credentials don’t change.

What you save from X is read by whichever text model you have loaded, always on your Mac, to summarize it and note what it
mentions. Brida doesn’t load a model for that or visit X’s shortened links (`t.co`). Categories are worked out on your Mac, without a model. When you ask the Assistant from that section, the model you’re talking to receives the open post or the first ones in the list.

> [!NOTE]
> **Verified downloads.** Civitai requires a published SHA-256. Hugging Face pins each revision to a commit, and Brida
> compares the SHA-256 when the provider publishes it for an LFS file. Engines are verified by SHA-256 or by a pinned
> commit, depending on how they are published.

> [!WARNING]
> **Tokens.** Brida sends your Hugging Face and Civitai tokens only to their official hosts. It doesn’t send them to
> mirrors or redirect destinations, unless you expressly confirm a trusted mirror in **Downloads** (**Trust this mirror for
> the token**). With that option, the mirror receives your token.

The Hugging Face downloader has its telemetry turned off. Third-party engines and apps may have separate settings.

## External providers

Brida connects apps to local addresses. The app doesn’t send what you write to a remote inference provider on its own. If
you set up an external app with a remote provider, that app sends it the requests you choose, and that provider’s policy
applies. MCP cleanup protects the log data; it doesn’t change the messages an app sends.

## Controlling other apps

If you ask the Assistant to use another app, it reads the text and controls in that app’s window and passes them to the
model you’re talking to. It doesn’t take screenshots or read password fields. With a local model, none of that leaves the
Mac. The session is limited to the app you approve, lasts an hour at most, ends if you quit Brida, and you can stop it from
the notice shown while it’s acting. The audit log records which operation was requested, without its text.

## Talking to the Assistant

The microphone only opens when you click **Talk**. It closes when you finish, when you close, minimize or hide the
window, when the screen locks or turns off, when the screen saver starts, when the Mac goes to sleep, when another
person takes over and after five minutes without anyone speaking or anything in progress. If another app covers Brida it
stays open, and while it does the menu bar says so: one click there closes it. What you say is transcribed and answered on your Mac, and the audio isn’t saved to disk. The
conversation stays in your history as text, just as if you had typed it.

The first time you talk, Brida downloads the voice and dictation models from Hugging Face, once; after that it works
offline. If you already have SherryOmni’s Qwen4 and your Mac has memory for her, it’s used and her ear is downloaded too;
clicking **Talk** doesn’t download Qwen4. Those downloads follow the `huggingface.co` row in the table above.

## Tasks and copies

Each **Work** task works in a separate copy inside the service state (`agentes/proyectos/`), not in your folder.
While the task is running, Brida keeps it locked inside that copy and doesn’t let it reach the Internet or other ports
on the Mac; if it asks for the Internet, Brida asks you per domain and remembers the answer for that task or for the
whole project. Changes reach your folder only when you click **Bring to my folder**; **Discard** deletes them.
Discarded copies are removed after 30 days; for those already brought in, after 30 days their files are removed —if
there are no unsaved changes and they aren’t in use— and the saves are removed 30 days later. **Activity** records
each task’s title and what was allowed, what was brought in and what was discarded, not the conversation.

If you choose Claude Code or Codex for a task, the program runs in its own sandbox with your account and its provider
handles it. Brida doesn’t read or copy your credentials, doesn’t sign in for you and doesn’t keep your conversation: only the
request, and the summary and questions the program sends to Brida.

Tasks in the same folder can send each other messages. Brida keeps them on your Mac; if Claude Code or Codex does one of
the tasks, what it receives goes out with your account.

## Stored data

Everything is stored on your Mac, or on the disk you choose in **Settings → Storage**. Brida uses these places:

- **App data:** `~/Library/Application Support/Brida`. If you choose another disk, the `Brida/Datos` folder on that disk.
- **Working library:** models and generations, in the path you set in **Settings → Storage**. The engines Brida installs
  live in `~/AI/runtimes` by default.
- **Service state:** the `estado` folder you declare in `~/.config/brida/raices.json`, if you declare one. If not, Brida
  decides in this order:
  1. If the log `~/.local/state/brida-migracion.json` says the migration to the disk finished, it uses
     `estado/modelos-motores` inside the `AI` folder of your working library.
  2. If `~/.local/state/modelos-motores` has public state at its root, it uses that.
  3. Otherwise, it uses the folder in point 1.

  If the migration isn’t recorded as finished, both your home folder and the disk have content and neither is declared,
  Brida doesn’t choose: it shows an alert with the steps to declare `estado` or merge them. Once the migration is finished,
  point 1 applies and the disk is used even if old state remains in your home folder.

  After a finished migration, the public state stays on the disk. Your home folder keeps the local secrets, the
  compatibility links, a copy of the previous public state (`~/.local/state/modelos-motores.heredado`) and the migration
  log (`~/.local/state/brida-migracion.json`).

| What is stored | Where | How to delete it |
| --- | --- | --- |
| Favorites | `favoritos.json` in the app data | Quit Brida and delete that file |
| Chats, projects, saved X posts and the Studio’s generation queue | App data | Quit Brida and delete the folder |
| Copies of **Work** tasks, with their saves, and `tareas.json` | `agentes/` inside the service state | **Settings → Storage → Task copies**: **Delete now** on a copy that’s no longer in use, or delete that folder with Brida closed |
| Backups you export or schedule | The folder you choose. They carry your whole conversations, with the text of the documents, and the Assistant’s memory; they aren’t encrypted. They never carry credentials or the paths of your images, and access keys Brida recognizes in text are masked | Delete those files |
| Automatic copy made before a restore | `respaldos-previos/` in the app data. It doesn’t leave this Mac, so it carries the text as is | Delete that folder |
| The Assistant’s memory and personas | `asistente/` inside the service state | Delete that folder |
| Audit log of the MCP server, with its arguments redacted, and the confirmations waiting for an answer | Always in `~/.local/state/modelos-motores`, even if the service state is elsewhere: `asistente-auditoria.jsonl` and `asistente/confirmaciones/`. The log rotates at 5 MB and keeps 5 copies (`.1` to `.5`) | Delete those files and that folder |
| Keys of the running engines, one per launch | `claves-motor/` inside the service state | They are replaced at each launch. Delete that folder with Brida closed |
| Networks on which your network disks were connected, as hashes | `~/.local/state/brida-red/estado.json` | Delete that file |
| Engine logs | `~/.config/modelos-locales/`. The manager that hands out the models keeps its own in the folder of each app it serves: `~/.minimax/mcode-*.log`, `~/.omp/modelos-servidor*.log` and `~/.gentle-shell/modelos-servidor*.log`. Brida masks or turns off the text of prompts and responses in engines that would otherwise log it | Delete the `.log` files in those folders |
| Thumbnails and local data copy | `cache/brida-miniaturas` in the working library, and the data snapshot inside the configured storage | Privacy center (**Settings → Privacy**): **Clear thumbnail cache** and **Delete local data copy** |
| Privacy center network log | In memory only: up to 100 entries with the host, bytes and date of the images the app loads, without URLs or credentials | It’s emptied when you quit Brida |
| Hugging Face and Civitai keys, and the proxy credential | macOS Keychain | **Accounts** → More → Unlink. Proxy: **Downloads** → Download settings → Remove |
| Hugging Face and Civitai keys you keep in `~/.config/brida/claves.env`, or in the file you declare | That file, which Brida only reads | Remove them from that file with your editor. Unlinking doesn’t touch them |
| Local signing keys, if any: one signs action confirmations (P-256, with its reference in the Secure Enclave) and the other signs the Assistant’s decisions accepted by the MCP server (Ed25519) | macOS Keychain if Brida carries an Apple certificate; otherwise, private files in your account | The app rotates the confirmation key but doesn’t remove either, and **Reset Brida** doesn’t touch them. Follow [Uninstalling completely](INSTALL.md#uninstalling-completely) |
| What you copy, if you turn on **Clipboard** in the menu bar. Nothing marked as secret, copied in the most common password apps, or coming from your iPhone or another Mac is kept. **A password copied in the browser**, from a web page or from your manager’s extension, **may not carry that mark, and then it is kept**: pause the history or exclude the browser | `~/.config/brida/utilidades/portapapeles/`, encrypted with AES-GCM. The key comes from your Mac’s Secure Enclave: those files can’t be opened on another computer. The folder is left out of Time Machine, so that what you delete doesn’t stay in the backup; a local macOS snapshot can keep it until it expires, and other backup programs may ignore the exclusion. It doesn’t protect against a program that runs under your account and is made to use the key. By default, 200 copies and 30 days. Only its settings are left unencrypted, with the apps you exclude | **Utilities → Clipboard**: delete one, **Clear** in its settings, or **Turn Off**, which also deletes the key. Removing Brida doesn’t delete it by itself: when uninstalling, turn on **Settings → Background tasks → Also delete the clipboard history** |
| Which menu bar utilities you have on, their order and their shortcuts, until when you keep the Mac awake, which apps quit with their last window, the volume of each app and the last 12 colors in the Color Picker | `~/.config/brida/utilidades/` | Turn off the utility, or delete that folder |
| X session of the built-in browser | Brida’s own WebKit store | **X** → Sign out of X |
| Session and cookies of the license browser | Brida’s own WebKit store, one per provider | On the license page, **Sign out and delete site data** |
| Metadata of models, LoRAs, generations and conversations | macOS Spotlight index | Conversations: **Settings → Spotlight**. The other entries leave the index when the model, LoRA or generation is no longer in Brida |
| Preferences | `~/Library/Preferences/<Brida-identifier>.plist` | **Settings → Reset Brida**, or delete the file |

Some menu bar utilities use macOS permissions, and only if you turn them on. **Windows** and **Quit with Last Window** use the permission to control other apps to read a window’s position, move it and know whether it has closed; they don’t read its content or its title. **Brightness** uses it only to press the macOS brightness keys; dimming doesn’t need it. **Sound** uses system audio: the sound of the apps whose volume you change passes through Brida to the output, in memory, and is not recorded, stored or sent off the Mac.

**Cleanup**, **Uninstall Apps** and **Disks** read file names, dates and sizes to tell you what takes up space, and which files your programs have open so as not to touch them. They don’t read the content of your documents; of the `.zip` files in Downloads, only the list of what they contain. **Full Disk Access** is optional. What you choose goes to the Trash. Only the project folders you add, what you don’t want offered again, and when and how much you last cleaned are stored, until you turn the utility off.

**Text from Screen** uses screen recording only for the area you mark: the image is read in memory, on this Mac, and is not saved. What it reads goes to the clipboard. **Color Picker** needs no permissions and keeps the last 12 colors in `~/.config/brida/utilidades/cuentagotas/` until you turn it off. **Brightness** stores nothing.

**Screen Recording** only receives the screen, window or app you choose in the macOS picker. The microphone is off until you turn it on. The video stays in the folder you choose, unencrypted, and turning off the utility doesn’t delete it.

**Ports** reads which programs of your account listen on a port, without connecting to them. **Mac Alerts** reads free space, memory pressure, thermal state and the battery. Neither of them stores anything or uses the network.

Spotlight indexes four categories, and only metadata. Each entry carries a title, a short description, a Brida identifier
(`brida://…`) and keywords:

- **Models:** titled with the name; described with status, engine and speed; keywords with the name, identifier, engine and
  modalities. No date.
- **LoRAs:** titled with the name; described with family, base and size; keywords with the name, identifier, family, base,
  engine and the words the LoRA itself declares. No date.
- **Generations:** titled with the model’s name, or “Generation without model”; described with type, date and engine;
  keywords with the job, model and engine identifiers.
- **Assistant conversations:** a neutral title (“Assistant conversation”) or the one you type; described with model and
  date; keywords with the model and, if you renamed it, your title. The first message and the content are never published.

Brida doesn’t index prompts, messages or file paths. Conversations are indexed by default; **Settings → Spotlight** removes
them from the index. That switch only affects conversations: models, LoRAs and generations are removed when they disappear
from Brida.

Deleting Brida doesn’t delete the working library. To remove everything above, follow
[Uninstalling completely](INSTALL.md#uninstalling-completely). For the security scope, see [Security](../SECURITY.md).

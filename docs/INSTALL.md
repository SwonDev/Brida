# Installing Brida

**English** · [Español](INSTALL.es.md) · [简体中文](INSTALL.zh-Hans.md)

## Requirements

| Requirement | Details |
| --- | --- |
| System | macOS 27.0 or later: the only one it’s built and tested on |
| Mac | Apple silicon. Intel Macs are not supported |
| Memory | 16 GB or more: chat, understanding and creating images, voice and transcription. 24 GB adds 3D from an image; 32 GB, music; 48 GB, video |

The 16 GB and 32 GB configurations have only been tested in simulation, not on real machines.

You don’t need Python or git: Brida ships its own or downloads and verifies them.
Homebrew is only needed to install, from **Apps**, the ones distributed through it,
such as Claude Code. On first launch, **Getting started** walks you through three steps: uses,
download and permissions. In the download step you choose where to keep models with
**Change folder…**.

- **FFmpeg and Bun.** If they are missing, **Engines** offers a button to install them.
- **Apple’s developer tools.** Only the engines that are built on your Mac ask for
  them. Brida opens the macOS installer and you accept its license.

## Download

1. Download `Brida-<version>.dmg` from [Brida releases](https://github.com/SwonDev/Brida/releases), the only place where it’s published.
2. Open it and drag **Brida** to **Applications** (`/Applications/`, or `~/Applications/` in your home folder). Don’t use it
   from the dmg or from Downloads: macOS would open it from a temporary path.

## First launch

The first time, macOS doesn’t open it and shows an alert. That’s because Apple hasn’t checked this version, not because it found anything
wrong with it: that check, notarization, requires a paid developer account the project doesn’t have. You open it like this, only once:

1. Open **Brida** from **Applications**. The alert says “Brida” Not Opened, and “Apple could not verify ‘Brida’ is free of malware that
   may harm your Mac or compromise your privacy.” Click **Done**, not **Move to Trash**.
2. Open **System Settings → Privacy & Security** and scroll down to **Security**.
3. Next to “Brida” was blocked to protect your Mac, click **Open Anyway**. Enter your password or use Touch ID
   if asked.
4. One last alert appears: Open “Brida”? Confirm with **Open** or **Open Anyway**. Brida opens and macOS remembers it.

> [!NOTE]
> **Open Anyway** appears only after the first attempt and is available for about an hour. If you don’t see it,
> open Brida again. These are Apple’s steps:
> [Open a Mac app from an unknown developer](https://support.apple.com/guide/mac-help/mh40616/mac)
> and [Open apps safely on your Mac](https://support.apple.com/102445).

In **Permissions**, the last step of **Getting started**, you can let the Assistant control other apps. macOS calls it
“Device Control and Data Access” and, since macOS 27.3, “System & App Protection Override”. In that version Brida doesn’t
show up in the list by itself: click **+**, choose it and decide whether it can control only some apps or all of them.
It’s optional, and everything else works without it.

## Verifying the download

You don’t need this to use Brida. It tells you whether what you downloaded is what was published. Both checks use **Terminal**.

**The dmg’s checksum.** Download `SHA256SUMS` too, keep it in the same folder as the dmg, go to that folder and run:

```sh
shasum -a 256 -c SHA256SUMS --ignore-missing
```

It must say `OK` next to the dmg. If it doesn’t, delete it and download it again.

**The app’s signature.** With Brida already in **Applications**, the first command checks that nobody has changed it since it was signed, and
the second one shows which certificate signed it:

```sh
codesign --verify --deep --strict --verbose=2 /Applications/Brida.app
codesign --display --requirements - /Applications/Brida.app
```

The first one ends with `satisfies its Designated Requirement`. In the second, what follows `certificate leaf` is the fingerprint of the
project’s certificate. It’s the same in every version, and each version’s notes include it.

> [!WARNING]
> `SHA256SUMS` and the notes are published in the same place as the app. They detect a download that was damaged or changed on the way, but
> prove nothing if someone takes over the repository. Later updates are signed with a key
> your copy already carries: [Signed updater](../SECURITY.md#signed-updater).

## Building your own Brida

`App/empaquetar.sh` signs with the identity you choose and records it inside the
app. Brida checks its confirmations with that identity, whichever it is:

| `FIRMA` | Identity | Where it keeps its keys |
| --- | --- | --- |
| `equipo` | Your Apple Development certificate. If you belong to several developer teams, choose one with `BRIDA_EQUIPO` | Keychain and Secure Enclave |
| `estable` | A local code-signing certificate | Keychain and Secure Enclave |
| `proyecto` | The project’s own certificate, used to publish Brida without an Apple account ([Publishing a version](PUBLICAR.md), in Spanish) | Private files in your home folder |
| `adhoc` | None; no Apple account is needed | Private files in your home folder |

Confirmations work the same in all cases. With `proyecto` and `adhoc` the guarantee is weaker:
a program running as your user can read those keys. **Settings → Privacy** says so. An app without an Apple certificate is never treated as one that has it: they keep their keys separately.

A copy signed with a certificate only confirms actions when it runs from **Applications**.

### What changes without an Apple certificate

A copy without one has all the same features. macOS recognizes the published one (`FIRMA=proyecto`) by the
project’s certificate, which is the same in every version. It identifies a `FIRMA=adhoc` one by the
fingerprint of its executable (`cdhash`), which changes with every build. Therefore:

- **Confirmations and Assistant.** Keys are kept in private files in your account
  (`~/Library/Application Support/Brida/seguridad/claves-locales` and
  `~/.local/state/modelos-motores/firma-local`), not in the Keychain or the Secure Enclave.
  Confirmations work the same, but another program running as your user could read them.
  **Settings → Privacy** explains it inside the app.
- **macOS permissions.** Microphone, screen recording and control of other apps are tied to that identity.
  The published one keeps them when it updates. With `adhoc`, macOS withdraws them in every version:
  Brida tells you beforehand which ones and then renews them with **Renew permissions**. Neither
  enables hardened runtime, because without a Team ID it would reject the bundled frameworks.
- **“Acceso almacenamiento”.** Brida doesn’t use the team-signed helper: it creates its own
  in `~/Applications/Acceso almacenamiento.app` and signs it ad hoc on your Mac. If you
  delete or replace it, you have to grant the volumes permission again. That helper trusts
  the app’s folder and doesn’t check its signature, so the watchdog doesn’t warn if
  Brida’s files are changed.
- **Share, widget and menu bar.** They ship inside the app; the extension uses the App
  Group `group.<identifier>` (without a team prefix) and the widget keeps its snapshot in
  its container. Without a Team ID, App Intents metadata is not embedded: the Shortcuts
  actions are unavailable and Spotlight may miss some results. The menu bar helper opens when Brida starts.
  To open it at login too, Brida asks macOS to register it and, if macOS rejects its signature,
  leaves its own agent in `~/Library/LaunchAgents/`. **Settings → Background tasks** says whether it’s set up and lets you
  turn it off. It hasn’t been checked on a clean Mac which of the two is used, or whether macOS registers the extension and the widget.
- **Updates.** The project’s Ed25519 signature is always required. With it, an ad hoc copy accepts the
  next one, with or without a certificate, and the one published with the project’s certificate accepts another
  with the same one or with an Apple Developer ID. A copy with a certificate never accepts one without.

## Updating

A copy of Brida downloaded from Releases updates itself: it downloads the new version in the background, checks that
the project signed it and installs it when you’re not using it. If it doesn’t open, it rolls back to the previous one. To
decide each time yourself, turn off **Update Brida automatically** in **Settings → Update Brida**.

Brida has to be in `/Applications/` or `~/Applications/`, and your account needs write permission for it. If your account isn’t an administrator, use the one in your home folder: from `/Applications/` it works, but it can’t update, and the panel tells you so.

If the panel says **Built on this Mac**, your copy doesn’t come from a release: build
it again, or install the one from Releases.

## Uninstalling completely

### Before deleting the app

1. In **Engines → Servers**, stop each server you started. On each one’s page, under
   **Turn on by itself**, turn off **Turn on at login and if it closes** and confirm
   the alert. Also stop the unified local API and confirm removing its LaunchAgent.
2. In **Apps**, click **Disconnect** on each app that has the button. It takes what Brida
   added out of the app’s configuration. In Codex, Claude Code, Hermes Agent and OpenClaw
   it deletes the separate folder Brida opened them with, **including the conversations
   you had there**; your usual app doesn’t change. Apps without that button, such as OMP,
   MiniMax Code or Gentle Shell, keep Brida’s models in their list; you can remove them
   from each app.
3. In **X**, click **Sign out of X**. It deletes the session, the cookies and the cache
   of the built-in browser.
4. In **Accounts** (sidebar, **Account** group), open **More** for Hugging Face and for
   Civitai and choose **Unlink**. That removes their keys from the Keychain. If you
   also keep a key in `~/.config/brida/claves.env`, remove it from that file with your
   editor: Brida reads it if it doesn’t find the Keychain one and never modifies it.
5. In **Downloads**, open **Download settings** and click **Remove** on the proxy
   credential, if you saved it.
6. In **Settings → Spotlight**, turn off **Include Assistant conversations**. The ones
   already indexed are removed.
7. In **Settings → Background tasks**, click **Prepare to uninstall**. It removes from
   macOS every task Brida registered: the engine manager, the watchdog, the update
   check, the local API and the servers that start automatically. It also unregisters its
   login item and closes the menu bar helper. Models and data are not touched. If the
   menu bar’s clipboard has anything stored, you can turn on **Also delete the clipboard
   history**: it’s deleted for good, along with its key. If a model is responding, Brida tells you and asks for confirmation.
8. Read the app identifier, which you will use later:

   ```sh
   defaults read /Applications/Brida.app/Contents/Info CFBundleIdentifier
   ```

   If Brida is in the Applications folder inside your home folder, type `~/Applications/`
   instead of `/Applications/`.

9. Quit Brida and move `Brida.app` to the Trash.

### After deleting the app

Check and delete only what you are willing to lose.

Some names don’t say “Brida”: `gestor-modelos-app` is what the project was called at first,
and `modelos-locales` and `modelos-motores` are its local service. They are kept so that
updating doesn’t lose settings or permissions.

| Location | Contents |
| --- | --- |
| `~/Library/LaunchAgents/dev.brida.unificada.plist` | Startup of the local API on `127.0.0.1:8920` (or the first free port up to `8929`). Remove it if it is still there |
| `~/Library/LaunchAgents/<Brida-identifier>.abrir-barra.plist` | Opens the menu bar helper at login, if macOS didn’t register its login item. Remove it if it’s still there |
| Other `.plist` files in `~/Library/LaunchAgents/` | Only if you skipped step 7. Brida’s start with `ai.gestor-modelos-app.`; an old installation may have used another prefix. Open each one and check that it points to a Brida path before removing it |
| `~/Applications/Acceso almacenamiento.app` | Helper that gives Brida’s background tasks access to the disks you authorized. It doesn’t open any other program |
| `~/.config/modelos-locales/servicios` | Logs and definitions of those servers |
| `~/.config/modelos-locales/agentes-retirados.json`, `agentes-por-reponer.json`, `agentes-pendientes.json`, `agentes-almacen.json` and `paradas-deliberadas.json` | Which background tasks you removed or stopped, how they were set up so they can be put back, which are pending an update and which folders they started with. If you install Brida again after step 7, it registers its tasks even if these files are still there and puts back the services you had; if you don’t want them, delete `agentes-por-reponer.json` first |
| `~/.gestor-modelos-app` and `~/.minimax/modelos-locales*.json` | Settings for each model and the model and image catalog. `~/.minimax` is also MiniMax Code’s folder: don’t delete all of it if you use it |
| `~/.minimax/mcode-*`, `~/.omp/modelos-servidor*` and `~/.gentle-shell/modelos-servidor*` | Logs and working files of the manager that hands out the models. Everything else in those folders belongs to each app |
| `~/Library/Logs/Brida/` | Log of the local API |
| `~/Library/Application Support/Brida` | App data. If you chose another disk, the `Brida/Datos` folder on that disk |
| `~/.local/state/modelos-motores` | Always: the audit log and confirmations of the MCP server (`asistente-auditoria.jsonl` with its `.1` to `.5` copies, and `asistente/confirmaciones/`), local secrets and compatibility links. If the service state lives here, also its jobs, logs and the Assistant’s memory |
| `~/.local/state/modelos-motores.heredado` | Copy of the public state that was in your home folder before migrating to the disk. It is a backup: if you remove it, you lose that backup, not the active state |
| The `estado` folder you declared in `raices.json`, or `estado/modelos-motores` inside the `AI` folder of your library | Public service state: jobs, logs and the Assistant’s memory. Brida uses it if you declared it, if the migration to the disk has finished or if your home folder has no public state in `~/.local/state/modelos-motores` |
| `~/.local/state/brida-migracion.json` | State migration log |
| `~/.config/brida/claves.env` | Only exists if you created it to give Brida your Hugging Face or Civitai keys. Brida never writes to it; delete it if you no longer use it |
| `~/.config/brida/` | Roots (`raices.json`), disk choice, app profiles and the menu bar utilities, including what the clipboard keeps. Also `claves-respaldo.json` and `apps-que-liberan.json`, if you wrote them |
| `~/Library/Preferences/<Brida-identifier>.plist` | Preferences. The identifier is the one you read in step 8 |
| `~/Library/Containers/<Brida-identifier>.BridaWidget/` | Snapshot shown by the widget |
| `Tern.app`, in Applications, and `~/Library/Application Support/Tern` | The Tern terminal, with its settings and the OMP it maintains. Removing Brida doesn’t delete it: it’s a separate app you can keep using |
| `~/.local/bin/omp` and `~/.omp` | OMP, if Tern doesn’t maintain it, and its settings with your conversations. Removing Brida doesn’t delete it either |
| `~/AI/runtimes/` | Engines, their Python, FFmpeg and Bun that Brida installed, by default |

### Signing keys in the Keychain

If you used a copy of Brida signed with an Apple certificate, the macOS Keychain may keep up to three items. They are
local keys that sign action confirmations and the Assistant’s decisions. The app lets
you rotate the confirmation key but not remove it from the Keychain, and **Reset Brida**
doesn’t touch them either. They are not the updater’s public key.

| Service | Account |
| --- | --- |
| `ai.gestor-modelos-app.brida.confirmacion-firmada.v1` | `activa` and `pendiente` |
| `ai.gestor-modelos-app.brida.decision-ed25519.v1` | `decision-ed25519-v1` |

Delete the ones that exist, with **Keychain Access** (search for `brida`) or with one
command per item:

```sh
security delete-generic-password -s ai.gestor-modelos-app.brida.confirmacion-firmada.v1 -a activa
security delete-generic-password -s ai.gestor-modelos-app.brida.confirmacion-firmada.v1 -a pendiente
security delete-generic-password -s ai.gestor-modelos-app.brida.decision-ed25519.v1 -a decision-ed25519-v1
```

A copy without one doesn’t use the Keychain. Its keys are in
`~/Library/Application Support/Brida/seguridad/claves-locales` and its log in
`~/.local/state/modelos-motores/firma-local`. Delete both folders.

“The specified item could not be found in the keychain” means that item didn’t exist. macOS may ask for your password: each
item only trusts Brida’s executable.

### Working library

The working library (models, generations and caches) is kept separately and is not deleted
with the app. Check its path in **Settings → Storage** before deleting it.

Don’t delete all of `~/.config/modelos-locales/` without checking it first. Brida writes
`rutas.env` there when it changes disks and other tools may use it. Only the
`servicios` subfolder belongs to Brida.

What you installed from **Apps** is managed by `pnpm`, Homebrew or `uv`. Remove it
with the tool that installed it.

To find out what Brida keeps, see [Privacy](PRIVACY.md). For signature checks, see
[Security](../SECURITY.md).

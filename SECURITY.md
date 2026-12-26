# Security

**English** · [Español](SECURITY.es.md) · [简体中文](SECURITY.zh-Hans.md)

Brida supports the latest published version. Earlier ones don’t receive fixes.

| Version | Supported |
| --- | --- |
| Latest published | Yes |
| Earlier ones | No |

## Reporting a vulnerability

Use [GitHub Private Vulnerability Reporting](https://github.com/SwonDev/Brida/security/advisories/new). Don’t open a public
issue or publish technical details or credentials.

If the form doesn’t appear, don’t publish the details. Try again later.

In the private report, include:

- the versions of Brida and macOS;
- the affected component: app, local API, MCP server or updater;
- the minimum steps to reproduce the problem;
- its impact and a temporary mitigation, if there is one.

You can write in English, Spanish or Chinese.

> [!WARNING]
> If a credential was exposed, revoke it right away. In the report, give the file and line. Don’t paste the credential in
> the report or in the code.

## Response times

| Milestone | Time |
| --- | --- |
| Acknowledgment | Up to 7 days |
| Assessment and fix plan | Up to 30 days from the acknowledgment |
| Public disclosure | Coordinated, after the fix is published |

## Scope

| Included | Outside Brida’s scope |
| --- | --- |
| The macOS app and its local service | Third-party engines and servers |
| Local servers on `127.0.0.1`: manager, unified API and bridges; and the local network gate, if you open it | Connected apps and external providers |
| The MCP server over `stdio` | Hugging Face or Civitai models and services |
| Downloading and installing updates | Issues that belong to those projects |

## What Brida protects on your Mac

| From what | How |
| --- | --- |
| A web page that tries to use your models | The manager, the unified API and the bridges only serve programs on this Mac. They check the request’s target host, its origin and its format |
| A request that tries to load another model or read a file | Only the fields and API routes on an allowlist reach the engine. Images and sounds travel inside the request, never as a path or an address |
| A model that brings its own code | Its usual engine doesn’t open it, and Brida says why. If it can run isolated, its details offer **Run**, with your permission for that code |
| A 3D object written by a model | Sculta puts it together in a sandbox: no network, no launching other programs, and no reading or writing outside the job’s folder. It’s stopped if it takes more than 60 seconds or goes over 6 GB |
| A program that tries to use Brida’s disk permission | “Acceso almacenamiento”, the helper that gives access to your disks, only launches the background tasks of the copy of Brida that installed it |
| A program that tries to write in Brida’s terminal | Only the copy of Brida that created a session, recognized by its code signature, can open and control it, and sessions live in a folder only your account can use. What runs in them doesn’t use the permissions macOS has given Brida |
| Someone else’s network | Network disks only mount automatically on networks where you already connected them |
| Other computers on your network | They can’t reach your models: everything listens on this Mac only. If you want them to, **Settings → Local network** opens a separate gate that always asks for a key, new each time you open it, and only serves private network addresses. It’s closed by default, closes with one click, and every change is recorded in the history |
| Someone else’s text with hidden instructions | Once the Assistant has read a page, a model’s description, a file or anything else you didn’t write, it asks for permission before each change in that conversation |
| A task that tries to touch your folder or reach the Internet | It works in a separate, sandboxed copy: it can’t reach your folder, the local network or this Mac itself. If it asks for the Internet, Brida asks you per domain and whatever isn’t allowed is cut off. Changes reach your folder only with **Bring to my folder**, and what was allowed or brought in is recorded in **Activity** |
| Another program on your Mac that tries to speak for a task | The door each task uses to reach Brida, its model and the Internet asks for a key that only its program receives, new each time it opens. Without it, or with another task’s key, nothing is answered: the task isn’t marked as finished, asks nothing and the domains you allowed it can’t be used. The key doesn’t show up in the list of open programs, in **Activity** or in Brida’s logs |
| Someone else’s text giving orders to a task | What comes from the repository, from another task or from a review is someone else’s text: it doesn’t grant permissions, doesn’t change states and doesn’t bring anything into your folder. Only you do that |
| A build of llama.blood that brings something else | It’s built on your Mac, in a separate folder and without a network: Blood’s chain is downloaded over HTTPS with its pinned checksum, and its dependencies are fetched inside the sandbox, the build doesn’t go out, the chain is deleted when it finishes, and only the program and its licenses remain |
| A program that tries to use your Claude Code or Codex credentials | Brida launches the official program unchanged: it doesn’t sign in, doesn’t read or copy your credentials, doesn’t switch accounts and doesn’t sit in the middle. The commands it runs go in that program’s own sandbox |
| An action you didn’t ask for | Anything with an effect carries a confirmation signed with Brida’s key |

### What it doesn’t protect

- **Another program in your own account.** It can use the models just like you. If it can also write to Brida’s
  configuration or engines, it can change what Brida runs. Each engine’s key prevents it from connecting directly, but that key is in a file in your account.
  The same goes for a task’s key: something that already runs code as you and looks for it can read it from the task’s program.
- **Another account on this same Mac.** While Brida is running, programs in that account can use the models through the manager or the
  local API, which don’t ask for a key inside the Mac. They can also see which model is answering, interrupt a response,
  unload a model from memory and use an audio file from your generations folder as a reference voice if they know its
  path.
- **What is sent over your network with the gate open.** It uses plain HTTP, without encryption: anyone who can listen on that network
  can read the questions, the answers and the key itself. Only open it on a network you trust, never on a public one. There’s a single key
  for all devices: whoever has it can use your models, and to take it away from one you have to close the gate and give the new key to the rest.
- **Engines that answer without a key:** uzu, Ollama, Magnitude, ACE Music and the semantic search model, which
  don’t support one or don’t ask for it, and stable-diffusion.cpp, which is left open for your programs to use. While they
  are running, any program on this Mac can use them, including one from another account. They reject web pages, with two
  exceptions. uzu doesn’t check the host name in the request, so a malicious web page could reach it (DNS rebinding). And
  Magnitude’s internal server handles whatever a web page sends it. The page can’t read the response, but it could still make the engine run.
- **megakernel’s key, from other accounts on this Mac.** That engine only accepts it as a command-line argument, which any account can read.
- **An older version of “Acceso almacenamiento”** launches any program. It isn’t replaced automatically, because macOS
  would withdraw the permission you gave it. **Alerts** tells you and renews it with **Fix** whenever you want; macOS will
  ask you for the permission once more.
- **A copy of Brida you build without a team signature.** The helper identifies it by its folder, not by its code signature.
  The terminal can’t tell it apart either: another program in your account can write in its sessions or open one.
- **A copy of Brida signed with the project’s certificate, without an Apple account.** macOS lets another program in your
  account put code into it, and from inside it passes for Brida, in the terminal too.
- **A malicious program in your own account, against the terminal.** Checking the signature keeps just any program from
  writing in a session, but it isn’t a barrier against something that already runs code as you: it can change what OMP or
  your shell read when they start, and get to the same place.
  macOS says which program last used a connection, not who wrote each message. That’s why Brida, when it starts, drops the
  connections to a service left open by whatever launched it, and a session only opens on the orders of whoever launched its
  helper.
- **What a program in the terminal does.** It has your account’s permissions and the ones macOS asks you to give it, under the
  name `brida-terminal-sesion`. What you allow applies to everything you open in that terminal afterwards.
- **macOS’s sandbox isn’t a virtual machine.** A program in it can read the environment variables of the other open
  programs, and a server it opens on all addresses can be reached from your home network. An allowed domain can be used
  to take code out. And the copy’s protection ends when you click **Bring to my folder**: from then on the code runs with
  your permissions.
- **Tasks with Claude Code or Codex.** They go out to the Internet with your account and use your plan. Their sandbox
  is their own, not Brida’s, because macOS doesn’t allow one inside another: it confines the commands they run, but not
  the program itself or the add-ons you’ve given it. What they read, keep and send is decided by that program and its
  provider.
- **llama.blood is experimental.** It’s built from source on your Mac, with the chain pinned by checksum
  and deleted when it finishes, but it has no server and only opens Llama 3.2 1B and 3B; Brida tells you when a new
  version works with your models.

If the problem is in an external component, tell its maintainer too. Describe only how it affects Brida and don’t attach
private data.

## Signed updater

A copy of Brida downloaded from a release carries the repository it comes from and the project’s public key. It checks that
repository when it opens and once a day, downloads the new version and installs it on its own when it’s not in use. With
**Update Brida automatically** turned off, in **Settings → Update Brida**, it tells you and waits for you to confirm. The
checks are the same in both cases.

| What it checks before installing | If it fails |
| --- | --- |
| The package’s SHA-256 | It isn’t installed |
| An Ed25519 signature of that checksum, in a `.sig` file next to the package, made with the key your copy already carries | It isn’t installed |
| That the package contains a newer Brida, signed by the same source as the installed one | It isn’t installed |

The key doesn’t travel with the version it has to verify: someone who controlled the repository couldn’t slip in a package
of their own. Whatever fails a check is deleted.

The same source means the same certificate. There are two exceptions, and in both cases the Ed25519 signature still verifies the update: a copy without a certificate, which has none to compare, and the move from the project’s own certificate to an Apple
Developer ID. A copy with a certificate never accepts one without.

The two versions swap places in a single file system operation, so there is no moment without Brida. The previous one is
kept whole until the new one has been open for a minute and a half or you close it yourself; if it crashes before that or
never opens, Brida rolls back to the previous one and doesn’t try that version again. Until then, the previous version’s executable does the monitoring, not the new one’s.

You can point Brida to another repository from the same panel, such as a mirror. The key doesn’t change: a published copy only
installs versions signed by the project, wherever they come from. If you built it yourself, Brida trusts the repository and
the key you enter; if you don’t enter one, it only checks the SHA-256. **Use the original repository** restores the default one and its key.

A copy you build yourself doesn’t know where its versions are published and doesn’t check anything until you tell it.

## Third-party components

Engines are maintained by other projects. When it installs one, Brida checks its bundled versions against OSV. An update
that adds advisories isn’t installed. In a new installation, the advisories are shown in its details. These remain today,
with no fixed version that the engine supports:

| Engine | Advisories | What Brida uses from it |
| --- | --- | --- |
| ACE-Step | gradio, starlette, transformers, pillow, orjson, setuptools and torch, pinned by the project itself | It generates music from text. Brida doesn’t open its gradio interface or pass it images |
| Rapid-MLX | transformers and pypdf | The transformers advisory is about its server, which isn’t used. Brida doesn’t pass it PDFs |
| MFLUX and MTPLX | transformers | The same advisory about the transformers server |
| ComfyUI, MFLUX, oMLX, mlx-vlm, vllm-mlx, MTPLX and Rapid-MLX | `ImageMath`, from pillow | It evaluates text expressions; Brida doesn’t send any |

Each `Brida.app` carries `Contents/Resources/sbom.cdx.json`, the inventory of everything it includes with its version and
license, and **About Brida** shows it. It’s the same file published as `Brida-<version>.cdx.json`. The project checks those
components against the public advisory database [OSV](https://osv.dev) on every change and once a week.

To check a manual download, see [Installation](docs/INSTALL.md#verifying-the-download). For network destinations, see
[Privacy](docs/PRIVACY.md#network-connections).

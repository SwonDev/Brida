# 安装 Brida

[English](INSTALL.md) · [Español](INSTALL.es.md) · **简体中文**

## 要求

| 要求 | 详情 |
| --- | --- |
| 系统 | macOS 27.0 或更高版本：Brida 只在该系统上构建和测试 |
| Mac | Apple 芯片。不支持 Intel Mac |
| 内存 | 16 GB 起：对话、理解和生成图像、语音与转写。24 GB 起还支持从图像生成 3D；32 GB 起支持音乐；48 GB 起支持视频 |

16 GB 和 32 GB 配置仅在模拟中测试过，未在真机上测试。

你不需要 Python 或 git：Brida 自带它们，或下载并校验后再使用。只有从**程序**中安装通过 Homebrew 分发的程序（例如 Claude Code）时，才需要 Homebrew。首次打开时，**开始使用**会带你完成三步：用途、下载和权限。在下载步骤中，用 **更改文件夹…** 选择模型的存放位置。

- **FFmpeg 和 Bun。** 如果缺少，**引擎**会提供一个按钮来安装它们。
- **Apple 开发工具。** 只有在你 Mac 上编译的引擎才会需要。Brida 会打开 macOS 安装器，由你接受其许可证。

## 下载

1. 从 [Brida 发布页](https://github.com/SwonDev/Brida/releases)下载 `Brida-<版本>.dmg`，这是唯一的发布位置。
2. 打开它，把 **Brida** 拖到**应用程序**（`/Applications/`，或你个人文件夹中的 `~/Applications/`）。不要从 dmg 或“下载”文件夹中直接使用它：那样 macOS 会从临时路径打开它。

## 首次打开

第一次打开时，macOS 不会打开它，而是显示提醒。这是因为 Apple 没有检查过这个版本，而不是因为发现了问题：这项检查（即“公证”）需要付费的开发者账户，而本项目没有。按以下步骤打开，只需操作一次：

1. 从**应用程序**打开 **Brida**。提醒的标题是：未打开“Brida”，内容为“Apple无法验证‘Brida’是否包含可能危害Mac安全或泄漏隐私的恶意软件”。点按**完成**，不要点按**移到废纸篓**。
2. 打开**系统设置 → 隐私与安全性**，向下滚动到**安全性**。
3. 在“已阻止‘Brida’以保护Mac”旁边，点按**仍要打开**。如果系统要求，请输入密码或使用触控 ID。
4. 最后会出现一个提醒：打开“Brida”？点按**打开**或**仍要打开**确认。Brida 打开后，macOS 会记住它。

> [!NOTE]
> **仍要打开**只在首次尝试后出现，并保留约一小时。如果没有看到，请再次打开 Brida。以上是 Apple 的步骤：[打开来自未知开发者的 Mac App](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac)和[在 Mac 上安全地打开 App](https://support.apple.com/zh-cn/102445)。

在**开始使用**的最后一步**权限**中，你可以让助手控制其他 App。macOS 称之为“设备控制和数据访问”；从 macOS 27.3 起，称为“系统与 App 保护覆盖”。在该版本中，Brida 不会自动出现在列表里：点按 **+**，选择 Brida，再决定它只能控制部分 App 还是全部 App。此项可选，不授予也不影响其他功能。

## 校验下载的文件

使用 Brida 不需要这一步。它可以确认你下载的就是发布的文件。两项检查都在**终端**中进行。

**dmg 的校验和。** 同时下载 `SHA256SUMS`，与 dmg 放在同一文件夹中，进入该文件夹并运行：

```sh
shasum -a 256 -c SHA256SUMS --ignore-missing
```

dmg 旁边必须显示 `OK`。如果没有，请删除并重新下载。

**应用的签名。** 把 Brida 放入**应用程序**后，第一条命令检查它在签名后是否被改动，第二条显示签名所用的证书：

```sh
codesign --verify --deep --strict --verbose=2 /Applications/Brida.app
codesign --display --requirements - /Applications/Brida.app
```

第一条的结尾应为 `satisfies its Designated Requirement`。在第二条中，`certificate leaf` 后面是项目证书的指纹。它在所有版本中都相同，并写在每个版本的说明中。

> [!WARNING]
> `SHA256SUMS` 和版本说明与应用发布在同一处。它们能发现下载损坏或途中被改动，但如果有人控制了仓库，就不能证明任何事。后续更新会用密钥签名，对应的公钥已在你的副本中：[签名更新](../SECURITY.zh-Hans.md#签名更新)。

## 编译你自己的 Brida

`App/empaquetar.sh` 使用你选择的身份签名，并将其记录在应用内部。无论哪种身份，Brida 都用它检查确认：

| `FIRMA` | 身份 | 密钥存放位置 |
| --- | --- | --- |
| `equipo` | 你的 Apple Development 证书。如果你属于多个开发团队，用 `BRIDA_EQUIPO` 选择一个 | 钥匙串和安全隔区 |
| `estable` | 本地代码签名证书 | 钥匙串和安全隔区 |
| `proyecto` | 项目自己的证书，用于在没有 Apple 账户的情况下发布 Brida（[发布版本](PUBLICAR.md)，西班牙语） | 你个人文件夹中的私有文件 |
| `adhoc` | 无；不需要 Apple 账户 | 你个人文件夹中的私有文件 |

所有情况下确认的作用相同。使用 `proyecto` 和 `adhoc` 时保障较弱：以你的用户身份运行的程序可以读取这些密钥。**设置 → 隐私**会说明这一点。没有 Apple 证书的应用永远不能当作有该证书的应用：它们分别保存密钥。

用证书签名的 Brida 只有从**应用程序**中运行时才会确认操作。

### 没有 Apple 证书时会有什么不同

没有该证书的 Brida 可以完整工作。对于发布的版本（`FIRMA=proyecto`），macOS 通过项目证书识别它，该证书在所有版本中都相同。对于 `FIRMA=adhoc`，macOS 通过可执行文件的指纹（`cdhash`）识别它，该指纹会随每个版本改变。因此：

- **确认与助手。** 密钥保存在你账户的私有文件中（`~/Library/Application Support/Brida/seguridad/claves-locales` 和 `~/.local/state/modelos-motores/firma-local`），而不是钥匙串或安全隔区。确认照常工作，但以你的用户身份运行的其他程序可能读取这些密钥。**设置 → 隐私** 会在应用内说明这一点。
- **macOS 权限。** 麦克风、屏幕录制和控制其他 App 的权限都与该身份绑定。发布的版本在更新时会保留这些权限。使用 `adhoc` 时，macOS 会在每个版本中撤销它们：Brida 会事先告诉你是哪些权限，之后可用**重新授予权限**恢复。两者都不会启用强化运行时（hardened runtime），因为没有 Team ID 时它会拒绝加载自带的框架。
- **“Acceso almacenamiento”。** Brida 不使用团队签名的辅助程序：它会在 `~/Applications/Acceso almacenamiento.app` 创建自己的辅助程序，并在这台 Mac 上以 ad hoc 方式签名。如果删除或替换它，需要再次授予磁盘卷权限。该辅助程序信任应用所在的文件夹，而不检查应用签名，因此应用文件被改动时监控程序不会发出警告。
- **共享、小组件和菜单栏。** 它们随应用一起分发；共享扩展使用 App Group `group.<标识符>`（没有团队前缀），小组件把快照保存在自己的容器中。没有 Team ID 时不会嵌入 App Intents 元数据：快捷指令操作不可用，“聚焦”中也可能缺少部分结果。Brida 启动时会打开菜单栏助手。为了让它在登录时也打开，Brida 会请求 macOS 注册它；如果 macOS 因签名而拒绝，Brida 会在 `~/Library/LaunchAgents/` 中放置自己的代理。**设置 → 后台任务**会显示它是否已就绪，并可将其关闭。尚未在干净的 Mac 上验证会使用哪种方式，也未验证 macOS 是否会注册扩展和小组件。
- **更新。** 始终需要项目的 Ed25519 签名。有了它，ad hoc 副本可以接受下一个版本（无论有无证书）；用项目证书发布的副本可以接受使用同一证书或 Apple Developer ID 的版本。有证书的副本永远不会接受没有证书的版本。

## 更新

从发布页下载的 Brida 会自动更新：它在后台下载新版本，校验其是否由项目签名，并在你未使用时安装。如果新版本无法打开，会恢复之前的版本。如果想每次自己决定，请在**设置 → 更新 Brida** 中关闭**自动更新 Brida**。

Brida 必须位于 `/Applications/` 或 `~/Applications/`，并且你的账户必须有写入权限。如果你的账户不是管理员，请使用个人文件夹中的那个：放在 `/Applications/` 中也能运行，但无法更新，面板会说明这一点。

如果面板显示**在这台 Mac 上编译**，说明你的副本不是来自发布版本：请重新编译，或安装发布页的版本。

## 彻底卸载

### 删除应用之前

1. 在**引擎 → 服务器**中，停止你启动的每个服务器。在每个服务器的详情页中，于**自动启动**下关闭**登录时及关闭后自动启动**并确认提醒。同时停止统一本地 API 并确认移除其 LaunchAgent。
2. 在**程序**中，对每个带有**断开**按钮的程序点按该按钮。它会从程序的配置中移除 Brida 添加的内容。对于 Codex、Claude Code、Hermes Agent 和 OpenClaw，它会删除 Brida 打开这些程序时使用的单独文件夹，**包括你在其中的对话**；你平时使用的程序不受影响。没有该按钮的程序（例如 OMP、MiniMax Code 或 Gentle Shell）会在列表中保留 Brida 的模型，你可以在各程序中自行移除。
3. 在 **X** 中，点按**退出 X 登录**。这会删除内置浏览器的会话、Cookie 和缓存。
4. 在**账户**（侧边栏的**账户**分组）中，分别打开 Hugging Face 和 Civitai 的**更多**，选择**解除关联**。这样会从钥匙串中移除它们的密钥。如果你还在 `~/.config/brida/claves.env` 中保存了密钥，请用编辑器从该文件中删除：Brida 在找不到钥匙串中的密钥时会读取它，但绝不会修改它。
5. 在**下载**中，如果你保存了代理凭据，请打开**下载设置**并点按其上的**移除**。
6. 在**设置 → 聚焦**中，关闭**包含助手对话**。已索引的对话会被移除。
7. 在**设置 → 后台任务**中，点按**准备卸载**。这会从 macOS 中移除 Brida 注册的所有任务：引擎管理器、监控程序、版本查询、本地 API 以及自动启动的服务器。它还会移除登录时打开菜单栏助手的设置，并将其关闭。模型和数据不会被改动。如果菜单栏的剪贴板保存了内容，可以打开**同时删除剪贴板历史记录**：它会连同密钥一起被永久删除。如果某个模型正在响应，Brida 会提醒你并请求确认。
8. 读取应用的标识符，之后会用到：

   ```sh
   defaults read /Applications/Brida.app/Contents/Info CFBundleIdentifier
   ```

   如果 Brida 位于你个人文件夹的“应用程序”中，请把 `/Applications/` 换成 `~/Applications/`。

9. 退出 Brida，把 `Brida.app` 移到废纸篓。

### 删除应用之后

只检查和删除你愿意失去的内容。

有些名称里没有“Brida”：`gestor-modelos-app` 是项目最初的名称，`modelos-locales` 和 `modelos-motores` 属于它的本地服务。保留这些名称，是为了在更新时不丢失设置和权限。

| 位置 | 内容 |
| --- | --- |
| `~/Library/LaunchAgents/dev.brida.unificada.plist` | 本地 API 在 `127.0.0.1:8920`（或 `8929` 之前第一个空闲端口）的启动项。如果仍然存在，请移除它 |
| `~/Library/LaunchAgents/<Brida 标识符>.abrir-barra.plist` | 如果 macOS 没有注册登录项，则由它在登录时打开菜单栏助手。如果仍然存在，请移除它 |
| `~/Library/LaunchAgents/` 中的其他 `.plist` | 仅当你跳过了第 7 步时才需要。Brida 的以 `ai.gestor-modelos-app.` 开头；旧安装可能用过其他前缀。移除前请打开每个文件并确认它指向 Brida 的路径 |
| `~/Applications/Acceso almacenamiento.app` | 让 Brida 的后台任务访问已授权磁盘的辅助程序。不会打开其他任何程序 |
| `~/.config/modelos-locales/servicios` | 这些服务器的日志和定义 |
| `~/.config/modelos-locales/agentes-retirados.json`、`agentes-por-reponer.json`、`agentes-pendientes.json`、`agentes-almacen.json` 和 `paradas-deliberadas.json` | 你移除或停止了哪些后台任务、它们原来的设置（以便恢复）、哪些还有待更新以及它们以哪些文件夹启动。即使这些文件仍在，若你在第 7 步之后重新安装 Brida，它会再次注册其任务，并恢复你原有的服务；如果不需要这些服务，请先删除 `agentes-por-reponer.json` |
| `~/.gestor-modelos-app` 和 `~/.minimax/modelos-locales*.json` | 每个模型的设置以及模型和图像目录。`~/.minimax` 也是 MiniMax Code 的文件夹：若你使用它，不要整个删除 |
| `~/.minimax/mcode-*`、`~/.omp/modelos-servidor*` 和 `~/.gentle-shell/modelos-servidor*` | 分配模型的管理器的日志和工作文件。这些文件夹中的其他内容属于各个程序 |
| `~/Library/Logs/Brida/` | 本地 API 的日志 |
| `~/Library/Application Support/Brida` | 应用数据。如果选择了其他磁盘，则为该磁盘上的 `Brida/Datos` 文件夹 |
| `~/.local/state/modelos-motores` | 始终存在：MCP 服务器的审计和确认记录（`asistente-auditoria.jsonl` 及其 `.1` 到 `.5` 副本，以及 `asistente/confirmaciones/`）、本地密钥和兼容性链接。如果服务状态存放在这里，还包括其任务、日志和助手记忆 |
| `~/.local/state/modelos-motores.heredado` | 迁移到磁盘前，你个人文件夹中公共状态的副本。它是备份：删除它只会失去这个备份，不会失去活动状态 |
| 你在 `raices.json` 中声明的 `estado` 文件夹，或库的 `AI` 文件夹中的 `estado/modelos-motores` | 服务公共状态：任务、日志和助手记忆。如果你声明过它、已迁移到磁盘，或你个人文件夹的 `~/.local/state/modelos-motores` 中没有公共状态，Brida 会使用它 |
| `~/.local/state/brida-migracion.json` | 状态迁移记录 |
| `~/.config/brida/claves.env` | 只有当你为了向 Brida 提供 Hugging Face 或 Civitai 密钥而创建它时才存在。Brida 不会写入；不再使用时请删除 |
| `~/.config/brida/` | 根目录（`raices.json`）、磁盘选择、程序配置档以及菜单栏工具（包括剪贴板保存的内容）。如果你自己写过，也包括 `claves-respaldo.json` 和 `apps-que-liberan.json` |
| `~/Library/Preferences/<Brida 标识符>.plist` | 偏好设置。标识符就是第 8 步读取的那个 |
| `~/Library/Containers/<Brida 标识符>.BridaWidget/` | 小组件显示的快照 |
| “应用程序”中的 `Tern.app` 和 `~/Library/Application Support/Tern` | Tern 终端及其设置，以及由它维护的 OMP。移除 Brida 不会删除它：它是独立的应用，你可以继续使用 |
| `~/.local/bin/omp` 和 `~/.omp` | OMP（如果不由 Tern 维护）及其设置和对话。移除 Brida 同样不会删除它 |
| `~/AI/runtimes/` | 默认情况下 Brida 安装的引擎及其 Python、FFmpeg 和 Bun |

### 钥匙串中的签名密钥

如果你使用过以 Apple 证书签名的 Brida，macOS 钥匙串可能保留最多三个项目。它们是本地密钥，用于为操作确认和助手的决定签名。应用允许轮换确认密钥，但不能从钥匙串中移除它，**重置 Brida** 也不会删除它们。它们不是更新程序的公钥。

| 服务 | 账户 |
| --- | --- |
| `ai.gestor-modelos-app.brida.confirmacion-firmada.v1` | `activa` 和 `pendiente` |
| `ai.gestor-modelos-app.brida.decision-ed25519.v1` | `decision-ed25519-v1` |

删除存在的项目：用**钥匙串访问**（搜索 `brida`），或逐个执行命令：

```sh
security delete-generic-password -s ai.gestor-modelos-app.brida.confirmacion-firmada.v1 -a activa
security delete-generic-password -s ai.gestor-modelos-app.brida.confirmacion-firmada.v1 -a pendiente
security delete-generic-password -s ai.gestor-modelos-app.brida.decision-ed25519.v1 -a decision-ed25519-v1
```

没有该证书的 Brida 不使用钥匙串。其密钥位于 `~/Library/Application Support/Brida/seguridad/claves-locales`，记录位于 `~/.local/state/modelos-motores/firma-local`。删除这两个文件夹。

“The specified item could not be found in the keychain”表示该项目本来不存在。macOS 可能会要求输入密码：每个项目只信任 Brida 的可执行文件。

### 工作库

工作库（模型、生成结果和缓存）单独保存，不会随应用一起删除。删除前请在**设置 → 存储**中查看其路径。

不要不看内容就删除整个 `~/.config/modelos-locales/`。Brida 切换磁盘时会在那里写入 `rutas.env`，其他工具也可能使用它。只有 `servicios` 子文件夹属于 Brida。

你从**程序**安装的内容由 `pnpm`、Homebrew 或 `uv` 管理。请用安装它的工具来移除。

要了解 Brida 保存什么，请查看[隐私](PRIVACY.zh-Hans.md)。有关签名检查，请查看[安全](../SECURITY.zh-Hans.md)。

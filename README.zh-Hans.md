<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/marca-oscuro.svg">
  <img alt="Brida" src=".github/imagenes/marca-claro.svg" width="220">
</picture>

**在你的 Mac 上运行 AI 模型：对话，生成图像、视频、语音、音乐和 3D，也能供其他程序使用。**

**[下载 Brida](https://github.com/SwonDev/Brida/releases/latest)** · 配备 Apple 芯片的 Mac · macOS 27 或更高版本 · 免费开源（Apache-2.0）<br>
尚未经过 Apple 公证：[首次打开时需手动允许一次](#安装)

[English](README.md) · [Español](README.es.md) · **简体中文**

</div>

<picture>
  <source media="(prefers-reduced-motion: reduce) and (prefers-color-scheme: dark)" srcset=".github/imagenes/inventario-zh-oscuro.webp">
  <source media="(prefers-reduced-motion: reduce)" srcset=".github/imagenes/inventario-zh-claro.webp">
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/recorrido-zh-oscuro.webp">
  <img alt="Brida 一览：模型清单、Hugging Face 搜索、画廊、文档和引擎" src=".github/imagenes/recorrido-zh-claro.webp" width="100%">
</picture>

Brida 会为每个模型选择内存放得下的版本，并安装运行它的引擎。你的对话、文档和生成结果都留在自己的 Mac 上，也不需要注册账户。

## 你可以做什么

### 下载之前就知道放不放得下

在 Hugging Face 和 Civitai 中搜索。每条结果都会显示大小，以及你的 Mac 内存放不放得下；详情里还有许可证和包含的文件。下载中断后可以继续；如果发布者提供了 SHA-256，还会用它校验。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/explorador-zh-oscuro.webp">
  <img alt="Hugging Face 搜索结果：七个模型的大小，以及这台 Mac 是否放得下" src=".github/imagenes/explorador-zh-claro.webp" width="100%">
</picture>

### 41 种引擎，其中 32 种可从 Brida 安装

引擎就是运行模型的程序。Brida 收录 41 种引擎，涵盖文本、图像、视频、语音、音乐、3D 和语义搜索。它可以安装其中 32 种，例如用于文本的 llama.cpp、Ollama、oMLX 和 vllm-mlx，用于图像的 ComfyUI、MFLUX 和 stable-diffusion.cpp，以及用于语音的 MLX-Audio。如果你已经装有某个引擎，会直接使用它。每个新版本都会先测试，失败时恢复到上一版本。有些是实验性的，例如 llama.blood：可以安装，但当前版本还不能用于对话。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/motores-zh-oscuro.webp">
  <img alt="引擎目录，显示每种引擎的用途、状态和版本" src=".github/imagenes/motores-zh-claro.webp" width="100%">
</picture>

Brida 会在你的 Mac 上测量每个模型与每种引擎的组合：首次响应要多久、输出有多快、占用多少内存。它根据这些数据选择引擎，并告诉你原因。

### 处理你的文件

选择一个文件夹和你的模型，说出需求，无需离开 Brida 就能看着它完成。更改文件或运行任何内容之前它会先询问；
即使退出应用，它也会继续工作，回来时仍在原处。

### 同时处理多项任务

对同一文件夹提出多项请求时，每一项都在各自的副本中工作：在你决定之前，你的文件夹不会改变。Brida 会根据 Mac 的内存将它们排队，完成后运行测试，并由另一个模型阅读改动；如果旁边放不下，则由同一模型在另一个对话中阅读。你可以逐行查看、评论想修改的地方，只把认可的改动带入你的文件夹，并且可以撤销。如果你已经安装并登录了 Claude Code 或 Codex，也可以把任务交给它们：这类工作会使用你的账户联网，并消耗你的套餐额度。如果工作较大，Brida 会建议如何拆分成多个任务。

### 生成图像、视频、语音、音乐和 3D

工作室在你的 Mac 上生成内容，并提供任务队列。画廊会保存每个结果所用的模型、种子和设置，还能按画面内容查找，而不仅仅按名称。

生成视频需要内存不低于 48 GB 的 Mac。其他功能取决于你的内存大小：Brida 会在下载之前告诉你哪些可以使用。

在 3D 中，你的文本模型还能用部件构建对象：可以根据一段描述，也可以根据最多五张照片（模型需能识别图像）。Brida 会检查每个版本并保留最佳版本，按你的要求修改，并导出为 GLB、USDZ、STL、STEP 等格式。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/galeria-zh-oscuro.webp">
  <img alt="画廊中的九张图像，每张都标有模型和日期" src=".github/imagenes/galeria-zh-claro.webp" width="100%">
</picture>

### 向你的文档提问

针对文件夹、文件和网页提问。每个回答都会注明出自哪个文件、哪一行。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/documentos-zh-oscuro.webp">
  <img alt="关于洗衣机保修的提问，附有回答和引用的两个文件" src=".github/imagenes/documentos-zh-claro.webp" width="100%">
</picture>

### 交给助手去做

助手可以替你操作 Brida：查看加载了哪些模型、生成图像或诊断故障。在更改或删除你的内容、联网或花钱之前，它会先征求你的同意。

点按**对话**即可直接说出需求：它会在你的 Mac 上聆听并用相同工具回答，遇到敏感操作会先询问你。完整的 SherryOmni 语音需要内存不低于 48 GB 的 Mac；内存更少时，它使用听写聆听，由你的模型回答。

### 在其他程序中使用你的模型

Brida 会把你已有的聊天和编程程序（例如 Claude Code 或 Codex）连接到你的模型，并提供兼容 OpenAI、Anthropic 和 Ollama 的本地地址，以及一个 MCP 服务器。

要在自己的代码中使用，请在**引擎 → 服务器**中打开**统一本地 API**。第一条命令会列出你的模型名称；把其中一个填入第二条命令中 `MODEL` 的位置：

```sh
curl http://127.0.0.1:8920/v1/models
curl http://127.0.0.1:8920/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"model": "MODEL", "messages": [{"role": "user", "content": "2 + 2"}]}'
```

如果 8920 端口被占用，Brida 会使用下一个空闲端口，并在该面板中显示。

### 在菜单栏照看你的 Mac

菜单栏中的 Brida 图标带有 16 个工具：剪贴板、窗口、各 App 音量、屏幕录制、清理、系统监视器等。它们默认全部关闭；只开启你要用的，
其余的不占用任何资源。

### 换上你喜欢的样子

15 种样式，浅色深色俱全，玻璃通透度可调。字体、图标和背景可以分别搭配。

<picture>
  <source media="(prefers-reduced-motion: reduce) and (prefers-color-scheme: dark)" srcset=".github/imagenes/estilo_tinta-zh-oscuro.webp">
  <source media="(prefers-reduced-motion: reduce)" srcset=".github/imagenes/estilo_tinta-zh-claro.webp">
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/estilos-zh-oscuro.webp">
  <img alt="四种样式下的 Brida 清单：玻璃、墨水屏、花砖和温室" src=".github/imagenes/estilos-zh-claro.webp" width="100%">
</picture>

截图使用演示数据，画廊中的图像也不是由旁边标注的模型生成的。

## 安装

| 你需要 | |
| --- | --- |
| Mac | 配备 Apple 芯片。不支持 Intel Mac |
| 系统 | macOS 27 或更高版本：Brida 只在该系统上构建和测试 |
| 内存 | 对话、生成图像和使用语音需要 16 GB；使用完整 SherryOmni 语音与助手对话需要 48 GB（配置更低时由听写聆听、你的模型回答）；从图像生成 3D 需要 24 GB，音乐需要 32 GB，视频需要 48 GB |
| 语言 | 简体中文、英语和西班牙语 |

1. 从 [Releases](https://github.com/SwonDev/Brida/releases/latest) 下载 `Brida-<版本>.dmg`。
2. 打开它，把 **Brida** 拖到 **应用程序**。
3. 打开 **Brida**。会出现提醒：未打开“Brida”。点按**完成**，不要点按**移到废纸篓**。
4. 前往**系统设置 → 隐私与安全性**，向下滚动到**安全性**。在“已阻止‘Brida’以保护Mac”旁边，点按**仍要打开**。该按钮会保留大约一小时。
5. 如果要求输入密码，请输入，然后在最后一个提醒中点按**打开**或**仍要打开**。

出现提醒是因为 Apple 没有检查过这个版本，而不是因为发现了问题：这项检查（Apple 称为“公证”）需要付费的开发者账户，而本项目没有。以上是 [Apple 给出的步骤](https://support.apple.com/zh-cn/102445)，只需操作一次。如果想先确认下载的文件，请[校验下载的文件](docs/INSTALL.zh-Hans.md#校验下载的文件)。此后，Brida 只会更新到用项目密钥签名的版本，对应的公钥已在你的副本中。

首次打开时，**开始使用**会带你完成三步：用途、下载和权限。在你确认之前，不会下载任何模型。[安装指南](docs/INSTALL.zh-Hans.md)有更详细的说明。

## 什么时候会联网，发送什么

模型在你的 Mac 上运行。Brida 没有自己的服务器，也不收集使用数据。

| 什么时候 | 与谁通信 | 发送什么 |
| --- | --- | --- |
| 你搜索或下载模型时 | Hugging Face 或 Civitai | 你搜索的内容。只有关联账户后才会发送你的密钥 |
| 在后台自动进行 | GitHub、PyPI、Hugging Face、Civitai、OSV 以及少数工具的官方网站 | 你已安装内容的名称和版本，用于查找新版本和安全公告，并刷新推荐 |
| 你在聊天中勾选**联网**时（默认关闭） | 搜索引擎：DuckDuckGo；如果没有响应，则为 Exa、Parallel 或 Wikipedia；根据主题，还包括 GitHub、Hugging Face、Hacker News、Stack Overflow 或 arXiv。如果返回的内容太少，还会打开排在最前面的网页。如果你粘贴链接，则只打开该网页 | 你的问题文本；如果问题很短且上一个问题也搜索过，还包括上一个问题 |
| 任务使用 Claude Code 或 Codex 时 | 该账户的提供商 | 任务的要求及其读取的文件；工作会联网并消耗你的套餐 |
| 任务请求联网时 | 你允许的域名 | 仅任务在你允许后发送到该域名的内容 |

有两件事 Brida 会自动去做，值得了解：它会把找到的兼容程序连接到你的模型；它会把模型、LoRA 和生成结果的名称以及对话标题加入“聚焦”，但绝不包括你在对话中写的内容。你可以在**程序**中断开某个程序，在**设置 → 聚焦**中移除对话；其余条目会在你从 Brida 中删除它们时移出索引。[隐私](docs/PRIVACY.zh-Hans.md)逐一列出了所有连接目标。

## 文件存放在哪里，如何移除

| 内容 | 位置 |
| --- | --- |
| 模型和生成结果 | 你在**开始使用**中选择的文件夹；可在**设置 → 存储**中更改 |
| 对话、项目和设置 | `~/Library/Application Support/Brida` 和 `~/.config/brida/` |
| Brida 安装的引擎 | `~/AI/runtimes` |
| 窗口关闭后仍在工作的部分 | `~/Library/LaunchAgents` 和 `~/Applications/Acceso almacenamiento.app` |
| **工作**中任务的副本 | 在 Brida 服务状态的 `agentes/` 文件夹中；已放弃的副本会在 30 天后自动移除，已带入的副本会在 30 天后移除其文件、30 天后移除存档 |
| Hugging Face 和 Civitai 的密钥 | macOS 钥匙串 |

要移除 Brida，请先在**设置 → 后台任务**中点按**准备卸载**，它会移除 Brida 在 macOS 中注册的内容。然后把应用移到废纸篓。你的模型不会随之删除。可以删除的全部内容见[彻底卸载](docs/INSTALL.zh-Hans.md#彻底卸载)。

## 已知限制

- 16 GB 和 32 GB 配置仅在模拟中测试过，未在真机上测试。
- 由于没有 Apple 证书，这个版本不会在**快捷指令**中提供操作，“聚焦”中也可能缺少部分结果。
- 尚未在全新的 Mac 上验证 macOS 是否会注册小组件和共享扩展，以及菜单栏助手是否会在登录时打开。**设置 → 后台任务**会显示它是否已就绪。
- 部分引擎存在尚无修复版本的安全公告。[安全](SECURITY.zh-Hans.md)中列出了这些公告，以及 Brida 用到了引擎的哪些部分。uzu 或 Magnitude 运行时，恶意网页可能会让它们执行任务。
- 供其他程序使用的本地地址在这台 Mac 内不要求密钥：模型加载期间，Mac 上的任何程序都可以使用它们。
- llama.blood 是实验性引擎：可以安装，但当前版本还不能用于对话：它没有服务器，而且只能打开 Llama 3.2 的 1B 和 3B。Brida 会在新版本适用于你的模型时通知你。

## 整体结构

```mermaid
flowchart LR
  App["应用、菜单栏和小组件"] --> Backend["本地服务"]
  Others["编辑器和智能体"] -->|"OpenAI、Anthropic 或 Ollama API"| Api["127.0.0.1 上的 API"]
  Others -->|MCP| Backend
  Api --> Engines
  Backend --> Engines["引擎：llama.cpp、MLX、ComfyUI…"]
  Engines --> Models["你的模型库"]
  Backend -.->|"搜索、下载或更新时"| Network["Hugging Face、Civitai、GitHub 和 OSV"]
```

该 API 默认只接受来自这台 Mac 的连接。

## 从源代码构建

需要 macOS 27、Xcode 27、通过 [rustup](https://rustup.rs) 安装的 Rust，以及互联网连接。首次构建时会下载随应用提供的 Python 和依赖，并用 SHA-256 校验：

```sh
git clone https://github.com/SwonDev/Brida.git
cd Brida
env CONFIG=release FIRMA=adhoc BUNDLE_ID=dev.swon.brida sh App/empaquetar.sh
open builds/Brida.app
```

## 文档

| 文档 | 用途 |
| --- | --- |
| [使用手册](docs/MANUAL.zh-Hans.md) | 逐节介绍应用的使用方法 |
| [安装](docs/INSTALL.zh-Hans.md) | 安装、更新和卸载 |
| [隐私](docs/PRIVACY.zh-Hans.md) | 保存哪些数据，哪些会联网 |
| [安全](SECURITY.zh-Hans.md) | 报告安全问题，以及更新的验证方式 |
| [参与贡献](CONTRIBUTING.zh-Hans.md) | 构建、测试和提交更改 |
| [更新日志](CHANGELOG.zh-Hans.md) | 每个版本的变化 |

遇到问题？[在这里告诉我们](https://github.com/SwonDev/Brida/issues/new/choose)，中文、英语或西班牙语都可以。欢迎提交代码；如果改动较大，请[先提交建议](https://github.com/SwonDev/Brida/issues/new/choose)，我们一起讨论。

## 许可证

Brida 以 [Apache-2.0](LICENSE) 许可证发布。所含组件保留各自的许可证，可在**关于 Brida** 以及应用内的 `LICENCIAS-DE-TERCEROS.txt`（第三方许可证）中查看。你下载的模型和引擎有各自的条款，Brida 会在下载前显示。其中 ComfyUI、Sculta 等采用 GPL 许可证：它们不随应用提供，而是由 Brida 从其官方发布页面单独下载。名单见 [NOTICE](NOTICE)。

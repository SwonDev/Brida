# 参与贡献

[English](CONTRIBUTING.md) · [Español](CONTRIBUTING.es.md) · **简体中文**

Brida 是一款用 Swift 编写的 macOS 应用，带有用 Python 和 Rust 编写的本地服务。所有内容都在这个仓库中，并一起打包进 `Brida.app`。感谢你的帮助：改一个错字、补一处翻译或把问题描述清楚，同样很有价值。你可以用中文、英语或西班牙语撰写。

开始较大的改动之前，请先提交建议，我们一起讨论。这里遵循[行为准则](CODE_OF_CONDUCT.md)。

| 文件夹 | 内容 |
| --- | --- |
| `App/` | 应用、菜单栏、小组件和打包脚本 |
| `backend/gestor_modelos/` | Python 服务及其测试 |
| `backend/bin/` | 应用与服务通信所用的命令 |
| `backend/rust/` | 由 Rust 处理的命令，以及分发命令的入口 |
| `backend/terminal/` | 应用内的终端，使用 Tern 的引擎。它单独编译，其他部分都不需要它（[详情](backend/terminal/README.md)） |
| `datos/suministro/` | Brida 所安装内容的版本和指纹 |
| `scripts/` | 持续集成运行的检查 |
| `marca/` | 标志和图标 |
| `docs/` | 使用手册、安装、隐私、服务契约和视觉语言 |

代码、注释以及 `docs/` 中的部分文档为西班牙语。

## 准备你的 Mac

需要一台配备 Apple 芯片并运行 macOS 27 的 Mac。

| 工具 | 版本 |
| --- | --- |
| Xcode | 27，含 Swift 6.4 |
| Rust | 1.100.1（`rustup toolchain install 1.100.1`） |
| Python | 3.12.16 或更高版本，用于运行检查。应用不使用它：应用自带 Python，在构建时下载 |
| uv | 0.14 或更高版本 |

```sh
git clone https://github.com/SwonDev/Brida.git
cd Brida
uv sync --frozen
cargo fetch --locked --manifest-path backend/rust/Cargo.toml
```

`cargo` 随 [rustup](https://rustup.rs) 提供，`uv` 请按照[其文档](https://docs.astral.sh/uv/getting-started/installation/)安装。

测试会把数据保存在你指定的位置。使用临时文件夹时，它们不会触碰你的模型库和设置：

```sh
export BRIDA_DATA_ROOT="$(cd "$(mktemp -d)" && pwd -P)"
export BRIDA_BUILDS="$BRIDA_DATA_ROOT/builds" BRIDA_TMP="$BRIDA_DATA_ROOT/tmp"
mkdir -p "$BRIDA_BUILDS" "$BRIDA_TMP"
```

服务使用随应用提供的同一个 Python 进行测试。下面的命令会下载它，并用 SHA-256 校验：

```sh
sh App/python/preparar.sh "$BRIDA_DATA_ROOT/python"
export BRIDA_PYTHON_DESARROLLO="$BRIDA_DATA_ROOT/python/bin/python3"
```

## 构建和测试

在仓库根目录下运行：

| 内容 | 命令 |
| --- | --- |
| 构建应用 | `swift build --package-path App` |
| 测试应用 | `swift test --package-path App` |
| 应用的单个测试套件 | `swift test --package-path App --filter ActualizacionBridaTests` |
| 测试服务 | `backend/python-control backend/gestor_modelos/suite_pruebas.py` |
| 服务的部分测试文件 | `backend/python-control backend/gestor_modelos/suite_pruebas.py --archivos hf,descargas` |
| 测试 Rust 部分 | `cd backend/rust && cargo test --locked` |
| 测试终端，仅在你改动它时需要 | `backend/terminal/compilar.sh cargo test --locked --release` |
| 打包 `Brida.app` | `env CONFIG=release FIRMA=adhoc BUNDLE_ID=dev.swon.brida sh App/empaquetar.sh` |

生成的应用位于 `$BRIDA_BUILDS/Brida.app`。使用 `FIRMA=adhoc` 时不需要 Apple 账户。

部分测试需要已安装的模型或引擎，找不到时会自动跳过。

## 提交更改之前

1. 添加一个没有你的改动就会失败的测试。
2. 运行与改动相关的测试以及以下检查：

   ```sh
   bash scripts/ci-pasos.sh codigo .
   bash scripts/ci-pasos.sh portabilidad .
   bash scripts/ci-pasos.sh contratos .
   bash scripts/ci-pasos.sh licencias .
   ```

3. 在拉取请求中说明它解决了什么问题，以及你如何验证。如果界面有变化，请附上浅色和深色截图各一张。

请注意：

- **文本：** 应用中显示的所有文本都放在 `.xcstrings` 字符串目录中，提供西班牙语、英语和简体中文。服务的消息用西班牙语编写，其翻译位于 `backend/gestor_modelos/frases/`。术语见[术语表](docs/GLOSARIO-IDIOMAS.md)。如果你不熟悉全部三种语言，请在拉取请求中说明。
- **设计：** 颜色、字体和组件均来自[视觉语言](docs/DESIGN.md)。
- **应用与服务：** 如果你改动了两者之间的通信内容，请更新[契约](docs/CONTRATOS.md)。
- **新的依赖：** 其许可证必须与 Apache-2.0 兼容。如果它不是由软件包管理器发布的，请在 `App/licencias/declarados.json` 中声明，然后重新生成清单。所需的 Python 软件包由 `App/python/preparar.sh` 放在缓存中；缺少的内容会自动下载，大约需要几分钟：

  ```sh
  python3 App/scripts/licencias.py generar --ruedas ~/Library/Caches/Brida/empaquetado/ruedas --crates "$BRIDA_DATA_ROOT/crates"
  ```

  持续集成会拒绝没有条目或存在未解决安全公告的依赖。
- **数据：** 不要包含个人路径、凭据、下载的模型或生成的结果。

贡献内容以 Apache-2.0（[LICENSE](LICENSE)）发布。安全问题不要写在拉取请求或公开问题中：请按照[安全](SECURITY.zh-Hans.md)操作。要准备发布版本，请阅读[发布版本](docs/PUBLICAR.md)（西班牙语）。

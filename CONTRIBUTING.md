# Contributing

**English** · [Español](CONTRIBUTING.es.md) · [简体中文](CONTRIBUTING.zh-Hans.md)

Brida is a macOS app in Swift with a local service in Python and Rust. Everything lives in this repository and ships
together inside `Brida.app`. Thank you for helping: fixing a typo, a translation or a well-written bug report counts too. You can write
in English, Spanish or Chinese.

Before starting something big, open a proposal and we’ll talk it over. The [code of conduct](CODE_OF_CONDUCT.md) applies
here.

| Folder | What it contains |
| --- | --- |
| `App/` | App, menu bar, widget and packaging scripts |
| `backend/gestor_modelos/` | Python service and its tests |
| `backend/bin/` | The commands the app uses to talk to the service |
| `backend/rust/` | The commands handled by Rust and the dispatcher that routes them |
| `backend/terminal/` | The app’s terminal, built on Tern’s engine. It is compiled separately and nothing else needs it ([details](backend/terminal/README.md)) |
| `datos/suministro/` | Versions and fingerprints of what Brida installs |
| `scripts/` | Checks run by continuous integration |
| `marca/` | Logo and icon |
| `docs/` | Manual, installation, privacy, service contracts and visual language |

The code, its comments and some documents in `docs/` are in Spanish.

## Setting up your Mac

You need a Mac with Apple silicon and macOS 27.

| Tool | Version |
| --- | --- |
| Xcode | 27, with Swift 6.4 |
| Rust | 1.100.1 (`rustup toolchain install 1.100.1`) |
| Python | 3.12.16 or later, for the checks. The app doesn’t use it: it carries its own, downloaded when you build |
| uv | 0.14 or later |

```sh
git clone https://github.com/SwonDev/Brida.git
cd Brida
uv sync --frozen
cargo fetch --locked --manifest-path backend/rust/Cargo.toml
```

`cargo` comes with [rustup](https://rustup.rs), and `uv` is installed as
[its documentation](https://docs.astral.sh/uv/getting-started/installation/) explains.

Tests keep their data where you tell them to. With a temporary folder they don’t touch your model library or your
settings:

```sh
export BRIDA_DATA_ROOT="$(cd "$(mktemp -d)" && pwd -P)"
export BRIDA_BUILDS="$BRIDA_DATA_ROOT/builds" BRIDA_TMP="$BRIDA_DATA_ROOT/tmp"
mkdir -p "$BRIDA_BUILDS" "$BRIDA_TMP"
```

The service is tested with the same Python that ships inside the app. This downloads it and verifies its SHA-256:

```sh
sh App/python/preparar.sh "$BRIDA_DATA_ROOT/python"
export BRIDA_PYTHON_DESARROLLO="$BRIDA_DATA_ROOT/python/bin/python3"
```

## Building and testing

From the root of the repository:

| What | Command |
| --- | --- |
| Build the app | `swift build --package-path App` |
| Test the app | `swift test --package-path App` |
| One app suite | `swift test --package-path App --filter ActualizacionBridaTests` |
| Test the service | `backend/python-control backend/gestor_modelos/suite_pruebas.py` |
| A few service files | `backend/python-control backend/gestor_modelos/suite_pruebas.py --archivos hf,descargas` |
| Test the Rust part | `cd backend/rust && cargo test --locked` |
| Test the terminal, only if you change it | `backend/terminal/compilar.sh cargo test --locked --release` |
| Package `Brida.app` | `env CONFIG=release FIRMA=adhoc BUNDLE_ID=dev.swon.brida sh App/empaquetar.sh` |

The package ends up in `$BRIDA_BUILDS/Brida.app`. With `FIRMA=adhoc` you don’t need an Apple account.

Some tests need a model or an engine installed and are skipped if they don’t find one.

## Before proposing a change

1. Add a test that fails without your change.
2. Run the tests for what you touched and these checks:

   ```sh
   bash scripts/ci-pasos.sh codigo .
   bash scripts/ci-pasos.sh portabilidad .
   bash scripts/ci-pasos.sh contratos .
   bash scripts/ci-pasos.sh licencias .
   ```

3. In the pull request, explain which problem it solves and how you checked it. If a screen changes, attach a light and a
   dark screenshot.

Keep in mind:

- **Text:** everything people read in the app goes in the `.xcstrings` catalogs, in Spanish, English and Simplified
  Chinese. The service writes in Spanish and its translation goes in `backend/gestor_modelos/frases/`. The terms are in the
  [glossary](docs/GLOSARIO-IDIOMAS.md). If you don’t speak all three, say so in the pull request.
- **Design:** colors, type and components come from the [visual language](docs/DESIGN.md).
- **App and service:** if you change what they say to each other, update the [contracts](docs/CONTRATOS.md).
- **New dependencies:** they need a license compatible with Apache-2.0. If no package manager publishes it, declare it in
  `App/licencias/declarados.json`. Then regenerate the inventory. The Python packages it reads are cached by `App/python/preparar.sh`; whatever is missing is downloaded, which takes a couple of minutes:

  ```sh
  python3 App/scripts/licencias.py generar --ruedas ~/Library/Caches/Brida/empaquetado/ruedas --crates "$BRIDA_DATA_ROOT/crates"
  ```

  Continuous integration rejects a dependency without an entry or with an open security advisory.
- **Data:** don’t include personal paths, credentials, downloaded models or generated results.

Contributions are distributed under Apache-2.0 ([LICENSE](LICENSE)). A security problem doesn’t go in a pull request or an
issue: follow [Security](SECURITY.md). To prepare a release, read [Publishing a version](docs/PUBLICAR.md), in Spanish.

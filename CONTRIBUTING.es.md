# Contribuir

[English](CONTRIBUTING.md) · **Español** · [简体中文](CONTRIBUTING.zh-Hans.md)

Brida es una app para macOS en Swift con un servicio local en Python y Rust. Todo vive en este
repositorio y viaja junto dentro de `Brida.app`. Gracias por ayudar: una errata, una traducción o un fallo
bien contado también cuentan. Puedes escribir en español, inglés o chino.

Antes de empezar algo grande, abre una propuesta y lo hablamos. Aquí se sigue el
[código de conducta](CODE_OF_CONDUCT.md).

| Carpeta | Qué contiene |
| --- | --- |
| `App/` | App, barra de menús, widget y guiones de empaquetado |
| `backend/gestor_modelos/` | Servicio en Python y sus pruebas |
| `backend/bin/` | Las órdenes con las que la app habla con el servicio |
| `backend/rust/` | Las órdenes que responde Rust y la puerta que las reparte |
| `backend/terminal/` | El terminal de la app, con el motor de Tern. Se compila aparte y no hace falta para lo demás ([detalle](backend/terminal/README.md)) |
| `datos/suministro/` | Versiones y huellas de lo que instala Brida |
| `scripts/` | Comprobaciones que ejecuta la integración continua |
| `marca/` | Logotipo e icono |
| `docs/` | Manual, instalación, privacidad, contratos del servicio y lenguaje visual |

El código, sus comentarios y algunos documentos de `docs/` están en español.

## Preparar el equipo

Hace falta un Mac con Apple Silicon y macOS 27.

| Herramienta | Versión |
| --- | --- |
| Xcode | 27, con Swift 6.4 |
| Rust | 1.100.1 (`rustup toolchain install 1.100.1`) |
| Python | 3.12.16 o posterior, para las comprobaciones. La app no lo usa: lleva el suyo, que se descarga al compilar |
| uv | 0.14 o posterior |

```sh
git clone https://github.com/SwonDev/Brida.git
cd Brida
uv sync --frozen
cargo fetch --locked --manifest-path backend/rust/Cargo.toml
```

`cargo` viene con [rustup](https://rustup.rs) y `uv` se instala como explica [su documentación](https://docs.astral.sh/uv/getting-started/installation/).

Las pruebas guardan sus datos donde les digas. Con una carpeta temporal no tocan tu biblioteca de
modelos ni tu configuración:

```sh
export BRIDA_DATA_ROOT="$(cd "$(mktemp -d)" && pwd -P)"
export BRIDA_BUILDS="$BRIDA_DATA_ROOT/builds" BRIDA_TMP="$BRIDA_DATA_ROOT/tmp"
mkdir -p "$BRIDA_BUILDS" "$BRIDA_TMP"
```

El servicio se prueba con el mismo Python que viaja dentro de la app. Se descarga fijado por su SHA-256:

```sh
sh App/python/preparar.sh "$BRIDA_DATA_ROOT/python"
export BRIDA_PYTHON_DESARROLLO="$BRIDA_DATA_ROOT/python/bin/python3"
```

## Compilar y probar

Desde la raíz del repositorio:

| Qué | Orden |
| --- | --- |
| Compilar la app | `swift build --package-path App` |
| Probar la app | `swift test --package-path App` |
| Una suite de la app | `swift test --package-path App --filter ActualizacionBridaTests` |
| Probar el servicio | `backend/python-control backend/gestor_modelos/suite_pruebas.py` |
| Unos archivos del servicio | `backend/python-control backend/gestor_modelos/suite_pruebas.py --archivos hf,descargas` |
| Probar la parte en Rust | `cd backend/rust && cargo test --locked` |
| Probar el terminal, solo si lo tocas | `backend/terminal/compilar.sh cargo test --locked --release` |
| Empaquetar `Brida.app` | `env CONFIG=release FIRMA=adhoc BUNDLE_ID=dev.swon.brida sh App/empaquetar.sh` |

El paquete queda en `$BRIDA_BUILDS/Brida.app`. Con `FIRMA=adhoc` no hace falta ninguna cuenta de Apple.

Algunas pruebas necesitan un modelo o un motor instalado y se omiten solas si no lo encuentran.

## Antes de proponer un cambio

1. Añade una prueba que falle sin tu cambio.
2. Ejecuta las pruebas de lo que has tocado y estas comprobaciones:

   ```sh
   bash scripts/ci-pasos.sh codigo .
   bash scripts/ci-pasos.sh portabilidad .
   bash scripts/ci-pasos.sh contratos .
   bash scripts/ci-pasos.sh licencias .
   ```

3. Explica en la propuesta qué problema resuelve y cómo lo has comprobado. Si cambia una pantalla, adjunta
   una captura en claro y otra en oscuro.

Ten en cuenta:

- **Textos:** todo lo que se lee en la app va en los catálogos `.xcstrings`, en español, inglés y chino
  simplificado. El servicio escribe en español y su traducción va en `backend/gestor_modelos/frases/`. Los
  términos están en el [glosario](docs/GLOSARIO-IDIOMAS.md). Si no dominas los tres, dilo en la propuesta.
- **Diseño:** colores, tipografía y componentes salen del [lenguaje visual](docs/DESIGN.md).
- **App y servicio:** si cambias lo que se dicen entre sí, actualiza los
  [contratos](docs/CONTRATOS.md).
- **Dependencias nuevas:** tienen que llevar una licencia compatible con Apache-2.0. Si no la publica un gestor de
  paquetes, declárala en `App/licencias/declarados.json`. Después regenera el inventario. Los paquetes de Python que lee
  los dejó `App/python/preparar.sh` en su caché; lo que falte lo descarga, y tarda un par de minutos:

  ```sh
  python3 App/scripts/licencias.py generar --ruedas ~/Library/Caches/Brida/empaquetado/ruedas --crates "$BRIDA_DATA_ROOT/crates"
  ```

  La integración continua rechaza una dependencia sin entrada o con un aviso de seguridad abierto.
- **Datos:** no incluyas rutas personales, credenciales, modelos descargados ni resultados generados.

Las contribuciones se distribuyen bajo Apache-2.0 ([LICENSE](LICENSE)). Un fallo de seguridad no va en una
propuesta ni en una incidencia: sigue [Seguridad](SECURITY.es.md). Para preparar una publicación, lee
[Publicar una versión](docs/PUBLICAR.md).

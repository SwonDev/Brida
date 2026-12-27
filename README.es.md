<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/marca-oscuro.svg">
  <img alt="Brida" src=".github/imagenes/marca-claro.svg" width="220">
</picture>

**Modelos de IA que se ejecutan en tu Mac: conversar, crear imágenes, vídeo, voz, música y 3D, y usarlos desde otros programas.**

**[Descargar Brida](https://github.com/SwonDev/Brida/releases/latest)** · Mac con Apple Silicon · macOS 27 o posterior · gratis y de código abierto (Apache-2.0)<br>
Todavía sin notarizar por Apple: [un ajuste, una sola vez, al abrirla](#instalar)

[English](README.md) · **Español** · [简体中文](README.zh-Hans.md)

</div>

<picture>
  <source media="(prefers-reduced-motion: reduce) and (prefers-color-scheme: dark)" srcset=".github/imagenes/inventario-es-oscuro.webp">
  <source media="(prefers-reduced-motion: reduce)" srcset=".github/imagenes/inventario-es-claro.webp">
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/recorrido-es-oscuro.webp">
  <img alt="Recorrido por Brida: el inventario de modelos, la búsqueda en Hugging Face, la Galería, los documentos y los motores" src=".github/imagenes/recorrido-es-claro.webp" width="100%">
</picture>

Brida elige la versión de cada modelo que cabe en tu memoria e instala el motor que lo ejecuta. Tus conversaciones,
documentos y resultados se quedan en tu Mac, y no hace falta ninguna cuenta.

## Qué puedes hacer

### Saber qué cabe antes de descargar

Busca en Hugging Face y Civitai. Cada resultado dice cuánto ocupa y si cabe en la memoria de tu Mac; la ficha, además,
con qué licencia se publica y qué archivos lo componen. Las descargas se reanudan tras un corte y se comprueban con su
huella SHA-256 si quien publica el archivo la da.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/explorador-es-oscuro.webp">
  <img alt="Búsqueda en Hugging Face: siete modelos con su tamaño y si caben en este Mac" src=".github/imagenes/explorador-es-claro.webp" width="100%">
</picture>

### 41 motores, 32 instalables desde Brida

Un motor es el programa que ejecuta un modelo. Brida conoce 41 motores para texto, imagen, vídeo, voz, música, 3D y
búsqueda por significado. Puede instalar 32: entre ellos, llama.cpp, Ollama, oMLX y vllm-mlx para texto, ComfyUI, MFLUX y
stable-diffusion.cpp para imagen, y MLX-Audio para voz. Si ya tienes alguno, lo reutiliza. Cada versión nueva se prueba antes y, si falla, vuelve la anterior. Alguno es experimental, como llama.blood: se puede instalar, pero su versión actual todavía no sirve para conversar.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/motores-es-oscuro.webp">
  <img alt="Catálogo de motores con lo que hace cada uno, su estado y su versión" src=".github/imagenes/motores-es-claro.webp" width="100%">
</picture>

Brida mide cada modelo con cada motor en tu Mac: cuánto tarda la primera respuesta, a qué velocidad escribe y cuánta
memoria usa. Con esos datos elige cuál usar, y te enseña por qué.

### Trabajar con tus archivos

Elige una carpeta y un modelo tuyo, di qué quieres y míralo hacerse, sin salir de Brida. Te pregunta antes de
cambiar un archivo o ejecutar algo, y sigue aunque cierres la app: al volver lo encuentras donde iba.

### Varias tareas a la vez

Pide varias cosas sobre la misma carpeta y cada una trabaja en una copia aparte: tu carpeta no cambia hasta que decides.
Brida las pone en cola según la memoria del Mac, pasa las pruebas al acabar y revisa los cambios otro modelo o, si no cabe al lado, el mismo en otra conversación. Los revisas
línea a línea, comentas lo que quieres cambiar y llevas a tu carpeta lo que apruebas, con opción de deshacer. Si ya tienes
Claude Code o Codex instalados y con tu sesión abierta, también puedes dar la tarea a uno de ellos: el trabajo sale a
Internet con tu cuenta y gasta tu plan. Y si el encargo es grande, Brida te propone cómo repartirlo en varias tareas.

### Crear imagen, vídeo, voz, música y 3D

El Estudio genera en tu Mac, con una cola de trabajos. La Galería guarda cada resultado con el modelo, la semilla y los
ajustes que lo produjeron, y lo encuentra por lo que muestra, no solo por su nombre.

Para crear vídeo hace falta un Mac con 48 GB de memoria o más. Lo demás depende de la memoria del tuyo: Brida dice antes
de descargar qué funciona en él.

En 3D, además, tus modelos de texto construyen objetos por piezas a partir de una descripción o, si ven imágenes, de
hasta cinco fotos. Brida revisa cada versión, se queda con la mejor, la cambia cuando se lo pides y la saca en GLB, USDZ,
STL o STEP, entre otros.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/galeria-es-oscuro.webp">
  <img alt="Galería con nueve imágenes, cada una con el modelo y la fecha" src=".github/imagenes/galeria-es-claro.webp" width="100%">
</picture>

### Preguntar a tus documentos

Pregunta sobre carpetas, archivos y páginas web. Cada respuesta cita el archivo y la línea de donde sale.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/documentos-es-oscuro.webp">
  <img alt="Una pregunta sobre la garantía de una lavadora, con la respuesta y los dos archivos que cita" src=".github/imagenes/documentos-es-claro.webp" width="100%">
</picture>

### Pedírselo al Asistente

El Asistente maneja Brida: consulta qué modelos hay encendidos, crea una imagen o diagnostica un fallo. Te pide permiso
antes de cambiar o borrar lo tuyo, salir del Mac o gastar dinero.

Pulsa **Hablar** y pídeselo de viva voz: escucha y contesta en tu Mac, con las mismas herramientas, y te pregunta antes de
lo delicado. La voz entera de SherryOmni pide un Mac de 48 GB de memoria o más; con menos, escucha el dictado y contesta
tu modelo.

### Usar tus modelos desde otros programas

Brida conecta con tus modelos los programas de chat y desarrollo que ya tienes, como Claude Code o Codex, y ofrece una
dirección local compatible con OpenAI, Anthropic y Ollama, además de un servidor MCP.

Para usarla desde tu código, enciende **API local unificada** en **Motores → Servidores**. La primera orden da los nombres de
tus modelos; pon uno en lugar de `MODEL` en la segunda:

```sh
curl http://127.0.0.1:8920/v1/models
curl http://127.0.0.1:8920/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"model": "MODEL", "messages": [{"role": "user", "content": "2 + 2"}]}'
```

Si el puerto 8920 está ocupado, Brida usa el siguiente libre y ese panel dice cuál.

### Cuidar el Mac desde la barra de menús

El icono de Brida en la barra de menús lleva dieciséis utilidades: portapapeles, ventanas, volumen de cada app, grabar la
pantalla, limpieza, monitor del sistema y más. Vienen apagadas; enciendes las que vayas a usar y las demás no gastan nada.

### Ponerla a tu gusto

Quince estilos, en claro y en oscuro, con cristal ajustable. Letra, iconos y fondo se combinan por separado.

<picture>
  <source media="(prefers-reduced-motion: reduce) and (prefers-color-scheme: dark)" srcset=".github/imagenes/estilo_tinta-es-oscuro.webp">
  <source media="(prefers-reduced-motion: reduce)" srcset=".github/imagenes/estilo_tinta-es-claro.webp">
  <source media="(prefers-color-scheme: dark)" srcset=".github/imagenes/estilos-es-oscuro.webp">
  <img alt="El inventario de Brida en cuatro estilos: Vidrio, Tinta, Azulejo e Invernadero" src=".github/imagenes/estilos-es-claro.webp" width="100%">
</picture>

Las capturas llevan datos de demostración, y las imágenes de la Galería no las hicieron los modelos que figuran al lado.

## Instalar

| Necesitas | |
| --- | --- |
| Mac | Con Apple Silicon. Los Mac con Intel no son compatibles |
| Sistema | macOS 27 o posterior: es el único en el que se compila y se prueba |
| Memoria | 16 GB para conversar, crear imágenes y usar la voz; 48 GB para hablar con el Asistente con SherryOmni entera (con menos, escucha el dictado y contesta tu modelo); 24 GB para 3D a partir de una imagen, 32 GB para música y 48 GB para vídeo |
| Idiomas | Español, inglés y chino simplificado |

1. Descarga `Brida-<versión>.dmg` desde [Releases](https://github.com/SwonDev/Brida/releases/latest).
2. Ábrelo y arrastra **Brida** a **Aplicaciones**.
3. Abre **Brida**. Sale el aviso «No se ha abierto Brida». Pulsa **Aceptar**, no **Trasladar a la Papelera**.
4. Ve a **Ajustes del Sistema → Privacidad y seguridad** y baja hasta **Seguridad**. Junto a «Se ha bloqueado Brida para
   proteger tu Mac», pulsa **Abrir igualmente**. El botón está ahí durante una hora más o menos.
5. Escribe tu contraseña si te la pide y confirma en el último aviso con **Abrir** o **Abrir igualmente**.

El aviso sale porque Apple no ha revisado esta versión, no porque haya encontrado algo malo en ella: la revisión, que Apple llama
notarización, exige una cuenta de desarrollador de pago que el proyecto no tiene. Estos pasos son los que
[indica Apple](https://support.apple.com/es-es/102445) y se hacen una sola vez. Si antes quieres asegurarte de lo que has bajado,
[comprueba la descarga](docs/INSTALL.es.md#comprobar-la-descarga). Después, Brida solo se actualiza a versiones firmadas con la clave del
proyecto, que tu copia ya lleva dentro.

Al abrirla, **Puesta en marcha** te acompaña en tres pasos: uso, descarga y permisos. No se descarga ningún modelo hasta
que lo confirmas. La [guía de instalación](docs/INSTALL.es.md) lo cuenta todo con más detalle.

## Qué sale a Internet y cuándo

Los modelos se ejecutan en tu Mac. Brida no tiene servidores propios ni recoge datos de uso.

| Cuándo | Con quién habla | Qué envía |
| --- | --- | --- |
| Al buscar o descargar un modelo | Hugging Face o Civitai | Lo que buscas. Tu clave, solo si vinculas la cuenta |
| Sola, en segundo plano | GitHub, PyPI, Hugging Face, Civitai, OSV y las webs oficiales de algunas herramientas | Los nombres y las versiones de lo que tienes instalado, para buscar versiones nuevas y avisos de seguridad y renovar las recomendaciones |
| Si marcas **Internet** en el chat, que viene apagado | Un buscador: DuckDuckGo o, si no contesta, Exa, Parallel o Wikipedia; y, según de qué trate, GitHub, Hugging Face, Hacker News, Stack Overflow o arXiv. Si cuentan poco, también se abren las primeras páginas encontradas. Si pegas un enlace, solo esa página | El texto de tu pregunta y, si es muy corta, el de la anterior si también se buscó |
| Si una tarea usa Claude Code o Codex | El proveedor de esa cuenta | Lo que pide la tarea y los archivos que lee; el trabajo sale a Internet y gasta tu plan |
| Si una tarea pide Internet | Los dominios que le permitas | Solo lo que la tarea envía a ese dominio, después de que lo permitas |

Dos cosas que hace sola y conviene saber: conecta a tus modelos los programas compatibles que encuentra, y añade a
Spotlight los nombres de tus modelos, LoRA y generaciones y el título de tus conversaciones, nunca lo que escribes en ellas.
Un programa se desconecta en **Programas**, y las conversaciones se quitan en **Ajustes → Spotlight**; lo demás sale del índice
cuando lo borras de Brida. El detalle, destino por destino, está en [Privacidad](docs/PRIVACY.es.md).

## Dónde guarda las cosas y cómo se quita

| Qué | Dónde |
| --- | --- |
| Modelos y resultados | La carpeta que elijas en **Puesta en marcha**; se cambia en **Ajustes → Almacenamiento** |
| Conversaciones, proyectos y ajustes | `~/Library/Application Support/Brida` y `~/.config/brida/` |
| Motores que instala Brida | `~/AI/runtimes` |
| Lo que trabaja con la ventana cerrada | `~/Library/LaunchAgents` y `~/Applications/Acceso almacenamiento.app` |
| Copias de las tareas de **Trabajar** | En la carpeta `agentes/` del estado de Brida; las descartadas se borran solas a los 30 días y, en las ya llevadas, sus archivos se quitan a los 30 días y los guardados se borran 30 días después |
| Claves de Hugging Face y Civitai | El llavero de macOS |

Para quitarla, pulsa antes **Preparar la desinstalación** en **Ajustes → Tareas en segundo plano**: retira lo que dejó en
macOS. Después, mueve la app a la Papelera. Tus modelos no se borran con ella. La lista completa de lo que puedes eliminar
está en [Desinstalar por completo](docs/INSTALL.es.md#desinstalar-por-completo).

## Límites conocidos

- Las configuraciones de 16 y 32 GB solo se han probado en simulación, no en equipos reales.
- Al no llevar un certificado de Apple, esta versión no ofrece sus acciones en **Atajos**, y en Spotlight pueden faltar
  resultados.
- No se ha comprobado en un Mac recién estrenado que macOS registre el widget y la extensión de Compartir, ni que la barra de
  menús se abra al iniciar sesión. **Ajustes → Tareas en segundo plano** dice si está preparada.
- Algunos motores tienen avisos de seguridad sin versión corregida. Están en [Seguridad](SECURITY.es.md), con lo que Brida
  usa de cada uno. Con uzu o Magnitude en marcha, una página web preparada para ello podría ponerlos a trabajar.
- Los puentes para otros programas no piden clave dentro del Mac: cualquier programa de este Mac puede usar los modelos mientras están encendidos.
- llama.blood es experimental: se puede instalar, pero su versión actual todavía no sirve para conversar: no tiene servidor y solo abre Llama 3.2 de 1B y 3B. Brida avisará cuando una versión nueva sirva para tus modelos.

## Cómo encaja

```mermaid
flowchart LR
  App["App, barra de menús y widget"] --> Backend["Servicio local"]
  Otras["Editores y agentes"] -->|"API de OpenAI, Anthropic u Ollama"| Api["API en 127.0.0.1"]
  Otras -->|MCP| Backend
  Api --> Motores
  Backend --> Motores["Motores: llama.cpp, MLX, ComfyUI…"]
  Motores --> Modelos["Tu biblioteca de modelos"]
  Backend -.->|"al buscar, descargar o actualizar"| Red["Hugging Face, Civitai, GitHub y OSV"]
```

De fábrica, la API solo acepta conexiones de este Mac.

## Compilar desde el código

Con macOS 27, Xcode 27, Rust instalado con [rustup](https://rustup.rs) y conexión a Internet. La primera vez descarga el
Python y las dependencias que viajan dentro de la app, comprobados con su SHA-256:

```sh
git clone https://github.com/SwonDev/Brida.git
cd Brida
env CONFIG=release FIRMA=adhoc BUNDLE_ID=dev.swon.brida sh App/empaquetar.sh
open builds/Brida.app
```

## Documentación

| Documento | Para qué |
| --- | --- |
| [Manual](docs/MANUAL.es.md) | Usar la app, sección a sección |
| [Instalación](docs/INSTALL.es.md) | Instalar, actualizar y desinstalar |
| [Privacidad](docs/PRIVACY.es.md) | Qué se guarda y qué sale a la red |
| [Seguridad](SECURITY.es.md) | Avisar de un fallo de seguridad y cómo se comprueban las actualizaciones |
| [Contribuir](CONTRIBUTING.es.md) | Compilar, probar y proponer cambios |
| [Cambios](CHANGELOG.es.md) | Qué trae cada versión |

¿Algo no funciona? [Cuéntalo aquí](https://github.com/SwonDev/Brida/issues/new/choose), en español, inglés o chino. Se aceptan propuestas de
código; si el cambio es grande, [abre antes una propuesta](https://github.com/SwonDev/Brida/issues/new/choose) y lo hablamos.

## Licencia

Brida se distribuye bajo [Apache-2.0](LICENSE). Los componentes que incluye conservan la suya: están en **Acerca de
Brida** y en el archivo `LICENCIAS-DE-TERCEROS.txt` que lleva la app. Los modelos y motores que descargas tienen sus
propias condiciones, que Brida muestra antes de descargarlos. Algunos, como ComfyUI o Sculta, llevan la GPL: no viajan en
la app, sino que Brida los descarga aparte, de su publicación oficial. Están en [NOTICE](NOTICE).

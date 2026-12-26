# Instalar Brida

[English](INSTALL.md) · **Español** · [简体中文](INSTALL.zh-Hans.md)

## Requisitos

| Requisito | Detalle |
| --- | --- |
| Sistema | macOS 27.0 o posterior: es el único en el que se compila y se prueba |
| Mac | Apple Silicon. Los Mac con Intel no son compatibles |
| Memoria | Desde 16 GB: conversar, entender y crear imágenes, voz y transcribir. Desde 24 GB, también 3D a partir de una imagen; desde 32 GB, música; desde 48 GB, vídeo |

Las configuraciones de 16 y 32 GB solo se han probado en simulación, no en equipos reales.

No necesitas Python ni git: Brida lleva los suyos o los descarga comprobados.
Homebrew solo hace falta para instalar desde **Programas** los que se distribuyen
con él, como Claude Code. Al abrirla por primera vez, **Puesta en marcha** te acompaña en
tres pasos: uso, descarga y permisos. En el de descarga eliges dónde guardar los modelos con
**Cambiar carpeta…**.

- **FFmpeg y Bun.** Si faltan, **Motores** ofrece un botón para instalarlos.
- **Herramientas de desarrollo de Apple.** Solo las piden los motores que se
  compilan en tu Mac. Brida abre el instalador de macOS y tú aceptas su licencia.

## Descargar

1. Descarga `Brida-<versión>.dmg` desde [Releases de Brida](https://github.com/SwonDev/Brida/releases), que es el único sitio donde se publica.
2. Ábrelo y arrastra **Brida** a **Aplicaciones** (`/Applications/`, o `~/Applications/` en tu carpeta personal). No la uses
   desde el dmg ni desde Descargas: macOS la abre entonces desde una ruta temporal.

## Primera apertura

La primera vez, macOS no la abre y te avisa. Es porque Apple no ha revisado esta versión, no porque haya encontrado algo malo en
ella: esa revisión, la notarización, exige una cuenta de desarrollador de pago que el proyecto no tiene. Se abre así, una sola vez:

1. Abre **Brida** desde **Aplicaciones**. Sale «No se ha abierto Brida», con el texto «Apple no ha podido verificar que Brida no
   contenga software malicioso que pueda dañar tu Mac o comprometer tu privacidad». Pulsa **Aceptar**, no **Trasladar a la Papelera**.
2. Abre **Ajustes del Sistema → Privacidad y seguridad** y baja hasta **Seguridad**.
3. Junto a «Se ha bloqueado Brida para proteger tu Mac», pulsa **Abrir igualmente**. Escribe tu contraseña o usa Touch ID
   si te lo pide.
4. Sale un último aviso, «¿Abrir Brida?». Confirma con **Abrir** o **Abrir igualmente**. Brida se abre y macOS la recuerda.

> [!NOTE]
> **Abrir igualmente** aparece solo después del primer intento y está disponible durante aproximadamente una hora. Si no lo ves,
> abre Brida otra vez. Son los pasos de Apple:
> [Abrir una app para Mac de un desarrollador desconocido](https://support.apple.com/es-es/guide/mac-help/mh40616/mac)
> y [Abrir apps de forma segura en el Mac](https://support.apple.com/es-es/102445).

En **Permisos**, el último paso de **Puesta en marcha**, puedes dejar que el Asistente maneje otras apps. macOS lo llama
«Control de dispositivos y acceso a datos» y, desde macOS 27.3, «Anulación de las protecciones del sistema y las apps». En esa
versión Brida no aparece sola en la lista: pulsa **+**, elígela y decide si puede manejar solo algunas apps o todas.
Es optativo, y lo demás funciona sin él.

## Comprobar la descarga

No hace falta para usar Brida. Sirve para saber si lo que has bajado es lo que se publicó. En los dos casos se usa **Terminal**.

**La huella del dmg.** Descarga también `SHA256SUMS`, déjalo en la misma carpeta que el dmg, ve a ella y ejecuta:

```sh
shasum -a 256 -c SHA256SUMS --ignore-missing
```

Tiene que salir `OK` junto al dmg. Si no, bórralo y descárgalo otra vez.

**La firma de la app.** Con Brida ya en **Aplicaciones**, la primera orden comprueba que nadie la ha cambiado desde que se firmó y
la segunda dice con qué certificado:

```sh
codesign --verify --deep --strict --verbose=2 /Applications/Brida.app
codesign --display --requirements - /Applications/Brida.app
```

La primera acaba en `satisfies its Designated Requirement`. En la segunda, lo que sale detrás de `certificate leaf` es la huella del
certificado del proyecto. Es la misma en todas las versiones y está en las notas de cada una.

> [!WARNING]
> `SHA256SUMS` y las notas se publican en el mismo sitio que la app. Detectan una descarga dañada o cambiada por el camino, pero no
> demuestran nada si alguien se hace con el repositorio. Las actualizaciones siguientes sí van firmadas con una clave
> que tu copia ya lleva dentro: [Actualizador firmado](../SECURITY.es.md#actualizador-firmado).

## Compilar tu propia Brida

`App/empaquetar.sh` firma con la identidad que elijas y la deja anotada dentro
de la app. Brida comprueba sus confirmaciones con esa identidad, sea cual sea:

| `FIRMA` | Identidad | Dónde guarda sus claves |
| --- | --- | --- |
| `equipo` | Tu certificado Apple Development. Con varios equipos, elige uno con `BRIDA_EQUIPO` | Llavero y Secure Enclave |
| `estable` | Un certificado local de firma de código | Llavero y Secure Enclave |
| `proyecto` | El certificado propio con el que se publica Brida sin cuenta de Apple ([Publicar una versión](PUBLICAR.md)) | Archivos privados de tu carpeta personal |
| `adhoc` | Ninguna; no hace falta cuenta de Apple | Archivos privados de tu carpeta personal |

Las confirmaciones sirven igual en todos los casos. Con `proyecto` y `adhoc` la garantía es
menor: un programa que se ejecute con tu usuario puede leer esas claves.
**Ajustes → Privacidad** lo indica. Una app sin certificado de Apple nunca vale por una que lo
lleva: guardan sus claves por separado.

Una Brida firmada con certificado solo confirma acciones desde **Aplicaciones**.

### Qué cambia sin certificado de Apple

Una Brida sin él funciona entera. macOS reconoce a la que se publica (`FIRMA=proyecto`) por el
certificado del proyecto, que es el mismo en todas las versiones. A una `FIRMA=adhoc` la identifica por
la huella de su ejecutable (`cdhash`), que cambia con cada una. Por eso:

- **Confirmaciones y Asistente.** Las claves se guardan en archivos privados de tu cuenta
  (`~/Library/Application Support/Brida/seguridad/claves-locales` y
  `~/.local/state/modelos-motores/firma-local`), no en el Llavero ni en el Secure Enclave.
  Las confirmaciones funcionan igual, pero otro programa de tu cuenta podría leerlas.
  **Ajustes → Privacidad** lo explica dentro de la app.
- **Permisos de macOS.** Micrófono, grabación de pantalla y control de otras apps se atan a esa identidad.
  La publicada los conserva al actualizarse. Con `adhoc`, macOS los retira en cada versión: Brida te
  dice antes cuáles y después los renueva con **Renovar permisos**. Ninguna activa el *hardened
  runtime*, que sin Team ID rechazaría los frameworks propios.
- **«Acceso almacenamiento».** Brida no usa el auxiliar firmado del equipo: crea el suyo
  en `~/Applications/Acceso almacenamiento.app` y lo firma ad hoc en tu Mac. Si lo borras o
  sustituyes, hay que darle otra vez el permiso de volúmenes. Ese auxiliar confía en la
  carpeta de la app y no comprueba su firma, así que el vigilante no avisa si se cambian
  los archivos de Brida.
- **Compartir, widget y barra.** Viajan dentro de la app; la extensión usa el App Group
  `group.<identificador>` (sin prefijo de equipo) y el widget guarda su instantánea en su
  contenedor. Sin Team ID no se incrustan los metadatos de App Intents: las acciones
  de Atajos no están disponibles y en Spotlight pueden faltar resultados. La barra se abre al arrancar
  Brida. Para que se abra también al iniciar sesión, Brida pide a macOS que la registre y, si la rechaza por su firma,
  deja un agente propio en `~/Library/LaunchAgents/`. **Ajustes → Tareas en segundo plano** dice si está preparada y permite
  apagarlo. No se ha comprobado en un Mac limpio cuál de las dos vías se usa, ni si macOS registra la extensión y el widget.
- **Actualizaciones.** Siempre hace falta la firma Ed25519 del proyecto. Con ella, una copia ad hoc
  acepta la siguiente, lleve o no certificado, y la publicada con el certificado del proyecto acepta otra con
  el mismo o con un Developer ID de Apple. Una copia con certificado nunca acepta una que no lo lleve.

## Actualizar

Una Brida descargada de Releases se actualiza sola: baja la versión nueva en segundo plano, comprueba que
la ha firmado el proyecto y la instala cuando no la estés usando. Si no se abre, vuelve la anterior. Para decidir
tú cada vez, apaga **Actualizar Brida automáticamente** en **Ajustes → Actualización de Brida**.

Brida tiene que estar en `/Applications/` o en `~/Applications/`, y tu cuenta tiene que poder escribir ahí. Si tu cuenta no es de administrador, usa la de tu carpeta personal: desde `/Applications/` funciona, pero no puede actualizarse, y el panel te lo dice.

Si el panel dice **Compilada en este equipo**, tu copia no viene de una
publicación: vuelve a compilarla, o instala la de Releases.

## Desinstalar por completo

### Antes de borrar la app

1. En **Motores → Servidores**, detén cada servidor que arrancaste. En la ficha
   de cada uno, en **Encender solo**, desactiva **Encender al iniciar sesión
   y si se cierra** y confirma el aviso. Detén también la API local
   unificada y confirma la retirada de su LaunchAgent.
2. En **Programas**, pulsa **Desconectar** en cada programa que lo tenga. Quita de su
   configuración lo que añadió Brida. En Codex, Claude Code, Hermes Agent y OpenClaw
   borra la carpeta aparte con la que Brida los abría, **también las conversaciones
   que tuviste ahí**; tu programa de siempre no cambia. Los que no tienen ese botón,
   como OMP, MiniMax Code o Gentle Shell, conservan los modelos de Brida en su lista;
   puedes quitarlos desde cada uno.
3. En **X**, pulsa **Cerrar sesión de X**. Borra la sesión, las cookies y la
   caché del navegador integrado.
4. En **Cuentas** (barra lateral, grupo **Cuenta**), abre **Más** en Hugging Face y
   en Civitai y elige **Desvincular**. Así se quitan sus claves del Llavero. Si
   además llevas una clave en `~/.config/brida/claves.env`, bórrala de ese archivo
   con tu editor: Brida lo lee si no encuentra la del Llavero y nunca lo modifica.
5. En **Descargas**, abre **Ajustes de descarga** y pulsa **Quitar** en la credencial
   del proxy, si la guardaste.
6. En **Ajustes → Spotlight**, desactiva **Incluir las conversaciones del
   Asistente**. Se retiran las ya indexadas.
7. En **Ajustes → Tareas en segundo plano**, pulsa **Preparar la
   desinstalación**. Quita de macOS todas las tareas que Brida registró: el
   gestor de motores, el vigilante, la búsqueda de versiones, la API local y los
   servidores con arranque automático. También quita lo que abre la barra de menús al iniciar
   sesión y la cierra. Los modelos y los datos no se tocan. Si el
   portapapeles de la barra tiene algo guardado, puedes activar **Borrar también
   el historial del portapapeles**: se borra del todo, con su clave. Si un modelo
   está respondiendo, Brida te avisa y te pide confirmación.
8. Lee el identificador de la app, que usarás después:

   ```sh
   defaults read /Applications/Brida.app/Contents/Info CFBundleIdentifier
   ```

   Si la tienes en las Aplicaciones de tu carpeta personal, escribe `~/Applications/`
   en lugar de `/Applications/`.

9. Cierra Brida y mueve `Brida.app` a la Papelera.

### Después de borrar la app

Revisa y elimina solo lo que quieras perder.

Algunos nombres no dicen «Brida»: `gestor-modelos-app` es como se llamó el proyecto al
principio, y `modelos-locales` y `modelos-motores` son su servicio local. Se conservan para
no perder ajustes ni permisos al actualizar.

| Ubicación | Contenido |
| --- | --- |
| `~/Library/LaunchAgents/dev.brida.unificada.plist` | Arranque de la API local en `127.0.0.1:8920` (o el primer puerto libre hasta `8929`). Quítalo si sigue presente |
| `~/Library/LaunchAgents/<identificador-de-Brida>.abrir-barra.plist` | Abre la barra de menús al iniciar sesión, si macOS no registró su elemento de inicio. Quítalo si sigue presente |
| Otros `.plist` de `~/Library/LaunchAgents/` | Solo si te saltaste el paso 7. Los de Brida empiezan por `ai.gestor-modelos-app.`; una instalación antigua puede haber usado otro prefijo. Abre cada uno y comprueba que apunta a una ruta de Brida antes de quitarlo |
| `~/Applications/Acceso almacenamiento.app` | Auxiliar que da a las tareas en segundo plano de Brida acceso a los discos que autorizaste. No abre ningún otro programa |
| `~/.config/modelos-locales/servicios` | Registros y definiciones de esos servidores |
| `~/.config/modelos-locales/agentes-retirados.json`, `agentes-por-reponer.json`, `agentes-pendientes.json`, `agentes-almacen.json` y `paradas-deliberadas.json` | Qué tareas en segundo plano retiraste o detuviste, cómo estaban para poder devolverlas, cuáles quedaron por actualizar y con qué carpetas arrancaron. Si vuelves a instalar Brida tras el paso 7, registra sus tareas aunque estos archivos sigan ahí y devuelve los servicios que tenías; si no los quieres, borra antes `agentes-por-reponer.json` |
| `~/.gestor-modelos-app` y `~/.minimax/modelos-locales*.json` | Ajustes de cada modelo y catálogo de modelos e imagen. `~/.minimax` también es la carpeta de MiniMax Code: no la borres entera si lo usas |
| `~/.minimax/mcode-*`, `~/.omp/modelos-servidor*` y `~/.gentle-shell/modelos-servidor*` | Registros y archivos de trabajo del gestor que reparte los modelos. Lo demás de esas carpetas es de cada programa |
| `~/Library/Logs/Brida/` | Registro de la API local |
| `~/Library/Application Support/Brida` | Datos de la app. Si elegiste otro disco, la carpeta `Brida/Datos` de ese disco |
| `~/.local/state/modelos-motores` | Siempre: la auditoría y las confirmaciones del servidor MCP (`asistente-auditoria.jsonl` con sus copias `.1` a `.5`, y `asistente/confirmaciones/`), los secretos locales y los enlaces de compatibilidad. Si el estado del servicio vive aquí, también sus trabajos, registros y la memoria del Asistente |
| `~/.local/state/modelos-motores.heredado` | Copia del estado público que había en tu carpeta personal antes de migrar al disco. Es un respaldo: si la quitas, pierdes ese respaldo, no el estado activo |
| La carpeta `estado` que declaraste en `raices.json`, o `estado/modelos-motores` dentro de la carpeta `AI` de tu biblioteca | Estado público del servicio: trabajos, registros y memoria del Asistente. Brida la usa si la declaraste, si la migración al disco ya terminó o si tu carpeta personal no tiene estado público en `~/.local/state/modelos-motores` |
| `~/.local/state/brida-migracion.json` | Registro de migración del estado |
| `~/.config/brida/claves.env` | Solo existe si lo creaste tú para darle a Brida tus claves de Hugging Face o Civitai. Brida no lo escribe; bórralo si ya no lo usas |
| `~/.config/brida/` | Raíces (`raices.json`), elección de discos, perfiles de los programas y las utilidades de la barra, con lo que guarda el portapapeles. También `claves-respaldo.json` y `apps-que-liberan.json`, si los escribiste tú |
| `~/Library/Preferences/<identificador-de-Brida>.plist` | Preferencias. El identificador es el que leíste en el paso 8 |
| `~/Library/Containers/<identificador-de-Brida>.BridaWidget/` | Instantánea que muestra el widget |
| `Tern.app`, en Aplicaciones, y `~/Library/Application Support/Tern` | El terminal Tern, con sus ajustes y el OMP que mantiene. Quitar Brida no lo borra: es una app aparte, que puedes seguir usando |
| `~/.local/bin/omp` y `~/.omp` | OMP, si no lo mantiene Tern, y su configuración con tus conversaciones. Quitar Brida tampoco lo borra |
| `~/AI/runtimes/` | Motores, su Python, FFmpeg y Bun que instaló Brida, por omisión |

### Claves de firma en el Llavero

Si usaste una Brida firmada con un certificado de Apple, el Llavero de macOS puede conservar hasta tres
elementos. Son claves locales que firman las confirmaciones de acciones y las
decisiones del Asistente. La app permite rotar la clave de las confirmaciones,
pero no retirarla del Llavero, y **Restablecer Brida** tampoco las toca. No son la clave pública del
actualizador.

| Servicio | Cuenta |
| --- | --- |
| `ai.gestor-modelos-app.brida.confirmacion-firmada.v1` | `activa` y `pendiente` |
| `ai.gestor-modelos-app.brida.decision-ed25519.v1` | `decision-ed25519-v1` |

Borra los que existan, con **Acceso a Llaveros** (busca `brida`) o con un comando
por elemento:

```sh
security delete-generic-password -s ai.gestor-modelos-app.brida.confirmacion-firmada.v1 -a activa
security delete-generic-password -s ai.gestor-modelos-app.brida.confirmacion-firmada.v1 -a pendiente
security delete-generic-password -s ai.gestor-modelos-app.brida.decision-ed25519.v1 -a decision-ed25519-v1
```

Una Brida sin él no usa el Llavero. Sus claves están en
`~/Library/Application Support/Brida/seguridad/claves-locales` y su registro en
`~/.local/state/modelos-motores/firma-local`. Borra las dos carpetas.

«The specified item could not be found in the keychain» significa que ese elemento no existía. macOS
puede pedirte la contraseña: cada elemento solo confía en el ejecutable de Brida.

### Biblioteca de trabajo

La biblioteca de trabajo (modelos, generaciones y cachés) se guarda aparte y no
se borra con la app. Revisa su ruta en **Ajustes → Almacenamiento** antes de
borrarla.

No borres `~/.config/modelos-locales/` entera sin mirarla. Brida escribe ahí
`rutas.env` al cambiar de disco y otras herramientas pueden usarla. Solo la
subcarpeta `servicios` es de Brida.

Lo que instalaste desde **Programas** lo gestionan `pnpm`, Homebrew o `uv`. Quítalo
con la herramienta que lo instaló.

Para saber qué guarda Brida, consulta [Privacidad](PRIVACY.es.md). Para las
comprobaciones de firma, consulta [Seguridad](../SECURITY.es.md).

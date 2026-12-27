# Privacidad

[English](PRIVACY.md) · **Español** · [简体中文](PRIVACY.zh-Hans.md)

Brida ejecuta los modelos en motores locales, en tu Mac. No incorpora analítica
ni telemetría de uso propia.

| Se queda en tu Mac | Sale a la red |
| --- | --- |
| Tus chats, favoritos, proyectos, generaciones, modelos y registros | Las conexiones de la tabla siguiente |
| Las claves de Hugging Face y Civitai, en el Llavero de macOS; si no están ahí, en tu archivo de secretos, que Brida solo lee | Una herramienta de terceros que tú lances puede abrir otras conexiones |

Si llevas tus claves en `~/.config/brida/claves.env`, Brida lee de ahí
`HF_TOKEN`, `HUGGINGFACEHUB_API_TOKEN` o `CIVITAI_API_KEY` cuando el Llavero no
tiene la clave. Solo lee ese archivo: nunca lo escribe ni lo borra. Tiene que ser tuyo y
tener permisos `0600`. Si ya las guardas en otro sitio, dilo en
`~/.config/brida/claves-respaldo.json`: `{"archivo": "/ruta/a/tus/claves.env"}`.

## Conexiones de red

Estos son los destinos que Brida contacta por sí misma. Un motor o un programa de terceros puede tener los suyos.

| Destino | Para qué | Cuándo |
| --- | --- | --- |
| `huggingface.co` | Buscar fichas, descargar archivos, comprobar si un modelo instalado tiene una revisión nueva y elegir qué modelos recomendarte | Al explorar o pedir una descarga. La comprobación de revisiones, una vez al día en segundo plano con todo inactivo, o al pedirla. La lista de recomendados, cada 12 horas en segundo plano, o al pedirla: solo lee fichas públicas |
| El CDN de Hugging Face al que apunta una descarga | Servir el archivo tras una redirección HTTPS a una URL firmada | Solo al descargar de Hugging Face. Brida quita la cabecera `Authorization` cuando la redirección cambia de host, de puerto o de esquema: el CDN recibe la URL firmada, no tu token |
| `cdn-avatars.huggingface.co` | Mostrar avatares de autor | Al mostrar una ficha de Hugging Face |
| `civitai.com` | Consultar galerías, fichas, archivos y versiones nuevas de lo instalado | Al explorar o pedir una descarga. La comprobación de versiones, como la de Hugging Face |
| El almacenamiento al que Civitai redirige una descarga | Servir el archivo tras una redirección HTTPS a una dirección firmada | Solo al descargar de Civitai. La clave no viaja a ese destino |
| `image.civitai.com`, `imagecache.civitai.com` | Mostrar miniaturas y muestras | Al ver contenido de Civitai |
| `blobs-b2.civitai.com` | Servir una redirección de imágenes | Solo como destino de redirección |
| `huggingface.co`, `hf.co`, `auth.huggingface.co`; `civitai.com`, `auth.civitai.com`; y, al entrar con otra cuenta, `accounts.google.com`, `github.com`, `discord.com`, `discordapp.com` | Mostrar la página de licencia de un modelo dentro de Brida y, si hace falta, iniciar sesión en el proveedor | Solo al abrir la página de licencia de un modelo desde su ficha o su plan de descarga. Usa un perfil web propio por proveedor, separado de tu navegador, y solo admite esos hosts por HTTPS. Los enlaces a otros hosts piden confirmación y se abren en tu navegador |
| Espejo o proxy de Hugging Face | Pasar por ellos el tráfico de Hugging Face | Solo si los configuras en **Descargas**. Sin ellos, se usa `huggingface.co` |
| `api.github.com`, `github.com`, `codeload.github.com` y sus servidores de descarga | Consultar versiones, etiquetas, commits e incidencias de motores, y descargar su código o paquete. También baja la cadena que compila llama.blood, con su suma fijada; sus dependencias se descargan por HTTPS de los servidores que indica su proyecto | Al buscar, comprobar o instalar un motor, y en segundo plano con todo inactivo para mantener al día los que tienes, salvo los que fijes o desactives. Al instalar o actualizar llama.blood: se baja la cadena, sus dependencias se descargan encerradas por HTTPS, la compilación corre en tu Mac sin red y la cadena se borra al acabar. También al instalar el nodo de aceleración para Apple Silicon de ComfyUI, tras confirmarlo |
| `raw.githubusercontent.com`, `github.com` | Descargar las listas de bloqueo de publicidad y rastreadores (EasyList y EasyPrivacy), y el programa que las convierte (SafariConverterLib), que aplica el navegador de licencias | Al abrir una página de licencia en Brida, como mucho una vez cada 24 h |
| `api.github.com` | Descubrir motores nuevos y vigilar las novedades de Splash | Al abrir la sección de motores o pedir una actualización. El resultado se guarda 24 h y, a mano, se repite como mucho una vez por hora. Splash se consulta una vez al día |
| `api.github.com`, `github.com` y sus servidores de descarga | Buscar versiones nuevas de Brida y descargarlas. Solo viaja la petición, sin datos tuyos ni credenciales | Si tu copia viene de una publicación o indicaste un repositorio en **Ajustes → Actualización de Brida**: al iniciar Brida, una vez al día, al pulsar **Comprobar ahora** y, con la app cerrada, cada diez minutos mientras haya una versión a medio instalar o cada hora si algo la retiene. Una copia compilada por ti no consulta nada |
| La dirección del paquete que publica esa release | Descargar el paquete, su suma y su firma | En segundo plano al salir una versión nueva, salvo con datos reducidos o compartiendo la conexión de un teléfono. Con **Actualizar Brida automáticamente** apagado, solo cuando pulsas **Preparar la versión nueva**. Brida solo sigue direcciones `https`, también en las redirecciones |
| `pypi.org`, `files.pythonhosted.org` | Consultar versiones y descargar paquetes | Si el motor usa un paquete de PyPI. El nodo de aceleración para Apple Silicon descarga además dos ruedas fijadas, con SHA-256, desde `files.pythonhosted.org` |
| `argos-net.com`, `raw.githubusercontent.com`, `huggingface.co` | Descargar un paquete de traducción Argos, su índice fijado y los recursos de segmentación de Stanza que necesita | Solo al instalar un paquete con la orden `modelos-control traduccion instalar`, que va dentro de la app, y confirmar su licencia; después la traducción funciona sin red |
| `ffmpeg.org`, `git-scm.com`, `www.python.org` | Leer cuál es la última versión de FFmpeg, Git y Python. Solo viaja la petición de la página, sin datos tuyos | Al comprobar los componentes de Brida |
| `ziglang.org` | Descargar el compilador Zig, con su SHA-256 fijado | Solo al instalar o actualizar nanoattention, que se compila en tu Mac |
| `api.osv.dev` | Comprobar si un componente tiene avisos de seguridad. Viajan su nombre y su versión, sin datos tuyos | Al comprobar los componentes de Brida, y al instalar o actualizar un motor |
| `ffmpeg.martin-riedl.de` | Descargar `ffmpeg`, con su SHA-256 fijado | Al instalar los componentes base, si tu Mac no lo tiene |
| `nodejs.org`, `github.com` | Comprobar y actualizar los runtimes compartidos, como Node o uv | Al comprobar o actualizar runtimes, a mano o con la tarea periódica de mantenimiento |
| `api.github.com`, `github.com` y sus servidores de descarga | Descargar Sculta, el programa que monta los objetos 3D por piezas. Solo viaja la petición, sin datos tuyos | La primera vez que lo instalas desde el Estudio 3D, y al buscar o instalar una versión nueva. Al montar un objeto no usa Internet |
| `registry.npmjs.org` | Consultar la última versión estable del Cua Driver, el programa con el que el Asistente maneja otras apps, en su canal de npm. Solo viaja la petición de versión, sin datos tuyos ni credenciales | Solo al consultar, instalar o actualizar el Cua Driver, con la telemetría del driver apagada |
| `api.github.com`, `github.com` y sus servidores de descarga | Consultar la última versión de Tern y de OMP y descargarlos. Solo viaja la petición, sin datos tuyos ni credenciales | Al instalarlos: con el sí de la puesta en marcha, o con su botón en **Programas** o en **Ajustes → Terminal**. Después se actualizan ellos, con sus propias conexiones. Brida deja apagado el envío de fallos del Tern que instala |
| `github.com` | Descargar el artefacto y su firma del Cua Driver desde su release pública. Solo viaja la petición de descarga, sin datos tuyos ni credenciales | Solo al consultar, instalar o actualizar el Cua Driver, con la telemetría del driver apagada |
| `rekor.sigstore.dev` | Consultar la entrada del registro de transparencia que anotó la firma del Cua Driver. Solo viaja la consulta del índice, sin datos tuyos ni credenciales | Solo al consultar, instalar o actualizar el Cua Driver, con la telemetría del driver apagada |
| `tuf-repo-cdn.sigstore.dev` | Descargar la raíz de confianza de Sigstore (TUF) para verificar la firma del Cua Driver. Solo viaja la petición de metadatos, sin datos tuyos ni credenciales | Solo al verificar la firma del Cua Driver al instalar o actualizarlo |
| Los registros que usan `pnpm` (npm), Homebrew y `uv` (PyPI) | Instalar un programa | Solo si lo instalas desde **Programas** y confirmas el aviso «Se ejecutará…» |
| `formulae.brew.sh`, `ghcr.io` y los servidores de donde Homebrew descarga cada aplicación | Ver qué tiene versión nueva de lo que instalaste con Homebrew, cuánto ocupa y descargarlo. Viajan los nombres de lo que está pendiente, sin datos tuyos y con las estadísticas de Homebrew apagadas | Solo si enciendes **Actualizar apps** en la barra de menús, y solo al pulsar **Buscar actualizaciones**, al instalar o al abrir un instalador |
| El remoto Git de cada nodo de ComfyUI instalado, de cualquier host | Comprobar y actualizar el nodo | Al comprobar o actualizar nodos |
| `html.duckduckgo.com`, `mcp.exa.ai`, `mcp.parallel.ai`, `es.wikipedia.org`, `en.wikipedia.org`, `zh.wikipedia.org`, `api.github.com`, `huggingface.co`, `hn.algolia.com`, `api.stackexchange.com` y `export.arxiv.org` | Buscar en Internet desde el chat. Primero DuckDuckGo, cuya página de resultados se abre en un WebKit de tu Mac sin cookies y sin ejecutar su código. Si no contesta, Exa, Parallel y Wikipedia por orden, y el que ha fallado hace poco va al final; de Wikipedia, solo la de tu idioma. GitHub, Hugging Face, Hacker News, Stack Overflow y arXiv solo reciben palabras de la pregunta cuando trata de lo suyo. Si la pregunta lleva un enlace, se abre esa página y no se pregunta a ningún buscador. Viaja el texto de tu pregunta y, si es muy corta, el de la anterior si también se buscó; nunca los archivos, la memoria ni el resto de la conversación. Va sin cuenta, sin clave y sin nada que diga quién pregunta; cada buscador al que se pregunta ve la dirección IP de tu conexión. Si aceptaste la búsqueda cuando solo estaba Exa, se usa solo Exa hasta que aceptes el aviso nuevo, que aparece si Exa falla o al volver a encenderla | Solo si enciendes **Internet** en el cuadro del chat, que viene apagado, una vez por mensaje y otra cada vez que repites la respuesta. Si la conversación es de un proyecto o tiene archivos, memoria o un texto largo tuyo, Brida te enseña lo que va a enviar y pregunta antes. Con las herramientas de Brida, el Asistente también puede proponer una búsqueda suya, y se pregunta siempre, con el texto exacto |
| La página que lee el Asistente | Leer su texto y sus enlaces. La pide tu Mac directamente a ese sitio, sin intermediarios, sin cookies y sin cuenta; el sitio, y aquellos a los que redirija, ven la dirección IP de tu conexión. Solo se abren direcciones públicas. El texto queda en tu Mac para seguir leyéndolo sin volver a salir: vale 15 minutos, se guardan cuatro páginas como mucho y se borra al apagar **Internet** | Solo con **Internet** encendido, y se pregunta cada vez con la dirección exacta |
| Las primeras páginas encontradas al buscar en Internet, hasta tres | Leer su texto cuando el buscador cuenta poco. Solo viaja la petición de la página, sin cookies ni nada que diga quién pregunta; esa web ve la dirección IP de tu conexión. Brida valida cada redirección y rechaza las direcciones privadas, de bucle local y reservadas | Al buscar en Internet desde el chat, si has aceptado el aviso y no usas un proxy |
| Los dominios que permitas a una tarea de **Trabajar** | Descargar lo que la tarea necesita cuando le das paso a Internet. Brida no la deja ir a la red local ni al propio Mac | Solo si una tarea pide Internet y respondes **Dejar en esta tarea** o **Dejar en todo el proyecto**; si no contestas, se le dice que no. Lo que queda permitido se recuerda para esa tarea o para todo el proyecto |
| El proveedor de la cuenta de Claude Code o Codex | Atender el trabajo que le pides a ese programa. Brida no inicia sesión, no lee ni copia tus credenciales y no cambia de cuenta | Solo si eliges ese programa al crear una tarea o al abrir un programa en Trabajar. Ese trabajo sale a Internet con tu cuenta y gasta tu plan |
| Las páginas `http` o `https` que añades a una colección de documentos | Descargar su texto para el chat con documentos | Al crear o actualizar esa colección. Brida valida cada redirección y rechaza las direcciones privadas, de bucle local y reservadas |
| `x.com`, mediante `agent-reach` | Leer publicaciones públicas sobre modelos y motores nuevos cuando Brida no está abierta; si lo está, las lee con su navegador | Solo si ya tienes instalado y configurado `agent-reach`, un programa aparte que lee X con su propia sesión; Brida no lo instala ni lo configura. A petición, como máximo cada hora. En segundo plano, cada 6 h si todo está inactivo |
| `x.com`, en el navegador integrado | Cargar las páginas que abres. Con tu sesión, y solo para leer: recorrer tus marcadores, abrir una publicación guardada para completar su texto o su hilo, y buscar en X lo que pidas. No toca nada de tu cuenta. X puede limitar las cuentas que leen de forma automática; por eso Brida va despacio y hace como mucho 60 lecturas por hora, contando las que completan lo guardado y sin contar el recorrido de tus marcadores | Al usar la sección **X**; cuando se lo pides al Asistente; tras traer una vez tus marcadores, cada 6 h para añadir los nuevos (se apaga en el menú de la sección); y al leer novedades de X |
| `api.github.com`, `huggingface.co`, `hn.algolia.com`, `export.arxiv.org` y `x.com` | Buscar novedades de los temas que sigues, en **X → Descubrir**. Solo se envía el nombre de cada tema. Los temas salen de lo que guardas y se calculan en tu Mac | Viene apagado: empieza cuando pulsas **Buscar novedades**. Desde entonces, como mucho cada 12 h si Brida está inactiva, o al pulsar **Buscar novedades ahora**. Se apaga en **Cambiar temas…** |
| `pbs.twimg.com` | Mostrar la imagen de las publicaciones de X que guardas. Sin cookies ni sesión | Al ver la publicación en **X → Guardados**. Se guarda en la caché de miniaturas y se borra al quitar la publicación |
| `huggingface.co`, `api.github.com`, `civitai.com` y `export.arxiv.org` | Comprobar que existe el modelo, el programa o el artículo que enlaza una publicación guardada. Solo viaja su identificador | Una vez al guardarla. Si no responden, Brida vuelve a probar pasados diez minutos |
| Páginas que abres desde Brida: notas de versión, fichas, licencias (salvo la página de aceptación de un modelo, que se abre dentro de Brida; ver la fila del navegador de licencias) y enlaces de apoyo al autor | Mostrar su contenido | Solo cuando pulsas el enlace; las abre tu navegador. Brida limita los hosts de estos enlaces. La guía oficial de un programa se muestra como texto, para copiarla: Brida no la abre |
| `127.0.0.1:1234`, o el puerto que tengas en LM Studio | Consultar el servidor local de LM Studio | Al comprobar el servicio o su lista de modelos |
| `127.0.0.1:8737` | Servicio local de embeddings, opcional, que usan el chat con documentos, la búsqueda semántica y las imágenes similares | Al usar esas funciones. Si el servicio no responde, la función no está disponible |
| `127.0.0.1:8829` | Servicio local de embeddings multimodales, opcional, para el chat con documentos | Solo si usas ese modelo de embeddings y lo tienes en marcha |
| `127.0.0.1:8792`, o el que use el gestor de OMP | Gateway local de comparación: lista los modelos que sirve y atiende el chat del comparador | Al abrir el comparador de modelos o enviar una comparación |
| `127.0.0.1:8740` a `8759` | Servicios locales de voz y de chat con imagen. El puerto lo asigna el propio servicio y viaja en la dirección que devuelve | Mientras ese servicio está en marcha. El de voz en tiempo real usa un WebSocket en `127.0.0.1` |
| `127.0.0.1:8920`, o el primer puerto libre hasta `8929` | API local unificada de Brida | Solo si la activas en **Motores → Servidores** |
| `127.0.0.1:8790`, o uno libre de `8930` a `8949` si otro programa lo ocupa | Servidor de modelos local al que la API unificada reenvía las peticiones | Mientras la API unificada está activa |
| Tu red local, puerto `8929`, `8928` u `8927` | Recibir las peticiones de otros equipos de tu red a tus modelos, con clave y sin cifrar. Brida no llama a nadie: solo contesta | Solo si la abres en **Ajustes → Red local**, y hasta que la cierras |
| `127.0.0.1`, otros puertos | Servidores que Brida arranca o consulta: desde `8810` los modelos compartidos, desde `8830` los de imagen, uno libre de `20000` a `60999` para ComfyUI y `10100` para Magnitude | Mientras ese servidor está en marcha |
| MCP por `stdio` | Intercambiar herramientas con una app local configurada | Cuando esa app inicia el servidor MCP |
| El servidor de tu disco de datos, si es de red | Comprobar que responde antes de tocarlo: una conexión TCP a su puerto de compartición | Al usar ese disco. Solo el destino que tengas montado, con un plazo corto |
| Los servidores de los discos de red que elegiste | Comprobar que responden y volver a montarlos con la contraseña de tu Llavero | Cada 15 s mientras estén desconectados: una conexión TCP con un plazo de 1 s. Solo se montan en las redes donde ya los conectaste |

Las conexiones a `127.0.0.1` no salen de tu Mac. El servidor MCP usa entrada y
salida estándar y no abre ningún puerto. El chat directo con un modelo y la voz
en tiempo real solo usan direcciones de `127.0.0.1`. La dirección oficial de LM
Studio se muestra como dato, para copiarla; Brida no abre esa página.

La consulta de X con `agent-reach` usa la sesión dedicada que hayas configurado
para ese canal. Brida no lee ni guarda sus cookies. Solo conserva texto público,
recortado y saneado, junto con el enlace. El navegador integrado guarda su
propia sesión de X, separada de Safari y de otros navegadores. Solo lee si existe
la cookie de sesión, para saber si hace falta volver a entrar.

El navegador de licencias guarda su propia sesión y sus cookies en un perfil web
por proveedor, también separado de Safari y del navegador de X. Si pulsas
**Cerrar sesión y borrar datos del sitio** en la página de la licencia, se borran
las cookies y los datos web de ese proveedor; la cuenta vinculada al descargador
y sus credenciales no cambian.

Lo que guardas de X lo lee el modelo de texto que tengas encendido, siempre en tu
Mac, para resumirlo y anotar qué nombra. Brida no enciende un modelo para eso ni
visita los enlaces acortados de X (`t.co`). Las categorías se calculan en tu Mac, sin
modelo. Cuando le preguntas al Asistente desde esa sección, el modelo con el que
hablas recibe la publicación abierta o las primeras de la lista.

> [!NOTE]
> **Descargas verificadas.** Civitai exige un SHA-256 publicado. Hugging Face
> fija cada revisión a un commit y compara el SHA-256 cuando el proveedor lo
> publica para un archivo LFS. Los motores se verifican por SHA-256 o por commit
> fijado, según el tipo de publicación.

> [!WARNING]
> **Tokens.** Brida envía los tokens de Hugging Face y Civitai solo a sus hosts
> oficiales. No los envía a espejos ni a destinos de redirección, salvo que
> confirmes expresamente un espejo de confianza en **Descargas**
> (**Confiar en este espejo para el token**). Con esa opción, el espejo recibe tu
> token.

El descargador de Hugging Face desactiva su telemetría. Los motores y programas
de terceros pueden tener ajustes separados.

## Proveedores externos

Brida conecta los programas a direcciones locales. La app no envía lo que escribes por su
cuenta a un proveedor de inferencia remoto. Si configuras un programa externo con
un proveedor remoto, ese programa envía allí las peticiones que elijas. Se aplica
la política de ese proveedor. El saneado de MCP protege los datos de registro;
no modifica los mensajes que envía un programa.

## Control de otras apps

Si le pides al Asistente que use otra app, lee los textos y los controles de la
ventana de esa app y se los pasa al modelo con el que estés hablando. No toma
capturas de pantalla ni lee los campos de contraseña. Con un modelo local, nada
de eso sale del Mac. La sesión se limita a la app que apruebes, dura como mucho
una hora, termina si cierras Brida y puedes pararla desde el aviso que se ve
mientras actúa. El registro de
auditoría guarda qué operación se pidió, sin sus textos.

## Hablar con el Asistente

El micrófono solo se abre cuando pulsas **Hablar** y se cierra al terminar, al
cerrar, minimizar u ocultar la ventana, al bloquear o apagar la pantalla, al
salir el salvapantallas, cuando el Mac entra en reposo, al entrar otra persona y
tras cinco minutos sin que nadie hable ni quede nada a medias. Si otra app tapa a
Brida sigue abierto, y mientras lo está la barra de menús lo dice: un clic ahí lo
cierra.
Lo que dices se transcribe y se contesta en tu Mac, y el sonido no se guarda en
el disco. La conversación queda en el historial como texto, igual que si la
hubieras escrito.

La primera vez que hablas, Brida descarga de Hugging Face los modelos de voz y
de dictado, una sola vez; después funciona sin conexión. Si ya tienes el Qwen4
de SherryOmni y tu Mac tiene memoria para ella, se usa y se descarga su oído;
pulsar **Hablar** no descarga el Qwen4. Esas descargas siguen la fila de
`huggingface.co` de la tabla anterior.

## Tareas y copias

Cada tarea de **Trabajar** trabaja en una copia aparte dentro del estado del
backend (`agentes/proyectos/`), no en tu carpeta. Mientras la tarea está en
marcha, Brida la encierra en esa copia y no la deja salir a Internet ni a otros
puertos del Mac; si pide Internet, Brida te pregunta por dominio y recuerda la
respuesta para esa tarea o para todo el proyecto. Los cambios solo llegan a tu
carpeta cuando pulsas **Llevar a mi carpeta**; **Descartar** los borra. Las
copias descartadas se quitan solas a los 30 días; de las ya llevadas, a los 30
días se quitan sus archivos —si no hay cambios sin guardar y no está en uso— y
los guardados se borran 30 días después. La **Actividad** guarda el título de
cada tarea y qué se permitió, qué se llevó y qué se descartó, no la
conversación.

Si eliges Claude Code o Codex para una tarea, el programa corre en su propio
recinto con tu cuenta y lo atiende su proveedor. Brida no lee ni copia tus
credenciales, no inicia sesión por ti y no guarda lo que habláis: solo el
encargo, y el resumen y las preguntas que el programa le manda a Brida.

Las tareas de una misma carpeta pueden mandarse mensajes. Los guarda Brida en tu
Mac; si una la hace Claude Code o Codex, lo que recibe sale con tu cuenta.

## Datos guardados

Todo se guarda en tu Mac, o en el disco que elijas en **Ajustes →
Almacenamiento**. Brida distingue estos sitios:

- **Datos de la app:** `~/Library/Application Support/Brida`. Si eliges otro
  disco, la carpeta `Brida/Datos` de ese disco.
- **Biblioteca de trabajo:** modelos y generaciones, en la ruta que fijes en
  **Ajustes → Almacenamiento**. Los motores que instala Brida viven por omisión
  en `~/AI/runtimes`.
- **Estado del servicio:** la carpeta `estado` que declares en
  `~/.config/brida/raices.json`, si la declaras. Si no, Brida decide en este
  orden:
  1. Si el registro `~/.local/state/brida-migracion.json` dice que la migración
     al disco terminó, usa `estado/modelos-motores` dentro de la carpeta `AI` de
     tu biblioteca de trabajo.
  2. Si `~/.local/state/modelos-motores` tiene estado público en su raíz, la usa.
  3. Si no, usa la carpeta del punto 1.

  Si la migración no consta como terminada, el HOME y el disco tienen contenido
  y ninguno está declarado, Brida no elige: muestra un aviso con los pasos para
  declarar `estado` o unirlas. Con la migración terminada manda el punto 1 y se
  usa el disco aunque quede estado antiguo en el HOME.

  Tras una migración terminada, el estado público queda en el disco. En el HOME
  quedan los secretos locales, los enlaces de compatibilidad, una copia del
  estado público anterior (`~/.local/state/modelos-motores.heredado`) y el
  registro de la migración (`~/.local/state/brida-migracion.json`).

| Qué se guarda | Dónde | Cómo borrarlo |
| --- | --- | --- |
| Favoritos | `favoritos.json` en los datos de la app | Cierra Brida y borra ese archivo |
| Chats, proyectos, publicaciones guardadas de X y cola de generaciones del Estudio | Datos de la app | Cierra Brida y borra la carpeta |
| Copias de las tareas de **Trabajar**, con sus guardados, y `tareas.json` | `agentes/` dentro del estado del backend | **Ajustes → Almacenamiento → Copias de las tareas**: **Borrar ya** en una copia que ya no se use, o borra esa carpeta con Brida cerrada |
| Copias de seguridad que exportas o programas | La carpeta que eliges. Llevan tus conversaciones enteras, con el texto de los documentos, y la memoria del Asistente; no van cifradas. Nunca llevan credenciales ni rutas de tus imágenes, y las claves de acceso que Brida reconoce en un texto van tapadas | Borra esos archivos |
| Copia automática previa a restaurar | `respaldos-previos/` en los datos de la app. No sale de este Mac, así que lleva los textos tal cual | Borra esa carpeta |
| Memoria y personas del Asistente | `asistente/` dentro del estado del backend | Borra esa carpeta |
| Registro de auditoría del servidor MCP, con los argumentos redactados, y las confirmaciones que esperan respuesta | Siempre en `~/.local/state/modelos-motores`, aunque el estado del backend esté en otro sitio: `asistente-auditoria.jsonl` y `asistente/confirmaciones/`. La auditoría se rota a los 5 MB y conserva 5 copias (`.1` a `.5`) | Borra esos archivos y esa carpeta |
| Claves de los motores en marcha, una por arranque | `claves-motor/` dentro del estado del backend | Se sustituyen en cada arranque. Borra esa carpeta con Brida cerrada |
| Redes en las que se conectaron tus discos de red, en huellas | `~/.local/state/brida-red/estado.json` | Borra ese archivo |
| Registros de los motores | `~/.config/modelos-locales/`. El gestor que reparte los modelos deja los suyos en la carpeta de cada programa al que atiende: `~/.minimax/mcode-*.log`, `~/.omp/modelos-servidor*.log` y `~/.gentle-shell/modelos-servidor*.log`. Brida tapa o desactiva el texto de prompts y respuestas en los motores que lo escribían | Borra los archivos `.log` de esas carpetas |
| Miniaturas y copia local de datos | `cache/brida-miniaturas` en la biblioteca de trabajo, y la instantánea de datos dentro del almacenamiento configurado | Centro de privacidad (**Ajustes → Privacidad**): **Vaciar caché de miniaturas** y **Borrar la copia local de datos** |
| Registro de red del centro de privacidad | Solo en memoria: hasta 100 entradas con host, bytes y fecha de las imágenes que carga la app, sin URL ni credenciales | Se vacía al cerrar Brida |
| Claves de Hugging Face y Civitai, y la credencial del proxy | Llavero de macOS | **Cuentas** → Más → Desvincular. Proxy: **Descargas** → Ajustes de descarga → Quitar |
| Claves de Hugging Face y Civitai que tengas en `~/.config/brida/claves.env`, o en el archivo que declares | Ese archivo, que Brida solo lee | Bórralas de ese archivo con tu editor. Desvincular no las toca |
| Claves de firma locales, si existen: una firma las confirmaciones de acciones (P-256, con su referencia en el Secure Enclave) y otra las decisiones del Asistente que acepta el servidor MCP (Ed25519) | Llavero de macOS si Brida lleva un certificado de Apple; si no, archivos privados de tu cuenta | La app rota la clave de confirmaciones, pero no las retira, y **Restablecer Brida** no las toca. Sigue [Desinstalar por completo](INSTALL.es.md#desinstalar-por-completo) |
| Lo que copias, si enciendes **Portapapeles** en la barra de menús. No se guarda lo marcado como secreto, lo copiado en las apps de contraseñas más usadas ni lo que llega de tu iPhone o de otro Mac. **Una contraseña copiada en el navegador**, desde una web o desde la extensión de tu gestor, **puede no llevar esa marca, y entonces se guarda**: pausa el historial o excluye el navegador | `~/.config/brida/utilidades/portapapeles/`, cifrado con AES-GCM. La clave sale del Secure Enclave de tu Mac: esos archivos no se pueden abrir en otro equipo. La carpeta queda fuera de Time Machine, para que lo que borres no siga en la copia; una instantánea local de macOS puede conservarlo hasta que caduque, y otros programas de copia pueden no respetarlo. No protege de un programa que se ejecute con tu cuenta y esté hecho para usarla. De fábrica, 200 copias y 30 días. Solo quedan sin cifrar sus ajustes, con las apps que excluyas | **Utilidades → Portapapeles**: borrar una, **Vaciar** en sus ajustes, o **Apagar**, que borra también la clave. Quitar Brida no lo borra por sí solo: al desinstalarla, activa **Ajustes → Tareas en segundo plano → Borrar también el historial del portapapeles** |
| Qué utilidades de la barra tienes encendidas, su orden y sus atajos, y hasta cuándo mantienes el Mac despierto, qué apps se cierran con su última ventana, el volumen de cada app y los 12 últimos colores del Cuentagotas | `~/.config/brida/utilidades/` | Apaga la utilidad, o borra esa carpeta |
| Sesión de X del navegador integrado | Almacén de WebKit propio de Brida | **X** → Cerrar sesión de X |
| Sesión y cookies del navegador de licencias | Almacén de WebKit propio de Brida, uno por proveedor | En la página de la licencia, **Cerrar sesión y borrar datos del sitio** |
| Metadatos de modelos, LoRA, generaciones y conversaciones | Índice de Spotlight de macOS | Conversaciones: **Ajustes → Spotlight**. Las demás entradas salen del índice cuando el modelo, la LoRA o la generación dejan de estar en Brida |
| Preferencias | `~/Library/Preferences/<identificador-de-Brida>.plist` | **Ajustes → Restablecer Brida**, o borra el archivo |

Algunas utilidades de la barra usan permisos de macOS, y solo si las enciendes. **Ventanas** y
**Cerrar con la última ventana** usan el permiso para controlar otras apps, y es para leer la posición de una ventana, moverla y saber
si se ha cerrado; no leen su contenido ni su título. **Brillo** lo usa solo para pulsar las teclas de brillo de
macOS; atenuar no lo necesita. **Sonido** usa el audio del sistema: el de las apps
cuyo volumen cambias pasa por Brida hacia la salida, en memoria, y no se graba, no se guarda ni sale del Mac.

**Limpieza**, **Desinstalar apps** y **Discos** leen nombres, fechas y tamaños de archivos para decirte qué ocupa
espacio, y qué archivos tienen abiertos tus programas para no tocarlos. No leen el contenido de tus documentos;
de los `.zip` de Descargas, solo la lista de lo que llevan. El **Acceso total al disco** es optativo. Lo que
eliges va a la Papelera. Solo se guardan las carpetas de proyectos que añades, lo que no quieres que se
vuelva a ofrecer y cuándo y cuánto limpiaste por última vez, hasta que apagas la utilidad.

**Texto de la pantalla** usa la grabación de pantalla solo para la zona que marcas: la imagen se lee en memoria, en este
Mac, y no se guarda. Lo leído va al portapapeles. **Cuentagotas** no necesita permisos y guarda los últimos 12 colores
en `~/.config/brida/utilidades/cuentagotas/` hasta que lo apagas. **Brillo** no guarda nada.

**Grabar la pantalla** solo recibe la pantalla, la ventana o la app que eliges en el selector de macOS. El
micrófono está apagado hasta que lo enciendes. El vídeo se queda en la carpeta que elijas, sin cifrar, y
apagar la utilidad no lo borra.

**Puertos** lee qué programas de tu cuenta escuchan en un puerto, sin conectarse a ellos. **Avisos del Mac** lee el
espacio libre, la presión de la memoria, el estado térmico y la batería. Ninguna de las dos guarda nada ni usa la red.

Spotlight indexa cuatro categorías y solo metadatos. Cada entrada lleva un
título, una descripción corta, un identificador de Brida (`brida://…`) y
palabras clave:

- **Modelos:** título con el nombre; descripción con estado, motor y velocidad;
  palabras clave con el nombre, el identificador, el motor y las modalidades.
  Sin fecha.
- **LoRA:** título con el nombre; descripción con familia, base y tamaño;
  palabras clave con el nombre, el identificador, la familia, la base, el motor
  y las palabras que declara la propia LoRA. Sin fecha.
- **Generaciones:** título con el nombre del modelo, o «Generación sin modelo»;
  descripción con tipo, fecha y motor; palabras clave con el identificador del
  trabajo, el del modelo y el del motor.
- **Conversaciones del Asistente:** título neutro («Conversación del
  Asistente») o el que tú escribes; descripción con modelo y fecha; palabras
  clave con el modelo y, si la renombraste, tu título. El primer mensaje y el
  contenido nunca se publican.

Brida no indexa prompts, mensajes ni rutas de archivo. Las conversaciones se
indexan de forma predeterminada; **Ajustes → Spotlight** las retira del índice.
Ese interruptor solo afecta a las conversaciones: modelos, LoRA y generaciones se
retiran cuando desaparecen de Brida.

Borrar Brida no elimina la biblioteca de trabajo. Para quitar todo lo anterior,
sigue [Desinstalar por completo](INSTALL.es.md#desinstalar-por-completo). Para
el alcance de seguridad, consulta [Seguridad](../SECURITY.es.md).

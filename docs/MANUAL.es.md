# Manual de usuario de Brida

Brida te ayuda a organizar modelos y motores de inteligencia artificial, conversar con modelos y crear contenido en este Mac. Puedes guardar modelos, cachés y generaciones en el disco interno, en un disco externo o en un volumen de red. Los motores, que son programas, se instalan en discos conectados a este Mac, nunca en un volumen de red.

## 1. Qué es Brida

Brida administra los modelos y los motores que usas en este Mac. Un **modelo** genera respuestas o contenido. Un **motor** es el programa que carga y ejecuta el modelo. Para conversar o crear contenido necesitas un modelo y un motor que sirvan para esa tarea.

Brida muestra los modelos y motores disponibles y te guía para usarlos. Los motores se ejecutan en este Mac. Los archivos de los modelos pueden estar en un disco externo o de red; el cálculo sigue usando este ordenador.

No todos los motores sirven para todas las tareas. En cada sección Brida indica qué está disponible y qué falta.

Brida funciona solo en Mac con Apple Silicon y macOS 27 o posterior. Para crear vídeo hace falta un Mac con 48 GB de memoria o más. Las configuraciones de 16 y 32 GB se han probado solo en simulación. Esta versión no está notarizada por Apple.

## 2. Primeros pasos

Al abrir Brida por primera vez, aparece **Puesta en marcha**. Puedes cerrar esta ventana y continuar más tarde; Brida conserva el paso en el que estabas.

1. En **Uso**, elige para qué quieres usar Brida. Puedes marcar varios: **Conversar y escribir**, **Entender imágenes**, **Preguntar a mis documentos**, **Generar imágenes**, **Crear vídeo**, **Voz y narración**, **Clonar mi voz**, **Transcribir audio**, **Música** o **Modelos 3D**.
2. En **Descarga**, Brida elige un modelo para cada uso según la memoria de este Mac y enseña qué se descarga, cuánto ocupa, cuánto queda libre y qué licencias hay que aceptar. Para conversar viene marcado el modelo más ligero, que se descarga antes; cuando ya funciona, Brida te ofrece el más capaz. En **Detalles** están la licencia de cada modelo, el programa que lo usa y la carpeta: si no te sirve, pulsa **Cambiar carpeta…**, elige otro disco y confirma con **Guardar aquí**. No se descarga nada hasta que pulses el botón de instalar, que nombra las licencias si las hay.
3. En **Permisos**, decide si quieres dar a Brida **Micrófono**, **Controlar otras apps**, **Grabación de pantalla** o **Avisos**. Brida pide cada permiso solo al pulsar su botón y funciona sin conceder ninguno. Pulsa **Revisar permisos** si quieres consultar su estado.

Usa **Volver**, **Saltar** y **Continuar** para moverte por los pasos. Si falta algo por descargar, el resumen muestra el avance y ofrece **Reintentar** o **Usar Brida mientras tanto**. Si falta sitio en el disco, dice cuánto y **Liberar espacio** te lleva a **Almacenamiento**. Cuando todo está listo, pulsa **Terminar**. Cierra la ventana para salir y seguir después, o activa **No volver a mostrar** si no quieres que aparezca sola. En **Ajustes**, busca el panel **Primera ejecución** y pulsa **Puesta en marcha…** para volver a abrirla, o **Dónde guardar los modelos…** para elegir en qué disco van.

### Después de la puesta en marcha

- Abre **Inventario** para ver los modelos que Brida ha encontrado.
- Abre **Motores** para revisar qué motores están instalados.
- Abre **Asistente** para conversar, diagnosticar un problema o consultar documentos.
- Abre **Estudio** para crear contenido.
- Usa el icono de Brida en la barra de menús para consultar actividad, memoria, descargas y avisos sin cambiar de sección.

### Qué hace Brida por su cuenta

| Tarea | Qué hace Brida | Qué decides tú |
|---|---|---|
| Detectar | Lee los modelos, motores y volúmenes de las carpetas que has elegido. También puede señalar actualizaciones disponibles. | Qué modelo o motor quieres usar. |
| Descargar | Verifica los archivos y reintenta algunos fallos recuperables. | Confirmas cada plan de descarga. Los pesos de modelos nunca se descargan solos. |
| Reparar | Puede resolver algunos avisos conocidos automáticamente. El panel **Avisos** está dentro de **Actividad** y también aparece en la barra de menús. | Para un diagnóstico completo, abre **Asistente** → **Analizar un modelo** → **Diagnóstico**. Revisa el plan antes de confirmar una reparación. |
| Actualizar | Pone al día Brida, los motores y sus piezas, los prueba y vuelve a la versión anterior si fallan. Los nodos de ComfyUI y los entornos MLX, solo si lo autorizas en cada uno. | Puedes desactivar los motores en **Ajustes** → **Actualizaciones automáticas** y la app en **Ajustes** → **Actualización de Brida**. Confirmas la descarga de pesos de modelos. |

Si una lista tarda en actualizarse, espera a que termine la lectura. Si aparece un error, sigue el mensaje y consulta el capítulo **28. Solución de problemas**.

## 3. Moverse por la app

La barra lateral agrupa las secciones bajo **Crear**, **Modelos**, **Sistema**, **Cuenta** y **Buscar**. **Inicio** permanece arriba. Las primeras nueve secciones tienen los atajos ⌘1 a ⌘9; la tabla del capítulo siguiente los muestra.

Pulsa ⌘K para **Buscar en Brida**. Encuentra secciones, modelos, creaciones, conversaciones por su título, lo guardado de X, estilos y acciones; sin escribir nada, enseña lo último que abriste. Muévete con las flechas: al pie se lee lo que puedes hacer con lo elegido y con qué tecla. En un modelo, Retorno abre su ficha, ⌘ Retorno lo carga o lo quita de la memoria, después de confirmarlo, y ⌥ Retorno te lleva a conversar o a generar con él. Lo que escribas también se lo puedes preguntar al Asistente, que lo deja en su cuadro sin enviarlo, o buscarlo por significado.

Puedes cambiar los atajos en **Ajustes** → **Atajos**. El menú **Ver** también permite mostrar u ocultar la navegación, cambiar entre **Rejilla** y **Lista compacta**, y abrir la búsqueda.

Los menús principales son **Brida**, **Archivo**, **Edición**, **Ver**, **Modelo**, **Ventana** y **Ayuda**. En **Modelo** puedes cargar el modelo seleccionado, preparar una descarga o ejecutar una medición cuando esas acciones estén disponibles. En **Ayuda**, abre **Ayuda de Brida** para leer el manual; **Atajos de teclado** muestra todas las combinaciones.

Puedes abrir **Chat**, **Galería**, **Comparador** y **Estudio** en ventanas propias desde las acciones de la app. Si ya tienes una ventana abierta, la encontrarás en **Ventana**.

### Soltar, arrastrar y pegar

Puedes traer un modelo de varias formas: arrastrando un archivo a la ventana, soltándolo sobre el icono de Brida en el Dock o copiándolo y pulsando **⌘V** con el foco fuera de un campo de texto. Los modelos `.gguf`, `.safetensors` y las carpetas MLX se añaden al **Inventario**. Los enlaces de Hugging Face y Civitai preparan una descarga. Los documentos se envían a **Documentos** y las imágenes, vídeos y audios compatibles se abren en **Estudio**.

Solo se admiten enlaces `https` de `huggingface.co` y `civitai.com`, archivos `.gguf` y `.safetensors`, y carpetas MLX que contengan `config.json` y pesos. **⌘V** no intercepta el pegado de los campos de texto: solo actúa cuando el foco no está en un campo. Brida muestra un aviso con el motivo cuando no puede aceptar un elemento.

## 4. Las secciones de la barra lateral

La lista sigue el orden en que aparecen los grupos. El número es el nombre corto de cada sección; no indica un orden.

1. Recorre la barra lateral por sus grupos: **Inicio** queda arriba, y debajo están **Crear**, **Modelos**, **Sistema**, **Cuenta** y **Buscar**.
2. Pulsa una sección para abrirla o usa ⌘1 a ⌘9 para las nueve primeras. La tabla dice qué hace cada una y su atajo.
3. Si buscas algo por su nombre, pulsa ⌘K para **Buscar en Brida**.
4. Lo técnico de **Inicio**, **Uso** y **Almacenamiento** está plegado en **Más detalles**.

| Grupo | N.º | Sección | Atajo | Para qué sirve |
|---|---:|---|---|---|
| Inicio | 01 | **Inicio** | ⌘1 | Ver qué modelo tienes listo y cómo va el Mac, y seguir donde lo dejaste. |
| Crear | 04 | **Estudio** | ⌘4 | Generar imágenes, vídeo, voz, música y contenido 3D. |
| Crear | 05 | **Galería** | ⌘5 | Consultar y editar tus generaciones. |
| Crear | 09 | **Asistente** | ⌘9 | Conversar con un modelo, consultar documentos, comparar respuestas o analizar un modelo. |
| Crear | 21 | **Proyectos** | Sin atajo | Agrupar conversaciones, fuentes y resultados. |
| Crear | 22 | **Trabajar** | Sin atajo | Que un modelo tuyo haga cosas con los archivos de una carpeta. |
| Modelos | 02 | **Inventario** | ⌘2 | Consultar y administrar los modelos disponibles. |
| Modelos | 03 | **Recomendados** | ⌘3 | Ver sugerencias para tu inventario y tus tareas. |
| Modelos | 06 | **Descargas** | ⌘6 | Seguir, pausar o reintentar descargas. |
| Modelos | 07 | **Hugging Face** | ⌘7 | Buscar modelos en Hugging Face. |
| Modelos | 08 | **Civitai** | ⌘8 | Explorar modelos publicados en Civitai. |
| Modelos | 19 | **Favoritos** | Sin atajo | Volver a los modelos que marcaste como favoritos. |
| Modelos | 20 | **X** | Sin atajo | Consultar lo que guardaste desde el navegador integrado, con el menú Compartir de otra app o copiando un enlace. **Traer mis marcadores** abre los tuyos de X en el navegador de Brida, baja por la página y los guarda todos; tienes que haber entrado con tu cuenta. Las categorías reúnen solas lo que habla de algo: vienen Blood y Rune, y en **Categorías** creas otras. **Repositorios y enlaces** junta los que mencionan. **Descubrir**, que viene apagado hasta que pulsas **Buscar novedades**, trae novedades de los temas que salen de lo que guardas —proyectos, modelos, artículos y publicaciones— y también busca en X lo que escribas: palabras, una @cuenta o el enlace de una publicación. Nada de eso se guarda hasta que pulsas **Guardar**. Cada publicación puede ser favorita, llevar nota y etiquetas; el modelo pone las primeras y las tuyas no las cambia. En el navegador de X, lo que añades a tus marcadores o cuyo enlace copias se guarda en el momento. Con varias marcadas las mueves, etiquetas, exportas o quitas a la vez, y ⌘Z lo deshace. **Comprobar cuáles ya no están en X**, en el menú de la sección, señala las que has desmarcado allí; aquí siguen guardadas. Con **Preguntar al Asistente** hablas de todo ello sin salir de la sección. También se agrupan por tema o por colección, y su ficha dice qué modelo, motor o LoRA nombran y te lleva a él. El resumen lo escribe el modelo de texto que tengas encendido. |
| Sistema | 10 | **Motores** | Sin atajo | Revisar, instalar y administrar motores y sus componentes. |
| Sistema | 11 | **Programas** | Sin atajo | Ver los programas de chat y desarrollo que usan tus modelos, y conectar otro. |
| Sistema | 12 | **Perfiles** | Sin atajo | Ajustar los parámetros de los modelos. |
| Sistema | 13 | **Actividad** | Sin atajo | Revisar acciones recientes y su estado. |
| Sistema | 14 | **Uso** | Sin atajo | Ver cuánto usas tus modelos, cuándo y cuáles. |
| Sistema | 15 | **Almacenamiento** | Sin atajo | Ver cuánto sitio queda en el disco elegido, qué lo ocupa y qué puedes liberar. |
| Cuenta | 16 | **Cuentas** | Sin atajo | Vincular o desvincular cuentas de servicios. |
| Cuenta | 17 | **Ajustes** | Sin atajo | Cambiar las preferencias de Brida. |
| Buscar | 18 | **Búsqueda semántica** | Sin atajo | Buscar por significado en los ámbitos disponibles. |

**Inicio**, **Uso** y **Almacenamiento** enseñan primero lo que hace falta para decidir. Lo técnico, como el motor, los tokens o las carpetas, está plegado en **Más detalles**.

## 5. Inventario y gestión de modelos

1. Abre **Inventario**, busca un modelo y abre su ficha. Revisa el formato, los archivos, el motor compatible y el estado.
2. Pulsa **Cargar** para iniciar el modelo. Usa **Probar** para comprobar que responde y **Parar** para liberar recursos. **Reiniciar** vuelve a iniciar el servicio. Si algún programa lo está usando, Brida te dice cuál y qué se corta, y decides tú: **Parar igualmente** o **Cancelar**. En la lista, cada modelo dice la memoria que usa (con «≈», la que pediría si está parado) y se carga o se para desde su fila. Los que dicen «En marcha» son servicios de búsqueda o de clasificación: se encienden y se apagan solos.
3. En modelos compatibles, pulsa **Chatear**, **Generar** o **Medir velocidad** en la ficha para abrir directamente esa tarea. Si el modelo todavía no está instalado, revisa y confirma el plan de descarga; Brida encadena la descarga, la instalación y la apertura del destino.
4. En el menú **Modelo**, puedes elegir **Cargar modelo**, **Medir velocidad**, **Ver qué se descarga** o **Abrir en…**. Las opciones disponibles dependen del modelo seleccionado.
5. Si la ficha indica una actualización, pulsa **Preparar actualización**, revisa los archivos que cambiarán y pulsa **Confirmar y actualizar** solo si aceptas el plan.

La ficha tiene un mapa del modelo: sus motores, los programas que lo usan, las mejoras disponibles, las medidas de este Mac, los fallos, lo que se ha publicado de él en X y dónde están sus archivos. Una frase junto al nombre dice si hay algo pendiente. Solo dice que todo está en orden si Brida lo ha comprobado en el último día; si no ha podido, explica por qué y ofrece **Comprobar ahora**, que consulta Internet sin descargar nada. Cada elemento lleva su acción: **Usar este** cambia de motor, **Actualizar** prepara la versión nueva y **Configurar** abre el programa conectado.

Si al modelo le falta la visión o el borrador que lo acelera, **Activar** lo pone con el archivo que ya está en el Mac y **Descargar…** dice antes cuánto ocupa. Brida prueba el modelo sin la mejora y con ella: si no funciona, se queda como estaba; si funciona, el mapa enseña la velocidad de antes y la de ahora. **Quitar** lo deja como al principio, sin borrar el archivo.

Si falta un dato, el mapa dice por qué.

Para cambiar el motor, pulsa **Usar este** en el mapa de la ficha y confirma el cambio. Para convertir o cuantizar un archivo, revisa el tamaño previsto, el espacio y el destino. Brida trabaja sobre una copia y conserva el original.

## 6. Cargar, parar y reiniciar: memoria y modo seguro

Antes de cargar un modelo, revisa la memoria disponible y el aviso que Brida muestra. Si la carga no cabe o el motor no puede iniciarse, cierra otros modelos que no uses o elige uno más pequeño. Brida explica por qué bloquea una acción cuando no puede continuar.

Puedes activar **Modo seguro** en **Ajustes**. En este modo Brida no carga motores ni empieza tareas nuevas. Las transferencias que ya estaban descargándose continúan. Los borradores de algunas tareas se conservan para que puedas retomarlos al salir del modo seguro.

Consulta **Recuperación tras un cierre** en **Ajustes** para saber qué borradores se recuperaron al volver a abrir Brida. Es solo informativo: no vuelve a ejecutar tareas por sí solo.

## 7. Perfiles de los modelos

Un perfil guarda los ajustes que usa un modelo al responder. En **Perfiles**, selecciona un modelo para revisar sus opciones, editar los valores o activar un preajuste. Los preajustes disponibles son **Equilibrado**, **Preciso**, **Creativo** y **Código**.

Un preajuste es un conjunto de ajustes ya preparado. Pulsa **Aplicar preajuste** para cargarlo y **Guardar** para conservar tus cambios. Brida valida los valores según el modelo y el motor. El perfil activo se usa en las conversaciones y herramientas compatibles. En cada perfil se lee de quién son los valores: de Brida, de su autor o tuyos; y, si constan, los que publica el autor del modelo.

## 8. Chat con modelos

**Asistente** se abre en **Chat** con un modelo ya elegido: el que esté encendido o, si no hay ninguno, el último que usaste. Escribe tu pregunta y adjunta una imagen si la necesitas; si el modelo está apagado, Brida lo enciende. También puedes pulsar uno de los tres ejemplos: se envía al momento. El modelo, los archivos y el envío están dentro del cuadro; el razonamiento, los ajustes, las instrucciones guardadas y este manual, en **Más**. La conversación queda en el historial; puedes retomarla, organizarla y exportarla.

El Asistente maneja Brida desde el primer mensaje. Pregúntale «¿qué modelos tengo encendidos y cuánta memoria usan?» o pídele «crea una imagen de un faro al atardecer»: mira tu Mac, usa la herramienta que toca y te pide permiso antes de cambiar o borrar lo tuyo, cancelar una descarga, apagar un modelo para hacer sitio a otro, salir del Mac o gastar dinero. Llama a tus modelos, motores y programas como quieras, por ejemplo «Qwen4»: si hay varios que encajan, te pregunta cuál. Sobre cada respuesta, una línea cuenta lo que ha hecho y lo que no ha salido; púlsala para ver cada paso y cómo acabó. Si prefieres que solo responda, sin ver tu Mac, elige **Solo conversar** en **Más**; se queda así en esa conversación. En **Ajustes** → **Conversaciones nuevas** decides con cuál empiezan todas. En **Razonamiento**, **Automático** deja que cada modelo piense lo que necesita para acertar con las herramientas.

Las herramientas las usa OMP, un programa gratuito que Brida instala en la puesta en marcha. Si falta o no arranca, el Asistente conversa igual, una línea bajo el cuadro dice por qué y su botón lo arregla; desde el siguiente mensaje ya las usa. Un modelo que solo puede conversar también lo dice ahí. Si es el servidor de modelos de Brida el que no responde, por ejemplo mientras se actualiza, no hace falta que hagas nada: el Asistente recupera sus herramientas en cuanto vuelve.

Marca **Internet** en el cuadro para que Brida busque antes de responder. Viene apagado. La primera vez te dice qué se envía y a quién: el texto de tu pregunta, y el de la anterior si es muy corta y también se buscó, a DuckDuckGo o, si no contesta, a Exa (exa.ai), Parallel o Wikipedia. Si va de lo suyo, también a GitHub, Hugging Face, Hacker News, Stack Overflow o arXiv. Ninguno pide cuenta, pero pueden dejar de contestar o llegar a su límite, así que alguna vez pueden fallar todos. Si cuentan poco, Brida abre las primeras páginas para leerlas. Si pegas un enlace, abre esa página en lugar de buscar; las que piden entrar con una cuenta o solo se ven en un navegador no las puede leer. Si la encendiste cuando solo estaba Exa y Exa falla, aparece el aviso de ahora: al aceptarlo, la búsqueda se repite sola. Bajo la respuesta quedan las fuentes, numeradas, y se abren en tu navegador. Si la conversación es de un proyecto o tiene archivos, memoria o un texto largo tuyo, Brida te enseña lo que va a enviar y te pregunta antes de cada búsqueda. Si no puede buscar, responde igual y lo dice. Con la casilla marcada, el Asistente puede además proponer una búsqueda suya o leer una página cuando le hace falta, y siempre te la enseña antes. Leer páginas no tiene cupo: las pide tu Mac. Desde que lee una página, la ficha de un modelo, un archivo u otra cosa que no has escrito tú, o desde que pegas un texto largo, en esa conversación te pide permiso para cada cambio, también para los que suele hacer solo, como encender un modelo.

Usa las **Instrucciones guardadas** del chat para no volver a escribir las que repites. Puedes ajustar el perfil de la conversación, revisar el razonamiento cuando esté disponible y consultar la actividad de la respuesta. Con `/` en el cuadro eliges una sin abrirlas todas. Si el modelo no ve imágenes, el Asistente recibe el texto que se lee en ellas.

En el cuadro, Retorno envía y ⇧ Retorno salta de línea. Puedes pegar imágenes y archivos con ⌘V o soltarlos en cualquier parte de la conversación; un texto muy largo se adjunta como archivo. Lo que dejes sin enviar te espera en esa conversación, también al volver a abrir Brida. Si cambias de conversación mientras se responde, la respuesta se detiene, lo escrito se guarda y puedes pulsar **Continuar**, igual que cuando se corta por el límite.

Al editar un mensaje o regenerar una respuesta no se pierde nada: con las flechas, por ejemplo en «2/3», vas de una versión a otra. Responde siempre el modelo que tengas elegido, y bajo cada respuesta se lee cuál la escribió. Con ⌘F buscas en la conversación. Con ⌘N empiezas otra y con ⌘⇧H abres el historial, mientras el Asistente está delante. **Recientes** lleva a las ocho últimas, y el menú junto al título la renombra, fija, exporta o borra. Tras la primera respuesta, el mismo modelo le pone un título corto; si lo escribes tú, no se toca. Cuando el principio ya no cabe en el contexto del modelo, una línea lo avisa.

Las ventanas de **Chat** guardan conversaciones independientes. Abrir una ventana no modifica las otras.

Antes del primer mensaje o con una conversación abierta, pulsa **Más** → **Ajustes de esta conversación** → **Memoria y personas…**. En **Memoria**, guarda datos con **Guardar dato**. Para borrarlos todos, pulsa **Borrar toda la memoria** y después **Confirmar**. Activa **Usar la memoria en este chat** si quieres que esa conversación use esos datos. En **Personas**, puedes crear una persona con nombre e instrucciones, y elegir herramientas o modelo si lo necesitas.

Con las herramientas, el Asistente también puede consultar y cambiar lo que guardas en Brida: favoritos y colecciones, alias, proyectos, estilos y glosario del Estudio, instrucciones guardadas y memoria. Pídeselo con tus palabras: «añade este modelo a favoritos», «archiva el proyecto Cuento», «recuerda que trabajo de noche». Añadir algo no pregunta; antes de cambiar o borrar lo que ya tenías, o de apuntar un dato tuyo, te enseña cómo está y cómo quedará.

### Hablar con el Asistente

Pulsa **Hablar** en el cuadro para conversar de viva voz. Brida te oye, contesta en voz alta y usa las mismas herramientas, el mismo historial y los mismos permisos que al escribir. Lo que dices se transcribe y se contesta en este Mac.

1. Pulsa **Hablar** y concede el micrófono si te lo pide. La primera vez te dice qué falta por descargar: la voz, el modelo que entiende lo que dices si no lo tienes y, cuando ya tienes el Qwen4 y el Mac tiene 48 GB o más, su oído. Se descargan una vez y después funciona sin conexión.
2. Pide lo que quieras. Para interrumpirle, habla; para acabar, pulsa **Terminar** o Esc. Mientras escucha, la banda dice en qué punto está —**Preparando la voz**, **Te escucho**, **Pensando** o **Hablando**— y se ve en todas las secciones.
3. Si algo necesita tu permiso, lo lee entero y pregunta: aprueba con «sí» o «sí, hazlo» en los veinte segundos siguientes, o cancela con «no» o «espera» cuando quieras. Lo que no se entiende bien de oído, como una ruta, o cuando la conversación lleva texto de fuera, se aprueba en la pantalla. Si lo pides de viva voz, aunque ya hayas pulsado **Terminar** o repitas la respuesta, Brida también te pregunta antes de cortar un trabajo, mover archivos o volver a una versión anterior, por si te ha oído mal.
4. El micrófono está abierto mientras dura la conversación: si cierras, minimizas u ocultas la ventana, si se bloquea o se apaga la pantalla, sale el salvapantallas, el Mac entra en reposo o entra otra persona, deja de escuchar. También se cierra si pasan cinco minutos sin que nadie hable y no tiene nada a medias. Si otra app tapa a Brida, la conversación sigue: mientras el micrófono está abierto, en la barra de menús pone **Escuchando**, y con un clic ahí se termina. Lo que dices no se guarda como audio; la conversación queda en el historial como texto.

Si tu Mac tiene 48 GB de memoria o más y ya están todas las piezas de SherryOmni, te oye y contesta ella: pide unos 36 GB. Si falta algo o no cabe, escucha el dictado, contesta el modelo que tenga el Asistente y SherryOmni pone la voz: unos 9 GB con el dictado. La banda dice quién te oye y contesta. Activar la voz no descarga el Qwen4 de SherryOmni por su cuenta: si ya está y cabe, se usa; si no, se habla igual.

## 9. Documentos

En **Asistente**, elige **Documentos**. Pulsa **Nueva colección…**, selecciona archivos o carpetas y confirma **Indexar en local**. También puedes añadir una página con **Añadir página**. Pon un nombre a la colección si quieres organizar tus fuentes. Indexar crea una lista local que Brida puede consultar.

Cuando termine la indexación, elige la colección y escribe tu pregunta. Brida consulta las fuentes en este Mac y muestra citas. Pulsa una cita para abrir el archivo o la página de origen. Si un archivo da error, consulta los errores dentro de la colección.

Para dejar de usar una colección, selecciónala y elige **Borrar**. Brida indica qué se eliminará antes de confirmar. Cada vez que preguntas, Brida lee antes lo que haya cambiado en las carpetas de la colección, también los archivos nuevos. Las páginas web se quedan como estaban cuando las añadiste.

## 10. Proyectos

En **Proyectos**, escribe un nombre y pulsa **Crear proyecto**; lo demás se puede cambiar después. Un proyecto reúne instrucciones, preferencias, conversaciones, colecciones de documentos y resultados de la Galería. Organiza referencias, no mueve los archivos originales.

Para empezar desde una plantilla, cambia a **Plantillas** y pulsa **Usar esta plantilla**. Para guardar una propia, abre un proyecto, elige **Más** → **Guardar como plantilla** y confirma con **Guardar plantilla**. Las plantillas integradas no se editan.

Al abrir un proyecto ves primero lo que tiene dentro: chats, creaciones, documentos y recetas. El nombre, las preferencias y las instrucciones están abajo, en **Ajustes del proyecto**, con un solo **Guardar cambios**. Puedes abrir un chat asociado, consultar sus fuentes, enlazar resultados de la Galería o abrirlos en **Estudio**. En un chat asociado puedes adjuntar colecciones de **Documentos**. Solo se consultan mientras esa conversación está abierta desde su proyecto: cambiar de conversación o salir del proyecto limpia ese contexto. Usa **Archivar** para apartar un proyecto sin eliminarlo. **Eliminar proyecto** pide confirmación.

## 11. Estudio: generar en local

En **Estudio**, elige una modalidad: **Imagen**, **Vídeo**, **Voz**, **Música**, **Efectos de sonido** (un sonido corto y suelto), **Ambientes** (el sonido de un lugar, o un audio tuyo transformado), **Texto** o **3D**. Casi siempre lo primero es escribir: la pregunta de la modalidad queda encima de un cuadro en el centro, con el modelo y **Generar** dentro. Debajo tienes tres ejemplos que llenan el cuadro con un clic. Brida te indica si falta el motor o algún componente.

Los mandos esperan detrás de **Ajustes**, en el cuadro, y salen solos si hace falta algo más que el texto: una pieza, una LoRA, una imagen de entrada, la semilla fija o el aviso de una receta. En **Música**, **Voz** y **3D** están siempre a la vista, porque ahí casi siempre hay que elegir algo más. Al escribir aparecen **Traducir al inglés** y **Mejorar el texto** junto al cuadro, sin mover nada. En **Imagen**, **Ambientes** y **Efectos de sonido**, la licencia del modelo se lee bajo el cuadro.

Si a una modalidad le falta algo, el mismo cuadro lleva **Instalar lo que falta**. Mientras se crea, en el lienzo ves por dónde va, con **Parar** al lado. Si no sale, ahí mismo se dice por qué, con **Volver a intentarlo**, y lo que escribiste sigue en su sitio. Y si cierras Brida a medias, al volver tu texto está en el cuadro.

En **Imagen**, puedes crear una imagen desde texto, usar otra imagen como entrada, repintar una zona o ampliar una imagen, si las plantillas y los motores disponibles lo permiten. En vídeo, música y 3D, las opciones dependen de lo que esté instalado.

### Construir un objeto 3D por piezas

En **3D** hay dos maneras. **A partir de una imagen** calcula una malla de una vez. **Construir con piezas** usa uno de tus modelos de texto:

1. Escribe qué quieres o añade hasta cinco imágenes del mismo objeto. Si usas imágenes, el modelo tiene que verlas; Brida propone el más capaz de los que tienes, o el que ya esté encendido si es casi tan grande. Valen las fotos del iPhone. Pulsa **Construir**.
2. Mientras lo construye ves crecer el objeto. Brida comprueba que cada pieza está cerrada, le enseña el resultado al modelo para que lo mejore y se queda con la mejor versión. Le da hasta cinco vueltas u ocho minutos, que cambias en **Avanzado**; **Quedarme con la mejor** lo termina antes.
3. Gíralo en el visor. Bajo él están todas las versiones: pulsa una para volver a ella.
4. Escribe un cambio, como «las torres más altas», y pulsa **Cambiar**. Lo demás se conserva, y el objeto anterior sigue en **Lo que has pedido**.
5. **Guardar como** lo saca en GLB, USDZ, OBJ, STL, 3MF, STEP o PLY, y **Abrir en** lo lleva a los programas 3D que tengas. Los colores van en GLB, USDZ, STEP y PLY; los demás llevan solo la forma. STL y 3MF salen a tamaño de imprimir, de unos 3 a 13 cm: dale el definitivo en tu programa de impresión.

Funciona mejor con objetos hechos de partes claras: edificios, muebles, máquinas, juguetes. Para caras, animales o telas, parte de una imagen. También puedes pedírselo al Asistente.

Las piezas las monta Sculta, un programa libre (GPL-3.0) de unos 6 MB que no viene con Brida: la primera vez, Brida te ofrece instalarlo y lo descarga de su publicación oficial. Lo usa por su línea de órdenes, sin Internet y sin más acceso que la carpeta de cada trabajo.

### Otros controles del Estudio

El botón **Cola** aparece, con la cuenta, cuando hay trabajos esperando o en marcha, o algo creado que dejó paso a otra creación sin guardarse. Mientras no los hay, la cola espera en **Más**, junto a los **Flujos de ComfyUI** y a **Glosario: palabras que no se tocan**, donde fijas los nombres y estilos que Brida deja como están al traducir o mejorar el texto; con palabras fijadas, su botón sale junto al cuadro. En el panel de estilos puedes recuperar estilos guardados. Las salidas se guardan en la Galería o durante un periodo temporal, según **Generaciones** en **Ajustes**.

Puedes buscar y añadir LoRA, complementos compatibles con determinados modelos, a una generación de imagen o vídeo, y entrenar adaptadores LoRA con tus propios datos. El **Inspector ComfyUI** (ComfyUI es un entorno visual de nodos para generación) muestra el grafo y los recursos que necesita un flujo. Es una vista de consulta: no ejecuta el flujo ni modifica el archivo original.

Al generar, el cuadro baja a su franja y el resultado ocupa el centro. El tiempo y la memoria previstos quedan junto a **Generar**: el tiempo es lo que tardó ese modelo en este Mac o, si aún no lo has usado, lo que midió Brida en uno con un chip como el tuyo; si nadie lo ha medido, no se dice. **Guardar** y **Descartar** salen encima, siempre a la vista, al terminar cada creación. Con **Avanzado** plegado, debajo están las **Recientes**. A la derecha están el modelo, la forma o la duración y el estilo; el motor, la cuantización, los pasos, la semilla y las LoRA están en **Avanzado**, que se queda como lo dejes.

### Comparar y recuperar versiones de una imagen

Bajo cada imagen verás sus versiones: las que hiciste con el mismo texto, las que salieron de editarla y los retoques de la Galería.

- Pulsa una miniatura para verla.
- Pulsa **Comparar** para ponerla frente a la anterior y arrastra la cortinilla. Mientras comparas, otra miniatura cambia con cuál.
- Pulsa **Volver a esta versión** para recuperar su texto, su modelo, su imagen de partida y sus ajustes. No genera nada hasta que pulses **Generar**, y **Deshacer** te devuelve lo que estabas preparando.

Al pasar el ratón sobre una miniatura, los dos botones salen en ella.

### Entrenar un LoRA en el Estudio

En **Estudio**, abre **Avanzado**, busca **LoRA** y pulsa **Entrenar LoRA**. Brida entrena con una receta única, **Krea 2 Raw · LoRA q8**, con el entrenador mflux: la receta fija el modelo base y los parámetros de entrenamiento; tú indicas la carpeta del dataset, los pasos de difusión y las épocas.

Antes de lanzar, revisa lo que necesita el entrenamiento:

- Una carpeta con el paquete de dataset validado para el perfil `krea-2-raw`: imágenes con su descripción, y licencia y procedencia declaradas muestra por muestra.
- La base técnica `krea/Krea-2-Raw`, que en Hugging Face exige aceptar antes sus condiciones: Brida la descarga por su vía con tu cuenta de Hugging Face guardada en el Llavero, y ocupa unos 35,7 GB.
- Espacio suficiente: Brida lo comprueba antes y avisa si falta.
- El runtime MFLUX: si no está instalado, Brida lo instala sola al lanzar el entrenamiento.
- La memoria del Mac: hasta la primera ejecución Brida muestra «sin dato en este Mac» porque aún no ha medido.

Pulsa **Planificar** para ensayar sin escribir nada: Brida revisa el dataset, el runtime, el espacio y la memoria, y te dice si está listo o qué falta. Con el plan listo, **Entrenar** queda disponible y lanza el trabajo en un proceso aparte, que se puede reanudar.

Mientras entrenas puedes **Pausar** (Brida interrumpe el entrenamiento y conserva el último checkpoint válido), **Reanudar** (continúa desde el último checkpoint verificado; como mucho se repite el paso que estaba en curso y nunca se pierde trabajo ya guardado) o **Cancelar** (detiene el trabajo).

Al completar, Brida extrae el adaptador del checkpoint, lo convierte al formato que carga el Estudio y lo publica en la biblioteca de LoRAs con su procedencia: hash, licencia y origen. En **Adaptadores publicados**, pulsa **Probar en Estudio** para añadirlo a la pila de LoRA de la generación.

## 12. Voz: subtipos y tiempo real

En **Estudio**, abre **Voz**. Despliega los usos de voz para ver qué tareas están disponibles, qué motor requieren y qué resultado ofrece cada una. Si una tarea no está disponible, Brida explica el motivo.

Para hablar o dictar en directo, elige **Dictado**, **Conversación** o **Manos libres**. Concede acceso al micrófono cuando Brida lo solicite. En Dictado, habla y revisa el texto transcrito. En Conversación, escucha y responde. En Manos libres, puedes interrumpir una respuesta mientras conversas.

En tiempo real, **Elegir archivo** carga la voz de referencia (WAV, FLAC o MP3); el audio que quieras transcribir se elige en la pantalla de transcripción. **Cortar** interrumpe la respuesta hablada en Manos libres, **Detener** termina la sesión y **Exportar** guarda la transcripción cuando esa opción está disponible.

## 13. Galería

1. Abre **Galería** y elige **Imágenes**, **Vídeo**, **Voz**, **Música**, **Ambientes**, **Efectos de sonido**, **3D** o **Papelera**. Los atajos ⌘⌥1 a ⌘⌥8 cambian de pestaña.
2. En la lista, filtra los resultados y abre una ficha para consultar la receta. En **Imágenes**, usa el editor rápido, crea una versión o compara dos resultados. El editor conserva el original.
3. Para ampliar una imagen guardada, abre su editor y pulsa **Ampliar en Estudio**. Para vídeo, abre el editor, ajusta el recorte y pulsa **Exportar**. Con **Suavizar movimiento** creas un vídeo nuevo con el doble o el cuádruple de fotogramas; se calcula en este Mac y el original no cambia. Para un vídeo tuyo, pulsa **Suavizar un vídeo tuyo** en la pestaña **Vídeo** de **Estudio**: no hace falta instalar ningún modelo. También puedes exportar varios resultados y abrir visores de modelos 3D, mallas y archivos *splat*, un formato para escenas tridimensionales.
4. La ficha de un resultado muestra con qué modelo, motor, ajustes y entradas se hizo, y **Ver origen** abre la generación de la que salió una entrada. **Usar en Estudio** recupera la receta con sus imágenes, su máscara o sus audios, y avisa de los archivos que ya no están.
5. Para alargar un vídeo, abre su ficha y pulsa **Continuar vídeo**: el Estudio se prepara con el último fotograma como punto de partida. Si añades un último fotograma, el vídeo se genera entre los dos.
6. En **Papelera**, revisa un elemento antes de restaurarlo o eliminarlo. Para encontrar una salida parecida a una imagen, abre su ficha y elige **Buscar similares**.

## 14. Buscar y descargar modelos

En **Hugging Face** o **Civitai**, busca el modelo y abre su ficha. Elige la versión y los archivos que quieras. Comprueba el tamaño, el formato, la compatibilidad y el espacio disponible. Civitai viene sin contenido para adultos: se enciende en **Ajustes** → **Contenido**, y entonces también se puede difuminar. La ficha marca como **INSTALADO** cada versión o archivo que Brida reconoce en el equipo.

Pulsa **Descargar** o prepara el plan desde la ficha. Revisa el resumen y confirma el plan para empezar. Los planes de descarga caducan a los 15 minutos; si el plan vence, prepáralo de nuevo.

Brida verifica los archivos descargados antes de añadirlos al inventario. Al terminar, abre la ficha del modelo y pulsa **Probar** para comprobar que responde. En **Descargas** puedes seguir el avance, pausar una descarga compatible, reanudarla o reintentarla. Si una transferencia se interrumpe, Brida conserva los tramos ya verificados cuando puede reutilizarlos.

## 15. Descubrimiento, favoritos y comparaciones

1. En **Recomendados**, abre una sugerencia y revisa la ficha del modelo.
2. En **Búsqueda semántica**, escribe lo que quieres encontrar, elige un ámbito y ajusta los filtros. La búsqueda compara el significado de tu consulta con el contenido disponible.
3. Para localizar imágenes parecidas a una generación, abre su ficha en **Galería** y elige **Buscar similares**.
4. En **Comparador**, añade hasta cuatro modelos, revisa sus datos o mediciones y guarda la comparación si quieres volver a ella.
5. Marca modelos como favoritos. Abre **Favoritos** para filtrarlos, crear una colección y asignar cada modelo a ella. Para localizar un favorito de nuevo en su catálogo, abre el menú **Más** y elige **Buscar en Hugging Face** o **Buscar en Civitai**.

## 16. Motores

Abre **Motores** y elige qué ver en el menú de la cabecera, que empieza en **Catálogo**:

| Vista | Para qué sirve |
|---|---|
| **Catálogo** | Consultar motores y preparar una instalación. |
| **Entornos** | Revisar los entornos que algunos motores necesitan para funcionar. |
| **Nodos de ComfyUI** | Consultar los complementos que amplían el entorno visual de generación ComfyUI. |
| **Curvas** | Comparar mediciones publicadas de velocidad según el modelo y la longitud de contexto. |
| **Benchmarks** | Consultar o ejecutar mediciones de rendimiento para texto, imagen, vídeo, voz, música, 3D, búsqueda semántica y decisión. |
| **Pruebas pesadas** | Revisar mediciones que conviene hacer cuando el equipo está libre. |
| **Servidores** | Consultar y controlar los servicios de los motores. |
| **Novedades** | Consultar novedades de motores conocidos y revisar las opciones disponibles. |

**LM Studio** es una app aparte: si la tienes, Brida reconoce sus modelos y mide su motor, pero no la instala, no mueve sus archivos y no la abre por su cuenta.

1. Para instalar un motor, abre **Catálogo**, selecciona el motor, revisa lo que se va a instalar y pulsa **Instalar**. Brida muestra el avance y verifica el resultado antes de dejarlo disponible. Si la comprobación falla, conserva la versión anterior cuando corresponde.
2. **Benchmarks** enseña tu última medida. Pulsa **Medir** para repetirla; en **Opciones de la medida** eliges otro modelo, otra modalidad o cuántas veces se mide. Un *benchmark* mide el rendimiento del motor en una tarea. En **Curvas**, selecciona un modelo y hasta dos motores para consultar las medidas publicadas. Allí aparece **Dos usuarios a la vez** cuando existen datos; Brida no crea resultados que no estén disponibles.
3. Abre **Nodos de ComfyUI** para consultar complementos del entorno visual ComfyUI. En la ficha de ComfyUI, revisa **Aceleración Apple Silicon** y confirma su instalación o retirada si decides continuar.

Las versiones nuevas de los motores y de sus piezas se instalan solas, salvo que lo desactives en **Ajustes** → **Actualizaciones automáticas**. Brida prueba cada una, vuelve a la anterior si falla y nunca cambia un motor que está trabajando. Los modelos no se descargan solos: Brida avisa y tú decides la descarga.

Si instalaste tú la versión de un motor, su ficha dice **Esta versión la pusiste tú** y ofrece **Usar la de Brida…**. Brida no la actualiza ni la cambia; si pasas a la de Brida, la tuya no se borra.

Algunos motores son experimentales. llama.blood se puede instalar, pero su versión actual todavía no sirve para conversar: no tiene servidor y solo abre Llama 3.2 de 1B y 3B. Su ficha avisa encima de **Instalar** de que todavía no sirve para conversar y, en **Canal**, dice que es experimental y que la versión está fijada a un commit. Se compila en este Mac con la versión de Blood que fija su ficha: la cadena se descarga con su SHA-256, las dependencias se traen encerradas, la compilación corre sin red y la cadena se borra al acabar. No se instala solo y su versión queda fijada: Brida mira cada versión nueva una vez por semana, avisará cuando sirva para tus modelos y te pedirá confirmar antes de compilarla y probarla.

### Quitar un motor que no usas

1. En **Catálogo**, abre la fila del motor y pulsa **Desinstalar**. Brida dice cuánto libera, cuándo lo usaste por última vez, qué modelos lo usan y con cuál seguirá cada uno.
2. Confírmalo. Se borran sus versiones y sus archivos de instalación. Tus modelos, ajustes y medidas se quedan. Si se está usando, se quita solo en cuanto queda libre; hasta entonces puedes elegir **Dejarlo instalado**. Si guardaste algo tuyo en su carpeta, no se toca y la hoja lo dice.
3. El motor sigue en la lista como **No instalado**, con lo que ocupará. Nada lo vuelve a instalar hasta que pulses **Instalar**, y al instalarlo cada modelo vuelve al motor que tenía, salvo que hayas elegido otro tú. Si un modelo se quedó sin motor, también le vale otro que instales y pueda con él.

Si un modelo se queda sin motor, su ficha lo dice y ofrece instalarlo. El Estudio hace lo mismo cuando falta el único motor de una modalidad. Los motores que no instaló Brida no se pueden quitar desde aquí: la fila explica por qué.

## 17. Servidores de motor

1. En **Motores**, abre **Servidores** y revisa la versión, el estado y el registro del servicio que te interesa.
2. Ajusta el inicio del servicio desde sus controles. Antes de arrancarlo o cambiarlo, lee el estado que muestra Brida.
3. Abre **API local unificada** para consultar la dirección de conexión. Una API es una dirección que permite a otras aplicaciones comunicarse con el servicio. De fábrica, Brida acepta conexiones solo desde este Mac y ofrece compatibilidad con formatos de OpenAI, Anthropic y Ollama. Si activas el inicio de sesión automático, revisa el aviso y confirma el cambio.
4. Para usar tus modelos desde otros equipos de tu red, abre **Ajustes** → **Red local** y activa **Abierta a la red local**. Lee el aviso y pulsa **Abrir**: Brida te da la dirección y una clave con **Copiar clave**. Lo que se envía y recibe viaja sin cifrar, también la clave, que es la misma para todos los equipos: ábrela solo en una red de confianza. Sigue abierta al reiniciar el Mac hasta que la cierres; al cerrarla, esa clave deja de valer.
5. En **Ajustes** → **Puertos**, revisa el **Rango de los modelos** y cámbialo con **Cambiar**, o vuelve al de fábrica. Brida da a cada modelo un puerto libre de ese rango. Si otro programa ocupa el puerto de un gestor, Brida usa otro libre y actualiza los programas conectados; si alguno estaba abierto, ciérralo y vuelve a abrirlo.

## 18. Programas

En **Programas** están las herramientas de chat y desarrollo que pueden usar los modelos de Brida, como Claude Code o Codex. La pestaña **Tus programas** enseña primero los que tienes instalados y con qué modelo está conectado cada uno. Los demás están plegados en «Más programas»: pulsa una fila para leer sus detalles, o su botón **Instalar**.

El primero es siempre OMP, para conversar y programar con tus modelos sin cuentas ni claves. Elige el modelo en **Conectar con** y pulsa **Abrir**: se abre dentro de Brida, en **Trabajar**. Si no lo tienes, su botón lo instala; la puesta en marcha también lo hace. Si ya tenías OMP, Brida usa los tuyos y no cambia sus ajustes: en tu OMP solo añade los modelos de este Mac a los que ya tenías. Los demás programas se abren en Tern, otro terminal, si lo tienes, y si no en el de macOS. Si prefieres que OMP también se abra fuera, elígelo en **Ajustes** → **Terminal**.

Brida conecta sola los que encuentra y les pone un modelo. Si prefieres otro, elígelo arriba, en **Conectar con**, y pulsa **Usar el modelo elegido** en su fila. **Conectar** lo hace a mano. Codex, Claude Code, Hermes Agent y OpenClaw se abren con una carpeta aparte y el tuyo de siempre no cambia; en ellos, **Desconectar** borra esa carpeta, con las conversaciones que tuviste en ella. En los demás quita lo que Brida añadió a su configuración. **Detalles** dice qué hace en cada uno. Brida no cambia tus cuentas, tus claves ni tus permisos. En **Avanzado: servidor y prueba** puedes indicar una dirección local y probar que responde.

La pestaña **En marcha** muestra los programas abiertos. En OMP, **Abrir** lo abre donde hayas elegido con el modelo que está usando o, si no hay ninguno cargado, con el más adecuado; en los demás, enseña la carpeta de su configuración. Brida no abre otro programa solo porque entres en esta sección.

### Trabajar con tus archivos

En el Asistente, el modelo te contesta y maneja Brida. En **Trabajar** hace cosas con los archivos de una carpeta: ordena, corrige, escribe o programa. Di qué quieres con tus palabras, elige la carpeta y el modelo y pulsa **Empezar**. Si falta OMP, ese mismo botón lo instala. También se llega desde el menú de un modelo en **Inventario**, su ficha, la búsqueda con ⌘K, la barra de menús y, en el Finder, con **Servicios** → «Trabajar aquí con Brida».

1. Elige la carpeta y el modelo, escribe lo que quieres y pulsa **Empezar**. Si falta OMP, ese mismo botón lo instala.
2. Sigue lo que hace en el terminal. Cuando te pida permiso o te pregunte algo, la franja de abajo te avisa y **Contestar** (⇧⌘U) te lleva. Deja **Preguntar antes de cambiar archivos** marcado si quieres que pregunte antes de tocar nada.
3. Si te vas, cierra la pestaña o la app: al volver sigue donde iba, y lo que escribiste sin empezar sigue guardado.

Pregunta antes de cambiar archivos o ejecutar algo. La carpeta es dónde empieza, no un límite. Si quitas **Preguntar antes de cambiar archivos**, podrá ejecutar cualquier cosa en el Mac sin decírtelo; se recuerda solo para esa carpeta. Lo que llega de un enlace, de Atajos o del Asistente siempre pregunta y nunca empieza solo. Si la carpeta trae ajustes propios para OMP, mientras preguntes no se usan ni se cargan extensiones: podrían saltarse la pregunta. Brida te lo dice en la sesión. Tampoco reparte el trabajo entre varios agentes, porque los demás no te preguntarían.

También puede usar Brida: mirar qué modelos hay, encender uno, generar una imagen o un modelo 3D. Consulta sin molestarte, pero cada cosa que cambie algo te la pregunta Brida en una tarjeta, aunque hayas quitado la casilla. Si nadie contesta en cinco minutos, no se hace.

Cada conversación es una pestaña. Puedes cerrar la ventana, o Brida entera: sigue trabajando, y al volver la encuentras donde iba. Lo que dejaste escrito sin empezar también sigue ahí. La franja de abajo dice qué está haciendo y cuánto lleva: esperar su turno, encender el modelo, leer tus instrucciones o preparar la respuesta. Si te pide algo, **Contestar** te lleva a él. El modelo se va encendiendo mientras escribes, si cabe sin apagar otro; la primera respuesta aún puede tardar, porque antes lee todas tus instrucciones. Las que cierras quedan en **Seguir con**. Puedes cambiar de modelo a mitad: la conversación se conserva. Si alguna no se puede abrir, **Volver a escribirlo** te devuelve al principio con el mismo texto, para elegir otra carpeta u otro modelo. Si un programa deja de contestar, su pestaña no se cierra sin más, porque podría seguir cambiando archivos: **Terminarlo** lo para del todo y conserva la conversación.

En el terminal puedes soltar archivos, que se escriben con su ruta, y pegar una imagen con ⌘V para que el modelo la vea, si sabe leer imágenes. La lupa (⌘F) encuentra cualquier cosa que haya salido en el terminal.

Con el teclado en el terminal, Tab y Esc son del programa. ⌃Tab sale hacia los botones; ⌘T empieza otra sesión, ⇧⌘W cierra la pestaña, ⇧⌘[ y ⇧⌘] cambian de una a otra y ⇧⌘U va a la que te espera. En un teclado español, macOS cambia las dos primeras por otras teclas: el menú **Trabajar** dice cuáles. Si activas los avisos en **Ajustes**, macOS te dice cuándo ha terminado o te necesita.

### Tareas: varias a la vez

En **Trabajar**, la pestaña **Tareas** reúne lo que has encargado. Cada tarea trabaja en una copia de tu carpeta: la original no cambia hasta que miras lo que ha hecho y decides. Si pides algo en una carpeta donde ya se está trabajando, Brida te ofrece **Hacerlo en una copia** o **Esperar a que acabe**; si lo prefieres antes, en el menú de la carpeta eliges **En una copia** o **Trabajar en la carpeta**.

1. Abre **Trabajar** → **Tareas** y pulsa **Nueva** (⌘T). Escribe lo que quieres, elige la carpeta y el modelo y pulsa el botón para empezar, que dice **Empezar** o **Poner en la cola** según haya otra tarea en marcha. Arriba se lee si empieza ya o qué espera. En **Más** están **Comprobarla al acabar**, **La lee**, el campo **Pruebas: la orden del proyecto** (para cambiar la orden con la que se pasan las pruebas), el **Límite de tiempo** y **Leer mis instrucciones de OMP**.
2. Si quieres que vaya detrás de otra, elige después de qué tarea va y, si procede, marca **Seguir sola**: empieza en cuanto la anterior acabe bien, desde lo que dejó hecho y sin tocar tu carpeta. Si no la marcas, espera a que lleves la anterior a tu carpeta.
3. Sigue las tareas en **Te esperan**, **En marcha**, **Después** y **Terminadas**. Cada fila dice en una frase qué pasa —como **Pide permiso**, **Pide internet** o **Lista para revisar**— y lo último que ha hecho su programa: qué lee, qué cambia o qué ejecuta. Lleva el botón que toca: **Contestar**, **Revisar**, **Ver** o **Seguir**, entre otros; en el menú de la fila están **Parar** y las demás acciones. Si una tarea pide internet, Brida pregunta por dominio antes de dejarla salir: puedes responder **No dejar**, **Dejar en esta tarea** o **Dejar en todo el proyecto**; si no contestas, se le dice que no.
4. Al acabar, Brida pasa las pruebas del proyecto en una copia aparte y revisa los cambios otro modelo o, si no cabe al lado, el mismo en otra conversación; lo importante vuelve a la tarea para que lo arregle. En la ficha ves **Lo que ha hecho, paso a paso** sin entrar en el terminal, los **Guardados**, la memoria que usa, el tiempo y los tokens, y puedes volver a uno de ellos.
5. Cuando esté **Lista para revisar**, pulsa **Ver los cambios** (⇧⌘D). Los archivos van uno detrás de otro, con la lista a un lado para ir a cualquiera (N y P pasan al siguiente y al anterior); si prefieres verlos de uno en uno, quita **Todos seguidos** (T). Elige **Lado a lado** o **Seguido**, busca en el código con ⌘F, marca lo que ya has leído con **Visto**, comenta una línea con **Comentar** y manda todos los comentarios juntos con **Pedir arreglos…**. En **Avisos y comentarios** → **Mira antes de aceptar** ves lo que se ejecuta solo, las posibles claves, los enlaces que salen de la carpeta y los caracteres invisibles.
6. Pulsa **Llevar a mi carpeta** solo cuando lo hayas visto. Si choca con cambios tuyos, no toca nada y lo dice. Si lo lleva, **Deshacer** devuelve tu carpeta a como estaba, salvo lo que hayas cambiado después. **Descartar** para la tarea y guarda lo hecho 30 días en **Terminadas**, de donde puedes **Recuperar**; si hay archivos sin guardar, te dice cuáles se perderían. **Copias de las tareas** dice lo que ocupan y permite borrarlas ya; las descartadas se borran solas a los 30 días y, en las ya llevadas, a los 30 días se quitan sus archivos —si no hay cambios sin guardar y no está en uso— y los guardados se borran 30 días después.
7. Las que ya no quieras ver en **Terminadas**, sácalas con **Quitar de la lista** (⌫) o **Quitar todas de la lista**. No borra nada: ni lo que llevaste a tu carpeta ni la copia, y si en ella queda algo sin llevar te lo dice antes. Lo puedes **Deshacer** durante un día.

### Trabajar con Claude Code o Codex

Si ya tienes Claude Code o Codex instalados y con tu sesión abierta, puedes elegirlos en **Trabajar** en lugar de un modelo de este Mac, para una tarea o para trabajar en la carpeta.

1. En el menú donde eliges el modelo salen los dos, detrás de tus modelos. El que está sin sesión se ve, pero no se puede elegir: ábrela antes en su programa, porque Brida no la abre por ti. De fábrica se trabaja con OMP y un modelo de este Mac.
2. Brida lanza el programa tal como lo tienes, sin modificarlo: no lee ni copia tus credenciales, no cambia de cuenta ni se pone en medio de su uso. Solo le pide, en esa sesión, que avise de cuándo trabaja, pide permiso o acaba. Ese trabajo sale a Internet con tu cuenta y gasta tu plan, y se lee antes de empezar.
3. Una tarea suya solo empieza cuando lo pides. Para que también pueda empezar desde la cola, ir detrás de otra o arreglar lo que vea el repaso, activa el permiso que sale al crearla y en su ficha. Vale para todas las tareas de ese programa y lo quitas en el mismo sitio: la que esté en marcha acaba su turno y no empieza ninguna más.
4. Al abrirse en una copia nueva, el programa puede preguntarte si te fías de la carpeta. Contéstale en su terminal; Brida no lo hace por ti.
5. Si tu cuenta se queda sin cupo, la tarea lo dice con las palabras del programa y sus demás tareas esperan. Cuando vuelvas a tener, pulsa **Seguir**: continúa la misma conversación. En el menú de la tarea también puedes pasarla a otro programa o a un modelo de este Mac, que recibe el encargo y sigue con los cambios ya hechos.
6. Lo demás es igual que con OMP: copia aparte, estado, pruebas, repaso con un modelo de este Mac, revisar los cambios y **Llevar a mi carpeta**. No van en el recinto de Brida, sino en el suyo, y la ficha dice qué protege y qué no.

### Repartir un encargo

En una copia, **Repartirlo…** pide a un modelo de este Mac que parta lo que has escrito en tareas, seis como mucho. Mira el proyecto sin cambiar nada y propone nombre, encargo, orden y archivos de cada una. Cambia lo que quieras, elige con quién va cada una y pulsa **Crear las tareas**: hasta entonces no se crea ninguna.

Las tareas de una misma carpeta pueden contarse cosas, como que una ha cambiado el nombre de algo que usan las dos. La otra lo lee al empezar su turno siguiente, como información y no como una orden tuya, y lo ves en su ficha, en **Con las otras tareas**.

Los cambios que ya estén en la carpeta de un proyecto también se revisan así, desde **Proyectos**.

## 19. Actividad y Uso

1. Abre **Actividad**. Cada fila dice qué pasó, a qué y cómo acabó; despliégala para leer lo que anotó el programa que lo hizo.
2. Para ver los avisos, despliega **Otros datos** y pulsa **Abrir** en el panel **Avisos**. También puedes abrirlos desde la barra de menús.
3. Para revertir una acción compatible, usa **Edición** → **Deshacer**. Usa **Rehacer** para aplicarla de nuevo.
4. Abre **Uso** y elige un periodo, de hoy a los últimos 90 días. Verás cuántas peticiones han hecho tus programas y tú, cuánto tardan los modelos en empezar a contestar y a qué velocidad escriben, a qué días y horas trabajan, cuáles usas más y qué has creado en el Estudio. En **Guardar estas cifras** las exportas en CSV o JSON; nunca incluyen lo que escribiste ni lo que te contestaron. Para ver cuánto habrías pagado en un servicio de pago, elige con cuál comparar; sin elegirlo no se enseña ninguna cifra.

## 20. Almacenamiento

En **Ajustes** → **Almacenamiento**, revisa el **Disco principal**, los discos conectados y lo que tiene asignado cada uno. Pulsa **Cambiar el disco principal** para elegir otro disco principal y revisar el plan de copia. **Todo en** lleva todas las bibliotecas al mismo disco. En **Repartir por tipo de contenido** eliges disco para cada una, y **Repartir por espacio** lo hace por ti entre los disponibles. El interruptor **Proteger el disco interno del Mac** controla si Brida permite usar el disco interno para los datos.

En **Puesta en marcha**, **Cambiar carpeta…** pregunta dónde quieres guardar tus modelos y enseña los discos que valen, con lo que les queda libre. En **Ajustes**, las bibliotecas se asignan por disco y tipo de contenido, no por carpetas. La sección **Almacenamiento** enseña cuánto sitio queda, qué puedes liberar y, en **Qué ocupa el disco**, un mapa: pulsa un bloque para ver qué hay dentro, modelo a modelo. Las carpetas y los archivos, uno a uno, están en **Más detalles**.

Puedes guardar modelos, cachés y generaciones en el disco interno, en uno externo o en un volumen de red. Los motores son programas: instálalos solo en discos internos o externos conectados a este Mac. El disco interno siempre puede alojar un motor, incluso si **Proteger el disco interno del Mac** está activo para los datos. Los motores nunca se instalan en red.

Al cambiar de disco principal puedes mover tus modelos o empezar vacío. Si empiezas vacío, los modelos y los motores que ya tenías se quedan donde están y Brida los sigue usando mientras ese disco esté conectado; lo nuevo se guarda en el disco elegido.

### Optimizar espacio

**Almacenamiento** enseña primero lo que puedes liberar, de más a menos: modelos y motores que no usas, versiones anteriores, archivos de instalación, copias repetidas y conversaciones guardadas. Los archivos de un mismo modelo van juntos en una línea; ábrela para verlos uno a uno. Cada línea dice qué es, qué se pierde y cómo se vuelve a tener. Marca las que quieras, pulsa el botón de liberar y confirma. Al acabar, Brida dice lo que se ha liberado de verdad, medido en el disco. No borra nada de esa lista sin ti.

Un motor sale aquí si lleva más de 30 días instalado, no lo has usado en ese tiempo y no está en marcha. Si marcas varios, la confirmación cuenta lo que pasa al quitarlos todos.

Los tamaños cuentan una sola vez los archivos que comparten espacio, así que una línea puede ocupar menos que en el Finder.

### Conversaciones guardadas en disco

Algunos motores guardan lo que un modelo ya ha leído para responder antes. No son tus chats: borrarlas solo hace que la siguiente respuesta tarde más. **Conversaciones guardadas en disco** enseña lo que ocupa cada modelo y el límite para todos. En **Automático** es como mucho el 5 % del disco y deja siempre 100 GB libres. Un cambio de límite vale la próxima vez que arranque cada modelo. Si a uno no le toca sitio, porque hace más que no lo usas o porque elegiste no guardar, lo que tenía se borra cuando está apagado. **Vaciar** espera a que el modelo se apague. Si pusiste un límite en los ajustes de un modelo, Brida lo respeta. Si otro programa usa el mismo motor, lo suyo sale aparte y Brida no lo borra por su cuenta.

### Archivos borrados que siguen ocupando

Si un programa mantiene abiertos más de 10 GB de archivos ya borrados, **Almacenamiento** lo nombra y dice qué hacer. Brida no cierra programas por ti.

Si un volumen de datos se desconecta, Brida conserva la asignación y detiene las escrituras en ese destino. No cambia al disco interno por su cuenta. Al reconectar el volumen, Brida puede volver a usarlo.

## 21. Cuentas

En **Cuentas**, vincula Hugging Face o Civitai para descargar los modelos que piden una cuenta: pega su clave de acceso, que esas webs llaman *token*, y pulsa **Vincular**. Brida la guarda en el llavero de macOS. Para retirarla, abre **Más** y elige **Desvincular**.

## 22. Ajustes

1. En **Ajustes**, escribe un tema en **Buscar en Ajustes**. Abre el resultado para ir al panel correspondiente.
2. Consulta esta tabla para elegir el panel:

| Panel | Para qué sirve |
|---|---|
| **Estilo** | Elegir entre 15 estilos y probarlos pasando por encima; **Brida** tiene además seis colores. Ajustar el cristal, los iconos, los títulos, la letra, el dibujo del fondo, la densidad y la forma de moverse por separado, guardar tus combinaciones o pulsar **Sorpréndeme**. Se deshace con ⌘Z. |
| **Icono del Dock** | Elegir el icono que aparece en el Dock. |
| **Idioma** | Elegir el idioma de los textos y formatos de Brida. |
| **Tamaño de texto** | Elegir entre cinco tamaños de letra, del estándar a uno la mitad más grande. Vale para Brida, la barra de menús y el widget. |
| **Movimiento** | Elegir cuánto se mueve Brida: como en macOS, completo o reducido. |
| **Fondo y mira** | Elegir el fondo y activar o desactivar la mira de la barra lateral. |
| **Contenido** | Decidir si Civitai muestra contenido adulto y si difumina sus miniaturas. |
| **Generaciones** | Elegir entre guardar las salidas temporalmente o conservarlas en la Galería. |
| **Cuánto siguen encendidos los modelos** | Definir cuánto tiempo permanece cargado cada modelo. |
| **Perfil de rendimiento** | Revisar el plan de rendimiento disponible para el servicio local. |
| **Caché** | Consultar y limitar las miniaturas guardadas; también puedes purgar las menos usadas. |
| **Almacenamiento** | Cambiar el disco principal, revisar los discos y asignar bibliotecas por disco. |
| **Avisos** | Elegir qué avisos recibes. |
| **Spotlight** | Controlar qué información de Brida aparece en la búsqueda de macOS. |
| **Actualizaciones automáticas** | Configurar las actualizaciones de motores y componentes compatibles. |
| **Actualización de Brida** | Elegir si Brida se actualiza sola, ver qué versión tienes o instalar la nueva ahora. |
| **Sonidos de interfaz** | Activar o desactivar los sonidos de Brida. |
| **Tareas en segundo plano** | Decidir si Brida trabaja con la ventana cerrada y preparar la desinstalación quitando las tareas y los servicios que dejó en macOS. |
| **Conversaciones nuevas** | Elegir si el Asistente empieza con las herramientas de Brida o solo conversando. |
| **Control del Mac** | Revisar los permisos y el componente para que el Asistente maneje otra app por ti, y parar la sesión abierta. |
| **Modo seguro** | Evitar que Brida cargue motores o inicie tareas nuevas. |
| **Recuperación tras un cierre** | Consultar qué tareas se recuperaron al volver a abrir Brida. |
| **Terminal** | Elegir dónde se abre OMP: dentro de Brida, en Tern o en el terminal de macOS. Desde aquí se instala Tern si falta. |
| **Puertos** | Ver y cambiar el rango de puertos de los modelos, o volver al de fábrica. |
| **Red local** | Abrir o cerrar el acceso a tus modelos desde otros equipos de la red y copiar la clave. |
| **Cifras para Prometheus** | Controlar la exportación local de métricas para herramientas de seguimiento. |
| **Privacidad** | Abrir la hoja **Centro de privacidad**, donde revisas las conexiones de red de Brida y los datos guardados en este equipo. |
| **Cuentas enlazadas** | Consultar las cuentas vinculadas y sus referencias. |
| **Manual** | Abrir el manual de Brida. |
| **Atajos** | Consultar o cambiar las combinaciones de teclado. |
| **Acerca de** | Consultar la información de Brida. |
| **Restablecer Brida** | Revisar y confirmar el restablecimiento de ajustes. |
| **Primera ejecución** | Elegir en qué disco van los modelos con **Dónde guardar los modelos…** o repetir el recorrido con **Puesta en marcha…**. |
| **Copia de seguridad** | Exportar o importar paquetes y preparar la migración a otro Mac. |

Pulsa **Abrir el manual de Brida** desde el panel **Manual** para consultar la ayuda. En **Atajos**, pulsa **Cambiar atajos…** para editar combinaciones.

### Estilos e iconos

1. Abre **Ajustes** → **Estilo**, pasa por encima de un estilo para probarlo en toda la ventana y pulsa para quedártelo. Claro u oscuro sigue a macOS.
2. Ajusta por separado las **Piezas**: **Cristal**, **Iconos**, **Títulos**, **Letra**, **Dibujo del fondo**, **Densidad** y **Movimiento**. Con **Volver a las del estilo** recuperas las del estilo elegido.
3. Para guardar tu combinación, pulsa **Guardar este estilo**, escribe el **Nombre del estilo** y pulsa **Guardar**. La tienes en **Tus estilos**.
4. Pulsa **Sorpréndeme** para que Brida elija otro estilo con piezas que combinan; se deshace con ⌘Z.
5. Para el icono del Dock, abre **Ajustes** → **Icono del Dock** y elige el que prefieras. **A juego con el estilo** lo cambia cuando cambias de estilo.

## 23. Copia de seguridad y restablecimiento

### Guardar y recuperar una copia

1. Abre **Ajustes** → **Copia de seguridad** y pulsa **Guardar copia…**, **Recuperar copia…** o **Migrar a otro Mac…**. Desde el menú **Archivo** también tienes **Guardar copia…** y **Recuperar copia…**.
2. Elige qué preferencias e información quieres incluir y guarda o abre el paquete.
3. Al recuperar, revisa en pantalla el resumen de lo que cambiará y confirma solo si quieres aplicarlo.
4. Las cuentas no viajan en la copia: después de importarla, vuelve a vincular las que necesites desde **Cuentas**.

Las conversaciones van enteras: el historial, el texto que Brida leyó de los documentos, las etiquetas, las comparaciones, los ajustes del chat, su persona y su memoria. De las imágenes va solo el nombre. No van la Galería, los proyectos, los estilos y el glosario del Estudio, las instrucciones guardadas, los alias de los modelos ni los modelos. Los perfiles de los modelos que todavía no están en este Mac esperan y se aplican al abrir Brida con el modelo instalado. Las recetas de modelos se guardan como referencia y no cambian tus modelos.

Una copia hecha con esta versión no se puede abrir con una Brida anterior, que lo dirá. Las copias antiguas se siguen pudiendo restaurar.

Las credenciales de las cuentas no se incluyen en la copia. Si en un texto hay una clave de acceso que Brida reconoce, la copia la lleva tapada y te avisa. Después de importarla, vuelve a vincular las cuentas que necesites desde **Cuentas**. Antes de restablecer Brida, lee el resumen que aparece en pantalla y confirma solo si quieres aplicar esos cambios.

## 24. Barra de menús y widget

El icono de Brida en la barra de menús de macOS abre un panel. En él ves cuánta memoria usan los modelos, cuánta usa todo el Mac y si va bien, cómo ha ido en la última hora, qué modelos están cargados, los tres programas que más memoria gastan aparte y hasta cinco avisos por resolver. El botón de cada aviso lleva a lo que lo arregla.

En cada modelo cargado puedes **Quitar de la memoria** o **Mantener cargado**. Su menú de los tres puntos abre **Trabajar** con él. Si en Ajustes elegiste otro terminal, lo abre en OMP allí; si falta OMP, te lleva a **Programas** a instalarlo. Si algún programa lo está usando, Brida te dice cuál y te pregunta antes de cortarlo. Pulsa la línea del Mac para saber qué quiere decir y cuánto ha pasado al disco. Lo demás está en **Más**: motores y programas, almacenamiento, novedades y actividad reciente. Pulsa una parte para desplegarla, o hazlo con la tecla Opción para abrirlas o cerrarlas todas. En **Motores y programas** puedes cambiar el puerto de un modelo.

Los dos botones de abajo a la derecha llevan a **Añadir modelos**, con lo que Brida recomienda para este Mac, y a **Motores y mantenimiento**, con la versión que usas de cada motor y cómo está. Si necesitas pedir ayuda, **Copiar diagnóstico** copia sus datos técnicos, sin rutas ni claves.

Si Brida ha preparado un arreglo, lee el aviso y pulsa **Revisar en Brida** para ver qué va a cambiar. Desde la barra solo puedes revisarlo; allí no se repara nada.

El panel tiene dos pestañas, **Modelos** y **Utilidades**, y se abre en la última que usaste. Las utilidades vienen apagadas. La primera vez eliges cuáles quieres; después, en **Elegir utilidades** las ordenas, quitas del panel las que no quieras ver y enciendes o apagas las demás. Si una necesita un permiso de macOS, antes de pedirlo te dice para qué. Al apagarla se para y se borra lo que guardaba, menos los vídeos que grabaste, que siguen en su carpeta. También llegas a ellas desde Brida: busca una por su nombre, o por lo que hace, con ⌘K o en **Ajustes**. Si está apagada, se abre la lista con ella señalada.

### Utilidades de la barra

1. Abre **BridaBarra**, elige la pestaña **Utilidades** y pulsa **Elegir utilidades**. Las utilidades vienen apagadas.
2. Marca las que quieras ver, ordénalas y enciende cada una. Si una necesita un permiso de macOS, antes de pedirlo te dice para qué.
3. Para abrir una directamente desde Brida, búscala por su nombre o por lo que hace con ⌘K o en **Ajustes**. Si está apagada, se abre la lista con ella señalada.
4. Para apagar una utilidad, desmárcala en **Elegir utilidades**: se para y se borra lo que guardaba.

- **Portapapeles.** Guarda los textos, enlaces, imágenes y archivos que copias para volver a usarlos. Escribe para buscar, elige con las flechas y pulsa Retorno para copiarlo otra vez; con Mayúsculas, sin formato. ⌘1 a ⌘9 copian los primeros, ⌘P fija el elegido y ⌘⌫ lo borra. ⌃⌘V lo abre desde cualquier app. En su menú de los tres puntos, o en **Ajustes**, puedes excluir una app. En **Ajustes** también decides cuántas copias se guardan, durante cuánto tiempo y si se pegan directamente. No guarda lo que venga marcado como secreto, lo que copies en las apps de contraseñas más usadas ni lo que llegue de tu iPhone. Una contraseña copiada en el navegador, también desde la extensión de tu gestor, puede no llevar esa marca: pausa el historial o excluye el navegador.
- **Mantener activo.** El Mac no se duerme durante el rato que elijas, hasta que se cierre una app o hasta que lo pares. En un portátil se para solo con menos del 20 % de batería. Con la tapa cerrada solo aguanta con corriente y una pantalla externa.
- **Monitor del sistema.** Procesador, gráfica, memoria, red y disco, ahora y en la última hora, y los cinco programas que más procesador, memoria o energía gastan. El porcentaje de cada programa es de todo el procesador, no de un núcleo como en Monitor de Actividad, y su energía es solo la del procesador. No incluye los procesos de macOS que no son de tu cuenta.
- **Ventanas.** Maximiza la ventana en la que estás sin crear otro espacio, o la lleva a una mitad, a una esquina, al centro o a la otra pantalla. Hazlo desde el panel o con los atajos: ⌃⌥ y las flechas para las mitades, ⌃⌥↩ para maximizar, ⌃⌥U, I, J y K para las esquinas y ⌃⌥⌫ para dejarla como estaba. Repetir el mismo sitio también la devuelve. En **Cambiar atajos** los cambias o los quitas. Si usas VoiceOver no se pone ninguno, porque ⌃⌥ es su tecla.
- **Cerrar con la última ventana.** Las apps que marques se cierran del todo al cerrar su última ventana. Si hay algo sin guardar, la app te pregunta. Si tiene ventanas en otro espacio, sigue abierta.
- **Sonido.** El volumen del Mac, por dónde suena, qué micrófono se usa y el volumen de cada app que esté sonando, de 0 a 150 %. La primera vez que cambias el de una app, macOS te pide permiso para el audio del sistema. Mientras no lo tenga, la app suena como siempre.
- **Brillo.** Atenúa cada pantalla, o todas a la vez, hasta el 20 %. En las de Apple también sube y baja el brillo real, como las teclas del teclado, y puedes ponerle un atajo; para eso pide permiso para controlar otras apps. En las demás, macOS solo deja atenuar. Al apagarla o cerrar la barra, cada pantalla vuelve a como estaba.
- **Texto de la pantalla.** Pulsa **Leer zona** y marca con el ratón la parte que quieras: su texto queda copiado, y también los códigos QR. Esc cancela. Necesita el permiso de grabación de pantalla.
- **Cuentagotas.** Pulsa **Elegir color** y después un punto de la pantalla: se copia en HEX, RGB, HSL u OKLCH, y los 12 últimos quedan a mano. Si el color no cabe en sRGB, te dice que HEX, RGB y HSL son aproximados.
- **Limpieza.** Busca cachés, registros, restos de apps que ya no tienes, carpetas de compilación e instaladores, y te dice cuánto ocupa cada cosa. Lo que se rehace solo viene marcado; lo demás lo marcas tú. Nada se borra del todo: va a la Papelera, y el espacio se libera al vaciarla. Lo que esté en uso se queda, y también la memoria de tus proyectos de Claude Code y las carpetas de compilación con un repositorio, un vídeo o un documento dentro. Lo que no viene marcado se puede ver antes en el Finder, con el botón de su fila. El ojo hace que no se vuelva a ofrecer. Los modelos y los motores se limpian en **Almacenamiento**, en Brida.
- **Desinstalar apps.** Elige una y verás todo lo que ha dejado: ajustes, cachés y arranques. Lo que es suyo va marcado, salvo si dentro puede haber cosas tuyas (documentos, fotos, proyectos o modelos) o si tienes otra copia de la app; lo que solo se llama igual, tampoco. Si está abierta, ciérrala antes con el botón. Las de la App Store pueden pedir tu contraseña: en ese caso, arrástrala a la Papelera desde el Finder.
- **Discos.** Cuánto queda en cada disco, qué carpetas ocupan más y expulsar los externos. Entra en una carpeta para ver lo de dentro. En su menú de los tres puntos la enseñas en el Finder o la mueves a la Papelera. Si dentro hay repositorios de Git o bibliotecas de fotos, música o vídeo, te lo dice antes. De un disco de red no se mueve nada: puede usarlo más gente.
- **Grabar la pantalla.** Pulsa **Elegir y grabar** y elige en el selector de macOS una pantalla, una ventana o una app; con **Solo una zona**, marca después la parte que quieras. Puede incluir el sonido del Mac, tu micrófono y los clics. Mientras graba hay un punto rojo con el tiempo en la barra de menús: púlsalo para parar. Los vídeos se guardan en Películas › Brida, o donde elijas.
- **Actualizar apps.** Pulsa **Buscar actualizaciones** para ver qué hay nuevo de lo que instalaste con Homebrew. Antes de instalar, Brida enseña todo lo que cambia, también los programas que Homebrew arrastra, y cuánto baja. Lo que necesita administrador no se instala desde aquí: se descarga su instalador para que lo sigas tú. Si apagas la utilidad a mitad, la que se está instalando termina y las demás no empiezan. Las apps de la App Store se actualizan en la App Store.
- **Puertos.** Enseña qué programa de tu cuenta escucha en cada puerto TCP, y si lo hace solo en este Mac o también en tus redes. **Abrir** lo abre en el navegador; **Cerrar** le pide que se cierre, nunca a la fuerza, y te dice si sigue abierto. Los de Brida y los de macOS no se pueden cerrar.
- **Avisos del Mac.** Cuando queda poco sitio en el disco, la memoria va justa, el Mac se calienta o la batería está baja, sale un aviso junto al icono de Brida. Púlsalo para ver qué hacer. No insiste: solo vuelve si empeora o si se repite pasada una hora.

**Limpieza**, **Desinstalar apps** y **Discos** funcionan sin permisos. Con **Acceso total al disco**, que es optativo, llegan también a las carpetas que macOS protege.

El widget de Brida viene en tres tamaños y sigue el estilo que hayas elegido. Muestra los modelos cargados, la memoria, lo que se está descargando y lo último que has creado. Con Brida cerrada dice de cuándo es lo que ves; ábrela para ponerlo al día.

## 25. Integración con el sistema

Brida incluye once acciones para **Atajos**: **Estado de Brida**, **Cargar un modelo o quitarlo de la memoria**, **Ejecutar benchmark** (medir el rendimiento), **Abrir sección**, **Abrir modelo**, **Nuevo chat**, **Trabajar con un modelo**, **Generar una imagen**, **Pausar descargas**, **Reanudar descargas** y **Estado de memoria**. **Cargar un modelo o quitarlo de la memoria** comprueba si el modelo cabe en la memoria disponible y abre su ficha. Nunca carga el modelo por su cuenta: si no cabe, abre la ficha igualmente y explica el motivo. macOS solo enseña estas acciones si tu copia de Brida está firmada con un certificado de Apple; sin él también pueden faltar resultados en Spotlight, que se activa en su panel de **Ajustes**.

Los enlaces `brida://` pueden abrir una sección, la ficha de un modelo, una búsqueda, una LoRA, una generación, una conversación o una acción de Brida. Por ejemplo, `brida://seccion/motores` abre **Motores** y `brida://modelo/<id>` abre la ficha de ese modelo en **Inventario**. La app solo acepta los destinos de su lista y rechaza el resto. `brida://trabajar` deja escrito un encargo en **Trabajar**, para que lo empieces tú. Un enlace navega a la vista indicada: nunca cambia datos ni inicia trabajos por sí mismo.

## 26. Privacidad y datos

| Información | Qué hace Brida |
|---|---|
| Conversaciones con un modelo local | Envía el mensaje al modelo local elegido para obtener una respuesta. |
| Documentos | Procesa las fuentes en este Mac y guarda el índice local. Las citas abren el archivo o la página de origen. |
| Búsqueda semántica | Compara el significado de tu consulta con el índice local disponible. Brida lo pone al día sola cuando el Mac está en reposo; **Actualizar ahora** lo hace en el momento. En **Estado del índice único**, **Borrar índice…** lo vacía sin tocar tus archivos. |
| Búsqueda de imágenes similares | Busca en tus propias generaciones. |
| Voz en tiempo real | La conversación de voz se procesa en este Mac. |
| Voz del Asistente | Escucha y contesta en este Mac; el sonido no se guarda en el disco y la conversación queda en el historial como texto. La voz y, si falta, el modelo de dictado se descargan una vez de Hugging Face; si ya tienes el Qwen4 y tu Mac tiene 48 GB o más, también su oído. |
| Tareas de **Trabajar** | Cada tarea trabaja en una copia guardada dentro de la carpeta de datos de Brida. Tu carpeta no cambia hasta que pulsas **Llevar a mi carpeta**; las descartadas se borran solas a los 30 días y, en las ya llevadas, a los 30 días se quitan sus archivos y los guardados se borran 30 días después. Internet está cerrado salvo los dominios que permitas. La **Actividad** guarda el título de cada tarea y qué se permitió, qué se llevó y qué se descartó, no la conversación. |
| Trabajar con Claude Code o Codex | Si los usas, el trabajo sale a Internet con tu cuenta y lo atiende su proveedor; Brida no inicia sesión ni lee tus credenciales. De cada tarea guarda el encargo, el resumen y las preguntas que el programa le manda, y los mensajes entre tareas. |
| Motores compilados en este Mac | Al instalar llama.blood, Brida descarga de GitHub la cadena Blood y las dependencias que fija su proyecto, comprueba su huella y borra la cadena al acabar; la compilación corre sin red. |
| Historial y favoritos | Brida los conserva en este equipo. Puedes incluir las conversaciones y los favoritos en una copia de seguridad si seleccionas esas secciones. |
| Búsqueda y descarga | Se conecta a Hugging Face o Civitai cuando buscas, consultas una ficha o descargas un archivo. |
| Publicaciones guardadas de X | Al traer tus marcadores, el navegador de Brida recorre tu página de marcadores de X con tu sesión; solo lee. Después añade los nuevos cada 6 h, y abre las publicaciones de las que solo tiene el enlace para leer su texto. Mientras el navegador de X está a la vista y Brida delante, mira si lo que copias es el enlace de una publicación. Las tres cosas se apagan en el menú de la sección o en el propio navegador. Brida pide las miniaturas a `pbs.twimg.com` sin cookies ni sesión, y el modelo de texto que tengas encendido en este Mac resume lo que guardas; Brida no enciende un modelo para eso ni sigue los enlaces `t.co`. |
| Internet en el chat | Viene apagado. Si marcas **Internet**, el texto de tu pregunta, y el de la anterior si es muy corta y también se buscó, se envía a DuckDuckGo o, si no contesta, a Exa (exa.ai), Parallel o Wikipedia, y según el tema a GitHub, Hugging Face, Hacker News, Stack Overflow o arXiv. Si cuentan poco, se abren las primeras páginas encontradas. Si pegas un enlace, se abre solo esa página. |
| Cuentas | Guarda las credenciales en el llavero de macOS. Las copias no incluyen tokens ni claves. |
| Copias de seguridad | Incluyen solo las secciones que elijas. No llevan modelos ni las claves de tus cuentas. |
| API local unificada | Acepta conexiones solo desde este Mac. Si abres **Red local** en **Ajustes**, otros equipos de tu red pueden usar tus modelos con la dirección y la clave que te da Brida, sin cifrar, hasta que la cierres. |
| Prometheus | Si activas **Guardar las cifras en un archivo**, Brida las guarda en un archivo local. No abre un puerto de red. |
| Avisos del sistema | No incluyen lo que escribes ni datos de los modelos. |
| Archivos de generación | Se guardan en las carpetas elegidas, según la preferencia de conservación. |

Brida solicita acceso al micrófono, al control de otras apps y a la grabación de pantalla solo cuando una función lo necesita. Revisa **Ajustes** → **Privacidad** y **Ajustes** → **Spotlight** para consultar los controles disponibles.

## 27. Instalar Brida o volver a una versión anterior

Descarga el archivo `.dmg` desde las publicaciones del proyecto en GitHub, ábrelo y arrastra **Brida** a la carpeta Aplicaciones. La guía de instalación, en esa misma página, explica cómo comprobar la descarga, qué hacer si macOS bloquea la primera apertura y cómo desinstalar por completo.

### Actualizaciones

1. Deja **Actualizar Brida automáticamente** encendido en **Ajustes** → **Actualización de Brida**: Brida busca la versión nueva y la instala cuando dejas de usarla.
2. Si prefieres decidir tú, apágalo. Allí pulsa **Preparar la versión nueva**, y después **Instalar y volver a abrir**.
3. **Comprobar ahora** busca en el momento; **Actualizar ahora** no espera a que dejes de usar Brida. **Aplazar una semana**, **Volver a ofrecer la versión** y **Descartar la copia** controlan la versión ofrecida.
4. Los motores y sus piezas se actualizan solos, salvo que lo desactives en **Ajustes** → **Actualizaciones automáticas**. Una versión que no arranca se deshace sola.

Una Brida descargada del proyecto se actualiza sola. Busca versiones nuevas al abrirse y una vez al día, la descarga en segundo plano, comprueba que la ha firmado el proyecto y la instala cuando lleves diez minutos sin usar Brida, o cuando la cierres. Si estaba abierta, se cierra y se vuelve a abrir donde estaba. Nunca lo hace con una respuesta, una descarga, una creación, un entrenamiento, una medida, una instalación o un diálogo en marcha, ni mientras hablas con el Asistente o suena un audio o un vídeo de tu Estudio o tu Galería, ni con un texto a medio escribir. Tampoco descarga con datos reducidos, con poca batería o con el disco justo: **Ajustes** → **Actualización de Brida** te dice a qué espera.

Después, una línea en la ventana lo cuenta y **Novedades** te enseña qué ha cambiado. También consta en **Actividad**. Si macOS ha retirado algún permiso al cambiar de versión, la misma línea ofrece **Renovar permisos**.

Si prefieres decidir tú, desactiva **Actualizar Brida automáticamente** en ese panel. Brida te avisará allí de cada versión: pulsa **Preparar la versión nueva** para descargarla y comprobarla, y luego **Instalar y volver a abrir**. Con **Aplazar una semana** esperas; con **Volver a ofrecer la versión** dejas de esperar, y con **Descartar la copia** no la instalas. **Comprobar ahora** busca en el momento, y **Actualizar ahora** no espera a que dejes de usar Brida.

Una copia que has compilado tú no se actualiza ni consulta nada, porque no sabe dónde se publican sus versiones: el panel la marca como **Compilada en este equipo**.

La app, su servicio interno y su servidor MCP se actualizan juntos. La versión anterior se guarda entera hasta que la nueva se abre y funciona. Si no lo consigue, Brida vuelve sola a la anterior, te lo dice y no intenta más esa versión; un corte de luz a mitad tampoco te deja sin Brida. Si necesitas una versión concreta, descárgala desde las publicaciones del proyecto.

## 28. Solución de problemas

| Problema | Qué puedes hacer |
|---|---|
| No aparece un modelo en Inventario | Abre **Inventario** y espera a que termine la lectura. Comprueba que la carpeta elegida esté conectada y que Brida tenga permiso para leerla. |
| No puedes cargar un modelo | Abre su ficha y revisa el motor, la memoria disponible y el mensaje de Brida. Cierra otros modelos o elige uno más pequeño si falta memoria. |
| La descarga no avanza o falla | Abre **Descargas**. Si aparece **Reintentar**, úsalo. Si el plan caducó, vuelve a preparar la descarga desde la ficha del modelo. |
| El modelo descargado no aparece | Espera a que termine la verificación. Si sigue sin aparecer, abre **Descargas** y revisa el mensaje del trabajo antes de volver a intentarlo. |
| No puedes crear cierto tipo de contenido | Abre **Motores** y comprueba que haya un motor instalado para esa modalidad. Brida muestra lo que falta. |
| Una generación se interrumpió | Consulta la **Cola** del Estudio, **Descargas** y **Actividad**. Revisa si Brida ofrece recuperar el borrador o reintentar el trabajo. |
| No encuentras un ajuste | Escribe una palabra en **Buscar en Ajustes**. También puedes usar **Buscar en Brida** con ⌘K. |
| El volumen externo o de red no aparece | Conecta el volumen y vuelve a abrir el panel de almacenamiento. Brida conserva la carpeta elegida y la usa cuando el volumen vuelve a estar disponible. |
| La API local no responde | En **Motores** → **Servidores**, revisa que **API local unificada** esté en marcha. La otra aplicación debe conectarse desde este mismo Mac, salvo que hayas abierto **Red local** en **Ajustes**. |
| Brida abre en Modo seguro | Desactiva **Modo seguro** en **Ajustes** y vuelve a abrir la tarea. Si se activó por una opción de inicio, abre Brida sin esa opción. |
| El icono de la barra de menús no aparece | Abre Brida desde Finder. Si solo falta al iniciar sesión, mira en **Ajustes** → **Tareas en segundo plano** qué dice **Abrir la barra de menús al iniciar sesión**. |
| El Asistente dice «No te oigo» o «Cambiando de micrófono» | Al poner o quitar unos auriculares, Brida abre sola el micrófono que quede y la conversación sigue. Si no llega sonido, mira si está silenciado o elige otro en Ajustes del Sistema › Sonido. Si no consigue abrir ninguno, lo dice y puedes pulsar **Volver a intentar**. |
| La voz del Asistente no empieza | Concede el micrófono cuando lo pida; si falta la voz o el modelo de dictado, Brida dice qué hay que descargar. En un Mac de menos de 48 GB o si falta el Qwen4 de SherryOmni, se habla con el dictado y tu modelo. |
| Una tarea no llega a tu carpeta | Mira si choca con cambios tuyos en la carpeta: Brida no toca nada y lo dice. Si se ha parado, pulsa **Seguir**; si te espera, pulsa **Contestar**. |
| Una tarea con Claude Code o Codex no arranca | Mira en su terminal si te pregunta algo, como si te fías de la carpeta. Si no, comprueba que el programa está instalado y con tu sesión abierta; Brida no inicia sesión por ti. |

Si un error continúa, copia el mensaje que muestra Brida y consulta el registro de **Actividad**. No compartas tokens ni credenciales al pedir ayuda.

Para revisar el sistema, abre **Asistente** → **Analizar un modelo** → **Diagnóstico** y pulsa **Comprobar todo**. Si aparecen hallazgos, pulsa **Arreglar** en el correspondiente. En la hoja **Arreglar con el Asistente**, revisa el diagnóstico y el plan; pulsa **Confirmar** solo si aceptas los cambios. Después puedes pulsar **Deshacer** si quieres revertir la reparación y la app ofrece esa opción.

## 29. Referencia de acciones

Usa esta tabla para encontrar dónde se realiza cada tarea. Los nombres en negrita coinciden con la app.

| Quieres… | Abre… | Siguiente paso |
|---|---|---|
| Revisar qué modelos tienes | **Inventario** | Abre la ficha del modelo. |
| Cargar o probar un modelo | **Inventario** | Pulsa **Cargar** o **Probar**. |
| Buscar un modelo | **Hugging Face** o **Civitai** | Abre su ficha y revisa los archivos. |
| Seguir una transferencia | **Descargas** | Abre el trabajo y revisa su estado. |
| Conversar, con o sin imágenes | **Asistente** → **Chat** | Escribe una pregunta y adjunta una imagen. |
| Consultar tus archivos | **Asistente** → **Documentos** | Elige una colección o crea una con **Nueva colección…**. |
| Que un modelo trabaje con tus archivos | **Trabajar** | Elige la carpeta, di qué quieres y pulsa **Empezar**. |
| Pedir varias tareas a la vez | **Trabajar** → **Tareas** | Pulsa **Nueva**. |
| Revisar los cambios de una tarea | **Trabajar** | Abre la tarea y pulsa **Ver los cambios**. |
| Hablar con el Asistente de viva voz | **Asistente** → **Chat** | Pulsa **Hablar** en el cuadro. |
| Trabajar con Claude Code o Codex | **Trabajar** | Elígelo en el menú del modelo, detrás de tus modelos. |
| Repartir un encargo en varias tareas | **Trabajar** | En una copia, pulsa **Repartirlo…**. |
| Generar contenido | **Estudio** | Elige una modalidad y describe lo que quieres. |
| Construir un objeto 3D | **Estudio** → **3D** | Elige **Construir con piezas** y describe el objeto. |
| Volver a una generación | **Galería** | Elige el tipo de resultado o **Papelera**. |
| Revisar los programas conectados a tus modelos | **Programas** | Abre **Tus programas** o **En marcha**. |
| Liberar espacio | **Almacenamiento** | Marca lo que sobra en **Optimizar espacio**. |
| Cambiar el disco principal o repartir bibliotecas | **Ajustes** → **Almacenamiento** | Usa **Cambiar el disco principal** o **Repartir por espacio**. |
| Ajustar un modelo | **Perfiles** | Selecciónalo y guarda el perfil. |
| Comprobar qué ocurrió | **Actividad** | Abre la acción y lee el mensaje. |
| Cambiar una preferencia | **Ajustes** | Usa **Buscar en Ajustes**. |
| Consultar un atajo | **Ayuda** → **Atajos de teclado** | Busca la acción en la lista. |

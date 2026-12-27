# Registro de cambios

[English](CHANGELOG.md) · **Español** · [简体中文](CHANGELOG.zh-Hans.md)

Formato [Keep a Changelog](https://keepachangelog.com/es-ES/1.1.0/).

## [Sin publicar]

## [0.2.1] - 2026-12-27

Los marcadores de X, donde X los enseña ahora.

### Cambiado

- **X**: el navegador ocupa la sección entera. Los mandos van en una sola fila, y **Guardar lo que copie o marque en X** y **Cerrar sesión de X** están en **Más**.

### Corregido

- **X**: **Traer mis marcadores** vuelve a funcionar ahora que X los enseña en «Historia». Brida leía la página, no la reconocía y decía que habías salido de ella.
- **X**: con una conexión lenta, Brida espera a que carguen tus marcadores en lugar de parar.

## [0.2.0] - 2026-12-27

X en Brida, y un Asistente más completo.

### Añadido

- **X**: trae todos tus marcadores con un botón o pidiéndoselo al Asistente, y guarda enlaces copiados.
- **X**: categorías que se llenan solas (vienen Blood y Rune), y una vista con los repositorios, modelos, artículos y vídeos que mencionan.
- **X**: chat del Asistente junto a lo guardado.
- **X**: **Descubrir**, con novedades de los temas que sigues y un buscador de X: palabras, cuentas y conversaciones con sus respuestas. Las novedades vienen apagadas hasta que las enciendes. El Asistente también puede leer en X.
- **X**: favoritas, notas y etiquetas; el modelo etiqueta y la persona manda. Filtros, selección de varias, exportar, búsqueda por significado y ⌘Z.
- **X**: lo que marcas o copias en el navegador de X se guarda en el momento, los marcadores nuevos llegan solos y de un enlace suelto se trae el texto y el hilo.
- **X**: avisa de las novedades de tus temas y de si X pide volver a entrar, y señala lo que ya no está en tus marcadores de X.
- **Novedades de X** ya no necesita `agent-reach` si Brida está abierta.
- **Asistente**: borra conversaciones, una o varias a la vez, y recupéralas si te equivocas.
- **Asistente**: editar o regenerar no pierde nada: vas de una versión a otra. **Continuar** sigue una respuesta cortada.
- **Asistente**: pega imágenes, guarda lo que dejas sin enviar en cada conversación, busca con ⌘F y pone títulos cortos.
- **Internet**: Brida lee páginas desde tu Mac, sin cupo y sin pasar por un servicio de lectura. Para buscar pregunta a varios buscadores y, si uno falla, prueba con otro.
- **Buscar en Brida** (⌘K) encuentra también conversaciones y lo guardado de X.

### Corregido

- **X**: vuelve el botón de guardar en el navegador, que había dejado de salir al cambiar X su página.
- El espacio libre del disco interno dice también cuánto ocupa macOS que soltaría si hiciera falta: es lo que el Finder cuenta de más.
- **Internet**: el Asistente se quedaba sin búsqueda cuando Exa llegaba a su límite.
- **Motores**: las actualizaciones pendientes se instalan solas; el instalador rechazaba una de sus propias opciones. Si una falla o el motor está en uso, Brida vuelve a probar.
- **Asistente**: si cambiabas de conversación mientras se cargaba el modelo, el mensaje o la respuesta podían acabar en otra.

## [0.1.2] - 2026-12-26

Hablar con el Asistente, más claro.

### Corregido

- Si el Mac no tiene micrófono, como un Mac mini, **Hablar** lo dice enseguida, antes de cargar la voz.
- Hablar con el Asistente cabe también con dos modelos grandes encendidos. Si no queda memoria, Brida dice cuál apagar.
- La primera vez, Brida espera a que la voz termine de cargar en vez de cortarla a los 30 segundos.

## [0.1.1] - 2026-12-26

Primera corrección de la versión pública.

### Corregido

- Brida ya no avisa de que falta algo en modelos de voz, de imagen y en piezas sueltas que están enteros.
- Los modelos que transcriben la voz, como Cohere Transcribe, aparecen con su tipo y ya no como desconocidos.
- Brida se puede compilar con el Rust de un gestor de paquetes, además del de rustup.rs.

## [0.1.0] - 2026-12-26

Primera versión pública.

### Modelos

- Búsqueda en **Hugging Face y Civitai**. Cada resultado dice cuánto ocupa y si cabe en la memoria de tu Mac.
- Descargas que se reanudan tras un corte, fijadas a una revisión y comprobadas con su SHA-256.
- **Inventario** con lo que usa cada modelo, a qué velocidad va y qué versiones nuevas hay. Junta las versiones de un mismo
  modelo y avisa si otra va claramente mejor en tu Mac.
- **Recomendados** para tu memoria, que se renuevan cada 12 horas y no repiten lo que ya tienes.
- Varios modelos a la vez si caben. Para hacer sitio se apaga el que lleva más tiempo sin usarse, nunca uno que esté
  contestando. Si vas a parar uno que un programa usa, Brida te dice cuál y espera a que aceptes.
- La visión o el borrador que le falta a un modelo se activa con un clic, tras probarlo, y se quita con otro.
- Las licencias de Hugging Face y Civitai se leen y se aceptan dentro de Brida.
- **Las cifras, en claro:** Inicio dice qué modelo tienes listo y cómo va el Mac; Uso, cuándo trabajan tus modelos y
  cuáles; Almacenamiento, qué ocupa y qué puedes liberar, modelo a modelo. Lo técnico va en «Más detalles».

### Motores

- 41 motores conocidos y 32 instalables, como llama.cpp, MLX-Serve, Ollama, ComfyUI, stable-diffusion.cpp y MLX-Audio.
- **Motores experimentales:** llama.blood se puede instalar, pero su versión actual todavía no sirve para
  conversar: no tiene servidor y solo abre Llama 3.2 de 1B y 3B. Se compila en este Mac, encerrado y sin red, con la versión
  de Blood que fija su ficha, y no se instala solo. Brida sigue sus versiones y avisará cuando sirva para tus modelos.
- Se actualizan solos con el Mac en reposo: cada versión se prueba y, si falla, vuelve la anterior. Se respeta lo que fijas o
  desactivas, y un motor que pusiste tú no se cambia ni se borra.
- Medición de cada modelo con cada motor en tu Mac, y un comparador de curvas.
- Desinstalación sin perder modelos ni ajustes. Nada automático los repone.

### Crear

- **Estudio** para imagen, vídeo, voz, música, efectos de sonido, ambientes y 3D, con cola de trabajos. Las versiones de una
  imagen se comparan y se recuperan con un clic.
- Vídeo: suavizado de movimiento 2× y 4×, continuación desde el último fotograma y generación entre dos imágenes.
- **Construir con piezas:** en Estudio › 3D, un modelo de texto construye un objeto a partir de una descripción o, si ve
  imágenes, de hasta cinco. Se ve crecer, Brida lo revisa y se queda con la mejor versión, se cambia por escrito y se guarda
  en GLB, USDZ, OBJ, STL, 3MF, STEP o PLY. Las piezas las monta Sculta, un programa GPL que Brida descarga aparte.
- **Galería** con el modelo, el motor, los ajustes y las entradas de cada resultado. «Usar en Estudio» los recupera.
- Entrenamiento de un LoRA con tus imágenes, que se puede pausar y reanudar.

### Trabajar

- **Trabajar:** un modelo tuyo hace cosas con los archivos de una carpeta, dentro de Brida. Pregunta antes de cambiar
  algo, cada conversación es una pestaña y sigue aunque cierres la app. Lo escrito sin empezar también se conserva.
- **Por dónde se llega:** el menú de un modelo en Inventario, su ficha, ⌘K, la barra de menús, Programas, el Finder,
  Atajos y el Asistente, que además sabe qué sesiones hay. Nada de eso empieza solo.
- **El terminal es de Brida:** sigue tu estilo, tu tamaño de texto y tu ajuste de movimiento, y habla tu idioma. Se puede
  buscar en él, soltar archivos y pegar imágenes.
- **Qué está pasando y cuánto lleva:** si espera su turno, enciende el modelo, lee tus instrucciones o prepara la respuesta. El modelo
  se va encendiendo mientras escribes, si cabe sin apagar otro.
- **Volver a escribirlo:** si una sesión no se puede abrir, tu texto vuelve al principio para llevarlo a otra carpeta.
- **Avisos** cuando una sesión que no estás mirando termina o te necesita.
- **El agente también maneja Brida**, con las herramientas del Asistente: mira sin preguntar y cada cambio lo decides tú en una tarjeta.
- **«Preguntar antes» lo decides tú:** los ajustes que traiga una carpeta no pueden apagarlo. Y si un programa no contesta, Brida lo dice
  y te deja terminarlo del todo.
- **Tareas:** cada tarea trabaja en su propia copia de tu carpeta, sin tocar la original y sin salir a Internet si no lo permites
  (pregunta por dominio). Brida las reparte según la memoria del Mac y las pone en cola; al acabar pasa las pruebas y revisa
  los cambios otro modelo o, si no cabe al lado, el mismo en otra conversación. Cada tarea muestra lo que hace
  paso a paso, su memoria, su tiempo y sus tokens, y las terminadas se quitan de la lista sin borrar nada.
- **Revisar cambios:** todos los archivos seguidos o uno a uno, línea a línea, **Lado a lado** o **Seguido**, con los
  colores del código, búsqueda y comentarios que se
  mandan juntos con **Pedir arreglos…**. **Mira antes de aceptar** avisa de lo que se ejecuta solo, de posibles claves y de
  enlaces e invisibles. **Llevar a mi carpeta** solo lleva lo que has visto y **Deshacer** lo revierte; las copias descartadas
  se borran solas a los 30 días y, en las llevadas, a los 30 días se quitan sus archivos y los guardados se borran 30 días después.
- **Tareas con Claude Code o Codex:** si ya los tienes instalados y con tu sesión abierta, puedes darles la tarea. Brida lanza el
  programa oficial sin modificarlo, no inicia sesión ni lee tus credenciales; con tu cuenta nada se lanza en segundo plano sin tu
  permiso, porque ese trabajo sale a Internet y gasta tu plan. También puedes abrirlos en tu carpeta, como un modelo más.
- **Repartir un encargo:** **Repartirlo…** pide a un modelo de tu Mac que lo parta en tareas; tú cambias lo que quieras antes de
  crearlas. Las tareas de una misma carpeta pueden mandarse mensajes.

### Conversar

- **Asistente** que maneja Brida y pide permiso antes de tocar lo tuyo. Si no puede usar sus herramientas, sigue conversando y
  dice por qué.
- **Documentos:** preguntas sobre carpetas, archivos y páginas web, con la cita de donde sale cada respuesta.
- Búsqueda en Internet desde el chat, apagada de fábrica. Dice qué envía y a quién, y enseña las fuentes.
- Comparador de modelos y voz en tiempo real.
- **Hablar con el Asistente:** pulsa **Hablar**, pídelo de viva voz y contesta con voz, con las mismas herramientas e historial;
  lo que dices se transcribe y se contesta en tu Mac. Puedes interrumpirle y lo delicado te lo pregunta antes de viva voz, con veinte segundos para aprobar; lo
  dudoso o cuando hay texto de fuera se aprueba en la pantalla. El micrófono está abierto mientras dura la conversación y se cierra al cerrar, minimizar u ocultar la ventana,
  si se bloquea o se apaga la pantalla, sale el salvapantallas, el Mac entra en reposo, entra otra persona o pasan cinco minutos sin que nadie hable, y el audio no se guarda.
  Mientras está abierto, la barra de menús lo dice y con un clic se termina. Si cambias de auriculares, la conversación sigue con el micrófono que quede. Con 48 GB o más y todas sus piezas, oye y contesta
  SherryOmni (unos 36 GB); si no, escucha el dictado, contesta tu modelo y SherryOmni pone la voz (unos 9 GB con el dictado).

### Otros programas

- **Programas** conecta con tus modelos las herramientas de chat y desarrollo que encuentra. Lo que desconectas a mano se queda
  sin conectar.
- OMP, para conversar y programar con tus modelos, se abre dentro de Brida. Si prefieres Tern o el terminal de macOS, elígelo en
  Ajustes › Terminal.
- API local en `127.0.0.1`, compatible con OpenAI, Anthropic y Ollama, y servidor MCP por `stdio`.
- Acceso desde otros equipos de tu red, cerrado de fábrica y con clave.

### La app

- Español, inglés y chino simplificado.
- **Quince estilos**, en claro y en oscuro, con cristal ajustable. Letra, iconos y fondo se combinan por separado.
- **Buscar en Brida** (⌘K) encuentra secciones, modelos, creaciones y acciones, y carga, quita de la memoria o usa un modelo
  sin salir de ahí.
- Barra de menús con la memoria de los modelos y la de todo el Mac, y widget.
- **Almacenamiento** repartido entre los discos que elijas. Si uno se desconecta, Brida espera a que vuelva y no escribe en otro.
- **Optimizar espacio:** una lista de lo que se puede liberar, con lo que se pierde en cada caso. Lo que está en uso no sale.
- **Actividad** en frases: qué pasó, a qué y cómo acabó.
- Publicaciones guardadas de X, ordenadas por tema y con el modelo o motor que nombra cada una.
- Centro de privacidad con el registro de red. Las claves de tus cuentas van al llavero de macOS.
- Brida se actualiza sola cuando no la usas, tras comprobar la firma del proyecto. Si la versión nueva no se abre, vuelve la
  anterior. Se puede apagar.

### Utilidades del Mac

En la barra de menús, dieciséis. Vienen apagadas, cada una dice para qué quiere su permiso
antes de pedirlo y, al apagarla, se borra lo que guardaba, menos los vídeos que grabaste. También se encuentran desde Brida, con ⌘K y en Ajustes.

- **Para trabajar:** portapapeles cifrado con búsqueda, mantener el Mac despierto, colocar ventanas, cerrar del todo las apps
  con su última ventana y ver qué programa usa cada puerto.
- **Pantalla y sonido:** copiar el texto de una zona de la pantalla, grabar con el sonido del Mac y tu voz, cuentagotas, volumen
  de cada app y brillo.
- **Para cuidar el Mac:** monitor del sistema, espacio de cada disco, limpieza, desinstalar apps con lo que dejan, actualizar lo
  de Homebrew y avisos de disco, memoria, calor y batería.
- Lo que se borra se enseña antes, con su tamaño, y va a la Papelera. Lo de macOS, lo que está en uso y tus modelos no se tocan.

### Límites conocidos

- No está notarizada por Apple: hay que [permitir la primera apertura](docs/INSTALL.es.md#primera-apertura).
- Las acciones de **Atajos** no están disponibles sin un certificado de Apple, y en Spotlight pueden faltar resultados.
- Las configuraciones de 16 y 32 GB solo se han probado en simulación.
- No se ha comprobado en un Mac recién estrenado el registro del widget y de la extensión de Compartir, ni que la barra de menús
  se abra al iniciar sesión.
- Para crear vídeo hace falta un Mac con 48 GB de memoria o más.
- llama.blood es experimental: se instala compilando su código en este Mac, pero su versión actual todavía no sirve para conversar.
- La voz entera de SherryOmni necesita un Mac de 48 GB de memoria o más; con menos, el Asistente escucha por dictado y contesta tu modelo.
- Las tareas con Claude Code o Codex necesitan que esos programas estén instalados y con la sesión abierta; el trabajo sale a Internet y gasta tu plan.

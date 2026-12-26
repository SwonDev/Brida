# Seguridad

[English](SECURITY.md) · **Español** · [简体中文](SECURITY.zh-Hans.md)

Brida da soporte a la última versión publicada. Las anteriores no reciben
correcciones.

| Versión | Soporte |
| --- | --- |
| Última publicada | Sí |
| Anteriores | No |

## Informar de una vulnerabilidad

Usa [GitHub Private Vulnerability Reporting](https://github.com/SwonDev/Brida/security/advisories/new).
No abras una incidencia pública ni publiques detalles técnicos o credenciales.

Si el formulario no aparece, no publiques los detalles. Vuelve a intentarlo más
tarde.

En el aviso privado indica:

- la versión de Brida y la de macOS;
- el componente afectado: app, API local, servidor MCP o actualizador;
- los pasos mínimos para reproducir el fallo;
- su impacto y una mitigación temporal, si existe.

Puedes escribir en español, inglés o chino.

> [!WARNING]
> Si una credencial quedó expuesta, revócala de inmediato. En el aviso indica el
> archivo y la línea. No pegues la credencial en el aviso ni en el código.

## Plazos

| Hito | Plazo |
| --- | --- |
| Acuse de recibo | Hasta 7 días |
| Valoración y plan de corrección | Hasta 30 días desde el acuse |
| Divulgación pública | Coordinada, tras publicar la corrección |

## Alcance

| Incluido | Fuera del alcance de Brida |
| --- | --- |
| App para macOS y su servicio local | Motores y servidores de terceros |
| Servidores locales en `127.0.0.1`: gestor, API unificada y puentes; y la puerta a la red local, si la abres | Programas conectados y proveedores externos |
| Servidor MCP por `stdio` | Modelos y servicios de Hugging Face o Civitai |
| Descarga e instalación del actualizador | Incidencias propias de esos proyectos |

## Qué protege Brida en tu Mac

| De qué | Cómo |
| --- | --- |
| Una página web que intente usar tus modelos | El gestor, la API unificada y los puentes solo atienden a programas de este Mac. Comprueban a quién va dirigida la petición, de qué página sale y qué formato trae |
| Una petición que intente cargar otro modelo o leer un archivo | Al motor solo llegan los campos y las rutas de la API que están en una lista. Las imágenes y los sonidos viajan dentro de la petición, nunca como una ruta o una dirección |
| Un modelo que trae su propio código | Su motor habitual no lo abre, y Brida dice por qué. Si se puede ejecutar aislado, su ficha ofrece **Ejecutar**, con tu permiso para ese código |
| Un objeto 3D escrito por un modelo | Sculta lo monta encerrado: sin red, sin lanzar otros programas y sin leer ni escribir fuera de la carpeta del trabajo. Se corta si tarda más de 60 segundos o pasa de 6 GB |
| Un programa que intente usar el permiso de discos de Brida | «Acceso almacenamiento» solo abre las tareas de fondo de la Brida que lo instaló |
| Un programa que intente escribir en el terminal de Brida | Las sesiones solo las abre y las maneja la Brida que las creó, reconocida por su firma, y están en una carpeta solo de tu cuenta. Lo que se ejecuta en ellas no usa los permisos que macOS haya dado a Brida |
| Una red ajena | Los discos de red solo se montan solos en las redes donde ya los conectaste |
| Otros equipos de tu red | No llegan a tus modelos: todo escucha solo en este Mac. Si quieres que los usen, **Ajustes → Red local** abre una puerta aparte que pide siempre una clave, nueva cada vez que la abres, y solo atiende a direcciones de redes privadas. Se cierra con un clic, consta en el historial y de fábrica está cerrada |
| Un texto ajeno con órdenes escondidas | Cuando el Asistente ha leído una página, la ficha de un modelo, un archivo u otra cosa que no escribiste, te pide permiso para cada cambio en esa conversación |
| Una tarea que intente tocar tu carpeta o salir a Internet | Trabaja en una copia aparte y encerrada: no alcanza tu carpeta, la red local ni el propio Mac. Si pide Internet, Brida pregunta por dominio y lo que no se permite se corta. Los cambios solo llegan con **Llevar a mi carpeta**, y lo que se permitió y lo que se llevó queda en la **Actividad** |
| Otro programa de tu Mac que intente hablar en nombre de una tarea | La puerta por la que cada tarea habla con Brida, con su modelo y con Internet pide una clave que solo recibe su programa, nueva cada vez que se abre. Sin ella, o con la de otra tarea, no se atiende nada: ni se da por acabada, ni pregunta, ni se usan los dominios que le permitiste. La clave no aparece en la lista de programas abiertos, en la **Actividad** ni en los registros de Brida |
| Un texto ajeno que dé órdenes a una tarea | Lo que llega del repositorio, de otra tarea o de un repaso es texto ajeno: no concede permisos, no cambia estados y no lleva nada a tu carpeta. Eso solo lo decides tú |
| Una compilación de llama.blood que traiga otra cosa | Se compila en tu Mac, en una carpeta aparte y sin red: la cadena de Blood se descarga por HTTPS con su suma fijada, y sus dependencias se traen encerradas, la compilación no sale a Internet, la cadena se borra al acabar y solo quedan el programa y sus licencias |
| Un programa que intente usar tus credenciales de Claude Code o Codex | Brida lanza el programa oficial sin modificarlo: no inicia sesión, no lee ni copia tus credenciales, no cambia de cuenta y no intermedia el uso. Los comandos que ejecuta van en el recinto del propio programa |
| Una acción que no pediste | Lo que tiene efecto lleva una confirmación firmada con la clave de Brida |

### Lo que no protege

- **Otro programa de tu misma cuenta.** Puede usar los modelos igual que tú. Si además puede escribir en la
  configuración o en los motores de Brida, puede cambiar lo que Brida ejecuta. La clave de cada motor evita
  que lo encuentre sin más, pero está en un archivo de tu cuenta. Con la de una tarea pasa lo mismo: quien ya ejecuta
  código como tú y la busca puede leérsela a su programa.
- **Otra cuenta de este mismo Mac.** Mientras Brida está en marcha, sus programas pueden usar los modelos a través del
  gestor o de la API local, que no piden clave dentro del Mac. También pueden ver qué modelo contesta, cortar una
  respuesta, sacar un modelo de la memoria y usar como voz de referencia un audio de tu carpeta de generaciones si
  saben su ruta.
- **Lo que viaja por tu red con la puerta abierta.** Va por HTTP sin cifrar: quien pueda escuchar esa red lee las
  preguntas, las respuestas y también la clave. Ábrela solo en una red de confianza, nunca en una pública. La clave es una sola
  para todos los equipos: quien la tenga usa tus modelos, y para quitársela a uno hay que cerrar la puerta y dar la nueva a los demás.
- **Los motores que contestan sin clave:** uzu, Ollama, Magnitude, ACE Music y el modelo que busca por significado, que no
  la admiten o no la piden, y stable-diffusion.cpp, que se deja abierto para que lo usen tus programas. Mientras están en
  marcha los puede usar cualquier programa de este Mac, también el de otra cuenta. A una página web la rechazan, con dos
  excepciones. uzu no comprueba el nombre con el que se le llama, así que una web preparada para ello podría usarlo. Y el
  servidor interno de Magnitude atiende lo que le envíe una web, aunque no le deja leer la respuesta: podría ponerlo a
  trabajar.
- **La clave de megakernel frente a otras cuentas de este Mac.** Ese motor solo la admite en su orden de arranque,
  que cualquier cuenta puede leer.
- **Un «Acceso almacenamiento» de una versión anterior** abre cualquier programa. No se cambia solo, porque
  macOS retiraría el permiso que le diste. **Avisos** te lo dice y lo renueva con **Arreglar** cuando quieras; macOS te
  pedirá el permiso una vez más.
- **Una Brida que compilas sin firma de equipo.** El auxiliar reconoce la suya por su carpeta, no por su firma. Tampoco el
  terminal puede distinguirla: otro programa de tu cuenta puede escribir en sus sesiones o abrir una.
- **Una Brida firmada con el certificado del proyecto, sin cuenta de Apple.** macOS deja que otro programa de tu cuenta
  meta código en ella, y desde dentro pasa por Brida, también ante el terminal.
- **Un programa malicioso de tu misma cuenta, frente al terminal.** La comprobación de la firma impide que cualquiera
  escriba en una sesión sin más, pero no es una barrera contra quien ya ejecuta código como tú: puede cambiar lo que OMP o
  tu intérprete leen al empezar, y así llegar a lo mismo.
  macOS dice qué programa usó por última vez una conexión, no quién escribió cada mensaje. Por eso Brida suelta al arrancar las
  conexiones con un servicio que le deje puestas quien la lanza, y una sesión solo se abre con la orden de quien ha lanzado a su
  ayudante.
- **Lo que haga un programa del terminal.** Tiene los permisos de tu cuenta y los que macOS te pida para él, a nombre de
  `brida-terminal-sesion`. Lo que concedas vale para todo lo que abras después en ese terminal.
- **El recinto de macOS no es una máquina virtual.** Un programa encerrado puede leer las variables de entorno de otros
  programas abiertos, y un servidor que abra en todas las direcciones puede verse desde la red de casa. Un dominio
  permitido puede usarse para sacar el código. Y lo que protege la copia acaba al pulsar **Llevar a mi carpeta**: desde
  ahí el código corre con tus permisos.
- **Las tareas con Claude Code o Codex.** Salen a Internet con tu cuenta y gastan tu plan. Su recinto es el suyo, no el
  de Brida, porque macOS no deja meter uno dentro de otro: encierra los comandos que ejecutan, pero no el programa ni los
  complementos que le hayas puesto. Lo que leen, guardan y envían lo decide ese programa y su proveedor.
- **llama.blood es experimental.** Se compila de fuente en tu Mac, con la cadena fijada por suma y
  borrada al acabar, pero no tiene servidor y solo abre Llama 3.2 de 1B y 3B; Brida avisa cuando una versión nueva sirve
  para tus modelos.

Si el fallo está en un componente externo, informa también a su mantenedor.
Describe solo cómo afecta a Brida y no adjuntes datos privados.

## Actualizador firmado

Una Brida descargada de una publicación lleva dentro el repositorio del que viene y la clave
pública del proyecto. Consulta ese repositorio al abrirse y una vez al día, descarga la versión nueva y la
instala sola cuando no se está usando. Con **Actualizar Brida automáticamente** apagado, en **Ajustes →
Actualización de Brida**, te avisa y espera a que lo confirmes. Las comprobaciones son las mismas en los dos casos.

| Qué comprueba antes de instalar | Si falla |
| --- | --- |
| El SHA-256 del paquete | No se instala |
| Una firma Ed25519 de esa huella, en un archivo `.sig` junto al paquete, hecha con la clave que tu copia ya lleva dentro | No se instala |
| Que el paquete contiene una Brida más nueva, firmada por el mismo origen que la instalada | No se instala |

La clave no viaja con la versión que tiene que verificar: quien controlara el repositorio no podría
colar un paquete propio. Lo que no pasa una comprobación se borra.

El mismo origen es el mismo certificado. Hay dos excepciones, y en las dos responde la firma Ed25519: una copia sin
certificado, que no tiene ninguno que comparar, y el paso del certificado propio del proyecto a un Developer ID de Apple.
Una copia con certificado nunca acepta una que no lo lleve.

Las dos versiones cambian de sitio en una sola operación del sistema de archivos, así que no hay un momento sin Brida.
La anterior se guarda entera hasta que la nueva lleva minuto y medio abierta o la cierras tú; si se cae antes o no llega a
abrirse, vuelve sola y esa versión no se intenta más. Hasta entonces la vigila el ejecutable de la anterior, no el de la nueva.

Puedes seguir otro repositorio desde el mismo panel, por ejemplo una réplica. La clave no cambia: una copia
publicada solo instala versiones firmadas por el proyecto, vengan de donde vengan. Si la compilaste tú, Brida
confía en el repositorio y en la clave que escribas; si no escribes ninguna, solo comprueba el SHA-256. **Volver al repositorio original**
recupera el de fábrica con su clave.

Una Brida que compilas tú no sabe dónde se publican sus versiones y no consulta nada hasta que se lo
indiques.

## Componentes de terceros

Los motores los mantienen otros proyectos. Al instalar uno, Brida comprueba en OSV las versiones que trae.
Una actualización que añade avisos no se instala. En una instalación nueva, los avisos quedan en su ficha. Hoy
quedan estos, sin versión corregida que el motor admita:

| Motor | Avisos | Qué usa Brida de ello |
| --- | --- | --- |
| ACE-Step | gradio, starlette, transformers, pillow, orjson, setuptools y torch, fijados por el propio proyecto | Genera música a partir de texto. Brida no abre su interfaz de gradio ni le pasa imágenes |
| Rapid-MLX | transformers y pypdf | El aviso de transformers es de su servidor, que no se usa. Brida no le pasa PDF |
| MFLUX y MTPLX | transformers | El mismo aviso del servidor de transformers |
| ComfyUI, MFLUX, oMLX, mlx-vlm, vllm-mlx, MTPLX y Rapid-MLX | `ImageMath`, de pillow | Evalúa expresiones de texto; Brida no manda ninguna |

Cada `Brida.app` lleva dentro `Contents/Resources/sbom.cdx.json`, el inventario de todo lo que incluye con su versión y
su licencia, y **Acerca de Brida** lo muestra. Es el mismo archivo que se publica como `Brida-<versión>.cdx.json`. El proyecto revisa esos componentes contra la base pública de avisos
[OSV](https://osv.dev) en cada cambio y una vez por semana.

Para comprobar una descarga manual, consulta [Instalación](docs/INSTALL.es.md#comprobar-la-descarga). Para los
destinos de red, consulta [Privacidad](docs/PRIVACY.es.md#conexiones-de-red).

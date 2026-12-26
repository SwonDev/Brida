# El terminal de Brida

Un terminal dentro de la app que ejecuta OMP, o cualquier programa, con el motor de [Tern](https://github.com/stencil-hq/tern)
(MIT, Stencil Labs, Inc.). Brida no abre Tern ni necesita que esté instalado.

**Si no vas a tocar esta carpeta, no necesitas nada de ella.** La app compila, pasa sus pruebas y arranca sin el motor: lo carga al
abrir el primer terminal y, si falta, lo dice.

## Compilar

```sh
backend/terminal/compilar.sh                       # compila si hace falta e imprime dónde ha quedado
backend/terminal/compilar.sh cargo test --release  # lo que sea con cargo, sobre la copia ya montada
```

Hace falta `rustup`. La primera vez descarga Tern y su Rust *nightly*, fijados en `versiones.env`, y tarda unos diez minutos. El
resultado se guarda por huella (nuestro código, la revisión de Tern, los parches y el Rust), así que solo se repite si algo de eso cambia.
`App/empaquetar.sh` lo mete en la app y lo firma con ella. Al distribuir es obligatorio; en los demás casos, si no se puede
compilar, avisa y sigue sin terminal.

El *nightly* lo impone Tern. Por eso esto no vive en `backend/rust`, que compila con el estable.

## Piezas

| Carpeta | Qué es |
| --- | --- |
| `motor/` | Biblioteca que dibuja el terminal y la conversación nativa de OMP en un `CAMetalLayer` ajeno, tras una frontera C. No crea ventanas, no toca el portapapeles y no abre enlaces: lo pide. |
| `sesion/` | Un proceso pequeño por programa. Tiene el pseudoterminal y la pantalla, y sigue vivo sin Brida. |
| `protocolo/` | Los mensajes entre los dos, por un socket que solo abre la misma cuenta. |
| `parches/` | Lo que se cambia en Tern. Cada uno explica por qué en su cabecera. |
| `humo/` | La prueba que pasa todo lo que se compila antes de guardarse: una sesión de verdad y lo peor que puede traer un archivo. |
| `medidas/` | El proxy que apunta cada petición de OMP y la comparación entre terminales. |
| `App/Sources/MotorTerminal/` | `VistaTerminal`, el `NSView` que se pone en una pantalla, y `SesionTerminal`. |

La cabecera de la frontera está en `App/Sources/CBridaTerminal/include/brida_terminal.h`.

## Probarlo dentro de la app

El producto no lleva esta ventana, porque abre cualquier programa que se le pida: está en lo que compila `swift build` y en una app
empaquetada con `BRIDA_TERMINAL_INTERNO=1`, que `FIRMA=distribucion` y `FIRMA=proyecto` rechazan.

```sh
Brida.app/Contents/MacOS/Brida --terminal-interno -- /bin/zsh -l
Brida.app/Contents/MacOS/Brida --terminal-interno=una-sesión -- omp --model proveedor/modelo
```

Cerrar la ventana no acaba el programa: con el mismo nombre se vuelve a él. `--guion-terminal=ARCHIVO` lo maneja y lo mide sin tocar el teclado de nadie (`GuionTerminal.swift`).

## Pasar a otra versión de Tern

`./al-dia.sh` lo hace solo: mira si hay una versión nueva, la prueba entera en una copia aparte y, si todo pasa, la deja en la rama
local `terminal/tern-X.Y.Z`. Si algo se rompe no toca nada, dice qué ha sido y sale con 75, y lo repite hasta que se arregle o se fusione. Tampoco entra sola si cambia el código que
imitamos en vez de usar (`seguido.txt`): hay que leer la diferencia que deja. La integración continua lo hace cada semana, y
`scripts/stack-al-dia.py` lleva a Tern en su inventario.

Por dentro, `./seguir-version.sh v1.0.5` cambia la revisión, el Rust que pide y las versiones de las bibliotecas, y enseña qué ha cambiado en el
código que seguimos. Parte del `Cargo.lock` de Tern a propósito: lleva bibliotecas modificadas que solo casan con las versiones
exactas con las que se publicó. Después, `python3 App/scripts/licencias.py terminal` pone al día las licencias.

## Lo que conviene saber antes de tocarlo

- **Los fotogramas se publican en el hilo principal.** Tern lo hacía desde un hilo de Metal que, de paso, maquetaba las vistas de la
  ventana. Con vistas de Swift eso cierra la app al cambiar de tamaño. Lo cambia el parche 01.
- **Con la ventana tapada, macOS no da refrescos.** Si nadie confirma los fotogramas, OMP se para al segundo; por eso hay un reloj.
- **Un aviso que llega de otro hilo no puede ser un cierre de una clase `@MainActor`.** Son funciones libres.
- **El entorno lo decide quien abre la sesión**, entero: la sesión no añade nada de Brida. El terminal solo pone lo que lo describe a
  él (`TERM_PROGRAM`, `COLORTERM`, `KITTY_*`, y `TERM` si no viene). OMP lee variables de otros programas; por eso no se hereda nada.
- **Un programa no hereda los permisos de macOS de Brida** (micrófono, discos, Accesibilidad). La sesión responde por sí misma, y
  macOS pregunta por ella cuando el programa necesita uno.
- **El estado del programa** (OSC 7501: quieto, trabajando, espera, terminado o fallo, con su frase) llega por
  `terminal(_:estado:novedad:)`. OMP lo publica en cada turno. Solo merece un aviso si `novedad` es cierto.
- **`SesionTerminal.vivas(en:con:)`** dice qué sesiones siguen en marcha, en qué carpeta empezaron, qué hacen y si esta Brida se
  entiende con ellas. Lo pregunta al ayudante, sin cargar el motor.
- **Quién maneja una sesión** lo decide la firma (`sesion/src/firma.rs`). Con Brida firmada, solo la app saluda, escribe y abre; el
  propio ayudante puede preguntar y terminar; nadie más. Por eso la orden de abrir llega por un socket en la entrada estándar, y no en
  los argumentos: el socket dice quién la da. Toda conexión empieza con un
  número al azar que hay que devolver: sin él, un programa podría dejar escritas sus órdenes y convertirse en Brida con `exec`. Además, la
  orden tiene que darla quien ha lanzado al ayudante, y Brida suelta al arrancar las conexiones que herede (`ConexionesHeredadas`):
  así nadie le presta la suya para que hable por él. Sin firma basta con ser la misma cuenta.
- **La enseña un solo panel, el último que la abre.** Al anterior se le dice con `terminalCortada(_:por:)`, igual que si la sesión es de
  otra versión de Brida o no la reconoce. En todos esos casos el programa sigue.
- **Lo que no puede cambiar nunca del protocolo** está al principio de `protocolo/src/lib.rs`: una Brida nueva lo habla con las sesiones
  que dejó la anterior. Lo demás cambia subiendo `VERSION`.
- **Un panel que no lee no llena la memoria.** Deja de recoger salida; si se retrasa mucho, la sesión le manda la pantalla entera cuando
  se pone al día, así que `terminalLista` puede llegar más de una vez.
- **`SesionTerminal.terminar(con:)`** acaba un programa y vuelve cuando ya no está, aunque no haga caso a SIGHUP. Sirve también para la
  sesión que dejó abierta otra versión de Brida, a la que no se puede volver: el protocolo o la instantánea han cambiado.
  Si la sesión no contesta, falla: no da por acabado lo que puede seguir vivo. Con `aLaFuerza` la mata, con su programa y todo lo que
  cuelga de él (`sesion/src/procesos.rs`), y vuelve cuando no queda ninguno.
- **Cada sesión tiene cogido un archivo** (`<nombre>.viva`) mientras vive. Una parada deja de aceptar conexiones y, con la cola llena,
  macOS contesta lo mismo que si no hubiera nadie: sin él se abriría otra con el mismo nombre.
- **Una sesión no se queda perdida.** Si su socket desaparece, acaba el programa; si el programa falla nada más abrirse, espera unos
  segundos a que alguien lea lo que dijo.
- **Lo que cuenta el motor se atiende cuando su llamada ha vuelto** (`VistaTerminal.llamar`). Atenderlo antes es entrar en él dos veces, y
  cerrar el terminal en ese momento libera la memoria que está usando.
- **La interfaz nativa es solo para OMP.** Cualquier archivo puede imprimir la secuencia que la abre.
- **Las sesiones** están en `~/Library/Application Support/<id de la app>/Terminal/`, solo para la cuenta. macOS limita la ruta de
  un socket a 104 bytes, así que las largas se abren por un enlace corto en la carpeta temporal de la cuenta.
- **La memoria gráfica se suelta al quedarse quieto.** Tern caduca sus texturas contando fotogramas, y un panel quieto no pinta: por
  eso `Descanso` las suelta tras un segundo sin entrada ni salida, y con ellas las superficies de pantalla que no se ven. Al ocultar el
  panel se suelta todo, y al volver se dibuja entero. Mientras hay animación, Metal usa
  unos 200 MB más de bloques suyos: cuentan como memoria de Brida, y al parar pasan a ser recuperables (`PURGE=V` en `vmmap`). **Está aceptado:** unos 200 MB en reposo y
  unos 400 mientras OMP trabaja. Más que eso es un fallo.
- **Buscar** (`motor/src/buscar.rs`) mira en la rejilla y en los textos de la interfaz nativa. La barra la
  pone la app, no el motor: Trabajar con su botón «Buscar en el terminal» (⌘F) y la ventana de pruebas con `pideBuscar`.
- **VoiceOver** lee el árbol de Tern, y solo se prepara si alguien lo pide. Sabe dónde se escribe porque `brida_terminal_foco` se lo dice.
  Lo que solo se oye también se traduce: los nombres que manda OMP (`aria`) y los que pone Tern (parche 07). El humo lo comprueba.
- **La letra** agranda el documento entero: menos puntos y más píxeles por punto. Todo lo que entra o sale en puntos pasa por `letra`.
- **Brida no abre ningún archivo que nombre un programa.** El protocolo de imágenes deja decir «está en esta ruta»: la lee la sesión,
  que no tiene los permisos de Brida, y manda la imagen ya hecha (`Aviso::Imagen`). El parche 06 cierra lo que Tern no releva.
- **Una imagen se pega con su tipo** solo si el programa lo admite (modo 5522). Si no, se pega el texto, si lo hay.
- **El aspecto lo pone la app** (`AspectoMotor`): colores con los nombres de `DESIGN.md`, letra y esquinas. `motor/src/aspecto.rs` los
  pasa a las variables de estilo de Tern, en una hoja que manda sobre las suyas; una prueba falla si Tern cambia alguna de nombre. Va al
  abrir, para que el primer fotograma ya salga bien, y la vista lo repite sola cuando cambia el tema, la apariencia
  de macOS o el ajuste de movimiento de Brida, que manda sobre el de macOS.
- **Los colores que pregunta un programa los contesta la sesión**, no el panel. Por eso van también en la orden de arranque: hay
  programas que los preguntan antes de que haya una vista delante.
- **Los rótulos fijos de OMP**, que solo habla inglés, se enseñan en el idioma de Brida (`motor/src/rotulos.rs`, `motor/textos/omp.tsv`).
  OMP no tiene ajuste de idioma. Una extensión puede resumir una tarjeta en unas líneas suyas (`registerTranscriptPresenter`), pero no
  cambiarle el título sin perder lo que lleva dentro, y no llega a los avisos ni a la pregunta de permiso.
  Es una tabla cerrada: cada texto vale solo en su papel, y los que OMP manda sin papel lo reciben por dónde van. A OMP le vuelve el nombre
  de la acción, no lo que pone en el botón. Lo que no está en la tabla sale en inglés: la salida de sus órdenes (`/help`, `/usage`…), sus
  listas y ajustes, y los errores que escribe para el modelo.
- **Lo que se va a aprobar no se traduce por dentro.** De la tarjeta de permiso solo cambian las etiquetas («Path:», «Content:»). Las líneas
  del archivo llegan igual que un aviso, sin papel: por eso el parche 05 dice también de qué nodo es cada texto.

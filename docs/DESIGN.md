---
version: beta
name: Brida
description: "Brida para macOS 27: armazón propio y quince estilos completos (color, forma, letra, iconos, fondo y movimiento), con cristal ajustable. Los valores de esta cabecera son los del tema Brida; los de cada tema, en App/Sources/GestorModelosCore/Aspecto."
colors:
  fondo: "#FBFBFB"
  fondo-dark: "#0C0C0C"
  fondo-tono: "#EDEDED"
  fondo-tono-dark: "#242424"
  superficie: "#FFFFFF"
  superficie-dark: "#161616"
  relleno: "#F5F5F5"
  relleno-dark: "#1A1A1A"
  hover: "#EEEEEE"
  hover-dark: "#242424"
  linea: "#E0E0E0"
  linea-dark: "#2E2E2E"
  borde-control: "#767676"
  borde-control-dark: "#8A8A8A"
  linea-fuerte: "#D2D2D2"
  linea-fuerte-dark: "#4B4B4B"
  icono: "#888888"
  icono-dark: "#707070"
  visor-neutro: "#D6D6D6"
  visor-neutro-dark: "#353535"
  texto-secundario: "#6B6B6B"
  texto-secundario-dark: "#8F8F8F"
  texto-cuerpo: "#5C5C5C"
  texto-cuerpo-dark: "#AEAEAE"
  texto-enfasis: "#3A3A3A"
  texto-enfasis-dark: "#DBDBDB"
  texto: "#161616"
  texto-dark: "#FAFAFA"
  primary: "#0B6E77"
  primary-dark: "#7FD8D0"
  acento-grafito: "#434D57"
  acento-grafito-dark: "#ADB7C1"
  acento-ambar: "#8C4A00"
  acento-ambar-dark: "#FFBE55"
  acento-coral: "#A5342A"
  acento-coral-dark: "#FF978E"
  acento-violeta: "#6741A5"
  acento-violeta-dark: "#C5ACFF"
  acento-bosque: "#24643C"
  acento-bosque-dark: "#7BCB91"
  tono-fondo-grafito: "#F2F3F4"
  tono-fondo-grafito-dark: "#232629"
  tono-fondo-ambar: "#F5EFE3"
  tono-fondo-ambar-dark: "#261F12"
  tono-fondo-coral: "#F5ECEA"
  tono-fondo-coral-dark: "#261819"
  tono-fondo-violeta: "#F2EDF8"
  tono-fondo-violeta-dark: "#241B30"
  tono-fondo-bosque: "#EEF5F0"
  tono-fondo-bosque-dark: "#17251A"
  activo: "#187539"
  activo-dark: "#6EE7A0"
  aviso: "#9A5B00"
  aviso-dark: "#FFB454"
  error: "#B3261E"
  error-dark: "#FF9B95"
  desconocido: "#595959"
  desconocido-dark: "#A1A1A6"
typography:
  titulo-vista: { fontFamily: "OpenTUI Mono", fontSize: 22pt, fontWeight: 400, lineHeight: 26pt }
  encabezado: { fontFamily: "OpenTUI Mono", fontSize: 17pt, fontWeight: 400, lineHeight: 22pt }
  valor: { fontFamily: "OpenTUI Mono", fontSize: 15pt, fontWeight: 400, lineHeight: 20pt }
  cuerpo: { fontFamily: "Inter", fontSize: 13pt, fontWeight: 400, lineHeight: 19.5pt }
  descripcion: { fontFamily: "Inter", fontSize: 12pt, fontWeight: 400, lineHeight: 18pt }
  etiqueta: { fontFamily: "OpenTUI Mono", fontSize: 11pt, fontWeight: 400, lineHeight: 15pt, letterSpacing: 0.04em, textTransform: uppercase }
  ayuda: { fontFamily: "Inter", fontSize: 11pt, fontWeight: 400, lineHeight: 16.5pt }
  procedencia: { fontFamily: "OpenTUI Mono", fontSize: 11pt, fontWeight: 400, lineHeight: 15pt }
  navegacion: { fontFamily: "OpenTUI Mono", fontSize: 13pt, fontWeight: 400 }
  boton: { fontFamily: "OpenTUI Mono", fontSize: 12pt, fontWeight: 400 }
spacing:
  micro: 4pt
  control: 8pt
  grupo: 12pt
  tarjeta: 16pt
  seccion: 24pt
  margen: 24pt
rounded:
  todo: 0
  punto: 9999px
components:
  boton-primario: { background: "{colors.primary}", text: "#FFFFFF / #0C0C0C", height: 28pt, rounded: 0 }
  boton-secundario: { border: "1pt {colors.borde-control}", text: "{colors.texto}", pressed: "{colors.linea-fuerte}", height: 28pt, rounded: 0 }
  campo-busqueda: { background: "{colors.relleno}", border: "1pt {colors.linea}", height: 32pt, maxWidth: 720pt }
  navegacion-fila: { height: 28pt, selected: "texto sobre fondo invertidos" }
---

# Brida · lenguaje visual

Brida es una herramienta de trabajo (modo *Operate*): quien la abre quiere saber qué modelo corre, cuánto rinde, cuánta memoria y disco queda, y actuar. El lenguaje visual es un **sistema de estilos**: la estructura, los textos y el comportamiento son los mismos en todos, y cada estilo decide color, forma, letra, iconos, fondo, aire y movimiento. Brida conserva su icono, su firma (`marca/logo/`, con sus reglas en `marca/README.md`) y su acento propio.

**De fábrica sale con Vidrio.** Al tema Brida, el de siempre, le pesan tres cosas: letra monoespaciada pequeña y gris, muchas cajas con borde y mucha densidad. Vidrio responde a las tres: letra de palo seco con pesos, superficies sin borde y aire, con el mismo acento e icono. Brida sigue entero, con sus seis acentos, a una pulsación.

**Tipografía y acento.** Brida usa OpenTUI Mono más Inter, no «todo en mono», y su botón primario va relleno del acento de Brida, no en tinta. La excepción es la letra pequeña: la escala de referencia baja a 10 pt y Brida se queda en 11 para que se lea bien. La selección de la navegación es por inversión.

## Lo que la hace distinta

- **No es una app de plantilla de macOS.** No hay barra de título del sistema, ni barra de herramientas, ni `NavigationSplitView`, ni botones de cristal, ni `.searchable`, ni `Form` agrupado. El cristal de los estilos que lo llevan lo pone el armazón propio. El armazón es propio: barra superior, barra lateral numerada y cabecera de sección.
- **Los números informan.** La navegación tiene 22 filas, `[01] Inicio`… `[22] Trabajar` (21 en una copia sin terminal), y del 01 al 09 coincide con ⌘1–⌘9. El índice se dibuja **solo en la fila activa y solo en los estilos técnicos** (`Estilo.numeraSecciones`: Brida, Fósforo, Sintonía y Cartucho); entre corchetes es voz de terminal y en Vidrio o en Rotativa desentonaría. Las demás filas, y los demás estilos, lo llevan en el tooltip y en VoiceOver. No hay contador «05 / 14».
- **Lo elegido se marca igual en toda la app.** En Brida, invirtiendo texto y fondo; en los demás, con la marca de su estilo (`MarcaElegida`). Una vista nunca dibuja la suya.
- **El fondo es lo único animado en bucle** por defecto; los efectos del catálogo añaden como mucho uno más, y solo mientras una pieza tiene el protagonismo. Las microinteracciones se disparan solo por eventos y usan los tokens de `MovimientoBrida`; el tecleo y la navegación por teclado no se animan. La acción ⌘0 para plegar la barra sí activa la transición. «Ondas» es un mar de fondo en terrazas de gris casi igual al fondo, con la orilla deshecha en cuadros de 4 pt. Alternativa: «Seda», una tela colgada que se mece despacio.
- **Sin cuadrícula de líneas.** No se dibujan líneas de guía ni papel milimetrado detrás del contenido en ninguna pantalla; el único fondo es el animado.

## Color

Cada color tiene un solo trabajo y un nombre que dice cuál; las vistas piden el trabajo y el estilo pone el valor. La tabla da los valores del tema Brida; los demás están en `PaletasTemas.swift`.

| Token (`Estilo`) | Claro | Oscuro | Trabajo |
|---|---:|---:|---|
| `fondo` | `#FBFBFB` | `#0C0C0C` | Base de la ventana, debajo del fondo animado |
| `superficie` | `#FFFFFF` | `#161616` | Paneles con datos, ventanas emergentes, inspector (opacos) |
| `relleno` | `#F5F5F5` | `#1A1A1A` | Campos, bandas discretas, código en línea |
| `rellenoHover` | `#EEEEEE` | `#242424` | Hover, fila pulsada |
| `linea` | `#E0E0E0` | `#2E2E2E` | Reglas y bordes de 1 pt |
| `rellenoPulsado` | `#D2D2D2` | `#4B4B4B` | Control secundario mientras se pulsa |
| `bordePanel` | `#E0E0E0` | `#2E2E2E` | Borde de una caja con datos; en los estilos de tinta es más fuerte que `linea` |
| `lineaFuerte` | `#D2D2D2` | `#4B4B4B` | Separaciones con más peso; decorativo, nunca texto. Borde de control solo con `.bordesSuaves()` |
| `bordeControl` | `#767676` | `#8A8A8A` | Borde del botón secundario y desactivado; 3:1 sobre cualquier fondo de la escala y de los temas |
| `iconoTerciario` | `#888888` | `#707070` | Iconos y trazos con significado; nunca texto pequeño |
| `fondoVisorNeutro` | `#D6D6D6` | `#353535` | Lienzo del visor 3D y del editor de vídeo: ni fondo ni superficie, para ver splats claros y oscuros sin ruido de marca |
| `barraFondo`, `barraTexto`, `barraSecundario`, `barraHover`, `barraSeleccion`, `barraSobreSeleccion` | — | — | Barra lateral. Salen de la escala, salvo en Laca, que la viste de rojo |
| `superficieOpaca` | `#FFFFFF` | `#161616` | La superficie sin cristal: menús, ayudas, hojas |
| `textoSecundario` | `#6B6B6B` | `#8F8F8F` | Etiquetas, procedencia, metadatos, índice `[01]` |
| `textoCuerpo` | `#5C5C5C` | `#AEAEAE` | Lectura normal |
| `textoEnfasis` | `#3A3A3A` | `#DBDBDB` | Valores y encabezados secundarios |
| `texto` | `#161616` | `#FAFAFA` | Títulos, cifras principales, fila seleccionada (como fondo) |
| `acento` · tema Brida | `#0B6E77` | `#7FD8D0` | Foco, botón primario, barra de capacidad y texto destacado; nunca decoración |
| `estadoActivo` | `#187539` | `#6EE7A0` | «Activo», siempre con texto; el claro sube de `#1B7D3E` para pasar AA sobre todos los tonos de fondo |
| `estadoTrabajando` | `#9A5B00` | `#FFB454` | Aviso, siempre con texto. Lo que está en marcha no lo usa: va en `textoEnfasis`, con su icono y su barra en el acento |
| `estadoError` | `#B3261E` | `#FF9B95` | Error, siempre con su causa |
| `estadoDesconocido` | `#595959` | `#A1A1A6` | Estado no confirmado |

Los nombres del front matter no coinciden con los del código: `hover` es `rellenoHover`, `icono` es `iconoTerciario`, `linea-fuerte` es `lineaFuerte`, `borde-control` es `bordeControl`, `texto-secundario` es `textoSecundario`, `texto-cuerpo` es `textoCuerpo`, `texto-enfasis` es `textoEnfasis`, `primary` es `acento`, `activo` es `estadoActivo`, `aviso` es `estadoTrabajando`, `error` es `estadoError`, `desconocido` es `estadoDesconocido`, `fondo-tono` es el tono del tema (`TemaBrida.hexTono`) y `visor-neutro` es `fondoVisorNeutro`. Los hex son los mismos en los dos sitios.

**Aumentar contraste.** Con «Aumentar contraste» de macOS, `Paleta.dinamica` sustituye cada token por su variante de `PaletaAltaContraste` y el acento por `TemaBrida.acentoAltoContraste`: mismo matiz, luminancia más separada del fondo. Es un eje más, no un tema ni una apariencia; los hex viven en `Estilo.swift` y `TemasBrida.swift`, y `AccesoParaTodosTests` mide los que se pintan de verdad con el ajuste puesto. El dibujo del fondo se acerca al fondo hasta que toda la escala se lee encima (`PaletaAltaContraste.tono`).

Reglas:

- Texto con contraste ≥ 4,5:1 contra su fondo. Iconos y controles, ≥ 3:1. Sobre `rellenoHover` se usa `textoSecundario` o más oscuro.
- `linea` y `lineaFuerte` solo para reglas y decoración, nunca para texto. Tampoco como borde de un control, con una excepción: una zona con `.bordesSuaves()` (hoy, el Estudio) usa `lineaFuerte`, a 1,5:1 en claro y 2:1 en oscuro. Ahí el control se reconoce por su texto o su icono, que sí cumplen; al pasar el ratón vuelve a `bordeControl`, y con «Aumentar contraste» o «Mostrar bordes» no se suaviza.
- Fuera de esa excepción, el borde de un botón secundario o desactivado es `bordeControl` (3:1 sobre todo fondo de la escala y de los temas), porque el botón se reconoce por su borde.
- Desactivado es un único lenguaje para botones, casillas, menús y selectores: texto `textoSecundario` (`textoDesactivado`) y borde `bordeControl` (`bordeDesactivado`; el suave, donde lo haya), sin `opacity`. En un selector, la opción elegida sigue invertida, con `textoDesactivado` de fondo. Atenuar con opacidad dejaba el texto del menú en 1,48:1 en claro.
- El acento no decora: no rellena tarjetas, no tiñe filas, no subraya títulos. Sí se pinta como texto (enlaces, cifras destacadas, valores activos): 37 usos de `foregroundStyle(Estilo.acento)` en `App/Sources`, y `ContrasteTokensTests` lo mide con el mínimo de texto (4,5:1), no con el de control.
- Botón primario: relleno del acento del tema, texto blanco en claro y `#0C0C0C` en oscuro (`textoSobreAcento`). Pasar el cursor lo deja al 90 % de opacidad; pulsarlo oscurece el relleno con un velo negro del 14 %, para que el texto siga por encima de 4,5:1 en todos los temas.
- El atajo de teclado dentro de un botón (`⌘ Retorno`) hereda el color del botón, activo o desactivado. Nunca lleva color fijo.
- El gris de apoyo se escribe `Estilo.textoSecundario`, nunca `.secondary`: la raíz lo cambia por el de la paleta, pero en una hoja o en la barra de menús vuelve al del sistema, que en claro se queda en 3,95:1. Lo vigila `ContrasteTokensTests`.

### Estilos

Un **estilo** es un tema y las piezas que la persona le cambie (`AspectoBrida`). Un **tema** (`TemaBrida`, `FichaTema`) lo decide todo; una **pieza** sustituye una sola decisión: cristal, iconos, letra, títulos, dibujo del fondo, densidad o movimiento. Sin colores libres: así cualquier combinación llega a AA. **Un cambio de color no es otro tema:** dos temas se distinguen al menos en tres rasgos además del color (`AspectoBridaTests.temasConCaracter`). Por eso Brida es uno, con un acento a elegir (`AcentoBrida`); quien tenía «Coral» como tema lo sigue viendo igual (`BaseEstilo`). La apariencia clara u oscura sigue a macOS.

**La regla para admitir un tema:** se reconoce con los ojos entornados, tiene una idea que se dice en una frase, y frente a cualquier otro cambia al menos tres rasgos que no son color (lo exige `AspectoBridaTests`). Nada de fondos con resplandor morado, papel crema con serif de moda ni brillos sin motivo.

| Tema | Idea | Caja | Lo elegido | Letra · título | Iconos | Fondo |
|---|---|---|---|---|---|---|
| **Vidrio** (de fábrica) | Cristal que deja ver el escritorio | Sin borde, canto con luz, radio 16 | Acento al 16 % | Hanken · Hanken seminegra | Línea | Corriente: luz que cruza agua |
| Rotativa | Papel salmón de periódico | Ninguna: regla doble encima | Subrayado | Instrument y Newsreader · Newsreader | Línea | Punto de imprenta |
| Hormigón | Bloque de obra | Borde 2, sombra dura | Bloque de acento | Archivo · Archivo negra | Sólido | Tablas del encofrado |
| Fósforo | Tubo verde; papel continuo en claro | Borde fino | Bloque de acento | Red Hat Mono · VT323 | Píxel | Barrido; bandas de papel |
| Carta náutica | Agua, tierra y notas en magenta | Borde fino, radio 3 | Acento al 16 % | Schibsted · Newsreader cursiva | Línea | Curvas de profundidad |
| Cuaderno | Bolígrafo y rotulador; pizarra en oscuro | Contorno a mano | Rotulador | Shantell y Atkinson · Shantell | A mano | Sombreado a lápiz |
| Laca | Laca roja y oro | Brillo que baja, radio 14 | Bloque de acento | Figtree · Gloock | Línea | Polvo de oro |
| Invernadero | Sombra de plantas tras el cristal | Sin borde, radio 22 | Bloque de acento | Rubik · Rubik | Duotono | Hojas que se mecen |
| Cielo | Del cenit al horizonte | Sin borde, radio 18 | Acento al 16 % | Figtree · Hanken seminegra | Sólido | Horizonte; estrellas en oscuro |
| Sintonía | Un aparato de sonido | Moldeada, radio 9 | Tecla hundida con piloto | Host · Host fina | Línea | Rejilla de altavoz |
| Tinta | Libro electrónico | Regla gruesa encima | Bloque negro | Literata · Literata | Sólido | Trama de puntos |
| Cartucho | Consola de 8 bits: plástico gris y botón rojo | Esquinas en escalera | Bloque de acento | OpenTUI e Inter · Departure Mono | Píxel | Cuadros de 20 pt |
| Azulejo | Zócalo pintado a mano | Doble filete, esquinas hacia dentro | Bloque amarillo o cobalto | Atkinson · Gloock | Duotono | Azulejos que giran |
| Papiroflexia | Hoja doblada, con el reverso de color | Esquina doblada, sombra corta | Acento al 16 % | Figtree · Host ligera | Línea | Pliegues con luz que los rodea |
| Brida | El de siempre: grises y seis acentos (turquesa, grafito, ámbar, coral, violeta, bosque) | Borde fino, recta | Invertido | OpenTUI e Inter · Departure Mono | Píxel | Ondas |

**Cómo se pide desde una vista.** `Estilo.forma(.panel | .control | .insignia | .flotante | .medidor)` en vez de `Rectangle()` para cualquier contorno; `.cajaBrida()` para una caja con datos y `.cajaFlotanteBrida()` si flota; `CaraControl` para la cara de un control secundario; `.fondoElegido(_:)` y `Estilo.textoElegido()` para lo elegido. Un `borde:` explícito en `cajaBrida` solo se usa si significa algo (elegido, aviso, error) y se dibuja en todos los estilos. Una imagen, un vídeo o un campo con relleno propio va con `.marcoBrida()`, que recorta y bordea a la vez: con el borde suelto, las esquinas rectas del relleno asoman por fuera. Una tarjeta que abre con una foto lleva `cajaBrida(foto: true)`: la regla de Rotativa y de Tinta no cae sobre la imagen.

**Contraste.** Texto ≥ 4,5:1; iconos, bordes de control y foco ≥ 3:1, sobre los cinco fondos de su paleta (`fondo`, `tono`, `superficie`, `relleno`, `hover`), sobre el relleno de los controles y con el cristal de 0 a 100 % sobre escritorios blanco, negro, rojo, verde y azul puros. `ContrasteAspectoTests` recorre los 15 temas y los seis acentos × 2 apariencias × 11 pasos de cristal; `ContrasteTokensTests`, los colores que pinta AppKit. El `tono` es de verdad el máximo del dibujo: ningún fotograma lo pasa. Letra, títulos, iconos, densidad y dibujo no cambian ningún color.

**Controles sin borde.** En los estilos `cristal`, `suave`, `relieve` y `escalon` un control se reconoce por su relleno (el texto al 6 %, 9,5 % al pasar y 12 % al pulsar: más tinte rompería el AA del rótulo con el cristal al máximo) y por su rótulo. Con «Aumentar contraste» o «Mostrar bordes» de macOS vuelve el borde de 3:1, también en los botones que solo son texto o icono y en la barra de menús (`bordesVisiblesBrida`). Con «Aumentar contraste», además, y todos los temas comparten la escala neutra de alto contraste, sin cristal.

### Cristal (`Visual/CristalBrida.swift`, `CristalTema`)

- **Qué es cristal y qué no.** Cristal es lo que manda sobre el contenido: barra lateral, menús, ayudas y el panel de la barra de menús. Las cajas con datos no llevan el efecto de Apple: solo se aclaran. Un panel de cristal dentro de otro no existe. Una lista larga que no vive en una caja lleva `.planoDeLectura()`, en todos los estilos y con cristal o sin él: nada se lee directamente sobre el escritorio ni sobre el dibujo del fondo. Es la caja del estilo con el canto liso y sin sombra (un degradado o una sombra del alto de cien filas cuestan memoria), con el mismo borde exterior que las de encima y de debajo, y el texto por dentro; `ListaBrida` y `TablaBrida` lo ponen solas, y dentro de una caja no añaden otro. En Rotativa, que no tiene cajas, tanto los bloques como las listas son papel sin trama.
- **Capas, de atrás adelante:** el escritorio difuminado (`NSVisualEffectView`, material `fullScreenUI`, detrás de la ventana) · el fondo del estilo con la opacidad del **velo** (una sola para todo el lienzo: con `.opacity`, cada fotograma superpuesto la repetiría y el cristal casi no se vería) · superficies al 70–100 %: donde se lee, el plano es estable · barra lateral con `glassEffect` teñido. En Vidrio la barra lateral flota a 10 pt del borde.
- **El canto** (`CantoCristal`) coge luz por la esquina de arriba a la izquierda, se apaga y vuelve a asomar en la opuesta; en oscuro lo separa del fondo un filo negro por fuera. La sombra de una caja se transparenta con el cristal, así que sale de `EstiloPanel.sombra` y la prueba de contraste la cuenta.
- **El ajuste es continuo**, de opaco a muy translúcido, y vale para cualquier tema. El velo se aclara hasta donde el texto principal conserva 5,2:1 sobre lo más claro y lo más oscuro que el material deja pasar (medido en pantalla: de `#6E6E70` a `#F0F0F0` en claro y de `#212124` a `#9F9FA1` en oscuro). También cuentan un control pulsado y lo elegido, que tiñen lo que tienen debajo: 4,6:1. Los textos secundarios se acercan al principal lo justo para lo que asoma: el cristal nunca cuesta legibilidad. Las reglas y los bordes de adorno van con la tinta del texto diluida (`CristalTema.regla`): un color fijo desaparecería en cuanto el escritorio se le pareciera.
- **«Reducir transparencia» de macOS se respeta**: sin tocar nada, Brida sale opaca. Ajustes lo dice y ofrece verlo solo en Brida; esa elección vive en la memoria del proceso (dominio de argumentos) y no escribe en las preferencias del sistema; como AppKit lee el ajuste una sola vez, vale al volver a abrir Brida, y Ajustes ofrece hacerlo. «Aumentar contraste» quita el cristal siempre.

### Colores del código (`SintaxisTema`, `TintasCodigo`)

- Los colores de sintaxis de «Revisar cambios» salen de cada estilo: una rueda de cinco matices fríos (190°, 227°, 264°, 301° y 338° en OKLCH) y el acento del estilo para las palabras del lenguaje, si también es frío. Ni verde ni rojo, que dicen lo que se pone y lo que se quita, ni ámbar.
- **El ámbar en el código siempre es un aviso.** Una letra que engaña o un carácter invisible va en negativo sobre ámbar, y encima de los colores del código, de lo que cambia y de lo que se ha buscado.
- Todos llegan a 4,5:1 (7:1 con «Aumentar contraste») sobre la superficie, sobre el tinte de una línea nueva o quitada (9 %) y sobre lo que cambia dentro de ella (otro 17 %), con cualquier cristal. Lo comprueba `RevisionCodigoTests` en todos los estilos.
- Lo encontrado lleva un marco del acento; lo que se está mirando, relleno del acento con su texto encima. En los estilos de acento ámbar los dos van con el color del texto: parecerían un aviso.

### Galería de estilos (`VistaAjustes+Estilos.swift`)

Cada muestra es una ventana en miniatura pintada con los valores reales del tema. Al mover el puntero hasta ella 130 ms, o al llegar con Tab (vale la última a la que se llega, aunque el aviso de salir de la anterior venga después), Brida entera se prueba ese estilo; al salir vuelve el elegido. Si es la muestra la que llega debajo de un puntero quieto (al abrir Ajustes, al desplazar), no se prueba nada (`PunteroQueMira`, el mismo criterio de la paleta). Todo cambia en el mismo fotograma, fondo incluido: un fundido enseñaría textos dobles o el estilo nuevo sobre el color del anterior. **Mientras se prueba no se mueve nada de la galería** (`.quietaDurantePrueba()`): columnas, márgenes y medidas son las del estilo elegido; si no, la muestra se aparta del puntero, entra la de al lado y la ventana parpadea sin fin. Las quince van en tres o en cinco columnas, sin filas a medias. Los cinco juegos de iconos se preparan al abrir Ajustes, y un icono que aún no está enseña el del estilo elegido. Elegir un tema trae sus propias piezas; cambiar una pieza no toca las demás. Todo se deshace con ⌘Z. «Sorpréndeme» elige otro tema y solo mezcla piezas que comparten **voz** con él (`VozEstilo`): nunca pone letra de terminal en un periódico. El Asistente lo cambia con las órdenes `estilo` y `estilo_*`; la barra de menús y el widget siguen al estilo, también en los iconos.

En Brida, el token de icono oscuro es `#707070` para conservar 3:1 sobre `#242424`, que es el **tono de referencia** del tema Brida (el fondo más claro que considera la prueba), no un fotograma dibujado: el shader pinta el 58 % del salto y se queda en `#1A1A1A` (Ondas) y `#1C2222` (Seda). `linea` y `lineaFuerte` siguen siendo reglas decorativas: no pueden ser la única señal de foco, selección, estado o interacción.

## Tipografía

Cada estilo trae una pareja de letra (`LetraBrida`: rótulos y cifras, y lectura) y una letra de título (`TituloBrida`). Son 14 familias libres (SIL OFL 1.1) además de las tres de la marca, recortadas al alfabeto latino con fontTools y renombradas «Brida …»: 36 archivos y 1,8 MB en total. Se registran la primera vez que se usan (`FabricaLetras`), solo para el proceso. Cada una viaja con su licencia y está en `App/licencias/declarados.json`.

- **Chino.** Las letras con remate (Newsreader, Literata, Gloock) se acompañan de Songti; las demás, de PingFang. Las dos vienen con macOS. Nunca se pide por su nombre una letra china que no viene de serie: macOS intentaría descargarla.
- **Pesos.** En las familias con pesos, el rótulo es normal por debajo de 13 pt, medio desde 13 y seminegro desde 15. Desde 20 pt, las cifras y los nombres destacados usan la letra de título del estilo. Brida sigue teniendo un solo peso.
- **Nombres de campo.** En mayúsculas solo en las familias técnicas (`brida`, `consola`); en las demás, como una frase.
- **Código, rutas y salidas de programas** van en `Estilo.codigo(_:)`: ancho fijo en cualquier estilo.
- **Cifras** siempre del mismo ancho (`kMonospacedNumbers`), para que no bailen al cambiar.

La familia de la marca:

- **OpenTUI Mono**, el OpenMono 1.000 de Anomaly (sobre Iosevka). Los subconjuntos WOFF2 oficiales `latin` y `rest` se convirtieron a TrueType y se fusionaron con fontTools sin tocar ningún contorno. Su nombre PostScript es `OpenMonoNerd-Regular`. Licencia SIL OFL 1.1, sin nombre reservado.
- **Inter 4.1** Regular (`Inter-Regular`). Licencia SIL OFL 1.1.

- **Departure Mono** 1.500 (Helena Zhang, `DepartureMono-Regular`), solo para el título de sección (33 pt; 44 con texto grande) y la numeración «[01]» de la navegación (11 pt; 22). Su em es de 11 px: solo se usa a múltiplos exactos de 11 pt (11, 22, 33, 44) para que cada píxel caiga entero; a 10, 13, 17 o 48 pt se emborrona y no se usa. OpenTUI Mono va en cascada para los glifos que le falten. Elegida por ser monoespaciada, neutra y con cifras tabulares; casa con los iconos pixel y con la voz mono de OpenCode. **Licencia**: SIL OFL 1.1, sin nombre reservado; viaja dentro del `.app` con `DepartureMono-OFL.txt`.

Las licencias viajan dentro del `.app`, en `Contents/Resources/Fuentes/`. En Brida solo existe el peso 400: no hay negritas. La jerarquía se hace con el tamaño, el color y la familia. Datos, cuerpo y rótulos nunca van en la fuente pixel.

| Rol (`Estilo.RolTexto`) | Familia | Tamaño | Uso |
|---|---|---:|---|
| título de sección | la del estilo; en Brida, Departure Mono | 28–48; 33 en Brida | Lo dibuja el armazón (`Estilo.tituloSeccion`), en un hueco de alto fijo |
| título de panel | la del estilo | 13–19 | `Estilo.tituloPanel` |
| índice «[01]» | Departure Mono con títulos de píxel; si no, la de rótulos | 11 | Navegación (`Estilo.indice`) |
| `tituloVista` | Mono | 22 | Nombre del modelo destacado y cifras grandes |
| `encabezado` | Mono | 17 | Encabezado de bloque o de inspector |
| `valor` | Mono | 15 | Cifra o nombre principal de una fila o tarjeta |
| `cuerpo` | Inter | 13 | Lectura normal; fuente por defecto de la raíz |
| `descripcion` | Inter | 12 | Subtítulos y texto de apoyo |
| `etiqueta` | Mono | 11, mayúsculas, +0,04 em | Cabeceras de columna y nombres de campo; nunca encima de un título |
| `ayuda` | Inter | 11 | Causas, avisos breves |
| `procedencia` | Mono | 11 | Fuente y hora de cada cifra |
| `navegacion` | Mono | 13 | Filas de la barra lateral |
| `boton` | Mono | 12 | Etiqueta de los botones |

- La preferencia «Tamaño de texto» vale para la app, la barra de menús y el widget (`TamanoTextoBrida`). Amplio y grande suman +1 y +2 pt, o +2 y +4 a partir de 16 pt; muy grande multiplica por 1,3 y máximo por 1,5, siempre hacia arriba. El título de la sección crece con ella, en múltiplos de su rejilla si es de píxel.
- **Con la letra crece lo que la rodea.** Un alto con texto dentro es un mínimo (`Estilo.conLetra`), una columna de texto se mide con `Estilo.escalado` y lo que comparte la ventana con el contenido (barra lateral, ficha de al lado, panel de la barra) crece la mitad (`Estilo.holgado`). Los cortes de composición se deciden con el ancho dividido entre `Estilo.escalaLetra`: a 900 pt con la letra máxima hay sitio para lo que cabría en 580. El widget no puede crecer, así que enseña menos cosas.
-  **Nada baja de 11 pt**, tampoco en la barra de menús, el widget ni las gráficas; un `minimumScaleFactor` tampoco puede llevar la letra por debajo. Una frase que no cabe baja de línea, no encoge. Lo vigilan `LetraLegibleTests` y `LetraLegibleBarraTests`.
- Una medida pensada para un texto crece con él: las columnas fijas de `FilaTablaBrida` ya lo hacen, hasta donde la tabla cabe en su margen, y un ancho suelto se pide con `Estilo.escalado(_:)`. Los cortes de una tabla se deciden con el ancho dividido entre `Estilo.escalaLetra`. Lo vigila `ReflujoComponentesTests`.
- La familia pixel no sigue esa suma: con «Grande» salta de 33 a 44 pt (título) y de 11 a 22 pt (índice), para no salir de la rejilla de 11 px.
- Los tokens (`Estilo.cuerpo`, `Estilo.ayuda`…) ya respetan la preferencia. Las vistas no escriben `.font(.caption)` ni `.system(size:)`.
- El interlineado va en el token. `cuerpo`, `descripcion` y `ayuda` son `Estilo.TextoLectura`: traen la fuente y el aire que falta hasta 1,5 veces su tamaño, y `.font(Estilo.cuerpo)` aplica los dos. Una sola línea mide lo mismo que antes. La raíz pone el de `cuerpo` y los demás roles lo heredan, salvo la navegación, que va ajustada a su fila. Donde hace falta un `Font` suelto se pide `.fuente`; las vistas no escriben `lineSpacing`.
- Cifras siempre en mono, con `.monospacedDigit()` cuando se alinean en columna.
- Lectura de unas 70 columnas como máximo (`frame(maxWidth: 560)` en párrafos largos).

## Espacio y forma

- Todo en múltiplos de 4: 4 · 8 · 12 · 16 · 24 · 32. La densidad del estilo (compacta, normal, amplia) mueve control, grupo, tarjeta, sección y margen a la vez; las medidas de abajo son las de la normal.
- Margen exterior de cada sección: 24 pt. Relleno interior de un panel: 16 pt. Separación entre paneles o celdas: 16 pt (nunca menos de 12).
- La esquina, el grosor y la sombra los pone el estilo (`FormaTema`, `Estilo.forma`). Una pieza dentro de otra lleva un radio menor. Son siempre redondos los puntos de estado y de color, y el botón de icono de fila de `MenuAccionesBrida`.
- La sombra dice que algo está por encima: en `bloque` es dura y corta; en `cristal`, `suave`, `relieve` y `laca`, blanda; en los demás no hay.
- **Donde manda el contenido, los controles pesan menos.** Una zona con `.bordesSuaves()` (hoy, el Estudio) dibuja sus controles con `lineaFuerte` y les devuelve `bordeControl` al pasar el ratón. Con «Aumentar contraste» no cambia nada.
- **Nunca un panel dentro de otro panel.** Dentro de un panel, las divisiones son reglas de 1 pt.
- La acción de un panel entero va en la línea de su título, a la derecha (`PanelBrida(titulo:accion:)`): no gasta una fila propia.
- Otras medidas del armazón viven en `Estilo`: navegador 248 pt (64 pt en raíl compacto), barra superior 40 pt, control 28 pt, campo de búsqueda 32 pt con ancho máximo de 720, inspector de 300 a 360 pt (340 ideal) y ventana mínima de 900 × 600 pt.

## Armazón (`ShellView.swift`)

```
Ventana sin barra de título (.hiddenTitleBar, barra de herramientas oculta)
└ ZStack
   ├ FondoBrida            ← hoja aislada: shader, estático o nada
   └ VStack
      ├ BarraSuperiorBrida  40 pt: semáforos centrados · plegar · wordmark de Brida · Buscar · Actualizar
      ├ regla
      ├ BandaCondiciones    ← avisos de condición del sistema, solo si hay alguno
      ├ BandaActualizacion  ← una línea tras cambiar de versión, hasta que se cierra
      └ HStack
         ├ NavegadorBrida   248 pt (64 pt en raíl compacto), se pliega con ⌘0; mira solo aquí
         ├ regla vertical
         └ MarcoSeccion       ← uno por sección: la cabecera nace y se va con su contenido
            ├ CabeceraSeccion   título pixel de 48 pt arriba a la izquierda, subtítulo y lectura
            └ vista de la sección
```

- La firma de Brida aparece una sola vez, en la barra superior, en su versión a una tinta (`Brida-wordmark-mono.svg`) y en un color del estilo (el acento en claro con Vidrio y Brida; si no, el del texto): el del archivo es fijo y sobre un escritorio oscuro se apagaba. La barra superior se arrastra para mover la ventana.
- La navegación se agrupa en seis bloques plegables (Inicio, Crear, Modelos, Sistema, Cuenta y Buscar) y agrupar no renumera: `[04] Estudio` sigue siendo ⌘4 aunque viva en Crear. La primera vez salen abiertos Inicio y Crear, más el de la sección abierta; lo que se abra o se pliegue se recuerda (`navegacion.gruposPlegados`). Por debajo de 1100 pt de ventana la barra se convierte en un raíl de 64 pt con icono y número, sin títulos.
- La cabecera es estado de `MarcoSeccion` (`Visual/MarcoSeccion.swift`), no del armazón: una sección no puede enseñar el subtítulo ni la lectura de otra, ni siquiera mientras se cambia.
- **«Buscar» (⌘K)** es la única superficie donde se mezclan cosas distintas, y por eso la única con iconos de color. Mide 760 pt; el campo va a 20 pt y cada fila, de 46, lleva el icono en su placa, el nombre a 15 y una frase corta que dice qué es o para qué sirve. Su velo es del 12 % (una hoja, del 32 %; con «Reducir transparencia», 24 y 50 %): se sigue viendo dónde se está. Sin texto enseña lo último que se abrió, las secciones y los modelos; con texto, también acciones, estilos, creaciones y conversaciones, y al final siempre «Preguntar «…» al Asistente» y «Buscar «…» por significado».
  - Cada fila enseña lo que es: el logo del modelo, la miniatura de la creación, los colores del estilo o, si no hay nada mejor, `PlacaIconoBrida` con el color de su familia. Una línea por fila, siempre del mismo alto: nombre, detalle, estado y teclas.
  - El pie dice lo que se puede hacer con la fila elegida, a la vista y sin otro menú: ↩ lo principal, ⌘↩ y ⌥↩ lo demás.
  - Elige el teclado o el puntero que se mueve; un puntero quieto no elige la fila que le toca debajo.
- **Color de los iconos** (`FamiliaColor`, `BaseEstilo.tinta`): inicio y modelos llevan el acento del estilo; crear, violeta; sistema, grafito; cuenta, ámbar; buscar, bosque; acciones, coral. Son los seis acentos de Brida ajustados a cada superficie (≥ 3:1): placa teñida al 16 %, o maciza en los estilos que marcan con un bloque. Rotativa, Fósforo y Tinta van con una sola tinta. No se usa en listas de cosas iguales.
- **Atajos** dibujados como teclas (`TeclasBrida`), una por símbolo, con el canto de abajo más grueso.
- «Actualizar» es único y se despacha por sección (`SeccionesVistas.actualizar`); solo aparece donde hace algo, y en Hugging Face, Civitai y Asistente no se muestra. Su atajo es ⌘R fijo. El de «Buscar» sale del registro de atajos (`ver.buscar`, editable) y el de plegar, de `ver.alternar-navegacion`: la barra muestra el texto vigente, no uno fijo. Las vistas no ponen botones en una barra de herramientas del sistema: está oculta.
- **Los materiales, solo en los estilos de cristal y donde dice «Cristal»**; el efecto de borde de macOS está apagado en la raíz (`scrollEdgeEffectHidden`): el borde lo funde Brida.
- **Nada se corta en seco al desplazarse.** Por donde queda contenido, el borde se desvanece en 16 pt (`FundidoBordesBrida`, que pone `.barrasBrida()`); donde empieza o acaba, no. Es una máscara, así que vale sobre cristal y sobre cualquier dibujo, y su fuerza sale de cuánto queda por ver: no se anima. No lo llevan los editores de texto ni lo que mide menos de 72 pt.
- **Lo fijo tiene su propio sitio** (`.pieFijo { }`): el contenido acaba donde empieza el pie y nunca pasa por debajo. Nada de `safeAreaInset` en el borde de abajo: con cristal se leían los dos textos a la vez. Como no tapa nada, el pie va sobre el mismo lienzo, sin plano propio.
- **Ninguna sección tapa el lienzo con `Estilo.fondo`.** Donde hace falta leer sobre algo liso, `.planoDeLectura()`: así van las respuestas del Asistente.
- **Un aviso de una línea va en su caja** (`.bandaBrida()` en la sección, `.bandaDeVentana()` arriba del todo), con su margen: pintado de lado a lado era una losa que cortaba el cristal.
- **Los semáforos no se mueven.** `AjusteSemaforos` vigila los tres botones y su barra de título y los devuelve a su sitio en el mismo fotograma.
- **Plegar la barra lateral.** La sección se desliza con la barra sin que cambie nada de dentro y se recoloca una sola vez (`SitioDeSeccion`): al plegar se ensancha al acabar; al desplegar se estrecha justo antes de moverse. Mientras se mueve tiene siempre el ancho estrecho, así que nada sale cortado ni doble. Para que esa recolocación sea corta, ningún borde se pinta con un degradado directo: `strokeBorder(LinearGradient)` se repinta entero en la CPU con cada cambio de tamaño; se usa `LinearGradient.enElCanto(de:)`.
- Con todos los grupos abiertos, las 21 filas de la barra lateral caben en la ventana de fábrica (1280 × 800) con densidad normal.
- La ventana mide como mínimo 900 × 600 pt y la composición responde a su ancho en tres tramos (`DisposicionBrida`): estrecha (menos de 1100, raíl y columnas apiladas), media (1100 a 1439) y amplia (1440 o más).
- **La ficha de lo elegido** (`.inspectorAdaptativo`, y la de Hugging Face y Civitai) va sobre `.planoDeFicha()`: en los estilos con esquinas de 8 pt o más es una pieza suelta con su hueco alrededor, como la barra lateral; en los de cajas rectas, una columna con su regla. Mide de 300 a 360 pt y se ensancha arrastrando su borde. No se usa `.inspector`: pinta su propio fondo detrás y al montarse rehace la barra de título, que descolocaba los semáforos.

## Fondo animado (`Visual/FondoBrida.swift`, `Visual/FondoBrida.metal`)

- **Qué transmite.** Brida trabaja sola y sin prisa. El fondo respira detrás del trabajo y se nota al volver la vista, no mientras se lee: dos tonos muy próximos, movimiento de decenas de segundos y ninguna figura que pida atención. Los dos dibujos son propios de Brida y se escribieron desde esta descripción.
- **Un dibujo por tema**, todos escritos para Brida desde la idea de su estilo; la persona puede poner cualquiera en cualquiera. Cada dibujo da un peso de 0 a 1 entre `fondo` y `tono`, así que nunca sale de los dos colores comprobados. Los de filo duro (trama de imprenta, tramado, píxeles, bandas de Fósforo y azulejos) se retiran bajo la cabecera, por piezas enteras: el título y su frase van siempre sobre liso (`bajoCabecera`).
- **Cada dibujo tiene su ritmo** (`DibujoFondo.ritmo`): agua, luz y viento se funden sin parar (8 fotogramas, 3,2 s); imprenta, mar y altavoz avanzan por pasos (2,6 s); el tubo, a 0,9 s; tinta y cartucho cambian a golpes de 0,3 s cada 5 s, como una pantalla de tinta electrónica.
- **Principal: «Ondas»**, un mar de fondo. Tres oleajes largos (crestas cada 760, 430 y 290 pt) avanzan en direcciones distintas, y el mayor curva a los otros dos. La altura se aplana en terrazas entre `fondo` y el tono del tema, como las curvas de nivel de un mapa, y la orilla de cada terraza se deshace en una trama ordenada de cuadros de 4 pt: el mismo grano de píxel que los iconos y OpenTUI Mono. Se amplía sin suavizar para que los cuadros queden nítidos.
- **Alternativa: «Seda»**, una tela colgada. Los pliegues nacen juntos arriba y se abren al caer; cada uno sube despacio hacia la luz y cae deprisa en su sombra, y el aire los mece de lado. Es continua, sin cuadros; medio nivel de grano evita que un degradado tan corto se vea a franjas. Para quien prefiere un fondo más blando que las terrazas.
- SwiftPM compila `FondoBrida.metal` en `default.metallib`; se carga con `MTLDevice.makeLibrary(URL:)` resolviendo la ruta a mano (nunca `Bundle.module`). Si no carga, fondo liso.
- **El movimiento lo compone Core Animation, no la app.** `VistaFondoAnimado` es un `NSView` con capas: genera de **seis a ocho fotogramas** del dibujo, a 1 px cada 2 pt (cada punto en los de línea fina), y los funde en ping-pong. Cada fotograma aparece encima del anterior, que sigue entero debajo: el fondo liso nunca asoma. En «Ondas» son seis, con un fundido de 1,2 s y un paso de 4 s, o sea un bucle de 40 s. No hay bucle de dibujo ni temporizador en el proceso: en reposo su CPU es 0, y solo se vuelve a dibujar cuando cambian el tamaño, el tema o la apariencia (con 0,2 s de espera para que el redimensionado se estabilice). El cambio de Metal vivo a capas liberó unos 190 MiB de footprint.
- Dos colores, base y tono, con peso acotado. En Brida el tono es el 58 % del salto entre `fondo` y el color del tema: en Brida, Ondas va de `#FBFBFB` a `#F3F3F3` en claro y de `#0C0C0C` a `#1A1A1A` en oscuro. **Seda** usa su propio par en el tema Brida (`#FBFBFB → #ECF1F1` y `#0C0C0C → #1C2222`); en los demás temas usa el tono del tema. El acento no se añade al shader.
- **Se anima siempre que la ventana se vea en pantalla**, aunque no tenga el foco o la app esté detrás. Solo se pausa si la ventana queda tapada del todo (`occlusionState` sin `.visible`), minimizada, la app oculta (⌘H), o la pantalla dormida o bloqueada.
- Con el movimiento reducido o con Reducir transparencia se dibuja un fotograma fijo. En capturas (`--seccion`) también, salvo que pidan `--movimiento=completo`.
- El modo (animado, estático o ninguno) se elige en `AjustesFondoVista`; el dibujo, con el estilo. El icono del Dock va a juego con el estilo (`ArteIconoEstilo`) o es uno de los diecisiete de la colección (`AjustesIconosColeccionVista`, `marca/iconos/`); el de la colección se ve también en el Finder y en el Dock con la app cerrada (`IconoFinder`).
- **Las superficies con datos tapan el dibujo** (`superficie`; con cristal, dejan pasar un poco): el fondo solo se ve en los márgenes, la barra superior y la navegación.

## Mira de la navegación (`Visual/MiraNavegador.swift`)

**Qué transmite.** «Estás aquí»: la barra lateral es una lista numerada, como la de un terminal, y la mira es su cursor. Señala sin tocar el texto y acompaña a la mano sin retraso.

Es un bloque de 3 pt de ancho en el acento que vive en el margen de la barra, a la izquierda de las filas (8 pt; 4 pt en el raíl compacto). Sobre una fila se estira a su alto; entre filas o sobre una etiqueta de grupo se encoge a una marca de 12 pt a la altura del puntero, al 45 %. Se desliza con el muelle rápido de `MovimientoBrida` y se desvanece con el de salida. Se dibuja **debajo** del contenido y nunca sale del margen, así que no cruza texto (`CursorNavegador.marco`). Solo en la barra lateral; ninguna otra zona lleva el efecto. Sin coste en reposo: solo hay estado mientras el puntero se mueve dentro, y a saltos de 4 pt. No recibe clics, no es accesible (VoiceOver y teclado no la ven) y se desactiva con el movimiento reducido o con el ajuste «Mira».

## Iconos (`Visual/IconosBrida.swift`)

- **Cinco juegos** (`EstiloIconos`): píxel, línea, sólido, duotono y a mano. Todos dibujan la lista completa de `IconoBrida`: lo comprueba `AspectoBridaTests`, y un icono nuevo se dibuja en los cinco o no entra. Los de píxel se ven a 12 o 24 pt; los demás, a 16 o 28 dentro del mismo hueco, que no cambia de tamaño. Los cuatro juegos de trazo salen de una sola geometría propia por objeto (`App/herramientas/iconos/`).
- El juego de píxel es **pixelarticons** v2.4.2 (MIT, `pixelarticons-LICENSE.txt` en el paquete), en SVG de plantilla que toman el color del texto: 100 archivos `px-*.svg`. Ningún SF Symbol en la interfaz.
- Los conceptos que la librería no tiene están dibujados en la misma rejilla de 24 px y se nombran `brida-` (`brida-comparar`, `brida-corazon-lleno`, `brida-distinto`, `brida-estrella-llena`, `brida-importar`); las reglas están en `ICONOS.md`. Un icono propio nunca se disfraza de oficial.
- Un único catálogo `IconoBrida` (concepto → archivo). **Dos conceptos distintos nunca comparten icono**: lo comprueba `IconosBridaTests`, que además exige que cada `px-` exista en el manifiesto de pixelarticons 2.4.2 y que ninguna modalidad repita el icono de una sección.
- Lo que la prueba no cubre: un mismo caso del catálogo puede servir a varios conceptos. Hoy `modeloGenerico` (`box`) lo usan el estado vacío de la ficha de HF, la modalidad «Otro», el marcador de un modelo sin modalidad y el avatar de un modelo sin fabricante reconocible. Es una excepción conocida, no un fallo de la prueba.
- **Alineación.** `IconoPixel` se centra con las mayúsculas del texto de al lado cuando la fila va por línea base; las vistas no lo corrigen a mano.
- **Encima de una foto**, un control de solo icono es `.controlSobreImagen()`: 28 pt, opaco, con la esquina de los controles y a 8 pt del borde.
- Tamaños: 12 pt (24 px en Retina) o 24 pt (`IconoPixel(_:tamano:)`), sin interpolación; la imagen sale ya rasterizada de `IconoRaster`.
- Los logos de proveedores de modelos no pasan por el catálogo.

## Controles y superposiciones (`Visual/ControlesBrida.swift`, `Visual/SuperposicionesBrida.swift`, `Visual/ComponentesBrida.swift`, `Visual/BarrasDesplazamientoBrida.swift`, `Visual/TooltipBrida.swift`)

Ningún control nativo con aspecto de macOS por defecto. `SistemaVisualTests.sinControlesNativos` recorre todo `App/Sources` y falla si aparece `.alert`, `.confirmationDialog`, `.sheet`, `.contextMenu`, `.popover`, `Picker`, `.pickerStyle(.segmented`, `Toggle`, `DisclosureGroup`, `.searchable`, `.buttonStyle(.bordered…/.glass)`, `.roundedBorder`, `Stepper`, `Slider`, `.help(`, `.textSelection(`, `.scrollIndicators(`, `ProgressView(`, `Table(`, `.listStyle(`, `.tableStyle(`, `Alert(` o un SF Symbol (`systemName:`/`systemImage:`) en cualquier archivo. También falla un `ScrollView`, `List` o `TextEditor` sin `.barrasBrida()` y un `TextField` o `SecureField` sin `.menuEdicionBrida`. Hay tres exenciones: `reglaCampo` en `ControlesBrida.swift` y `.textSelection(` en `ComponentesBrida.swift`, porque esos archivos implementan justamente eso, y el submenú Estilo de `ComandosBrida.swift`, que vive en la barra de menús de macOS. Para cantidades continuas, `DeslizadorBrida`.

**Menús, sin exenciones en ningún archivo:** toda lista desplegable es de Brida (`MenuBrida`, `MenuAccionesBrida`, panel propio en `Visual/MenuDesplegableBrida.swift` y `MenuDesplegableBrida+Panel.swift`) y el menú contextual del texto seleccionable también (`.menuEdicionBrida`, `.seleccionBrida()`). La prueba falla ante `Menu`, `.pickerStyle(.menu)` o `.menuStyle`. Solo quedan del sistema la barra de menús, el Dock, los paneles del sistema, el diccionario y el selector de emoji. La ayuda emergente es `.tooltipBrida()`, nunca `.help`.

| Componente | API | Sustituye a |
|---|---|---|
| Selector segmentado | `SelectorSegmentadoBrida(opciones:seleccion:etiquetaAccesible:)` | `Picker(.segmented)` |
| Interruptor | `InterruptorBrida("Texto", activo: $b)` (casilla pixel) | `Toggle` |
| Menú de selección | `MenuBrida("Orden", opciones: [(v, "Título")], seleccion: $v)` | `Picker(.menu)` |
| Menú de acciones | `MenuAccionesBrida("Título", acciones: [AccionMenuBrida])` | `Menu` |
| Desplegable | `DesplegableBrida("Título") { … }` | `DisclosureGroup` |
| Menú por grupos | `AccionMenuBrida(titulo:abreGrupo: true)` separa con una regla lo que habla de otra cosa (orden · vista · aire · barra) | `Divider` |
| Campo de texto | `CampoTextoBrida("Indicación", texto: $t, seguro: false)` | `TextField`/`SecureField` con bisel |
| Hoja | `.hojaBrida(isPresented:titulo:) { … }` y `.hojaBrida(item:titulo:) { … }` | `.sheet` |
| Diálogo | `.dialogoBrida("Título", isPresented:, mensaje:, confirmar: AccionDialogoBrida(titulo:destructiva:accion:))` | `.alert`, `.confirmationDialog` |
| Popover | `.popoverBrida(isPresented:) { … }` | `.popover` |
| Menú contextual | `.menuContextualBrida([AccionMenuBrida(titulo:destructiva:accion:)])` | `.contextMenu` |
| Tooltip | `TooltipBrida` | `.help` |
| Barra de desplazamiento | `.barrasBrida` | Barra nativa de `ScrollView`, `List` o texto desplazable |
| Cerrar desde el contenido | `@Environment(\.cerrarBrida) private var dismiss` y `dismiss()` | `@Environment(\.dismiss)` |

Las hojas y los diálogos los presenta `SuperposicionesBrida` sobre toda la ventana: oscurecimiento del 32 %, superficie opaca, borde de 1 pt, sombra corta, Esc cancela, Retorno confirma (`.defaultAction`) salvo lo que borra, sustituye o corta algo (`.retornoConfirma(salvoSi:)`), y el resto de la ventana queda inerte y oculto a VoiceOver. El contenido de una hoja se evalúa al abrirla: lo que cambie con ella abierta va en una vista propia o en `ContenidoVivoHoja`, leído de un observable. Todo `Button` sin estilo explícito hereda `.bridaSecundario` desde la raíz. Los paneles del sistema que la app no controla (abrir archivo, permisos) se quedan como están.

`TooltipBrida` tiene retardo y estilo Brida; muestra ayuda contextual al puntero o al foco, pero nunca oculta una acción o un dato esencial solo al hover. La selección de texto usa el acento, mantiene la selección por teclado y no cambia la inversión de la fila activa de navegación. `CampoTextoBrida` conserva un menú contextual propio con Cortar, Copiar, Pegar y Seleccionar todo. La casilla «Escribir métricas en archivo» usa `InterruptorBrida`.

`.barrasBrida` dibuja una barra fina y recta con `lineaFuerte` (`.barrasEnMargenBrida()` si la lista llega de borde a borde en una hoja o un panel: la barra corre por el margen, no por encima de los botones); al pasar el puntero usa `textoSecundario`. Aparece al desplazar, respeta «Mostrar barras de desplazamiento» de macOS y admite arrastre/clic de pista y desplazamiento de VoiceOver. El indicador no se convierte en una superficie redondeada ni tapa el contenido.

## Componentes (`Visual/ComponentesBrida.swift` y afines)

Única API para todas las pantallas. Nada de `.bordered`, `.borderedProminent`, `.glass`, `.searchable`, `Form` ni `GroupBox`.

| Componente | API | Archivo | Uso |
|---|---|---|---|
| Botón primario | `.buttonStyle(.bridaPrimario)` | `Visual/ComponentesBrida.swift` | La acción principal de una zona; una sola por zona |
| Botón secundario | `.buttonStyle(.bridaSecundario)` | `Visual/ComponentesBrida.swift` | El resto de acciones: Reintentar, Abrir, Ver detalle (estilo por defecto de la raíz) |
| Botón destructivo | `.buttonStyle(EstiloBotonBrida(tipo: .destructivo))` | `Visual/ComponentesBrida.swift` | Confirmaciones que borran o desvinculan |
| Campo de búsqueda | `CampoBusquedaBrida(texto: $q, indicacion: "Filtrar por nombre", etiquetaBoton: "Buscar", alEnviar: {…})` | `Visual/ComponentesBrida.swift` | Siempre en la zona fija, nunca dentro del scroll; 32 pt de alto y ancho máximo de 720. La lupa que busca va dentro del campo, y el texto se centra por su mayúscula (`CeldaCentradaBrida`), igual en todas las letras. El cursor, en el acento |
| Contenedor de sección | `ContenedorSeccion { fijo } contenido: { … }` o `ContenedorSeccion { … }` | `Visual/ComponentesBrida.swift` | Zona fija arriba (búsqueda, filtros, orden) y debajo un único scroll con margen de 24 |
| Barra de filtros | `BarraFiltrosBrida`, `RotuloHerramientaBrida` | `Visual/BarraFiltrosBrida.swift` | En todas queda a la vista lo de cada día (buscar, «Filtros» con sus filtros puestos, el orden y el recuento) y «Más» guarda lo demás: rejilla o lista, densidad, ocultar la barra y las acciones de la sección. Una regla para todas: cada herramienta lleva icono y palabra mientras caben, y solo el icono (con tooltip y nombre accesible) cuando no. Todas las de una barra cambian a la vez |
| Cabecera | `.cabeceraBrida(subtitulo:lectura:)` | `Visual/ComponentesBrida.swift` | La vista solo aporta el subtítulo y la lectura; el armazón dibuja el título. Admite además `indicador`, `demostracion`, `estadoForzado`, `ayuda`, `detalleProgresivo` y `enLinea` (el subtítulo, a la derecha del título). Las 21 secciones llevan subtítulo y el título está siempre a la misma altura: al cambiar de sección, los mandos no se mueven |
| Rejilla | `RejillaFilasIguales(minimo: 320, espacio: 16) { ForEach … }` | `Visual/ComponentesBrida.swift` | Toda rejilla: filas de igual altura, columnas exactas, sin solapes a ningún ancho. `columnasSinSuelta(_:caben:)` quita una columna antes que dejar una tarjeta sola en la última fila |
| Columnas | `ColumnasQueSeAsientan(minimo: 460) { … }` | `Visual/ColumnasIndependientes.swift` | Paneles de alturas muy distintas que no se comparan entre sí (Ajustes, las fichas): cada uno mide lo suyo y va a la columna más corta; los ocho últimos se reparten de la forma que deja las columnas más iguales. Mientras llegan los datos se vuelve a repartir; en cuanto alguien baja a leerlos, o a los cuatro segundos, nadie cambia de lado. Una tarjeta a todo el ancho nunca va en medio: deja un hueco encima |
| Tarjeta de ficha | `TarjetaFicha(titulo:) { … }`, `CabeceraFicha` | `Visual/TarjetaFicha.swift` | La cabecera, la misma en el panel y en la ventana: logo, nombre, cómo está y lo que se puede hacer, con lo principal primero. Una tarjeta sin nada que decir no se dibuja |
| Lo elegido | `Estilo.tinta(elegida:)` con `.fondoElegido(_:)` | `Visual/CajaBrida.swift` | Título, segunda línea e icono salen del mismo sitio que el fondo. `LoElegidoTests` lo mide pintado, en los 15 estilos |
| Fila señalada | `.fondoDeFila(_:vuelo:)` | `Visual/CajaBrida.swift` | La fila con el puntero encima o con su ficha abierta, con la esquina del estilo |
| Alto recordado | `.altoRecordado("clave", inicial: 200, asentado: leido)` | `Visual/AltoRecordado.swift` | Un panel que tarda en leer ocupa desde el principio lo que ocupó la última vez: al llegar los datos, lo de debajo no se mueve |
| Cantidad en color | `EscalaAcento.color(fraccion)`, `EscalaAcento.rotulo(sobre:en:)` | `Visual/EscalaAcento.swift` | «Cuánto hay» en un mapa o una rejilla: de la caja al acento, un solo tono. Verde, ámbar y rojo son de los estados. El rótulo de encima lo elige `rotulo`, que garantiza 4,5:1 en todos los estilos. El cero no es el tono más claro: es un punto. Los cortes de un mapa de calor salen de `EscalaCalor`, cada uno varias veces el anterior y con números redondos en la leyenda |
| Lista densa | `ListaBrida(filas) { fila in … }` y `FilaClaveValor("Motor", "mtplx")` | `Visual/ComponentesBrida.swift` | Tablas y registros con reglas de 1 pt en lugar de tarjetas. La regla va entre filas, nunca tras la última: la cierra el borde del plano o de la caja |
| Panel | `PanelBrida(titulo: "Memoria", detalle: "…") { … }` | `Visual/ComponentesBrida.swift` | Superficie opaca con borde; nunca anidado |
| Etiqueta | `EtiquetaBrida("Motor")` | `Visual/ComponentesBrida.swift` | Cabecera de columna o nombre de campo |
| Insignia | `InsigniaBrida("Activo", tono: .activo)` | `Visual/ComponentesBrida.swift` | Diez tonos: activo, trabajando, aviso, novedad, pausa, error, bloqueado, desconocido, neutro y prueba. La rueda de `trabajando` es solo para lo que está pasando ahora; lo que pide que alguien mire es `aviso`, y una versión que se puede poner, `novedad`. `desconocido` lleva un icono de pregunta: es solo para lo que no se sabe. `neutro` no lleva icono y es para lo que se sabe y no pide nada («Archivado», «Otra versión»). Un tipo o un formato va en `ConteoBrida` |
| Encaje | `EncajeVista(encaje:enLinea:alineacion:)` | `EncajeVista.swift` | Lo que ocupa un modelo publicado y si cabe, igual en filas, tarjetas y fichas; el motivo, en el tooltip y escrito en la ficha |
| Insignia de modalidad | `InsigniaModalidad` | `Visual/InsigniaModalidad.swift` | Icono pixel y nombre; tono neutro, nunca sustituye el texto |
| Regla | `ReglaBrida()` / `ReglaBrida(vertical: true)` | `Visual/ComponentesBrida.swift` | Divisiones de 1 pt |
| Selector | `SelectorBrida(opciones: [(valor, "Título")], seleccion: $x, etiquetaAccesible: "…")` | `Visual/AjustesFondo.swift` (`SelectorSegmentadoBrida` es su alias) | Sustituye al Picker segmentado; la opción elegida va invertida. Si acompaña a otro principal (`\.selectorSecundario`), se marca con una línea de 2 pt |
| Mapa de un modelo | `MapaModeloVista(relaciones:origen:titulo:acciones:)` | `MapaModeloVista.swift` | El grafo 360: el modelo y, en ramas, sus motores, programas, mejoras, medidas, fallos, hallazgos y archivos |
| Medidor | `BarraCapacidad(fraccion:tinte:altura:)` | `Visual/PiezasComunes.swift` | Memoria y disco, horizontal y recto |
| Destino de desplazamiento | `.destinoDesplazamiento("graficas")` | `Visual/ComponentesBrida.swift` | Para `--desplazar=graficas` |
| Estados | `EstadoSinDatos` (con `.centrado()`), `EstadoCargando`, `ContratoVacioBrida` | `EstadosDatos.swift` | Vacío, carga, error y datos obsoletos, con causa y acción |
| Ayuda y divulgación | `AyudaUnaLineaBrida`, `DivulgacionProgresivaBrida` | `Visual/ComponentesBrida.swift` | Una frase de ayuda y «Más detalles» |

Estados: vacío, carga, error y datos obsoletos van dentro de la zona de resultados, con causa y acción. Un error es siempre `EstadoSinDatos`, y su composición la elige el sitio, no quien lo pide: si ocupa la sección, va centrado, con su icono en una placa, qué ha pasado, por qué y el siguiente paso; dentro de un panel o de una hoja, en línea y arriba a la izquierda. El título dice qué no se ha podido hacer («No se han podido leer tus modelos»), nunca «Error» ni «Sin inventario», y una causa que vale para dos cosas se dice una vez. Un vacío que ocupa la sección se centra con `.centrado()`. Los datos obsoletos llevan el aviso encima y se atenúan con desaturación suave, sin bajar el contraste del texto por debajo de 4,5:1 (`EstadoCargando`). Las galerías y las listas usan esqueletos con la geometría final (`EsqueletoBrida`): las cajas del estilo, las columnas de la propia tabla y la función de rejilla de la vista, y la barra de filtros de verdad encima. Los huecos son una mancha de la tinta del texto al 12 % (15 % en oscuro), sin borde (con borde parecían campos vacíos), que se ve igual con cristal. El texto «Leyendo…» flota sobre la silueta: no ocupa una línea, y al llegar los datos nada sube. No usan spinner genérico ni brillo. Los esqueletos hacen una pulsación suave de opacidad (1 → 0,5, medio ciclo de 4 × entrada) solo mientras cargan; con Reducir movimiento la pulsación desaparece y el esqueleto queda estático. Si falla, explican la causa y ofrecen «Reintentar».

### Tarjeta de un modelo del Inventario (`TarjetaModelo.swift`)

Dos bloques. Arriba, quién es: icono, nombre (una o dos líneas), estado y, en un renglón, qué hace y con qué motor. Abajo, pegado al pie, lo que mide y lo que se puede hacer: memoria, velocidad, contexto y disco, y los botones, con la nota de si cabe a su izquierda. El bloque de abajo mide lo mismo en todas las tarjetas, así que la rejilla las alinea: la procedencia de cada cifra va en una línea, entera en su ayuda, y la fila de botones guarda el sitio de dos renglones de nota en la letra y el idioma que toquen. Ningún hueco es mayor que la segunda línea de un nombre. La caja es la del estilo (`cajaBrida`).

### Mapa de un modelo

Responde a dos preguntas sin leer más: qué rodea a este modelo y si hay algo que hacer con él. El nodo del modelo lleva su nombre, una frase («1 fallo sin resolver · 2 mejoras disponibles») y la única acción primaria. A un lado va para qué se usa y qué se ha visto al usarlo; al otro, con qué funciona y qué puede mejorar.

Una mejora que ya está en el disco se activa con su botón, sin hoja; la que hay que bajar lleva «Descargar…» y una hoja con lo que ocupa. Activada, se queda en su rama con el punto verde, la velocidad de antes y la de ahora (o «sin medir»), de qué prueba y día salen, y «Quitar». Lo que va en marcha y cómo acabó se dice en su misma fila.

- **No es un dibujo de nodos sueltos.** Cada rama es una lista con rótulo, icono y recuento, y las líneas de 1 pt en `lineaFuerte` van de rótulo a rótulo. El orden es siempre el mismo, así que se aprende. Las líneas no reciben clics ni las lee VoiceOver.
- **Cada nodo es una fila con su acción**: usar otro motor, actualizar, configurar un programa, volver a medir. Si tiene ficha, su nombre la abre. Ninguno está solo de adorno.
- **Primero lo que importa ahora**, con un punto de color y su texto: el motor y el programa en uso, la mejora pendiente y el fallo sin arreglar.
- **Tres filas por rama** y «Ver N más»: con 200 generaciones el mapa sigue cabiendo. Un recuento que el servicio corta se escribe «200+».
- **Lo que falta también se dice**, con la causa y qué hacer. «No se sabe» y «se ha mirado y no hay» son frases distintas.
- **«Todo en orden» y «No le falta nada» piden una comprobación de menos de un día que saliera bien**, y el motor instalado. Si no la hay, la frase lleva el icono neutro `informacion`, dice por qué no se sabe y la fila ofrece «Comprobar ahora».
- **Una acción que no se puede hacer no se ofrece**: un motor que Brida no puede instalar o cuyo disco no responde lleva a su ficha, con la causa escrita; un fallo al actualizar solo se repite si queda una versión que aplicar.
- **El progreso y el fallo salen en la fila que se pulsó** (`AvisoMapa`) y se anuncian a VoiceOver. Si la fila ya no está a la vista, van junto al nombre del modelo.
- Desde 920 pt, tres columnas con el modelo en el centro; desde 620, el modelo arriba y dos columnas; por debajo, o si solo hay ramas de un lado (la ficha de un motor), una sola con el tronco a la izquierda. Con columnas, VoiceOver lee el modelo, después con qué funciona y al final para qué se usa.

## Galerías, modalidades y muestras

Las tarjetas de galería son cajas del estilo, sin paneles anidados. El hueco de la imagen conserva una relación de aspecto fija para que la lista no salte. La miniatura se carga al aproximarse al área visible; si el origen ofrece versiones pequeñas y grandes, la pequeña aparece primero y se sustituye en el mismo hueco. En caso contrario se solicita una sola imagen del tamaño mostrado. El patrón de placeholder inmediato, geometría reservada, carga progresiva y error con reintento sigue la guía de [Apple HIG: carga](https://developer.apple.com/design/human-interface-guidelines/loading).

| Modalidad | Etiqueta visible |
|---|---|
| Texto | Texto |
| Código | Código |
| Imagen | Imagen |
| Vídeo | Vídeo |
| Audio o voz | Audio/voz |
| Música | Música |
| Embeddings | Embeddings |
| Multimodal | Multimodal |
| 3D | 3D |
| Otro | Otro |

La taxonomía tiene diez modalidades (`ModalidadBrida`). Nueve llevan un icono pixel propio y distinto del de las secciones; «Otro» y el marcador de un modelo sin modalidad reutilizan `modeloGenerico`. Las cinco modalidades de generación (Imagen, Vídeo, Audio/voz, Música y 3D) usan el mismo caso del catálogo que la acción del Estudio correspondiente, porque es el mismo concepto. La ficha recibe la modalidad del backend. Si falta, no se escribe ninguna; la vista no la deduce del nombre o de la extensión del modelo. `InsigniaModalidad` acompaña el texto y no codifica significado solo con color.

La galería Civitai usa de una a cuatro columnas adaptables y sus tarjetas muestran vista previa, creador, nombre, base, descargas/favoritos y las insignias de tipo, modalidad, «Instalado», «Actualización» y «Acceso anticipado». El acento queda reservado a selección y acción principal. Las flechas para recorrer muestras aparecen con hover y también al enfocar la tarjeta; el visor se abre con Espacio, usa 768 pt de ancho (1280 pt cuando el ancho visible de la pantalla llega a 1300 pt), muestra n/N y vuelve con Esc al mismo elemento y a la posición previa. La receta se representa como texto plano no confiable, sin enlaces activos, y cada campo público se copia por separado. Si no se publicó, la ficha dice «receta no publicada».

### Imágenes y red

La app solo tiene acceso HTTP propio a imágenes públicas de una lista cerrada (`PoliticaImagenes`): `image.civitai.com`, `imagecache.civitai.com` y `cdn-avatars.huggingface.co` como hosts iniciales; `blobs-b2.civitai.com` solo como destino de redirección. El cliente usa HTTPS, no envía cookies ni credenciales, no comparte caché HTTP y solo sigue redirecciones dentro de esa lista, con un máximo de tres. Todo el resto de red pasa por `modelos-control`; las vistas no descargan modelos, cards ni metadatos directamente.

El cargador común limita cada imagen a 2 MiB y 40 Mpx, reduce con ImageIO al tamaño de presentación, deduplica solicitudes en curso y las cancela al salir de pantalla; además aplica topes propios de 150 KB para la miniatura de tarjeta y de 12 MiB para los vídeos de muestra. La caché en memoria tiene 64 MiB; la de disco vive en `cache/brida-miniaturas` dentro del volumen de datos, con 512 MiB por omisión, configurables entre 128 y 8192 MiB en `cache/brida-presupuesto.json`. Si el volumen de datos no está montado, o existe como carpeta del disco interno (que no cuenta), la caché queda solo en memoria y nunca escribe bajo `~`. Una ranura de pruebas con `--almacen` usa la caché de su propio almacén y no toca la global. Fuera de los hosts permitidos, una imagen se rechaza y la tarjeta conserva modalidad, causa y reintento. No se usa `AsyncImage` para evitar un segundo camino de red.

Rendimiento: la única fuente es `ResumenModelo` de `BridaCore` (benchmark publicado del motor actual). La prueba corta se muestra solo como dato secundario «orientativo» y atenuado. Formatos: `FormatoNumeros` (coma decimal, `256K`, `dd/mm/aa hh:mm`, plurales).

## Por pantalla

La navegación tiene 22 secciones y el número visible sale de `Seccion.todas`: `[01]`…`[22]`, con ⌘1–⌘9 para las nueve primeras. La tabla sigue ese orden. La última, Trabajar, solo está si la app lleva su terminal; va al final para no cambiar el número de ninguna otra.

| Nº | Sección | Vista | Composición |
|---|---|---|---|
| 01 | Inicio (referencia) | `VistaInicio` → `InicioPanel` → `InicioGaleria` | Una idea arriba: el modelo que tienes listo, en una frase, y el botón que lleva a usarlo. «Ahora» solo sale si pasa algo. «Tu Mac» dice con una palabra y una barra cómo van la memoria, el disco y la salud. Después, tus modelos y lo último que hiciste, con su miniatura, para seguir donde estabas. El motor, el contexto, la velocidad, las gráficas y las comprobaciones van plegados en «Más detalles»; la salud sube si pide algo. Sin nada que decir, un bloque no se dibuja: nunca «Ocioso» ni un panel vacío. Dos columnas desde 860 pt. |
| 02 | Inventario | `VistaInventario` | Zona fija con búsqueda y orden por modalidad declarada. Arriba, `ResumenEnMarchaVista`: «2 cargados», «58 de 104 GB» y cada uno con su memoria; esos van también primero en la lista, con cualquier orden, y detrás los servicios en marcha. El resumen, la insignia, los filtros y VoiceOver usan las mismas palabras: «Cargado» solo lo que se cargó para hablar o crear; un servicio de búsqueda o de clasificación dice «En marcha», sin caja. La lista tiene columna de memoria, que se queda cuando ya no caben el tipo ni el motor, y «Cargar» o «Parar» en cada fila. Parar o reiniciar uno que un programa usa abre una hoja corta: a quién se corta, qué pierde, «Cancelar» y, en rojo y sin Retorno, «Parar igualmente». Las piezas que usan otros modelos van aparte, al final, en una línea que dice de qué son; las tarjetas sin medidas son más bajas y se agrupan para no dejar huecos. Rejilla con `RejillaFilasIguales` o lista: cada fila es un modelo instalado de cualquier modalidad de la taxonomía (texto, código, imagen, vídeo, audio/voz, música, embeddings, multimodal, 3D u otro), con la modalidad que publica el backend (nunca deducida del nombre), la memoria prevista real (lectura si está cargado; si no, `capacidad` para lenguaje o la puerta del Estudio) y el rendimiento publicado (tok/s en lenguaje; la métrica principal de su modalidad en el resto). Lo que no se sabe no se escribe: ni formato, ni tipo, ni medida. Lo que un modelo o un servicio usa por dentro lleva el distintivo «Pieza» y dice de quién es. Inspector con pares clave–valor. |
| 03 | Recomendados | `VistaRecomendados` | Arriba, `RecomendadoParaEsteMac`: uno solo, qué hace, por qué ese y el único botón primario. Debajo, los demás, una fila por modelo con la versión que conviene a este Mac y las otras en «Otras versiones»: qué hace cada uno en una frase, lo que ocupa con «Cabe», lo deprisa que contesta en palabras («Rápido», «A buen ritmo», «Despacio»; sin medida, «–») y «Descargar». Motor, formato y tok/s van en «Datos». |
| 04 | Estudio | `VistaEstudio` | Zona fija de dos filas como mucho: modalidades y, junto a ellas o debajo, el modo (selector secundario) y las acciones; el título y su frase, como en las demás secciones. El resultado manda (`LienzoEstudio`): ocupa todo el alto sobre la franja, sin panel alrededor y con la misma medida en todas las modalidades, haya o no resultado. Los mandos van a su derecha en una columna de 300 pt (340 desde 1.000 pt de zona), o debajo si mide menos de 740. A la vista solo está lo que se elige casi siempre: modelo por su nombre, lo que falta para usarlo, licencia, entrada, forma o duración y estilo. Sin ninguno instalado, sale elegido el que Brida instalaría en este Mac sin cuenta ni licencia que aceptar, con lo que ocupa y «Descargar». Motor, cuantización, familia, archivos, muestreo, semilla y LoRA van en «Avanzado» (`AvanzadoEstudio`), que se recuerda abierto o cerrado para todo el Estudio. Con «Avanzado» plegado no se lee ningún nombre de archivo ni «sin dato»: lo que no se sabe no se dibuja. Con «Avanzado» plegado, debajo van las «Recientes» (`RecientesEstudio`): miniaturas en Imagen y Vídeo, los últimos textos en Efectos y Ambientes, y nada si no se ha hecho nada. Al terminar, «Guardar» y «Descartar» salen en un pie sobre la franja (`PieGuardarEstudio`), que se mide con ella: se ven en cualquier modalidad y tamaño. Bajo una imagen, la tira de versiones (`TiraVersionesEstudio`) y sus acciones, en la misma fila si caben: un clic enseña una versión, otro la compara con cortinilla en el propio lienzo y otro vuelve a ella con su texto y sus ajustes; el aviso ofrece «Deshacer». El contador, «Traducir al inglés» y «Mejorar el texto» van pegados al cuadro de texto, en `FranjaCrearEstudio`, fija abajo; a la derecha, encima de «Generar» y en la columna de los mandos, cuánto tardará, cuánta memoria pide y si cabe, o lo que falta. El tiempo sale de una medida (`TiempoPrevisto`): la de este Mac o, con un chip de la misma generación, la de la plantilla ajustada a los núcleos de GPU; sin medida no se dice. Antes del primer resultado, escribir es lo primero, como en el chat, y es igual en las ocho modalidades: una pregunta en grande, el cuadro en el centro del lienzo (640 pt) con el modelo y «Generar» dentro, y tres ejemplos que lo llenan con un clic (`CuadroInicialEstudio`); si se parte de un archivo, su entrada ocupa el sitio del texto. Sin nada instalado para esa modalidad, el mismo cuadro lleva «Instalar lo que falta» (`FaltaEstudio`), que lo instala. **En marcha, si falla o si falta algo, se cuenta en el lienzo** (`EstadosLienzoEstudio`): qué hace ahora y cuánto lleva, una sola vez y con «Parar» (⌘.); o por qué no salió, con «Volver a intentarlo» y sin perder lo escrito. Lo que quedó a medias al cerrar vuelve solo a su cuadro, sin preguntar. Nada se llama «prompt»: se dice «lo que quieres» o «el texto». Los mandos esperan en «Ajustes» y salen solos si falta algo más que el texto; «Traducir al inglés» y «Mejorar el texto» salen al escribir, sin mover nada. Lo que no tiene nada que enseñar espera en «Más», también con resultado: la cola sin trabajos, los flujos de ComfyUI y el glosario sin palabras fijadas. Al generar, el cuadro baja a su franja. Lo que parte de un archivo lleva la franja sin campo, y la voz en vivo ocupa todo el ancho. En 3D, «Construir con piezas» (`VistaPiezas3D`) enseña el objeto mientras se escribe, en el mismo sitio y tamaño que el visor; la fase, la vuelta y el tiempo van encima, y «Quedarme con la mejor» sale en cuanto hay una. Debajo, sus versiones: la elegida lleva el número en negativo y la que se ve, el aro del acento. Con un objeto terminado, la franja pide el cambio y el botón dice «Cambiar». La hoja «Cola» (640 pt) mide lo que tiene dentro, una fila o veinte: en marcha, esperando, lo que no salió, con su causa y «Volver a intentarlo», y lo hecho; «Pausar» solo si algo espera. Hojas propias de «Estilos del Estudio», «Historial del Estudio» y las palabras que no se cambian. |
| 05 | Galería | `VistaGaleria` | `BarraFiltrosBrida` en la zona fija y un único scroll con pestañas, tableros y rejilla. Cada tarjeta se titula con lo que se pidió (`TitularGeneracion`) y debajo dice con qué modelo y cuándo; sin texto, manda el modelo. Hojas de borrado con confirmación, «Nuevo tablero», «Etiquetar», «Editor rápido» (920 pt) y «Versiones» (600 pt). |
| 06 | Descargas | `VistaDescargas` | La cola y las terminadas. Cada fila lleva un solo botón y, si falló, la causa en una frase; lo viejo no va en rojo y se quita de una vez con «Quitar todas de la lista». Lo que pide permiso va en «Por confirmar». |
| 07 | Hugging Face | `VistaContenedorExplorador(proveedor: .hf)` | Zona fija con campo y filtros planos. Sin nada escrito abre con el recomendado para este Mac y las tendencias. Cada fila dice qué es, qué hace, cuánto ocupa y si cabe (`EncajeVista`: «Cabe», «No cabe» o qué lo impide, en una columna de ancho fijo que no salta al llegar), y lleva «Descargar», que baja la versión que cabe y dice de quién es. Formato, licencia y repositorio van en el tooltip y la ficha. Un clic abre la ficha. |
| 08 | Civitai | `VistaContenedorExplorador(proveedor: .civitai)` | Zona fija con campo y filtros planos, y la galería de una a cuatro columnas. Sin nada escrito abre con lo popular de este mes entre las bases que Brida sabe usar; lo antiguo sale al buscar o filtrar. Cada tarjeta dice qué se consigue con él, lo que ocupa y si cabe (`EncajeVista`), abre su ficha con un clic y lleva «Descargar». |
| 09 | Asistente | `VistaAsistente` | Cuatro pestañas (Chat, Documentos, Comparar y Analizar un modelo) y se abre en Chat con un modelo ya elegido (`EleccionModelo`: el que ya está en memoria; si no, el último usado, el predeterminado o el primero que se pueda ejecutar). **Escribir es lo primero:** encima del cuadro solo está la fila de las pestañas, con «Recientes» (las ocho últimas, `MenuRecientesVLM`), «Nueva conversación» e «Historial» a la derecha. Recogida la cabecera, el título lleva al lado su menú: renombrar, fijar, exportar y borrar. Al conversar, título, frase y pestañas se recogen y el hilo gana ese sitio (`CabeceraConversacion`); vuelven al subir, al empezar otra o al llegar a ellas con el teclado. Sin mensajes, una pregunta en `tituloVista`, el cuadro en el centro y tres ejemplos que se envían con un clic, dos de ellos de lo que hace Brida; con mensajes, el mismo cuadro al pie, sin volver a crearse. El modelo, «Adjuntar» y «Enviar» van dentro del cuadro; el razonamiento, cómo responde («Con las herramientas de Brida», de serie, o «Solo conversar»), los ajustes, los textos guardados y el manual, en «Más». Debajo del cuadro, una línea dice qué pasará al enviar; si las herramientas no están, esa línea dice por qué, en `textoCuerpo` y no en rojo, porque la conversación sigue, y lleva su botón (`AvisoHerramientasVista`); si lo que falta es que el gestor responda, calla los primeros segundos y vuelve sola en cuanto contesta. Hilo y cuadro comparten columna de 760 pt. El hilo baja con la respuesta solo mientras se lee el final; si se sube, «Ir al final» flota al pie. ⌘F abre `BarraBuscarHilo` sobre la esquina y rodea con el acento el mensaje hallado. Las versiones de un mensaje van delante de sus acciones («← 2/3 →»); debajo, el modelo que lo escribió y, con el puntero encima, la hora, que tiene su sitio reservado y no mueve nada. **El hilo se lee sobre `fondo` liso:** lo de la persona va en un bloque `relleno` a la derecha; la respuesta, sin caja ni rótulo, con los párrafos a 640 pt en `textoEnfasis` y el código y las tablas como lo único con borde, los dos con el mismo marco (`marcoDeRespuesta`): el código, con los colores del estilo (`SintaxisTema`), el nombre del lenguaje y «Copiar»; la tabla, con reglas rectas y su propio desplazamiento si no cabe. Listas, citas, casillas y fórmulas se dibujan mientras se escriben: lo que aún no se ha cerrado espera, así que nada cambia de forma ni salta. Un enlace enseña a dónde lleva antes de abrirse. Las acciones de un mensaje son icono y palabra sin borde (`BotonDiscretoChatVLM`): Copiar y Regenerar a la vista, el resto en el menú. El modelo y su velocidad van en una línea que se abre para ver todas las cifras. Lo que el Asistente hizo va encima de su respuesta en una línea plegada (`PasosAsistenteVista`: «Consultó el espacio y cambió tus favoritos · 3 s»), que al abrirse da cada paso con su estado y, si no salió, el motivo; con la respuesta acabada ninguno queda en curso. La espera, el fallo y la cancelación se dicen una vez, dentro del hilo. **Internet** es una casilla del cuadro, apagada de fábrica: la primera vez un diálogo dice qué se envía y a quién; con archivos, memoria o textos de la persona, una tarjeta enseña lo que saldría y pregunta; las fuentes van numeradas bajo la respuesta. En modelos razonadores, el `reasoning_content` va en streaming dentro de un `DesplegableBrida` titulado «Razonamiento» (plegado por defecto, antes del contenido) con su métrica de tokens; las cifras desdoblan el TTFT en «TTFT razonamiento» y «TTFT contenido» junto a «Tokens de razonamiento». Si el modelo agota `max_tokens` razonando sin contenido (`finish_reason=length`), la respuesta muestra el aviso «El modelo agotó el límite razonando» con botones «Continuar» y «Subir el límite» y nunca queda vacía sin explicación. |
| 10 | Motores | `VistaMotores` | Lista: motor, estado, versión, modelos y mejor tok/s. El icono de duda es solo para lo que no se sabe: con versión instalada, no; con archivos y sin ninguna activa, «Sin activar». Detalle en el inspector. Nunca se ofrece una versión anterior a la instalada. Benchmarks enseña la última medida y «Medir»; opciones, historial y trabajos van plegados. |
| 11 | Programas | `VistaHarnesses` | «Tus programas»: los instalados primero, una fila cada uno con el modelo que usa de verdad (el de su configuración o el del perfil aparte que le preparó Brida, y lo dice) y sus botones, siempre con el mismo nombre («Conectar», «Abrir», «Desconectar»; lo que cambia de uno a otro lo dice «Detalles»). Todas las filas miden igual: la lista decide una vez si los botones van al lado o debajo, no cada fila por lo larga que sea su frase. El resto, plegado en «Más programas»: la fila entera abre sus detalles y solo lleva «Instalar», así que no hay una columna de botones iguales. El servidor a mano va en «Avanzado». «En marcha»: una fila por programa abierto, con la procedencia desplegable. |
| 12 | Perfiles | `VistaPerfiles` | `ContenedorSeccion` con `BarraFiltrosBrida` y la lista de perfiles. Hojas «Editar perfil del modelo» y «Detalle del perfil». |
| 13 | Actividad | `VistaActividad` | Línea temporal: hora en mono (columna de 120 pt), evento y origen. |
| 14 | Uso | `VistaUso` | Tres cifras, cuándo trabajan los modelos y qué modelos se usan, por su nombre y de más a menos. El mapa de calor enseña todos los días del rango: hasta 14, un día por fila; con más, un día por columna. Los tokens, la caché y los tiempos van en «Más detalles». Las duraciones se dicen como se hablan («18 s», «2 min»), sin decimales. |
| 15 | Almacenamiento | `VistaAlmacenamiento` | Contesta por este orden y no cambia al leer: cuánto queda, qué puedes liberar, qué ocupa, qué conversaciones se guardan y en qué discos. Lo que sobra se agrupa por modelo («Hy4 Flash · 9 descargas a medias») y dice qué es y qué pasa si se quita; los archivos, al abrir la fila; lo que Brida no quita, plegado. Cada bloque del mapa lleva su nombre y su tamaño, y al elegirlo se ve qué hay dentro ahí mismo. Rutas y datos del disco, en «Más detalles». Las barras crecen con lo ocupado y lo dicen: «87 % ocupado». |
| 16 | Cuentas | `VistaCuentas` | Una fila por proveedor, en una línea: «Comprobar» y «Más» (detalle, cambiar de cuenta y desvincular) en una columna de ancho fijo. |
| 17 | Ajustes | `VistaAjustes` | Fichas propias de etiqueta y control con reglas, todas en un solo `ColumnasQueSeAsientan` bajo la galería de estilos: sin huecos en ningún ancho. 33 paneles: Tema, Icono del Dock, Idioma, Tamaño de texto, Movimiento, Fondo y mira, Contenido, Generaciones, Cuánto siguen encendidos los modelos, Caché, Perfil de rendimiento, Almacenamiento, Avisos, Spotlight, Actualizaciones automáticas, Actualización de Brida, Sonidos de interfaz, Utilidades de la barra de menús, Tareas en segundo plano, Control del Mac, Modo seguro, Recuperación tras un cierre, Puertos, Red local, Cifras para Prometheus, Privacidad, Cuentas enlazadas, Manual, Atajos, Acerca de, Restablecer Brida, Primera ejecución y Copia de seguridad. |
| 18 | Búsqueda semántica | `VistaSemantica` | Campo arriba y estado del servicio local en una línea. |
| 19 | Favoritos | `VistaFavoritos` | `ContenedorSeccion` con `BarraFiltrosBrida` y `ListaBrida`, con la misma fila que Hugging Face (`FilaResultadoHF`) y sin panel alrededor: logo, nombre, qué es, si cabe en este Mac, descargas y tamaño cuando se saben. El nombre y la nota que haya puesto la persona mandan sobre los del catálogo. Hojas «Añadir favorito», «Editar favorito», «Detalle del favorito» y «Renombrar colección». |
| 20 | X | `X/VistaX` | Selector de cuatro modos: «Guardados», «Repositorios y enlaces», «Descubrir» y «Navegador»; todos menos el último van en `ContenedorSeccion` con `BarraFiltrosBrida`. Guardados se agrupa por categoría, por tema o por colección; las categorías se llenan solas con sus pistas y se editan en una `hojaBrida`. Descubrir junta las novedades de los temas que se siguen y lo que se busca en X, con «Guardar» en cada fila; lo de fuera nunca entra solo en Guardados. Favorita, etiquetas y nota van en la ficha y, para varias a la vez, en la barra de selección. Enlaces enseña cada repositorio, modelo, artículo, vídeo o página una sola vez, con las publicaciones que lo mencionan. «Preguntar al Asistente» abre su chat al lado con `inspectorAdaptativo` (medidas `.chat`) y la cabecera dice qué ve. Cada fila enseña la miniatura de 96 × 64 (sin hueco si no hay imagen), el resumen, lo que nombra y de dónde salió, y abre su ficha debajo; solo lleva insignia lo que falta o falló. Lo pendiente se explica una vez, encima de la lista. En «Navegador» manda X: el título se recoge, todos los mandos van en una sola fila (dos si no caben) y la página llega a los bordes; lo de cada tanto va en «Más» y los avisos solo salen cuando hay algo que decir. |
| 21 | Proyectos | `VistaProyectos` | La lista a la izquierda (con su buscador cuando hay muchos) y el proyecto a la derecha; en estrecho, uno debajo del otro. **Primero lo que hay dentro:** chats, creaciones, documentos y recetas (`PanelDeProyecto`), cada uno con su recuento, las primeras seis filas y «Ver más». Los ajustes van al final, plegados y con un solo «Guardar»; lo escrito sin guardar espera aunque se cambie de proyecto. Un dato que falta se explica en su fila, sin identificadores. Sin proyectos, solo el formulario: nombre y «Crear proyecto»; lo demás, en «Más opciones». Hoja «Guardar como plantilla». |
| 22 | Trabajar | `VistaTrabajar` | Sin sesiones, un cuadro de hasta 760 pt centrado: lo que se pide, «Preguntar antes de cambiar archivos», carpeta, modelo y «Empezar»; debajo, tres ejemplos o «Seguir con». Con sesiones, pestañas arriba, la fila de carpeta, modelo y permiso, el terminal a todo el alto y la franja del pie con un solo botón. En la barra lateral, un icono de aviso si alguna espera algo. |

## Terminal (`Trabajar/`)

- **Los seis colores de un terminal son los seis acentos de Brida**, siempre los mismos aunque cambie el estilo: rojo Coral, verde Bosque, ámbar Ámbar, azul Grafito, morado Violeta y cian Turquesa (`AspectoMotor+Brida.swift`). Los vivos repiten los normales. Fondo `superficie`, texto `texto`, cursor `acento`, selección `lineaFuerte` y la letra de código del estilo a 13 pt, que crece con «Tamaño de texto». Todos llegan a 4,5:1 sobre las superficies de cada estilo —el que no, se acerca lo justo al texto—, salvo el negro en oscuro, que solo se usa de fondo.
- **La franja del pie no cambia de alto** (`FranjaSesion`, 96 pt, para que quepan el estado y tres líneas): dice el estado y lleva un solo botón, el que toca. Nada aparece encima ni debajo del terminal mientras hay un programa dentro, porque lo obligaría a dibujarse de nuevo.
- **El terminal nunca es de cristal:** va sobre la superficie opaca del estilo. El motor solo sabe redondear, así que las esquinas en escalera, hacia dentro o dobladas son rectas dentro del terminal. Donde el estilo redondea las cajas, el terminal es una más, con sus esquinas y su aire; en los demás va de borde a borde.
- Pestañas arriba, en una línea y con la elegida como la marque el estilo (`fondoElegido`). El icono de estado solo sale si hay algo que contar.
- El terminal no lleva marco. Con el teclado dentro, un borde de 2 pt en el acento.
- **Lo que dibuja el programa también es de Brida:** tarjetas, botones, código y diferencias usan los colores, la letra y las esquinas del estilo, y los rótulos fijos de OMP salen en el idioma de la app. Cambian al momento, sin tocar el programa, al elegir otro estilo, pasar de claro a oscuro, cambiar el tamaño de texto o el ajuste de movimiento.
- La lupa «Buscar en el terminal» (⌘F), solo con su icono, abre una barra sobre la esquina del terminal, que no cambia de tamaño. Al cerrarla, el teclado vuelve al programa.
- **Revisar cambios, todos seguidos** (`Revision/TablaCambios.swift`): una sola tabla con todas las líneas, y entre archivo y archivo una cabecera de 44 pt sobre `relleno`. La del que se lee está siempre arriba y tapa a la suya al pasar, así que nunca salen dos iguales. El que atiende a las teclas lleva una raya de 3 pt en el acento y, solo él, las letras C y V en sus botones. Nada salta: lo que crece por encima de lo que se lee no lo mueve.
- Si una sesión no se puede abrir, en el sitio del terminal se ve lo que se había escrito, con «Volver a escribirlo».

**Una ficha en su ventana** usa `.ventanaDeFicha(titulo:cerrar:acciones:)` (`BarraVentanaFicha.swift`): el título de la ventana es el nombre de lo que se mira y su barra comparte línea con los botones de macOS, así que no hay un segundo «Cerrar» ni un título repetido; ⌘W cierra. Con `\.fichaEnVentana` la ficha quita lo que ahí no tiene sentido: volver a la lista y abrir en ventana.

## Widget (`App/Sources/BridaWidget`)

- Tres tamaños. **Pequeño:** logotipo, nombre del modelo, memoria y una sola línea más, por este orden: de cuándo es lo que se ve si Brida está cerrada, lo que baja o lo último que se creó. **Mediano:** añade motor, memoria del modelo y dos botones. **Grande:** todos los modelos cargados (hasta tres con su fila), la memoria en grande y la descarga con su barra.
- Lleva el fondo, el acento, el redondeo, la letra y el grosor de los iconos del estilo elegido. La extensión no lee nada de la app: los colores y el logotipo viajan con el estado (`AspectoWidgetBrida`, `ModeloWidgetBrida`) y las letras, dentro del widget.
- Los nombres son los de la app, nunca los del catálogo. Palabras enteras: «Memoria», «Lo último». Teñido por macOS, la jerarquía la dan la opacidad y `widgetAccentable`.
- `WidgetDibujadoTests` lo dibuja con su código en los tres tamaños, tres idiomas y quince estilos, y comprueba que cabe; con `BRIDA_CAPTURAS_INTERFAZ` deja las fotos.

## Panel de la barra de menús (`App/BarraBrida`)

- **Contesta a tres preguntas y a nada más a primera vista:** cuánta memoria hay en uso, quién la usa y qué hay que resolver. En grande, la de los modelos; debajo, «Mac: 56 de 128 GB · Normal» con una barra (los modelos en el acento, lo demás en gris); después, los modelos cargados, los tres programas que más gastan aparte, los avisos y lo que se descarga. El resto va en «Más», plegado. El panel mide lo que su contenido, con la pantalla como tope, y cambia de alto una sola vez por acción. Un proceso sin nombre de programa no se enseña con el de su archivo: cuenta en «Programas en segundo plano».
- Un dato sale una sola vez. Lo técnico (motor, contexto, velocidad, archivo, destino) va en el menú ⋯ o en la ayuda.
- Ningún texto se corta: baja de línea (`enteroBarra()`). Lo vigila `TextosEnterosBarraTests`.
- Un modelo parado no es una avería: no se cuenta ni se colorea. El color de aviso es para lo que pide algo a la persona.
- Los programas se leen solo con el panel abierto; con él cerrado no se leen ni se mide el panel.
- **«Añadir modelos» y «Motores y mantenimiento» dicen lo mismo que la app**, porque lo sacan de las mismas piezas (`ResumenMotor`, `RazonYOrdenRecomendados`): de cada motor, nombre, versión en uso y la frase del servicio; de cada recomendado, «18,1 GB · Cabe · Rápido» y «Descargar». Se pregunta al servicio solo con el panel abierto y cuando algo ha cambiado. Una lectura que falla se dice; «Todo al día» solo sale sabiéndolo. Puertos, identificadores, fechas en crudo y resultados de pruebas van en la ayuda o en «Copiar diagnóstico», sin rutas ni claves.
- **Lo que avanza va en el acento** (`DisenoBarra.enMarcha`: descargas, creaciones, un modelo que contesta) y su cifra, en `texto`. El ámbar es de los avisos.
- **Dos pestañas en la cabecera, «Modelos» y «Utilidades»**, en el sitio del título: no gastan una fila y la elegida se invierte. Se recuerda la última. Lo de arriba vale para «Modelos»; `losModelosNoCrecen` vigila que las pestañas no le añadan alto.
- **«Utilidades»** (`Utilidades/`): solo las que la persona enciende, en su orden y todas con la misma fila (icono, nombre, cómo está y su mando). Al pulsarla se abre entera, con su atajo y «Apagar» siempre abajo. El monitor es la única con fila propia, porque lo suyo son cuatro cifras. Sin ninguna encendida, la pestaña abre en la lista para elegir. En esa lista, encender o apagar no mueve ninguna fila mientras se mira, y cada utilidad se explica en una línea. Una utilidad nueva no trae otro patrón de fila ni otro sitio para apagarla.
- **Controles propios de la barra** (`Utilidades/Base/ControlesUtilidades.swift`): `SelectorBarra`, `CasillaBarra`, `CampoBusquedaBarra`, `LineaBarra`, `DeslizadorBarra` (pista de 5 pt, tirador de 8 × 16, marca en el 100 % si puede pasar de él; flechas y VoiceOver) y `BotonAtajoBarra`. Una utilidad los usa; no trae los suyos. Los bordes, los fondos y el tirador salen de `DisenoBarra.forma`, para que vistan el estilo elegido; un `Rectangle()` con borde se queda recto en los estilos redondeados.
- **Lo que mueve archivos** (`Utilidades/Espacio/VistasEspacio.swift`) tiene siempre la misma forma: lista con casilla, qué pasa al quitarlo en la segunda línea y tamaño a la derecha; debajo, fijo, el total elegido y «Mover a la Papelera». Lo que no se puede tocar se ve atenuado y dice por qué. Un total incompleto lleva «≥».
- **Dentro de una utilidad se vuelve de una sola manera:** lo que se abre dentro (unos ajustes, una carpeta, una app) se declara en `dentro`; la cabecera toma su nombre y su flecha vuelve un paso. Sin «Listo» ni otra flecha.
- **Se enseña el nombre, no el dato de dentro:** «Caché» con su ruta debajo, «Películas › Brida», «Abierta hace 5 días», «4.40.0» sin el número interno. El identificador, el PID y lo que otro programa solo da en inglés van en la ayuda. Una carpeta de 0 B no sale.
- **Lo que conviene saber y no pide nada** va junto y al final (`NotasBarra`); lo que se está haciendo, en `CargandoBarra`, con puntos suspensivos.
- **Una lista que sigue se funde 16 pt** en el borde por el que queda contenido (`ScrollConIndicadorBarra`).
- Donde el dibujo dice más que el nombre, se elige por el dibujo: los sitios de una ventana son un plano a escala con las mismas proporciones con las que se mueve.
- Lo que copia la persona puede no tener fin: su historial es lo único que se enseña recortado, a dos líneas.

## Movimiento y consumo

- El fondo es el único movimiento en bucle por defecto; los efectos del catálogo añaden como mucho uno más mientras una pieza tiene el protagonismo. Cada microinteracción responde a una acción o cambio de estado, dura lo mínimo útil y se interrumpe desde el valor actual si llega otro evento.
- **Cuánto se mueve lo decide la persona**, en Ajustes → Movimiento: «Como en macOS» (de fábrica), «Completo» o «Reducido». `MovimientoActivo` (`GestorModelosCore/Movimiento/`) junta esa elección con lo que pide macOS y da la única respuesta para la app y la barra. Una vista pregunta con `@Environment(\.reducirMovimientoBrida)`; el código sin vista, con `MovimientoActivo.reducirAhora`. Leer el ajuste de macOS por libre está prohibido y lo vigila `AjusteMovimientoTests`. Si macOS lo reduce y Brida lo sigue, el panel lo dice y ofrece «Completo».
- `MovimientoBrida` es la fuente de duración y curva: rápido 0,12 s; estándar 0,20 s; entrada 0,28 s; salida 0,16 s, sin rebote. Los segundos están en `TiemposMovimiento`, que comparten la app y la barra de menús. La única excepción es la curva `easeInOut` de la pulsación de los esqueletos, cuya duración sí sale del token de entrada. Ninguna vista escribe una duración o una curva propia.
- **Cada tema puede moverse a su manera** con un `CaracterMovimiento`: sereno, fluido, seco, mecánico, papel, orgánico o píxel. El carácter elige curva, ritmo, recorrido y escala de pulsación; los límites no se eligen: menos de 300 ms, sin rebote e interrumpible. `MovimientoBrida.caracter` es el único punto donde se conecta con el estilo, y se elige aparte como cualquier otra pieza. El gesto protagonista sigue el contorno de lo que celebra.
- **Las transiciones son propias.** Con «Reducir movimiento» en macOS, SwiftUI cambia por un fundido toda transición que declare moverse, así que `.move`, `.scale`, `.slide` y `.push` no se usan y las de Brida declaran `hasMotion: false`: manda el ajuste de Brida.
- **Lo que causa una tecla no se anima** (`MovimientoBrida.desdeTeclado`): abrir o cerrar una hoja, un menú o una ficha con el teclado es inmediato.
- Con Reducir movimiento, los cambios de posición o escala se vuelven instantáneos; los cambios no espaciales pueden conservar un fundido breve o desaparecer. La acción no espera a la animación. El fondo se congela o se apaga. Vale también para el desplegable «Detalles» de Programas y el desplazamiento de la barra de menús.
- Al cambiar de sección, la que entra se funde desde el lado de su fila en la barra lateral y la que sale desaparece en el primer fotograma (`SaleEnSeco`): nunca hay dos títulos superpuestos. `.identity` no sirve para salir: conserva la vista hasta que acaba la animación de lo que entra. El bloque de la fila elegida solo se desliza entre filas contiguas; en un salto largo aparece en su sitio.
- Nada parpadea ni late en bucle, salvo la pulsación de opacidad de los esqueletos mientras cargan, que desaparece con Reducir movimiento.
- El fondo animado consume ≤ 1 % de CPU mientras la ventana está visible y 0 % cuando queda oculta, minimizada o tapada; el fondo estático no consume. En la implementación actual el proceso no dibuja el fondo en bucle (el fundido lo compone Core Animation), así que su coste en reposo es 0. Las microinteracciones devuelven su CPU a ≤ 0,2 % en ≤ 1 s, medida aparte del fondo; el contador de movimiento solo cuenta las que pasan por `MovimientoBrida.animar`, y hay animaciones que llaman a `withAnimation` directamente.

### Efectos del catálogo

Los efectos inspirados en libraries.dev añaden **un único bucle continuo más** al fondo, nunca varios: Voice Pixel, el revelado de imagen y Thinking Orbs comparten un anfitrión que solo concede el protagonismo a una pieza a la vez. La que no lo obtiene espera sin temporizador y arranca cuando el hueco se libera. Ninguna pieza se superpone a otra protagonista en la misma pantalla.

El lenguaje de los efectos se resuelve en `Visual/Efectos/`: seis niveles de la escala neutra y un solo uso semántico del acento. **Excepción aprobada al acento:** puede señalar actividad de audio real en el visualizador de voz, siempre junto a una etiqueta visible y a VoiceOver; sigue prohibido como decoración, relleno de tarjetas o color de estado. El color o el movimiento nunca son la única manera de conocer el estado o su causa.

Ciclo de vida compartido (`CicloVidaEfecto.swift`): sin actividad, fuera de pantalla (oclusión, minimizado, app oculta, pantalla dormida) o al desaparecer la vista se detiene el programador y se suelta el protagonismo en ≤ 1 s, sin retener muestras ni cierres. Lo que ya vale al aparecer (actividad y movimiento) se entrega en `onAppear`: `onChange` solo avisa de lo que cambia después. Con Reducir movimiento queda una imagen estable dibujada una sola vez. Al volver no se muestra audio ni progreso anterior; ocultar el dibujo no cancela una grabación o reproducción que la persona ya inició.

Medición (`MedicionCPUEfectos.swift`): `top -pid <PID> -l 61 -s 1 -stats pid,cpu,command` sobre **un solo PID**, con la primera muestra descartada por histórica. En reposo se congela el fondo y se comparan 60 s sin la pieza y 60 s con ella: el incremento debe redondear a **0,00 %**. En uso visible se toman 60 muestras del proceso completo: media y p95 por debajo del **2 %**, con el máximo registrado. La política del fondo animado no cambia; un 0 % absoluto del proceso exigiría cambiarla aquí, no solo la pieza visual.

### Catálogo de microinteracciones

Cada entrada identifica archivo, evento, token y variante de Reducir movimiento. Hover no sustituye el foco, el teclado ni una acción visible.

| Elemento y archivo | Evento | Movimiento | Reducir movimiento |
|---|---|---|---|
| Filas y tarjetas · `Visual/ComponentesBrida.swift`, `TarjetaCivitai.swift` | Entra/sale el puntero o el foco | Hover 0,12 s; se revela la acción secundaria sin cambiar el tamaño de la fila. | Fundido breve o cambio instantáneo. |
| Todo lo que se pulsa · `.pulsacionBrida` (`Visual/MovimientoBrida.swift`) | Pulsar/soltar | Escala 0,98; 0,12 s al pulsar y 0,20 s al soltar. | Sin escala; respuesta visual estática. |
| `SelectorBrida` · `Visual/AjustesFondo.swift` | Cambia la selección | El indicador se desplaza con estándar (`matchedGeometryEffect`). | Cambio instantáneo. |
| Paso entre secciones · `ShellView.swift`, `Visual/MarcoSeccion.swift` | Clic en la barra lateral | La nueva se funde en 0,20 s y recorre 6 pt desde el lado de su fila; la anterior se va en el primer fotograma. ⌘1–⌘9, en seco. | Fundido de 0,12 s. |
| Resultados · `GaleriaCivitai.swift`, `TarjetaCivitai.swift` | Llega una respuesta nueva | Las 8 primeras del lote, 30 ms entre cada una, con entrada; volver a la sección no lo repite. | Aparición inmediata. |
| Tarjeta → ficha · `TransicionTarjetaFicha.swift`, `VistaExplorador.swift` | Abrir/cerrar la ficha con clic | Un recorte crece desde el marco de la tarjeta hasta llenar la sección (0,28 s) y vuelve a él (0,16 s); el contenido se coloca una sola vez. La de Hugging Face entra desde su borde. Con el teclado, en seco. | Fundido corto; el foco vuelve a la tarjeta. |
| Menús, popovers y ayudas · `Visual/AparicionPanelBrida.swift` | Abrir/cerrar | Crecen desde 0,96 en el borde que toca su botón, 0,20 s, con fundido de 0,12 s; se van en 0,16 s sin moverse. Al pasar de una ayuda a otra, la siguiente sale ya puesta. | Aparecen y se van en seco. |
| Hojas y diálogos · `Visual/SuperposicionesBrida.swift` | Presentar/cerrar | Fundido y escala desde 0,98: 0,20 s al abrir y 0,16 s al cerrar. | Sin transición. |
| Avisos · `AvisoEnvioVista.swift`, `Arrastre/ArrastreEnrutador.swift`, `DeshacerBrida.swift` | Llega o se va un aviso | Sube 6 pt desde abajo, 0,20 s; se va fundiéndose en 0,16 s. | Fundido de 0,12 s. |
| Cifras · `.cifraViva` | Cambia una medida, un porcentaje | Solo ruedan los dígitos que cambian, 0,20 s. | Valor inmediato. |
| Progreso y medidores · `Visual/PiezasComunes.swift`, `Visual/Efectos/BarraProgreso.swift` | Cambia el valor observado | La anchura se interpola o la celda se funde, 0,20 s, solo con un valor real nuevo. | Valor inmediato. |
| Estado de un modelo · `ChipEstadoModelo`, `InsigniaBrida` | Cargando, cargado, parado, error | Texto, icono y color se funden en el sitio, 0,20 s; al quedar cargado, el gesto protagonista. | Fundido de 0,12 s, sin gesto. |
| Listas · `.reordenBrida`, `VistaInventario.swift`, `VistaDescargas.swift` | Cambia el orden o una fila cambia de grupo | Las filas van a su sitio en 0,20 s si al menos la mitad de las que se ven siguen a la vista; si el orden nuevo trae otras, cambia en seco. Filtrar escribiendo no se anima. | Cambio inmediato. |
| Asistente · `ChatVLM/CabeceraConversacion.swift` | Se empieza a conversar o se sube por el hilo | Título, frase y pestañas se recogen o vuelven en 0,20 s; el hilo no pierde el renglón que se lee. | Cambio inmediato. |
| Asistente · `ChatVLM/VistaChatVLM+Hilo.swift` | Se envía una pregunta; llega la primera palabra | La pregunta sube 6 pt desde el cuadro; la primera palabra releva a la espera. Ni lo que se va escribiendo ni el relevo por la respuesta guardada se animan. | Fundido de 0,12 s. |
| Creación terminada · `Visual/Efectos/ReveladoImagen.swift` | Se lee una imagen recién hecha | Se revela una vez por cuadros de 8 pt en diagonal, 0,28 s, en la tarjeta gráfica. | Imagen entera desde el principio. |
| Gesto protagonista · `Visual/Efectos/ProtagonistaBrida.swift` | Algo que se esperaba: un modelo que se veía cargar, una creación que se veía hacer | Una sola vez, menos de 300 ms y sin mover nada; cada carácter tiene el suyo. Nunca al aparecer la vista ni con lo recuperado de antes, y nunca un relleno a pantalla completa. | No hay gesto. |
| Descarga verificada · `Visual/Efectos/ConfetiInstalacion.swift` | Una descarga vista en curso termina y se comprueba | Diez cuadros, 0,28 s, una vez por descarga, también cuando la fila pasa a «Terminadas». | No hay cuadros. |
| Copiar · `FichaCivitai.swift` | Se copia un campo | «Copiado» aparece en 0,12 s y se va en 0,16 s; no tapa ni mueve el contenido. En Favoritos, Documentos, Comparar, Chat VLM y el diagnóstico de error el cambio es inmediato. | Cambio inmediato. |
| Botón de barra lateral · `Visual/CromoBrida.swift`, `ShellView.swift` | Clic o ⌘0 | El icono cambia de forma en fotogramas pixel sincronizados con el ancho de la barra (salida 0,16 s al plegar, entrada 0,28 s al desplegar); texto y filas no saltan. | Cambio instantáneo. |
| Esqueletos · `Visual/EsqueletosBrida.swift` | Mientras carga una sección o una lista | Pulsación de opacidad 1 → 0,6, medio ciclo de 4 × entrada (1,12 s); termina al llegar los datos. | La pulsación desaparece; esqueleto estático. |

Al pulsar Escape o volver de la ficha, la posición y el foco regresan al elemento de origen. Ninguna animación retrasa una acción. El tecleo y la navegación por teclado son inmediatos; la única excepción es ⌘0 al plegar o desplegar la barra lateral. Al terminar, el contador de movimiento vuelve a cero en ≤ 1 s; la CPU de las microinteracciones vuelve a ≤ 0,2 % en ≤ 1 s, medida aparte del fondo animado.

## Accesibilidad

- Contraste AA medido por tema y apariencia sobre el fotograma más claro del fondo; no se distingue estado o modalidad solo por color.
- **Un solo aro de foco** (`AnilloFocoBrida`, con `.anilloFocoBrida`): 2 pt del acento del estilo, con la forma del control, y por dentro un filo de 1 pt de la superficie. El filo no se nota sobre un fondo normal; sobre algo relleno del acento es lo que lo deja ver. En la barra lateral toma sus colores. Ninguna vista dibuja el suyo.
- **Tab recorre zonas enteras:** la barra de arriba, la lateral y la sección, en ese orden y sin volver a ninguna (`focusSection`). La barra lateral es una sola parada: dentro, arriba y abajo mueven, a los lados se pliega y se despliega un grupo, y Espacio o Retorno abren. Se entra por la sección abierta. Lo vigila `OrdenDeTabTests` en las 21 secciones, sin rehacer antes el recorrido, que taparía el desorden.
- Lo que recibe el foco se ve: al llegar con el teclado a un control que queda fuera del área visible o detrás de una franja fija, su `ScrollView` se desplaza lo justo (`Visual/FocoALaVista.swift`, montado por `.barrasBrida`). Solo lo hace el teclado: con el ratón, la rueda, una hoja que devuelve el foco al cerrarse o datos que llegan, la página se queda donde estaba. El salto es en seco, así que Reducir movimiento no lo cambia. Lo que se oculta con `opacity(0)` lleva también `.disabled`, o Tab se para en él.
- Un botón plano usa `EstiloBotonPlanoBrida`; `.plain` no enseña el foco y queda solo para las filas y tarjetas que pintan su propio aro.
- Las filas de navegación son botones con el rasgo `isSelected`. La raíz no aplana la accesibilidad.
- El foco visible conserva ≥ 3:1 en todos los estilos. Reduce Motion y Reduce Transparency dejan el fondo fijo y aplican la variante descrita en `MovimientoBrida`.
- **Todo lo que se pulsa tiene nombre y se alcanza.** Un `.combine` nunca envuelve un control: se combina el icono con su texto y el botón queda al lado. `ArbolDeLasSeccionesTests` y `ArbolDeLaBarraTests` comparan lo que recorre Tab con lo que anuncia el árbol en las 21 secciones y en los paneles de la barra.
- **Nada se dice solo con color.** Con «Distinguir sin color» de macOS, los puntos de estado cambian de forma (`SenalDeEstado`: punto, rombo, triángulo y aro). Dos curvas en una gráfica llevan siempre otro trazo y otra marca, y la leyenda los repite (`MarcaDeSerie`).
- **Lo que no se puede usar se ve desactivado**, no desaparece. Las flechas de un visor están siempre a la vista.
- **Una lista que cambia al escribir lo dice una vez**, al parar: cuántos hay y cuál está elegido. Con las flechas, solo lo elegido (`AnunciadorLista`).
- Con «Reducir movimiento», o sin imágenes animadas en macOS, un vídeo de muestra no arranca al pasar el ratón: hay que pedirlo.
- Accesibilidad: lo necesario para que cualquiera la use (contraste AA, foco y teclado, etiquetas en los botones que solo llevan icono). Las pasadas completas con VoiceOver se hacen a mano, fuera de la suite.

## Do's and Don'ts

- **Sí:** reglas de 1 pt, cifras en mono, una acción primaria por zona, procedencia en cada cifra, estados con causa.
- **No:** cuadrícula de fondo, materiales o desenfoques, botones de cristal o cápsula, tarjetas dentro de tarjetas, negritas, eyebrows encima de los títulos, SF Symbols de 20 pt en la navegación, jerga interna en la interfaz, shimmer, animar el tecleo o la navegación por teclado (salvo ⌘0), red directa desde la app fuera de la lista de imágenes, el nombre, logo o azul de OpenCode, un segundo bucle continuo además del fondo (salvo el efecto protagonista), un icono propio con prefijo `px-` o un color o tamaño que no salga de `Estilo`.

## Argumentos de captura (`Visual/ArgumentosCaptura.swift`)

`--seccion=<id>`, `--apariencia=claro|oscuro`, `--movimiento=completo|reducido`, `--tema=<id>`, `--ficha=<id>`, `--inspector=abierto|cerrado` (gana a `--ficha`), `--barra=plegada`, `--desplazar=400|graficas`, `--estado=`, `--condicion=`, `--error-simulado=`, `--captura-voz=<fase>` (con `--captura-vlm=1`), `--contador-movimiento` y `--almacen=<ruta>`. Con `--seccion` el fondo se congela en un fotograma fijo para que las capturas sean comparables, salvo con `--movimiento=completo`. La lista completa vive en `Visual/ArgumentosCaptura.swift`.

## Compatibilidad del validador web

`@google/design.md` 0.4.0 valida tokens con unidades propias del diseño web y marca `pt` como error. Brida es una app nativa SwiftUI/macOS: los puntos son la unidad correcta para tipografía, controles y espaciado, así que esos errores de unidad se aceptan y no se convierten a `px`, `rem` ni `em`. Esta excepción no acepta errores del lint que no procedan de esa incompatibilidad.

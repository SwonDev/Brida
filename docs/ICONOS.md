# Iconos de Brida

Hay cinco juegos y todos llevan la misma lista: **píxel** (pixelarticons, abajo) y cuatro **de trazo** dibujados para Brida. El estilo elige uno y la persona puede poner otro. Un concepto nuevo se dibuja en los cinco o no entra: lo comprueba `AspectoBridaTests.iconosCompletos`.

## Juegos de trazo: línea, sólido, duotono y a mano

**Origen.** Los pidió la persona para que cada estilo tuviera iconos con su carácter. Una sola geometría por objeto (`App/herramientas/iconos/geometria.py`, propia, sin nada copiado de una librería) y una regla de construcción por juego (`genera.py`). Se regeneran con la orden que encabeza ese guion.

**Reglas comunes.** Lienzo de 24; área viva de 2,5 a 21,5; de frente; `currentColor`. Cada pieza de la geometría dice qué es: `B` cuerpo cerrado, `L` trazo, `D` detalle sobre un cuerpo, `S` pieza maciza, `P` punto sobre un cuerpo. Esa marca, y no el juego, decide qué se rellena y qué se recorta.

| Rasgo | Línea | Sólido | Duotono | A mano |
|---|---|---|---|---|
| Construcción | Trazo de 1,5 | Cuerpos macizos crecidos 0,8; trazos de 2,3 | Trazo de 1,6 y cuerpo al 28 % | Trazo de 1,75 que engorda y afina |
| Extremos y esquinas | Redondos | Redondos | Redondos | Cada tramo es un gesto: se corta en la esquina y se pasa hasta 0,7 |
| Detalles | Trazo de 1,5 | Recortados, 1,7 de ancho | Trazo de 1,6 | Trazo de 1,55 |
| Pulso | Exacto | Exacto | Exacto | Dos ondas lentas de hasta 0,4; semilla fija por nombre |

**Tamaños.** 16 pt junto a texto (1,5 unidades son 2 px en Retina) y 28 pt sueltos, dentro del mismo hueco de 12 o 24 pt que ocupan los de píxel. El hueco mínimo entre piezas es de 1,35 unidades: si dos cuerpos están más cerca, en el juego sólido crecen menos.

**Decisiones.**

- `star`, `heart` y `checkbox` son trazo (`L`) y no cuerpo: en sólido y duotono tienen que seguir vacíos, porque su gemelo relleno significa otra cosa (valoración, favorito, marcada).
- `sparkles`, el Estudio, es un caballete: los destellos no dicen «Estudio», dicen «IA».
- `x`, la sección X, es la marca de X: el brazo ancho es cuerpo (`B`) y el fino, trazo (`L`). En píxel es el `x` oficial de pixelarticons. Un marcador decía «guardado», no de dónde.
- `box` es una caja de archivo, para no confundirse con el paquete del Inventario.

**Vecinos** para dibujar uno nuevo: `package`, `message` y `sliders-horizontal`.

## Juego de píxel: origen

El set es **pixelarticons v2.4.2** (MIT, `Sources/GestorModelos/Resources/Iconos/pixelarticons-LICENSE.txt`), fijado en `DESIGN.md` § Iconos, siempre con el archivo oficial. Los conceptos que la librería no cubre están dibujados en la misma retícula y se nombran `brida-`. Nada de la app usa SF Symbols, emoji ni caracteres como icono; las excepciones están abajo, una por una, con su motivo. El paquete lleva **120 `px-*.svg` y 10 `brida-*.svg`** más la licencia y el manifiesto de nombres: 130 iconos en total; `chevron-left` es la referencia oficial del botón «Volver» de la barra.

**La barra de menús y el widget son otros procesos y usan el juego del estilo elegido.** La barra lleva en el código los trazos de píxel (`IconoBarra.trazos`) y lee los demás juegos de la app que la contiene (`JuegoIconosBarra`, `Iconos/iconos-<juego>.json`); si no los encuentra, queda el de píxel. El widget solo dibuja la flecha de descarga, en píxel o en trazo con el grosor del juego. Lo comprueba `IconosEstiloBarraTests`.

## Reglas del juego de píxel (medidas sobre los SVG del paquete)

- **Lienzo**: `viewBox="0 0 24 24"`, `width`/`height` 24, `fill="currentColor"`.
- **Retícula**: coordenadas enteras, sin decimales, en pasos de 2 unidades.
- **Área viva**: 2…22 (20×20) en la mayoría; corazón y estrella llegan a 1…23; `contact` y `lightbulb` ocupan 0…24.
- **Construcción**: unión de rectángulos rellenos. La mayoría de archivos trae un solo `<path>`; ninguno usa `stroke`.
- **Grosor**: 2 unidades (tramos de 2; 4, 6, 8… son estructurales, nunca trazos).
- **Esquinas y remates**: rectos, sin radio; los remates son el borde del rectángulo.
- **Diagonales**: escalones de 2 unidades, nunca una línea inclinada.
- **Tono**: uno solo (`currentColor`); 0 archivos con `opacity`, degradado, `<mask>` o `<clipPath>`.
- **Huecos**: separación entre bloques (2 unidades, 4 en `close`), no trazos con `stroke`.
- **Antialias**: ninguno; a 12 pt (24 px en Retina) una unidad es un píxel y el borde cae entero.
- **Modificadores**: no existen; el concepto se cambia de icono, no se le añade insignia.
- **Firma**: nada decorativo; la silueta sola ya dice el objeto.
- **Sin improvisación**: ningún carácter, emoji, SF Symbol ni `Path` dibujado a mano hace de icono. Lo comprueba `IconosBridaTests.sinIconosImprovisados` sobre `Sources` y `BarraBrida/Sources` —incluidos `−`, `≠`, `…` y `+` y las etiquetas de `boton`, `MenuAccionesBrida` e `InsigniaImagen`—, y `IconosBridaTests.barraSinInventados` compara los trazos de la barra con los SVG oficiales.

## Tamaños

Se dibuja una sola vez por concepto, en el lienzo de 24. `IconoPixel(_:tamano:estilo:)` lo muestra a 12 pt (24 px a 2×) o 24 pt (48 px a 2×); `IconoRaster` precarga 12, 24, 36, 48 y 72 px y rasteriza cualquier otra escala. No hay dibujos por tamaño: la retícula de 2 unidades se lee igual a los dos tamaños.

## Pipeline

Los gemelos sólidos salen del contorno oficial: se rasteriza a 24×24, se rellena el interior por inundación desde un punto hueco y las filas se funden en rectángulos maximales. Así la silueta es exactamente la del contorno y no se dibuja a ojo.

```js
// sharp + el SVG oficial: silueta binaria 24×24
const { data } = await sharp(svgOficial).resize(24, 24, { fit: "fill", kernel: "nearest" })
  .ensureAlpha().raw().toBuffer({ resolveWithObject: true });
const m = filas(data, 24);            // alpha > 127 → ocupado
rellenarPorInundacion(m, cx, cy);     // pinta el interior hueco
const d = rectangulosMaximales(m)     // filas iguales consecutivas → un rect
  .map(r => `M${r.x} ${r.y}h${r.ancho}v${r.alto}h${-r.ancho}Z`).join("");
```

`brida-comparar` no es un gemelo: son cinco rectángulos escritos a mano en la misma retícula (marco 2…22 × 4…20, muro de 2 y divisoria central de 2 × 16).

## Iconos propios

| Concepto (`IconoBrida`) | Archivo | Origen |
|---|---|---|
| `compararVideo` | `brida-comparar.svg` | Dibujado: dos paneles de vídeo lado a lado. pixelarticons no tiene «comparar» (`frame` es una ventana de cuatro paños y `layout` una ventana con barra). |
| `favoritoActivo` | `brida-corazon-lleno.svg` | Gemelo sólido de `heart`. La librería no trae `heart-solid`; el contorno sí es oficial. |
| `valoracion` | `brida-estrella-llena.svg` | Gemelo sólido de `star`. La estrella de «Recomendados» es el contorno; la valoración de novedades va rellena. |
| `distinto` | `brida-distinto.svg` | Dibujado: dos barras de 2 unidades y una escalera de 2 en 2, el signo ≠ de la retícula. pixelarticons no trae un «distinto» y el comparador lo escribía como carácter. Se revisó en hoja a 12 pt junto a `close`, `check`, `cancel` y `filter`, en claro y oscuro. |
| `importarDatos` | `brida-importar.svg` | Dibujado: marco abierto por la izquierda (`8…22 × 2…22`) con flecha recta entrando (`2…18 × 7…17`) en la misma retícula 24×24 de paso 2, sin `stroke` ni decimales. `download` es la sección Descargas y `file-text` es planificar descarga. Revisado en hoja junto a `px-upload`, `px-copy` y `px-external-link`, en claro y oscuro. |
| `actualizacionManual` | `brida-lapiz.svg` | Dibujado: lápiz diagonal de rectángulos rellenos en pasos de 2 unidades, para distinguir la intervención manual de las actualizaciones preparadas. |
| `generarAudio` | `brida-audio.svg` | Dibujado: altavoz en escalera de 2 en 2 (`2…12 × 4…20`) con dos ondas rectas (`14…16 × 8…16` y `18…20 × 4…20`), distinto de la onda partida de `brida-sfx` y de `px-mic`/`px-music`. |
| `generarTexto` | `brida-texto.svg` | Dibujado: cuatro líneas de texto y cursor de escritura (`16…18 × 16…20`) en la retícula 24×24 de paso 2, distinto de `px-text-align-left` (párrafo) y `px-file-text` (planificar descarga). |
| `semantica` | `brida-sentido.svg` | Dibujado: la lupa oficial (`search`) con dos renglones de 2 unidades en la lente (`6…14 × 8…10` y `6…10 × 12…14`). `ai-view` es un ojo y no dice «buscar». |
| `generarSFX` | `brida-sfx.svg` | Dibujado: seis bloques de señal de audio en escalones de 2 unidades, sin trazo, para identificar la generación de efectos de sonido. |

## Excepciones declaradas

Cada una tiene motivo y, cuando se puede, una prueba que la vigila. No son huecos de la regla: son superficies donde el icono lo pinta el sistema o donde la pieza no es un icono.

| Excepción | Dónde | Motivo | Vigilada por |
|---|---|---|---|
| **Diez SF Symbols de Atajos y Spotlight** | `Intents/IntentsBrida.swift`, `AtajosBridaAppShortcuts` | `AppShortcut.systemImageName` no acepta SVG ni `Image` propia: Atajos y Spotlight pintan el nombre que les da el sistema. Son la única superficie de la app fuera del control de Brida. Cada nombre existe en macOS y describe su acción: `cpu` estado del motor, `shippingbox` cargar modelo, `gauge` benchmark, `sidebar.left` abrir sección, `doc.text.magnifyingglass` abrir modelo, `message` nuevo chat, `photo.badge.plus` generar imagen, `pause.circle`/`play.circle` pausar y reanudar descargas, `memorychip` estado de memoria. | `IconosBridaTests.sinIconosImprovisados` falla con cualquier otro `systemName` fuera de esa lista y de ese archivo. |
| **Glifo de marca** | `BarraBrida/Sources/BarraBrida/DisenoBarra.swift`, `IconoBarra.glifo` | Es el logotipo de Brida, no un icono: trazo con curvas y decimales, fuera de la retícula, escalado con `transformacion`. Se repite en la barra porque es otro proceso. | Queda fuera de `barraSinInventados` por nombre; el resto de casos se compara con su SVG oficial. |
| **Menús de la barra** | `BarraBrida/Sources/BarraBrida/ModelosBarraVista.swift` | La opción marcada de un menú la dibuja el propio menú del sistema (`Toggle`), que es la convención de macOS; no se escribe ningún carácter. El disparador y el aviso de despliegue son iconos de `IconoBarra` como **imagen** (`ImagenIconoBarra`): un `Menu` no pinta trazos hechos con `Shape` y el disparador quedaría en blanco. | `sinIconosImprovisados` vigila los caracteres. |
| **`IconoPlegarNavegacion`** | `Visual/IconosBrida.swift` | Dibuja con `Canvas` el marco de `layout` para animar el divisor píxel a píxel con el ancho de la barra; es la excepción aprobada por `DESIGN.md`, porque el icono tiene que cambiar de forma en fotogramas intermedios. Abierto es idéntico a `px-layout.svg`. Cada borde se ajusta a la rejilla del dispositivo (`rectangulos(fotograma:lado:escala:)`), que a escala 1 evita que las columnas impares del divisor caigan a mitad de píxel. | `IconosBridaTests` cubre la rejilla a 1× y 2×. |
| **Efectos de `DESIGN.md`** | `Visual/MiraNavegador.swift`, `Visual/Efectos/VoicePixel.swift`, `ReveladoImagen.swift`, `OrbesPensamiento.swift`, `ConfetiInstalacion.swift` | Son piezas de movimiento y de estado, no iconos: no sustituyen a nada ni se leen como una imagen con significado propio. Van ocultas a accesibilidad y con Reduce Motion se apagan o quedan quietas. | No dibujan iconos: la comprobación de caracteres y de catálogo no las afecta. |
| **Ilustración de resultado vacío** | `GaleriaGeneraciones+Vista.swift`, `IlustracionResultadoVacio` | Ilustración decorativa de un estado vacío, oculta a accesibilidad y por decisión de esa pantalla; no es un icono de acción. | Fuera de la prueba de caracteres por no ser etiqueta. |
| **Sitios de una ventana** | `BarraBrida/Sources/BarraBrida/Utilidades/Ventanas/VistaVentanas.swift`, `DibujoSitioVentana` | Es un plano a escala: la pantalla y la parte que ocupará la ventana. Sale de las mismas proporciones con las que se mueve, así que no puede decir una cosa y hacer otra. | Oculto a accesibilidad; el botón lleva su nombre. |
| **Widget** | `Sources/BridaWidget/BridaWidget.swift` | La extensión no enlaza el catálogo; repite la geometría oficial de `arrow-down` a 11 pt. | Su trazo es la copia literal del oficial. |
| **Tarjeta de benchmark** | `Benchmarks/TarjetaBenchmarkDibujo.swift` | Es una imagen exportada (PNG y SVG de 1200 × 675), no una vista: su geometría se dibuja para el archivo. | Fuera de la interfaz. |
| **Leyendas de teclado y rutas de menú** | `AtajosEditables.swift`, `GuardiaUI.swift`, textos de ayuda | `⌘ ⌥ ⌃ ⇧`, las flechas de tecla y el separador `›` de una ruta de menú («Ayuda › Ayuda de Brida») son tipografía de macOS, la misma que dibuja el sistema. No son iconos. | `sinIconosImprovisados` solo marca un símbolo suelto en la etiqueta de un control o al inicio de su texto. |

## Decisiones

- **`px-` solo para lo oficial.** `IconoBrida.nombreArchivo` devuelve `px-<archivo>` para pixelarticons y el nombre tal cual para `brida-*`; el archivo propio nunca se disfraza de oficial. `empaquetar.sh` copia ambos y `IconosBridaTests.sinInventados` falla si un `px-` no está en `pixelarticons-2.4.2-nombres.txt`.
- **Audio genérico y voz son conceptos distintos.** `ModalidadBrida.audio` usa `IconoBrida.modalidadAudio` (`audio-waveform`); no comparte el micrófono de `audioVoz`.
- **Vectorial y describir imagen son conceptos distintos.** `ModalidadBrida.vector` usa `IconoBrida.modalidadVector` (`shapes`); no reutiliza el icono del caption.
- **Un concepto, un icono, también entre procesos.** `IconoBarra.aviso` repite `square-alert`, igual que `IconoBrida.aviso`.
- **Las utilidades de la barra**: cada `IdUtilidadBarra` tiene su icono, y dos no lo comparten (`BaseUtilidadesTests.catalogo`). Veinte salen solo en la barra y están en los cinco juegos: su geometría cierra `geometria.py`. El ojo cerrado es un párpado y no un ojo tachado, porque en el juego sólido la raya se perdía. `cerrarUltima` es `door-closed`: la app se cierra del todo, no solo su ventana.
- **El widget no enlaza el catálogo.** `BridaWidget.swift` repite el trazado de `arrow-down` a 11 pt porque la extensión no depende de la app; es la geometría oficial copiada literal, no un dibujo nuevo.
- **Zoom, etiquetas y carpetas**: `alejar`/`acercar` son `zoom-out`/`zoom-in` (dos conceptos, dos archivos); la sección Semántica usa `brida-sentido`, una lupa con dos renglones dentro: busca por lo que dice un texto y no se confunde con la lupa lisa ni con las del zoom. `plegarEtiquetas`/`desplegarEtiquetas` son `collapse`/`expand`, distintos de las flechas de menú y de los chevrones. `crearCarpeta` es `folder-plus`. `distinto` y `actualizacionManual` son iconos propios dibujados en la retícula.
- **Tipografía declarada, no icono**: `•` marca listas en `LectorMarkdownBrida.swift`, `VistaMarkdownChatVLM.swift`, `FichaModelo.swift`, `VistaBenchmarksMultimedia.swift`, `VistaHistorial.swift`, `VistaInspectorComfyUI.swift`, `VistaMotores+Benchmarks.swift` y `SeccionesBarra.swift`; `·` separa datos en una línea. No sustituyen a ningún icono y no se dibujan. `IconosBridaTests` vigila los caracteres que sí pueden ser icono (`− ≠ … +` incluidos).
- **Conceptos separados a propósito**: `cerrar` (`close`) y `borrarTexto` (`delete`) no comparten forma; `pausa` (`pause`) no usa el cuadrado de `detenerTrabajo` (`stop`); `desplegarMenu` (triángulo sólido) frente a `desplegableAbierto` (`chevron-down`) y `desplegableCerrado` (`chevron-right`); `abrirDetalle` (`corner-up-right`) es la flecha de hover de una fila y no la de pasar muestra (`muestraSiguiente`, `arrow-right`).
- **Las cifras de un dato van con su palabra en el texto.** En el tooltip de un resultado HF se lee «6,1 M descargas · 21,7 K me gusta»; el icono del dato lo pone el chip de la fila, que sí es una superficie visible.
- **Sin tolerancias por concepto**: el icono equivocado no lo detecta el auditor de caracteres; se revisa a mano. Reproducir y pausar usan `.pausa`, no el cuadrado de `.detenerTrabajo`; «Exportar» usa `.exportarVideo`, no `.descargas`; y una valoración lleva `IconoPixel(.valoracion)` junto a la cifra, no `★`.

## Vecinos

Para dibujar uno nuevo, renderizar su hoja junto a `px-frame`, `px-layout` y `px-copy` (formas cerradas), o junto a `px-camera`, `px-crop` y `px-video` si es de vídeo.

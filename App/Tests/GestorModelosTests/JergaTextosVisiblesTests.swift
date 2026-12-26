//
//  JergaTextosVisiblesTests.swift
//
//  Guardia contra jerga interna en los textos que puede leer una persona.
//  Recorre los literales de App/Sources y BarraBrida/Sources y falla si alguno
//  que se muestra contiene términos de proceso, códigos de unidad, ids crudos,
//  nombres de archivo o ejecutables internos. Además vigila el uso directo de
//  campos crudos en `Text(...)`, que no son literales y por eso no los ve la
//  lista negra.
//

import Foundation
import Testing

@Suite("Jerga en textos visibles", .estadoDePruebaPropio)
nonisolated struct JergaTextosVisiblesTests {
    private struct Regla {
        let nombre: String
        let expresion: NSRegularExpression
        let permiteArchivoDeBrida: Bool

        init(_ nombre: String, _ patron: String, opciones: NSRegularExpression.Options = [],
             permiteArchivoDeBrida: Bool = false) {
            self.nombre = nombre
            self.expresion = try! NSRegularExpression(pattern: patron, options: opciones)
            self.permiteArchivoDeBrida = permiteArchivoDeBrida
        }
    }

    /// Regla sobre el código fuente completo, no sobre un literal. Sirve para campos
    /// crudos que llegan a la pantalla sin pasar por una cadena fija.
    private struct ReglaCodigo {
        let nombre: String
        let expresion: NSRegularExpression

        init(_ nombre: String, _ patron: String) {
            self.nombre = nombre
            self.expresion = try! NSRegularExpression(pattern: patron)
        }
    }

    private struct Hallazgo: CustomStringConvertible {
        let archivo: String
        let linea: Int
        let regla: String
        let texto: String

        var description: String { "\(archivo):\(linea) [\(regla)] «\(texto)»" }
    }

    /// Raíz del paquete: este archivo vive en App/Tests/GestorModelosTests.
    private static let raiz = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// Reglas sobre el texto fijo de un literal (sin interpolaciones). Los códigos de
    /// unidad cubren cualquier letra; las siglas de producto que se leen tal cual
    /// (Q4, FP16…) quedan en la lista blanca del primer negativo.
    private static let reglas: [Regla] = [
        Regla("backend", #"\bback[- ]?end\b"#, opciones: [.caseInsensitive]),
        Regla("gestor de proceso", #"\bgestor\b(?! de (?:contraseñas|correo|tareas|archivos)\b)"#,
              opciones: [.caseInsensitive]),
        Regla("JSON", #"\bJSONL?\b"#),
        Regla("identificador de trabajo", #"\bjobId\b|\bjob\b|\bplanId\b|\bmodeloId\b"#,
              opciones: [.caseInsensitive]),
        Regla("contrato interno", #"\bversion_contrato\b|\bcontrato v\d"#),
        Regla("código de unidad", #"\b(?!(?:V4|H3|H4|H26[45]|M[1-5]|Q[2-8]|FP(?:8|16|32)|A3B)\b)[A-Z]\d{1,3}[a-z]?(?:-\d+)?\b"#),
        Regla("archivo interno",
              #"\b[a-z0-9][a-z0-9_.-]*\.(?:safetensors|gguf|bin|pth?|onnx|npz|ckpt|jsonl?|py|sh|ya?ml|toml|plist|log|swift|dylib|zip|tar|lora)\b"#,
              permiteArchivoDeBrida: true),
        Regla("comando interno",
              #"\b(?:mcode-servidor|modelos-control|generar-recursos|llama-server|llama-cli|mlx_lm|agent-reach|harness-mantenimiento|nanoattention)\b"#),
        Regla("nombre de variable", #"\b[a-z][a-z0-9]*_[a-z0-9_]+\b"#),
        Regla("identificador técnico", #"^[a-z0-9]+(?:[-_.][a-z0-9]+)+$"#),
        Regla("palabra de desarrollo", #"(?i:\bfixtures?\b|\bmock\b|\bstub\b|\bdummy\b|\bplaceholder\b)|\bFIXME\b|\bTODO\b"#),
    ]

    /// Campos crudos que se pintan tal cual en `Text`. `Text(servicio.nombre)` mostró
    /// ids de modelo en el panel de servicios: el nombre visible pasa por
    /// `NombreModelo.visible`.
    private static let reglasCodigo: [ReglaCodigo] = [
        ReglaCodigo("campo crudo en Text",
                    #"Text\(\s*servicio\.(?:nombre|servicio|fuente|repo|id)\s*\)"#),
        ReglaCodigo("campo crudo en Text",
                    #"Text\(\s*\w+\.(?:fuente|servicio|repo|modeloId|jobId|planId)\s*\)"#),
    ]

    /// Prefijos del texto anterior a un literal que anuncian texto visible.
    private static let marcadoresVisibles = [
        "Text(", "Label(", "Button(", "Toggle(", "Section(", "Picker(", "Link(", "Menu(",
        ".help(", "tooltipBrida(", "accessibilityLabel(", ".navigationTitle(", ".alert(",
        "titulo: ", "nombre: ", "detalle: ", "etiqueta: ", "proposito: ", "mensaje: ",
        "subtitulo: ", "texto: ", "descripcion: ", "title: ",
    ]

    /// Sustituye cada interpolación por un hueco: el nombre de una variable
    /// dentro de `\(…)` no se muestra, y la guardia juzga solo el texto fijo.
    private static func sinInterpolaciones(_ texto: String) -> String {
        var salida = ""
        var profundidad = 0
        var anterior: Character?
        for caracter in texto {
            if anterior == "\\", caracter == "(" {
                profundidad += 1
                salida.removeLast()
                anterior = caracter
                continue
            }
            if profundidad > 0 {
                if caracter == "(" { profundidad += 1 }
                if caracter == ")" { profundidad -= 1 }
                anterior = caracter
                continue
            }
            salida.append(caracter)
            anterior = caracter
        }
        return salida
    }

    /// Un literal entra en la guardia si parece una frase para personas, una etiqueta
    /// corta o, dentro de un punto de texto visible, una palabra técnica con guion,
    /// guion bajo o punto (`modelos-control`, `hy4-flash`). Las claves, rutas, blobs
    /// y cadenas de registro quedan fuera: no se muestran y cambiarlas rompería el
    /// contrato con el servicio local.
    private static func esProsa(_ texto: String, visible: Bool) -> Bool {
        let recortado = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !recortado.isEmpty, recortado == texto else { return false }
        let pareceFrase = texto.count >= 10 && texto.contains(" ")
            && texto.rangeOfCharacter(from: .lowercaseLetters) != nil
        let pareceEtiqueta = texto.count >= 2 && texto.first?.isUppercase == true
        let pareceTecnico = visible && texto.count >= 3
            && texto.range(of: #"^[a-z0-9]+(?:[-_.][a-z0-9]+)+$"#, options: .regularExpression) != nil
        guard pareceFrase || pareceEtiqueta || pareceTecnico else { return false }
        // Rutas, claves, órdenes, plantillas y blobs no son textos de interfaz.
        if texto.hasPrefix("--") || texto.hasPrefix("/") || texto.hasPrefix("~")
            || texto.hasPrefix("{") || texto.hasPrefix("[") || texto.hasPrefix("\\\"") { return false }
        if texto.contains("://") || texto.contains("→") { return false }
        if texto.contains("INSERT ") || texto.contains("SELECT ") || texto.hasPrefix("PRAGMA") { return false }
        // Órdenes internas y líneas de registro de las autocomprobaciones.
        if texto.hasPrefix("modelos-control ") || texto.hasPrefix("mcode-servidor ") { return false }
        if texto.contains("_SMOKE_") { return false }
        // Trazados SVG (`M16 4h2v6h-2z…`): datos de dibujo, no texto.
        if texto.count > 6, texto.range(of: #"^[MmLlHhVvZzCcSsQqTtAa0-9 .,\-]+$"#, options: .regularExpression) != nil { return false }
        // Nombres de cabecera HTTP (`X-Gestor-Token`): contrato, no texto.
        if texto.hasPrefix("X-") { return false }
        // Fragmentos en inglés que solo sirven para reconocer errores del sistema.
        if texto.hasPrefix("is not valid") || texto.hasPrefix("JSON text") { return false }
        return true
    }

    /// Receptores de registro declarados en el propio archivo (`let registro = Logger(…)`,
    /// `static let log = OSLog(…)`). Lo que se escribe por ellos va al registro del
    /// sistema y no lo lee la persona. La declaración se ancla al inicio de la línea (solo
    /// modificadores delante): una comentada (`// let registro = Logger(…)`) no cuenta.
    private static func receptoresDeRegistro(en fuente: String) -> [String] {
        let declaracion = try! NSRegularExpression(
            pattern: #"(?m)^[ \t]*(?:(?:private|fileprivate|static|public|internal|nonisolated(?:\(unsafe\))?|lazy|final)\s+)*"#
                + #"(?:let|var)\s+(\w+)\s*(?::\s*[\w.]+\s*)?=\s*(?:os\.)?(?:Logger|OSLog)\("#)
        let rango = NSRange(fuente.startIndex..<fuente.endIndex, in: fuente)
        return declaracion.matches(in: fuente, options: [], range: rango).compactMap { coincidencia in
            Range(coincidencia.range(at: 1), in: fuente).map { String(fuente[$0]) }
        }
    }

    /// ¿El texto que precede a un literal lo convierte en mensaje de registro? Solo cuentan
    /// los receptores declarados en el archivo (`registro.error(`, `Self.registro.info(`) y
    /// `os_log(` con el literal como primer argumento o tras `.tipo, log:`. Un `estado.error(`
    /// sin receptor declarado sigue siendo texto que se vigila.
    private static func esMensajeDeRegistro(antes: Substring, receptores: [String]) -> Bool {
        let nivel = #"(?:trace|debug|info|notice|warning|error|fault|critical|log)"#
        var patrones = [#"os_log\(\s*(?:\.\w+\s*,\s*)?(?:log:\s*[\w.]+\s*,\s*)?$"#]
        if !receptores.isEmpty {
            let nombres = receptores.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
            patrones.append(#"(?:^|[^\w.])(?:(?:Self|self)\.)?(?:"# + nombres + #")\."# + nivel + #"\(\s*$"#)
        }
        return patrones.contains { patron in
            let expresion = try! NSRegularExpression(pattern: patron)
            let texto = String(antes)
            return expresion.firstMatch(in: texto, options: [], range: NSRange(texto.startIndex..<texto.endIndex, in: texto)) != nil
        }
    }

    /// Extrae los literales simples de un archivo omitiendo comentarios. Los
    /// literales multilínea (`"""`) son datos de captura, no frases de interfaz.
    /// Cada literal indica si va precedido de un marcador de texto visible. Los mensajes
    /// de registro (`receptores`) no entran: no se muestran.
    private static func literales(de fuente: String, receptores: [String]) -> [(linea: Int, texto: String, visible: Bool)] {
        var salida: [(Int, String, Bool)] = []
        var indice = fuente.startIndex
        var enBloque = false
        var linea = 1

        func avanzar(_ i: inout String.Index, _ n: Int) {
            var pasos = n
            while pasos > 0 && i < fuente.endIndex {
                if fuente[i] == "\n" { linea += 1 }
                i = fuente.index(after: i)
                pasos -= 1
            }
        }

        while indice < fuente.endIndex {
            let caracter = fuente[indice]
            let siguiente = fuente.index(after: indice)

            if enBloque {
                if caracter == "*", siguiente < fuente.endIndex, fuente[siguiente] == "/" {
                    enBloque = false
                    avanzar(&indice, 2)
                } else {
                    avanzar(&indice, 1)
                }
                continue
            }

            if caracter == "/", siguiente < fuente.endIndex, fuente[siguiente] == "/" {
                while indice < fuente.endIndex, fuente[indice] != "\n" { avanzar(&indice, 1) }
                continue
            }
            if caracter == "/", siguiente < fuente.endIndex, fuente[siguiente] == "*" {
                enBloque = true
                avanzar(&indice, 2)
                continue
            }
            if caracter == "\"" {
                if fuente.distance(from: indice, to: fuente.endIndex) >= 3 {
                    let tres = fuente[indice..<fuente.index(indice, offsetBy: 3)]
                    if tres == "\"\"\"" {
                        avanzar(&indice, 3)
                        while indice < fuente.endIndex {
                            if fuente.distance(from: indice, to: fuente.endIndex) >= 3 {
                                let cierre = fuente[indice..<fuente.index(indice, offsetBy: 3)]
                                if cierre == "\"\"\"" {
                                    avanzar(&indice, 3)
                                    break
                                }
                            }
                            avanzar(&indice, 1)
                        }
                        continue
                    }
                }

                let lineaInicio = linea
                let previos = fuente.distance(from: fuente.startIndex, to: indice)
                let desde = fuente.index(indice, offsetBy: -min(12, previos))
                let desdeContexto = fuente.index(indice, offsetBy: -min(80, previos))
                let antes = fuente[desdeContexto..<indice]
                let visible = Self.marcadoresVisibles.contains { antes.hasSuffix($0) }
                var j = siguiente
                var contenido = ""
                while j < fuente.endIndex {
                    let c = fuente[j]
                    if c == "\\" {
                        contenido.append(c)
                        let despues = fuente.index(after: j)
                        if despues < fuente.endIndex {
                            contenido.append(fuente[despues])
                            j = fuente.index(after: despues)
                        } else {
                            j = despues
                        }
                        continue
                    }
                    if c == "\"" { break }
                    if c == "\n" { break }
                    contenido.append(c)
                    j = fuente.index(after: j)
                }
                // Rótulos de datos (`unidad:`, `id:`, `name:`) y códigos devueltos como
                // valor interno no son textos de interfaz.
                let previo = fuente[desde..<indice]
                let rotulo = ["unidad: ", "id: ", "name: "].contains { previo.hasSuffix($0) }
                let codigoInterno = (previo.hasSuffix("return ") || previo.hasSuffix("? "))
                    && contenido.range(of: #"^[A-Z]\d+(/[A-Z]\d+)*$"#, options: .regularExpression) != nil
                let mensajeDeRegistro = esMensajeDeRegistro(antes: antes, receptores: receptores)
                if !rotulo && !codigoInterno && !mensajeDeRegistro {
                    salida.append((lineaInicio, contenido, visible))
                }
                indice = j < fuente.endIndex ? fuente.index(after: j) : j
                continue
            }

            avanzar(&indice, 1)
        }
        return salida.map { (linea: $0.0, texto: $0.1, visible: $0.2) }
    }

    /// Excepciones declaradas por archivo y fragmento. Cada una explica por qué el
    /// texto no es jerga: contratos de confirmación, datos que el usuario copia o
    /// nombres de servicios externos que la pantalla muestra a propósito.
    private static let excepcionesLiterales: [(archivo: String, fragmento: String)] = [
        // Confirmación escrita: el usuario teclea el id exacto para borrar el modelo.
        ("GestionModeloVistas.swift", "identificador: «\\(solicitud.modeloId"),
        // Texto que la prueba de endpoint envía al modelo, no lo lee la persona.
        ("ServicioPruebaEndpointHarness.swift", "brida_validar_endpoint"),
        // El nombre de un lenguaje, encima de su código.
        ("CodigoChatVLM.swift", "JSON"),
        // Dominios de la lista de privacidad: la pantalla los enumera a propósito.
        ("PresentacionPrivacidad.swift", "civitai.com"),
        // Rutas de configuración que el usuario copia en su harness.
        ("PerfilConfiguracionHarness.swift", "~/.config/brida/harnesses/"),
        ("PerfilConfiguracionHarness.swift", "~/\\(raizPropia)/"),
        ("PerfilConfiguracionHarness.swift", "CLAUDE_CONFIG_DIR="),
        // Claves del archivo de configuración de Codex, tal como las define su documentación.
        ("PerfilConfiguracionHarness.swift", "model_provider = "),
        ("PerfilConfiguracionHarness.swift", "model_context_window = "),
        ("PerfilConfiguracionHarness.swift", "base_url = "),
        ("PerfilConfiguracionHarness.swift", "wire_api = "),
        ("PerfilConfiguracionHarness.swift", "timeout_ms = "),
        // Dónde está el terminal dentro del paquete: no sale en pantalla.
        ("PiezasTerminal.swift", "Frameworks/libbrida_terminal.dylib"),
        // Vocabulario de harnesses: excepción permanente. Son comandos, rutas y términos de
        // CLI de terceros que el usuario copia o contrasta con su documentación; reescribirlos
        // como prosa los haría inexactos.
        ("CatalogoHarnesses.swift", "models.yml"),
        // Botón «Preparar plan»: rótulo literal exigido por la petición del inspector de ComfyUI.
        ("VistaInspectorComfyUI.swift", "Preparar plan"),
        // Ids de soporte: solo dentro de un tooltip, con la etiqueta «Referencia:». Nunca en una fila visible.
        ("VistaDescargas+Ejecucion.swift", "Referencia: \\("),
        ("VistaBenchmarksMultimedia.swift", "Referencia: \\("),
        ("VistaHistorial.swift", "Referencia: \\("),
        ("VistaMotores+PruebasPesadas.swift", "Referencia: \\("),
        ("VistaMotores+Benchmarks.swift", "Referencia: \\("),
        // URL de ejemplo en datos de demostración.
        ("AlmacenDocumentos.swift", "ejemplo.com"),
        // Nombres de archivo de muestra en datos de prueba de voz (no son textos de interfaz).
        ("AlmacenEstudioVoz.swift", "grabacion.wav"),
        ("AlmacenEstudioVoz.swift", "muestra-sintetica.wav"),
        ("AlmacenVozTiempoReal.swift", "muestra-sintetica.wav"),
        // Identificador de la herramienta invocada en el registro del chat (contrato).
        ("AlmacenChatVLM.swift", "entrenamiento_lora_cancelar"),
        ("AlmacenEstudio3D.swift", "muestra-sintetica.png"),
        // Etiqueta de la publicación sintética de las capturas: es una versión, no un id interno.
        ("ActualizacionBrida.swift", "v1.4.0"),
        // Ruta relativa del manifiesto de iconos dentro del paquete, nunca texto visible.
        ("IconosColeccion.swift", "IconosColeccion/coleccion.json"),
    ]

    private static let idCrudoInterpolado = try! NSRegularExpression(
        pattern: #"\\\((?:[A-Za-z_]\w*\.)*(?:modeloId|jobId|planId|job|uuid|id)(?:\s*\?\?|\))"#
    )

    /// Archivos de herramientas internas que no se pintan en la interfaz. Cada
    /// uno explica por qué su texto no cuenta como visible.
    private static let noSonInterfaz = [
        // Lista técnica de recursos que comprueba el empaquetado, sin interfaz.
        "GestorModelos/AutocomprobacionInstalacion.swift",
        // Lista de unidades vigiladas por la prueba de inventario.
        "GestorModelos/InventarioClavesBrida.swift",
        // Las palabras de cada lenguaje de programación: se comparan con el código, no se enseñan.
        "GestorModelos/Revision/ReglasLenguaje.swift",
        // Sonda interna de medición de fluidez; sus etiquetas de gesto no son interfaz.
        "GestorModelos/RecorridoFluidez.swift",
    ]

    /// Datos de muestra de las capturas de documentación: solo se ven en modo captura.
    private static func esSemillaDeCaptura(_ url: URL) -> Bool {
        url.lastPathComponent.hasPrefix("SemillaCaptura")
    }

    /// Analiza un archivo (o un fragmento) y devuelve sus hallazgos. La prueba real y
    /// los autotests usan esta misma función, así que lo que se demuestra es lo que corre.
    private static func analizar(fuente: String, archivo relativo: String) -> [Hallazgo] {
        var hallazgos: [Hallazgo] = []

        let receptores = Self.receptoresDeRegistro(en: fuente)
        for literal in literales(de: fuente, receptores: receptores)
        where esProsa(literal.texto, visible: literal.visible) {
            let crudo = NSRange(literal.texto.startIndex..<literal.texto.endIndex, in: literal.texto)
            let excepcion = excepcionesLiterales.contains {
                relativo.hasSuffix($0.archivo) && literal.texto.contains($0.fragmento)
            }
            if excepcion { continue }
            if idCrudoInterpolado.firstMatch(in: literal.texto, options: [], range: crudo) != nil {
                hallazgos.append(Hallazgo(archivo: relativo, linea: literal.linea,
                                          regla: "id crudo interpolado", texto: literal.texto))
            }
            let visible = sinInterpolaciones(literal.texto)
            let rango = NSRange(visible.startIndex..<visible.endIndex, in: visible)
            for regla in reglas {
                if regla.permiteArchivoDeBrida, visible.contains(".brida.json") { continue }
                if regla.expresion.firstMatch(in: visible, options: [], range: rango) != nil {
                    hallazgos.append(Hallazgo(archivo: relativo, linea: literal.linea,
                                              regla: regla.nombre, texto: literal.texto))
                }
            }
        }

        let rangoCompleto = NSRange(fuente.startIndex..<fuente.endIndex, in: fuente)
        for regla in reglasCodigo {
            for coincidencia in regla.expresion.matches(in: fuente, options: [], range: rangoCompleto) {
                guard let rango = Range(coincidencia.range, in: fuente) else { continue }
                let texto = String(fuente[rango])
                let linea = fuente[..<rango.lowerBound].reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
                hallazgos.append(Hallazgo(archivo: relativo, linea: linea, regla: regla.nombre, texto: texto))
            }
        }
        return hallazgos
    }

    private static func archivosSwift() -> [URL] {
        let carpetas = [
            raiz.appendingPathComponent("Sources"),
            raiz.appendingPathComponent("BarraBrida/Sources"),
        ]
        var archivos: [URL] = []
        for carpeta in carpetas {
            guard let enumerador = FileManager.default.enumerator(
                at: carpeta,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for caso in enumerador {
                guard let url = caso as? URL, url.pathExtension == "swift" else { continue }
                if Self.noSonInterfaz.contains(where: { url.path.hasSuffix($0) }) { continue }
                if Self.esSemillaDeCaptura(url) { continue }
                archivos.append(url)
            }
        }
        return archivos.sorted { $0.path < $1.path }
    }

    @Test("Ningún texto visible contiene jerga interna")
    func sinJergaEnTextosVisibles() throws {
        var hallazgos: [Hallazgo] = []
        for archivo in Self.archivosSwift() {
            let fuente = try String(contentsOf: archivo, encoding: .utf8)
            let relativo = archivo.path.replacingOccurrences(of: Self.raiz.path + "/", with: "")
            hallazgos += Self.analizar(fuente: fuente, archivo: relativo)
        }
        let detalle = hallazgos.map(\.description).joined(separator: "\n")
        #expect(hallazgos.isEmpty, "Jerga interna en textos visibles:\n\(detalle)")
    }

    /// Fragmentos de Swift que deben fallar, con la regla que los tiene que detectar.
    /// Incluye las dos fugas: el panel de servicios y el id de privacidad, que la
    /// versión anterior dejaba pasar.
    private static let ejemplosJerga: [(codigo: String, regla: String)] = [
        // El id va a `id:` (rótulo, no se mira) y el nombre visible a `nombre:`.
        (#"ContactoPrivacidad(id: "modelos-control", nombre: "modelos-control", proposito: "Estado")"#,
         "comando interno"),
        // El nombre crudo del servicio pintado en una lista.
        (#"Text(servicio.nombre).font(Estilo.mono(12))"#, "campo crudo en Text"),
        (#"Text(servicio.fuente)"#, "campo crudo en Text"),
        // Fragmentos de texto visible con jerga.
        (#"Text("Perfil G2 del motor")"#, "código de unidad"),
        (#"Text("Modelo T35b cargado")"#, "código de unidad"),
        (#"("Fixture", "fixture")"#, "palabra de desarrollo"),
        (#"Label("Cargar ace_step.safetensors", systemImage: "x")"#, "archivo interno"),
        (#"Text("Ejecuta mcode-servidor ahora")"#, "comando interno"),
        (#"Text("El backend no responde.")"#, "backend"),
        (#".help("hy4-flash")"#, "identificador técnico"),
        // Declarar un Logger en el archivo no excusa un texto visible con jerga.
        (#"let registro = Logger(subsystem: "dev.swon.brida", category: "video")"#
            + "\n" + #"Text("ffprobe devolvió un JSON no válido")"#, "JSON"),
        // Un `error(` con receptor no declarado en el archivo sigue siendo texto a vigilar.
        (#"estado.error("El motor devolvió un JSON no válido")"#, "JSON"),
        (#"let registro = Logger(subsystem: "dev.swon.brida", category: "video")"#
            + "\n" + #"otro.error("Respuesta con JSON ilegible")"#, "JSON"),
        // Una declaración comentada no convierte en receptor de registro al nombre que declara.
        (#"// let registro = Logger(subsystem: "dev.swon.brida", category: "video")"#
            + "\n" + #"registro.error("Respuesta con JSON ilegible")"#, "JSON"),
    ]

    /// Fragmentos limpios que deben pasar sin hallazgos: controles negativos contra
    /// falsos positivos (nombres de producto, sustantivos comunes, claves técnicas).
    private static let ejemplosLimpios: [String] = [
        #"Text(NombreModelo.visible(servicio.nombre).nombre).font(Estilo.mono(12))"#,
        #"Text("Gestor de contraseñas")"#,
        #"Text("Tool call")"#,
        #"Text("Modelo H3 · Q4 · M4 Pro")"#,
        #"Text("Guardar cambios en el disco.")"#,
        #"Text("Versión 2.3 de Brida")"#,
        #".accessibilityIdentifier("ajustes-privacidad")"#,
        #"UserDefaults.standard.set(true, forKey: "ajustes_ocultos")"#,
        // Mensajes de registro del sistema (Logger y os_log), no de pantalla.
        (#"let registro = Logger(subsystem: "dev.swon.brida", category: "video")"#
            + "\n" + #"registro.error("ffprobe devolvió un JSON no válido: \(error.localizedDescription, privacy: .public)")"#),
        (#"let registro = Logger(subsystem: "dev.swon.brida", category: "video")"#
            + "\n" + "registro.error(\n    \"Un JSON no válido llegó del registro\"\n)"),
        (#"static let registro = Logger(subsystem: "dev.swon.brida", category: "video")"#
            + "\n" + #"Self.registro.warning("Sonda sin JSON válido")"#),
        #"os_log("ffprobe devolvió un JSON no válido", log: registro, type: .error)"#,
        #"os_log(.error, log: registro, "Un JSON no válido")"#,
    ]

    @Test("La guardia reconoce la jerga que debe rechazar")
    func laGuardiaDetectaEjemplos() {
        for ejemplo in Self.ejemplosJerga {
            let hallazgos = Self.analizar(fuente: ejemplo.codigo, archivo: "Ejemplo.swift")
            #expect(hallazgos.contains { $0.regla == ejemplo.regla },
                    "La guardia no detecta «\(ejemplo.regla)» en: \(ejemplo.codigo)")
        }
    }

    @Test("La guardia no marca texto limpio")
    func laGuardiaDejaPasarTextoLimpio() {
        for limpio in Self.ejemplosLimpios {
            let hallazgos = Self.analizar(fuente: limpio, archivo: "Ejemplo.swift")
            #expect(hallazgos.isEmpty, "Falso positivo en: \(limpio) → \(hallazgos.map(\.description))")
        }
    }
}

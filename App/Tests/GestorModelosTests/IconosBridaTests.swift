//
//  IconosBridaTests — catálogo único de iconos (pixelarticons)
//
//  Regla del usuario: dos conceptos distintos nunca comparten icono, y cada
//  icono del catálogo existe como recurso empaquetado junto a su licencia MIT.
//

import AppKit
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Iconos de Brida", .estadoDePruebaPropio)
nonisolated struct IconosBridaTests {
    @Test("Ningún icono se repite para conceptos distintos")
    func sinRepetidos() {
        var vistos: [String: IconoBrida] = [:]
        for concepto in IconoBrida.allCases {
            if let previo = vistos[concepto.archivo] {
                Issue.record("«\(concepto.archivo)» lo usan \(previo) y \(concepto)")
            }
            vistos[concepto.archivo] = concepto
        }
        #expect(vistos.count == IconoBrida.allCases.count)
    }

    @Test("Cada modalidad tiene un icono propio, sin repetir el de una sección")
    @MainActor func modalidadesDistintas() {
        let modalidades = ModalidadBrida.allCases.filter { $0 != .otro }.map(\.icono)
        #expect(Set(modalidades).count == modalidades.count, "dos modalidades comparten icono")
        let secciones = Set(Seccion.todas.map { IconoBrida.seccion($0.id) })
        #expect(modalidades.allSatisfy { !secciones.contains($0) }, "una modalidad comparte icono con una sección")
    }

    @Test("Cada sección tiene su propio icono")
    @MainActor func seccionesDistintas() {
        let iconos = Seccion.todas.map { IconoBrida.seccion($0.id) }
        #expect(Set(iconos).count == Seccion.todas.count)
    }

    @Test("Todos los iconos y la licencia MIT están empaquetados")
    func recursos() {
        for concepto in IconoBrida.allCases {
            // El recurso se valida rasterizándolo fuera de la vista, no
            // exigiendo que el cuerpo de la vista lo haya cargado ya.
            let raster = IconoRaster.url(para: concepto)
                .flatMap { try? Data(contentsOf: $0) }
                .flatMap { IconoRaster.rasterizar(datos: $0, lado: 24) }
            #expect(raster != nil, "Falta \(concepto.nombreArchivo).svg")
        }
        #expect(RecursosBrida.url("pixelarticons-LICENSE.txt") != nil)
    }

    /// Un icono nunca se inventa. Todo `px-` existe en pixelarticons 2.4.2
    /// (manifiesto empaquetado) y todo icono propio se nombra `brida-` y tiene
    /// su recurso.
    @Test("Ningún icono es inventado: cada archivo px- existe en pixelarticons 2.4.2")
    func sinInventados() throws {
        let url = try #require(RecursosBrida.url("pixelarticons-2.4.2-nombres.txt"))
        let oficiales = Set(try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") })
        #expect(oficiales.count > 600)
        for concepto in IconoBrida.allCases {
            if concepto.archivo.hasPrefix("brida-") {
                #expect(IconoRaster.url(para: concepto) != nil,
                        "Falta el icono propio \(concepto.nombreArchivo).svg")
            } else {
                #expect(oficiales.contains(concepto.archivo),
                        "«\(concepto.archivo)» no existe en pixelarticons 2.4.2")
            }
        }
    }

    /// El catálogo no basta si una vista escribe el icono a mano. Ningún
    /// carácter ni emoji hace de icono en `Sources` ni en `BarraBrida/Sources`,
    /// y ningún SF Symbol aparece fuera de las diez frases de Atajos y
    /// Spotlight, que el sistema dibuja por su cuenta.
    @Test("Ningún carácter, emoji ni SF Symbol suelto hace de icono en las fuentes")
    func sinIconosImprovisados() throws {
        let archivos = AuditoriaIconos.archivosDeFuentes()
        #expect(archivos.count > 300)
        for archivo in archivos {
            let codigo = try String(contentsOf: archivo, encoding: .utf8)
            for hallazgo in AuditoriaIconos.hallazgos(codigo: codigo, archivo: archivo.lastPathComponent) {
                Issue.record("\(hallazgo.archivo):\(hallazgo.linea): \(hallazgo.motivo) → «\(hallazgo.texto)»")
            }
        }
    }


    /// El auditor deja de depender de que el carácter ya esté en la lista.
    /// Estos son los casos que se le escapaban y los tres controles propios
    /// donde se escribían; si deja de verlos, esta prueba lo dice.
    @Test("El auditor detecta −, ≠ y … como icono en etiquetas y controles propios")
    func auditorDetectaCaracteresDeIcono() {
        let casos: [(codigo: String, marca: String)] = [
            (#"Text("−")"#, "−"),
            (#"Button("≠")"#, "≠"),
            (#"MenuAccionesBrida("…", acciones: [])"#, "…"),
            (#"boton("−", "Reducir", activo: true) { }"#, "−"),
            (#"Button("+") { }"#, "+"),
            (#"InsigniaImagen(desplegadas ? "−" : "3")"#, "−"),
        ]
        for caso in casos {
            let hallazgos = AuditoriaIconos.hallazgos(codigo: caso.codigo, archivo: "Caso.swift")
            #expect(hallazgos.contains { $0.texto.hasPrefix(caso.marca) },
                    "el auditor no detecta «\(caso.marca)» en \(caso.codigo)")
        }
    }

    /// El catálogo de la barra repite los trazos oficiales porque es otro
    /// proceso. Se compara, caso por caso, con el SVG empaquetado del mismo
    /// nombre; el glifo de marca queda fuera porque es un logo, no un icono.
    @Test("Los trazos de IconoBarra son los oficiales de pixelarticons")
    func barraSinInventados() throws {
        let fuente = try String(contentsOf: AuditoriaIconos.raiz
            .appendingPathComponent("BarraBrida/Sources/BarraBrida/DisenoBarra.swift"), encoding: .utf8)
        let trazos = AuditoriaIconos.trazosIconoBarra(codigo: fuente)
        #expect(trazos.count == AuditoriaIconos.equivalenciasIconoBarra.count)
        for (caso, oficial) in AuditoriaIconos.equivalenciasIconoBarra {
            let declarados = try #require(trazos[caso], "falta el caso \(caso)")
            #expect(!declarados.isEmpty, "\(caso) no declara trazos")
            let url = try #require(RecursosBrida.url("px-\(oficial).svg"),
                                   "\(oficial) no está empaquetado")
            let svg = try String(contentsOf: url, encoding: .utf8)
            #expect(declarados == AuditoriaIconos.trazosDeSVG(svg),
                    "\(caso) no repite el trazo oficial de \(oficial)")
        }
        for (caso, declarados) in trazos {
            for trazo in declarados {
                #expect(!trazo.contains("."), "\(caso) lleva decimales fuera de la retícula")
            }
        }
    }

    /// La lista de diferidos no es un cajón: cuando un control ya usa su icono,
    /// la entrada deja de hacer falta y esta prueba pide retirarla.
    @Test("Cada sustitución diferida sigue pendiente")
    func diferidosSiguenPendientes() throws {
        for clave in AuditoriaIconos.diferidos.keys {
            let partes = clave.split(separator: "|", maxSplits: 1).map(String.init)
            let archivo = try #require(partes.first)
            let marca = try #require(partes.last)
            let url = try #require(AuditoriaIconos.archivosDeFuentes()
                .first { $0.lastPathComponent == archivo }, "falta \(archivo)")
            let codigo = try String(contentsOf: url, encoding: .utf8)
            let pendientes = AuditoriaIconos.hallazgos(codigo: codigo, archivo: archivo,
                                                       aplicarDiferidos: false)
            #expect(pendientes.contains { $0.texto.hasPrefix(marca) },
                    "\(archivo) ya no necesita la entrada diferida")
        }
    }

    /// Los diez nombres declarados existen en este macOS y describen su acción.
    /// Si Apple retirara uno, Atajos dejaría el atajo con un hueco y esta prueba
    /// lo diría antes de publicar.
    @Test("Cada SF Symbol declarado para Atajos existe en el sistema")
    func simbolosDelSistemaExisten() {
        for nombre in AuditoriaIconos.simbolosDelSistema.sorted() {
            #expect(NSImage(systemSymbolName: nombre, accessibilityDescription: nil) != nil,
                    "falta el SF Symbol \(nombre)")
        }
    }

    /// A 12 pt y escala 1 cada unidad mide 0,5 px. El divisor en las columnas
    /// impares (5 y 7) caía a mitad de píxel y `antialiased: false` redondeaba
    /// cada borde a un lado distinto. Ahora todo borde cae entero.
    @Test("El icono de plegar cae en píxeles enteros a 1× y a 2×")
    @MainActor func plegarSinMediosPixeles() {
        for escala in [1.0, 2.0] {
            for lado in [12.0, 24.0] {
                for fotograma in 0..<IconoPlegarNavegacion.columnasDivisor.count {
                    let rects = IconoPlegarNavegacion.rectangulos(
                        fotograma: fotograma, lado: lado, escala: escala)
                    #expect(!rects.isEmpty)
                    for rect in rects {
                        for valor in [rect.minX, rect.minY, rect.width, rect.height] {
                            #expect((valor * escala).rounded() == valor * escala,
                                    "\(valor) pt no cae en un píxel a \(escala)×")
                        }
                        #expect(rect.width > 0 && rect.height > 0)
                        #expect(rect.minX >= 0 && rect.maxX <= lado + 0.001)
                        #expect(rect.minY >= 0 && rect.maxY <= lado + 0.001)
                    }
                }
            }
        }
    }
}

/// Auditoría de iconos sobre el código fuente. Vive en las pruebas y no en la
/// app porque su único consumidor es esta suite: lee los `.swift` y aplica las
/// reglas de interfaz sobre el texto, no sobre la vista pintada.
nonisolated enum AuditoriaIconos {
    /// Raíz del paquete: `App/Tests/GestorModelosTests/IconosBridaTests.swift`.
    static var raiz: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Nombre de archivo oficial de cada caso de `IconoBarra`.
    static let equivalenciasIconoBarra: [String: String] = [
        "refrescar": "reload", "aviso": "square-alert", "descarga": "download",
        "chevronDerecha": "chevron-right", "chevronIzquierda": "chevron-left",
        "masAcciones": "more-vertical", "enlaceExterno": "external-link",
        "ajustes": "settings-cog", "anadir": "plus-box",
        "cerrar": "close",
        "deshacer": "undo",
        "otraPantalla": "arrow-right",
        "microfono": "mic",
        "mudo": "volume",
        "buscar": "search",
        "subir": "chevron-up",
        "bajar": "chevron-down",
        "visible": "eye",
        "oculto": "eye-off",
        "fijado": "bookmark",
        "casilla": "checkbox",
        "casillaMarcada": "checkbox-on",
        "texto": "text-align-left",
        "enlace": "link",
        "imagen": "image",
        "archivos": "files",
        "color": "colors-swatch",
        "monitor": "chart",
        "portapapeles": "clipboard",
        "mantenerActivo": "coffee",
        "sonido": "volume-2",
        "brillo": "sun",
        "textoPantalla": "text-start-t",
        "grabar": "video",
        "ventanas": "app-windows",
        "cerrarUltima": "door-closed",
        "discos": "server",
        "limpieza": "trash",
        "desinstalar": "eraser",
        "actualizarApps": "package",
        "cuentagotas": "pipette",
        "puertos": "plug",
        "avisosMac": "bell",
    ]

    /// Caracteres que en este producto solo pueden ser icono: si están solos en
    /// una etiqueta o abren su texto, hacen de imagen. Las flechas cuentan solo
    /// en esa posición; en medio de una frase son tipografía.
    static let caracteresIcono = Set("×⋮⋯−≠…★☆♥♡✓✔✗✘✕✖▸▹▶◀●○■□◆◇▲▼‹›+")
    static let flechas = Set("↓↑←→⬆⬇⬅➡")
    static var simbolos: Set<Character> { caracteresIcono.union(flechas) }

    /// Sustituciones pendientes. La entrada nombra el control; al sustituirlo,
    /// desaparece y la regla vuelve a aplicarse sola.
    static let diferidos: [String: String] = [
        "VistaEstudio+Controles.swift|−": "stepper del Estudio",
        "VistaEstudio+Controles.swift|+": "stepper del Estudio",
    ]

    /// Los diez nombres de SF Symbol que aceptan Atajos y Spotlight. Salen de
    /// `IntentsBrida.appShortcuts`, no de una vista: el sistema los pinta en su
    /// superficie y no admite SVG propios.
    static let simbolosDelSistema: Set<String> = [
        "cpu", "shippingbox", "gauge", "sidebar.left", "doc.text.magnifyingglass",
        "message", "photo.badge.plus", "pause.circle", "play.circle", "memorychip",
    ]

    /// Único archivo que puede declararlos.
    static let archivoDelSistema = "IntentsBrida.swift"

    struct Hallazgo: Hashable {
        let archivo: String
        let linea: Int
        let motivo: String
        let texto: String
    }

    static func esEmoji(_ escalar: Unicode.Scalar) -> Bool {
        escalar.properties.isEmojiPresentation
            || escalar.value == 0x200D || escalar.value == 0xFE0F || escalar.value == 0x20E3
    }

    /// Un literal hace de icono si, recortado, es un solo carácter de la lista
    /// —y está en la etiqueta de un control— o si empieza por uno seguido de un
    /// espacio («↓ 6,1 M», «✓ Opción»). Un carácter en medio de una frase
    /// («Ayuda › Ayuda de Brida») es texto.
    static func motivoComoIcono(_ literal: String, enEtiqueta: Bool) -> String? {
        if literal.unicodeScalars.contains(where: esEmoji) { return "emoji como icono" }
        let texto = literal.trimmingCharacters(in: .whitespaces)
        let letras = Array(texto)
        guard let primera = letras.first, simbolos.contains(primera) else { return nil }
        if letras.count == 1 { return enEtiqueta ? "carácter suelto como icono" : nil }
        // `+` solo es icono cuando está solo: `"+ algo"` es una marca de suma o
        // de diferencia en un texto, no una imagen.
        if primera == "+" { return nil }
        if letras[1] == " " { return "carácter como icono al inicio" }
        return nil
    }

    /// Literales de cadena de una línea, con la marca de si abren la etiqueta
    /// de un control. Los comentarios —de línea completa o de cola— se ignoran.
    ///
    /// Además de los controles de SwiftUI, la unidad tiene tres controles
    /// propios cuya etiqueta es el primer argumento: `boton` (stepper del
    /// Estudio), `MenuAccionesBrida` y `InsigniaImagen`. Sus etiquetas también
    /// cuentan: ahí vivían `−`, `…` y `+N`.
    static func literales(_ codigo: String) -> [(linea: Int, valor: String, enEtiqueta: Bool)] {
        let patrones = [
            #"(?<![\w.])(Text|Button|Label|Menu|TextField|Toggle)\s*\(\s*"((?:[^"\\]|\\.)*)""#,
            #"(?<![\w.])(boton|MenuAccionesBrida)\s*\(\s*"((?:[^"\\]|\\.)*)""#,
            #"(?<![\w.])InsigniaImagen\s*\([^)"]*"((?:[^"\\]|\\.)*)""#,
        ]
        var salida: [(Int, String, Bool)] = []
        for (indice, linea) in codigo.components(separatedBy: "\n").enumerated() {
            let limpia = sinComentario(linea)
            let rango = NSRange(limpia.startIndex..., in: limpia)
            for (numero, patron) in patrones.enumerated() {
                let grupo = numero == 2 ? 1 : 2
                for coincidencia in (try! NSRegularExpression(pattern: patron)).matches(in: limpia, range: rango) {
                    guard let r = Range(coincidencia.range(at: grupo), in: limpia) else { continue }
                    salida.append((indice + 1, String(limpia[r]), true))
                }
            }
            for (_, valor) in sueltos(limpia) {
                salida.append((indice + 1, valor, false))
            }
        }
        return salida
    }

    /// Quita el comentario de cola sin tocar los `//` que viven dentro de una cadena.
    private static func sinComentario(_ linea: String) -> String {
        var salida = ""
        var dentro = false
        var escapado = false
        var anterior: Character = " "
        for caracter in linea {
            if escapado { salida.append(caracter); escapado = false; anterior = caracter; continue }
            if caracter == "\\" { salida.append(caracter); escapado = true; anterior = caracter; continue }
            if caracter == "\"" { dentro.toggle(); salida.append(caracter); anterior = caracter; continue }
            if !dentro, caracter == "/", anterior == "/" { break }
            salida.append(caracter)
            anterior = caracter
        }
        return salida
    }

    /// Literales de una línea sin la etiqueta del control delante.
    private static func sueltos(_ linea: String) -> [(Int, String)] {
        let letras = Array(linea)
        var salida: [(Int, String)] = []
        var i = 0
        while i < letras.count {
            guard letras[i] == "\"" else { i += 1; continue }
            let inicio = i
            var valor = ""
            i += 1
            while i < letras.count, letras[i] != "\"" {
                if letras[i] == "\\", i + 1 < letras.count { valor.append(letras[i + 1]); i += 2; continue }
                valor.append(letras[i])
                i += 1
            }
            salida.append((inicio, valor))
            i += 1
        }
        return salida
    }

    /// Los `.swift` de la app y de la barra: la prohibición rige en los dos procesos.
    static func archivosDeFuentes() -> [URL] {
        let raices = [raiz.appendingPathComponent("Sources"),
                      raiz.appendingPathComponent("BarraBrida/Sources")]
        return raices.flatMap { raiz in
            FileManager.default.enumerator(at: raiz, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        }
    }

    static func hallazgos(codigo: String, archivo: String,
                          aplicarDiferidos: Bool = true) -> [Hallazgo] {
        var salida: Set<Hallazgo> = []
        for (numero, valor, enEtiqueta) in literales(codigo) {
            guard let motivo = motivoComoIcono(valor, enEtiqueta: enEtiqueta) else { continue }
            if aplicarDiferidos, diferidos.keys.contains(
                "\(archivo)|\(valor.trimmingCharacters(in: .whitespaces).prefix(1))") {
                continue
            }
            salida.insert(Hallazgo(archivo: archivo, linea: numero, motivo: motivo, texto: valor))
        }
        // Fuera de Atajos, ningún SF Symbol: ni `systemImageName:`, ni
        // `systemName:`, ni `systemSymbolName:` con un nombre que no esté en la
        // lista declarada.
        let patron = try! NSRegularExpression(
            pattern: #"(?:systemImageName|systemSymbolName|systemName)\s*:\s*"([^"]*)""#)
        let rango = NSRange(codigo.startIndex..., in: codigo)
        for coincidencia in patron.matches(in: codigo, range: rango) {
            guard let r = Range(coincidencia.range(at: 1), in: codigo) else { continue }
            let nombre = String(codigo[r])
            let linea = codigo[..<r.lowerBound].filter { $0 == "\n" }.count + 1
            if archivo == archivoDelSistema, simbolosDelSistema.contains(nombre) { continue }
            salida.insert(Hallazgo(archivo: archivo, linea: linea,
                                   motivo: "SF Symbol fuera de Atajos", texto: nombre))
        }
        return Array(salida)
    }

    /// Trazos declarados por cada caso de `IconoBarra` en `DisenoBarra.swift`.
    static func trazosIconoBarra(codigo: String) -> [String: [String]] {
        var salida: [String: [String]] = [:]
        for caso in equivalenciasIconoBarra.keys {
            let ancla = "case .\(caso):"
            guard let inicio = codigo.range(of: ancla) else { continue }
            var resto = codigo[inicio.upperBound...]
            guard let devolucion = resto.range(of: "return [") else { continue }
            resto = resto[devolucion.upperBound...]
            guard let fin = resto.range(of: "]\n") else { continue }
            salida[caso] = literalesDeTexto(String(resto[..<fin.lowerBound]))
        }
        return salida
    }

    /// Atributos `d` de un SVG, en el orden del archivo.
    static func trazosDeSVG(_ svg: String) -> [String] {
        let patron = try! NSRegularExpression(pattern: #"<path[^>]*\sd="([^"]*)""#)
        let rango = NSRange(svg.startIndex..., in: svg)
        return patron.matches(in: svg, range: rango).compactMap { coincidencia in
            Range(coincidencia.range(at: 1), in: svg).map { String(svg[$0]) }
        }
    }

    private static func literalesDeTexto(_ texto: String) -> [String] {
        let patron = try! NSRegularExpression(pattern: #""((?:[^"\\]|\\.)*)""#)
        let rango = NSRange(texto.startIndex..., in: texto)
        return patron.matches(in: texto, range: rango).compactMap { coincidencia in
            Range(coincidencia.range(at: 1), in: texto).map { String(texto[$0]) }
        }
    }
}

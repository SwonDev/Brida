//
//  RevisionCambiosTests.swift — revisar cambios: qué filas se ven, cómo sigue un comentario a su línea y qué se pide
//

import AppKit
import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

/// Contesta lo que se le diga a cada orden y apunta las que recibe.
actor EjecutorAgentesDoble: EjecutorAgentes {
    private(set) var ordenes: [OrdenAgentes] = []
    private var respuestas: @Sendable (OrdenAgentes) throws -> Data
    private var retenidas: [CheckedContinuation<Void, Never>] = []
    private var retener = false

    init(_ respuestas: @escaping @Sendable (OrdenAgentes) throws -> Data) { self.respuestas = respuestas }

    func ejecutar(_ orden: OrdenAgentes) async throws -> Data {
        ordenes.append(orden)
        if retener { await withCheckedContinuation { retenidas.append($0) } }
        return try respuestas(orden)
    }

    func cambiar(_ nuevas: @escaping @Sendable (OrdenAgentes) throws -> Data) { respuestas = nuevas }
    func parar() { retener = true }
    func soltar() {
        retener = false
        retenidas.forEach { $0.resume() }
        retenidas = []
    }
}

extension AlmacenRevision {
    /// Un archivo a la vista y los demás en la lista, en vez de todos seguidos.
    func unoAUno() -> AlmacenRevision {
        ponerTodosSeguidos(false)
        return self
    }
}

nonisolated enum MuestraRevision {
    static func lineas(_ textos: [String], desde: Int = 1) -> [LineaCambio] {
        textos.enumerated().map { LineaCambio(tipo: .mas, antes: nil, despues: desde + $0.offset, texto: $0.element) }
    }

    static func sobre(_ cuerpo: String) -> Data {
        Data(#"{"version_contrato":1,"estado":"ok","error":null,\#(cuerpo)}"#.utf8)
    }

    static func archivo(_ ruta: String, mas: Int, trozos: String? = nil) -> String {
        #"{"ruta":"\#(ruta)","antes":null,"tipo":"cambiado","clase":"texto","mas":\#(mas),"menos":0,"avisos":[]\#(trozos.map { ",\"trozos\":\($0),\"recortado\":false" } ?? "")}"#
    }

    static func trozo(_ textos: [String], desde: Int = 1) -> String {
        let lineas = textos.enumerated().map { #"{"tipo":"mas","antes":null,"despues":\#(desde + $0.offset),"texto":"\#($0.element)"}"# }
        return #"[{"dentro_de":"","lineas":[\#(lineas.joined(separator: ","))]}]"#
    }
}

@Suite("Revisar cambios: contrato y órdenes", .estadoDePruebaPropio)
struct RevisionContratoTests {
    @Test("Lee lo que contesta el programa, con un aviso de cada clase")
    func contrato() throws {
        let cambios = try Fixture.decodificar(CambiosAgentes.self, "revision_cambios")
        #expect(cambios.conGit && !cambios.sinMirar && cambios.archivos.count == 17)
        #expect(cambios.archivos.reduce(0) { $0 + $1.mas } == cambios.mas)
        let codigos = Set(cambios.archivos.flatMap(\.avisos).map(\.codigo))
        #expect(codigos == ["entorno", "ajustes_de_git", "integracion", "ganchos", "editor", "agentes", "ejecutable",
                            "enlace_fuera", "al_instalar", "clave", "invisibles"])
        // Cada uno tiene su frase, y ninguna es la de respaldo.
        let motivos = MotivoRevision.reunir(cambios.archivos)
        #expect(Set(motivos.map(\.frase)).count == codigos.count)
        #expect(!motivos.contains { $0.frase == TextosRevision.t("aviso.otro") })
        let copias = try Fixture.decodificar(ListaCopias.self, "revision_copias").copias
        #expect(copias.count == 1 && copias[0].activa && copias[0].creada.timeIntervalSince1970 > 1_700_000_000)
        let logo = try Fixture.decodificar(ArchivoCambiado.self, "revision_logo")
        #expect(logo.clase == .binario && logo.antesTamano == 1_133 && logo.ahoraTamano == 1_131)
    }

    @Test("Lee la huella, lo que está sin unir y los repositorios de dentro; sin ellos, la respuesta también vale")
    func loNuevo() throws {
        let cuerpo = #""carpeta":"/w","con_git":true,"sin_unir":["logo.png"],"archivos":[{"huella":"a:b","ruta":"lib","antes":null,"tipo":"cambiado","clase":"repositorio","mas":1,"menos":1,"avisos":[{"codigo":"sin_unir","linea":2}]}]"#
        let cambios = try JSONDecoder().decode(CambiosAgentes.self, from: MuestraRevision.sobre(cuerpo))
        #expect(cambios.sinUnir == ["logo.png"] && cambios.archivos[0].huella == "a:b" && cambios.archivos[0].clase == .repositorio)
        #expect(MotivoRevision.reunir(cambios.archivos)[0].frase == TextosRevision.t("aviso.sin-unir"))
        #expect(OrdenAgentes.verCarpeta("/w", .archivoEntero("a")).argumentos == ["agentes", "ver", "--carpeta", "/w", "--archivo", "a", "--entero"])
        let vieja = try Fixture.decodificar(CambiosAgentes.self, "revision_cambios")
        #expect(vieja.sinUnir.isEmpty && vieja.archivos.allSatisfy { $0.huella == nil })
    }

    @Test("Las órdenes son las de la lista, y nada de fuera puede colarse como otra opción")
    func ordenes() {
        #expect(OrdenAgentes.verCarpeta("/w", .conLineas).argumentos == ["agentes", "ver", "--carpeta", "/w", "--lineas"])
        #expect(OrdenAgentes.verCopia("a1", desde: 2, .archivo("--todo", todo: true)).argumentos
            == ["agentes", "copia", "ver", "a1", "--desde", "2", "--archivo", "--todo", "--todo"])
        #expect(OrdenAgentes.probarLlevar("a1").argumentos == ["agentes", "copia", "llevar", "a1", "--probar"])
        #expect(!OrdenAgentes.probarLlevar("--probar").bienEscrita)
        #expect(OrdenAgentes.verCopia("0e56414a0a0a", desde: nil, .conLineas).bienEscrita)
        for id in ["", "--confirmado", "a b", "../x"] {
            #expect(!OrdenAgentes.verCopia(id, desde: nil, .archivos).bienEscrita, "«\(id)»")
        }
        #expect(!OrdenAgentes.verCarpeta("w", .archivos).bienEscrita)
        #expect(!OrdenAgentes.verCarpeta("/w", .archivo("a\0b", todo: false)).bienEscrita)
    }

    @Test("Al llevar una copia, cada motivo tiene su frase; los rechazados llegan con el suyo y los demás solo con su ruta")
    func llevar() throws {
        func leer(_ cuerpo: String) throws -> PruebaLlevar { try JSONDecoder().decode(PruebaLlevar.self, from: MuestraRevision.sobre(cuerpo)) }
        #expect(try leer(#""resultado":"rechazada","archivos":[{"ruta":"a","motivo":"bloqueado"}]"#)
            == PruebaLlevar(resultado: .rechazada, archivos: [.init(ruta: "a", motivo: "bloqueado")]))
        #expect(try leer(#""resultado":"lista","como":"sin_confirmar","motivo":"con_cambios","archivos":["a","b"]"#)
            == PruebaLlevar(resultado: .lista, archivos: [.init(ruta: "a"), .init(ruta: "b")], motivo: "con_cambios"))
        #expect(try leer(#""resultado":"nada""#) == PruebaLlevar(resultado: .nada))
        #expect(try leer(#""resultado":"a_medias""#) == PruebaLlevar(resultado: .aMedias))
        for motivo in ["bloqueado", "reservado", "fuera", "enlace_fuera", "por_un_enlace", "dentro_de_git", "mismo_nombre", "no_es_archivo"] {
            #expect(PresentacionLlevar.rechazo(motivo) != TextosRevision.t("rechazo.otro"), "\(motivo)")
        }
        for motivo in ["carpeta_en_uso", "con_cambios", "sin_git", "sin_commits", "rama_suelta", "a_medias", "firma", "sin_nombre", "filtros"] {
            #expect(PresentacionLlevar.sinConfirmar(motivo) != TextosRevision.t("sin-confirmar.otro"), "\(motivo)")
        }
        let guardado = try JSONDecoder().decode(GuardadoCopia.self, from: Data(#"{"n":1,"titulo":null,"sin_guardar":[".GIT/x"]}"#.utf8))
        #expect(guardado.sinGuardar == [".GIT/x"])
    }

    @Test("Un fallo llega con su código y su mensaje; sin el programa se dice que no está")
    func fallos() async throws {
        let doble = EjecutorAgentesDoble { _ in
            Data(#"{"version_contrato":1,"estado":"error","error":{"codigo":"no_esta","mensaje":"No se encuentra.","datos":{}}}"#.utf8)
        }
        await #expect(throws: ErrorBackend.fallo(codigo: "no_esta", mensaje: "No se encuentra.")) {
            try await AgentesCliente(ejecutor: doble).cambios(.verCarpeta("/w", .archivos))
        }
        let sinPrograma = BackendProcessRunner(configuracion: .init(bundleBridaURL: nil))
        await #expect(throws: RunnerError.procesoNoDisponible) {
            try await sinPrograma.ejecutar(OrdenAgentes.verCarpeta("/w", .archivos))
        }
    }

    @Test("Ejecuta el programa de dentro de la app con la orden y el idioma, y nada más del entorno")
    func ejecutaElDeDentro() async throws {
        let raiz = FileManager.default.temporaryDirectory.appending(path: "revision-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let helpers = raiz.appending(path: "Brida.app/Contents/Helpers")
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        let programa = helpers.appending(path: "brida")
        try "#!/bin/sh\nprintf '%s|' \"$@\" \"$SECRETO\"\n".write(to: programa, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: programa.path)
        let runner = BackendProcessRunner(configuracion: .init(entornoBase: ["HOME": raiz.path, "SECRETO": "x"],
                                                               bundleBridaURL: raiz.appending(path: "Brida.app")))
        let salida = try await runner.ejecutar(OrdenAgentes.listarCopias(carpeta: "/con espacio"))
        #expect(String(decoding: salida, as: UTF8.self) == "agentes|copia|listar|--carpeta|/con espacio||")
    }
}

@Suite("Revisar cambios: lo que se ve", .estadoDePruebaPropio)
struct RevisionFilasTests {
    private static let bloque = TrozoCambio(dentroDe: "func a()", lineas: [
        LineaCambio(tipo: .igual, antes: 10, despues: 12, texto: "uno"),
        LineaCambio(tipo: .menos, antes: 11, despues: nil, texto: "  return es;"),
        LineaCambio(tipo: .mas, antes: nil, despues: 13, texto: "  return en;"),
        LineaCambio(tipo: .mas, antes: nil, despues: 14, texto: "nueva"),
        LineaCambio(tipo: .igual, antes: 12, despues: 15, texto: "fin"),
    ])

    @Test("Seguido, una línea por fila; lado a lado, cada una con su pareja y el hueco vacío")
    func modos() {
        let seguido = FilasRevision.hacer([Self.bloque], modo: .seguido)
        #expect(seguido.count == 6)
        #expect(seguido[0] == .salto(lineas: 11, dentroDe: "func a()", hueco: 12))
        #expect(seguido.map(\.sitio) == [nil, .init(lado: .ahora, numero: 12), .init(lado: .antes, numero: 11),
                                         .init(lado: .ahora, numero: 13), .init(lado: .ahora, numero: 14), .init(lado: .ahora, numero: 15)])
        let lado = FilasRevision.hacer([Self.bloque], modo: .ladoALado)
        #expect(lado.count == 5)
        guard case .pareja(let antes?, let ahora?) = lado[2], case .pareja(nil, let suelta?) = lado[3] else {
            Issue.record("no están emparejadas: \(lado)")
            return
        }
        #expect(antes.antes == 11 && ahora.ahora == 13 && suelta.ahora == 14)
        // Se señala la palabra que cambia, entera.
        #expect(antes.cambio == 9..<11 && ahora.cambio == 9..<11)
        #expect(lado[2].sitios == [.init(lado: .antes, numero: 11), .init(lado: .ahora, numero: 13)])
    }

    @Test("Entre dos trozos se dice cuántas líneas iguales hay; al principio, solo si se salta alguna")
    func saltos() {
        let primero = TrozoCambio(lineas: MuestraRevision.lineas(["a", "b"]))
        let segundo = TrozoCambio(lineas: MuestraRevision.lineas(["c"], desde: 9))
        #expect(FilasRevision.hacer([primero, segundo], modo: .seguido).compactMap { fila -> Int? in
            if case .salto(let lineas, _, _) = fila { lineas } else { nil }
        } == [6])
    }

    @Test("Una línea de megas enseña su principio, y entera va por partes sin perder ni una letra")
    func lineaEnorme() {
        let texto = String(repeating: "x=1;", count: 2_500)
        let trozo = TrozoCambio(lineas: [LineaCambio(tipo: .mas, antes: nil, despues: 1, texto: texto)])
        let sitio = SitioLinea(lado: .ahora, numero: 1)
        let corta = FilasRevision.hacer([trozo], modo: .seguido)
        #expect(corta.count == 2 && corta[1] == .restoDeLinea(sitio, faltan: 8_000))
        for modo in ModoRevision.allCases {
            let entera = FilasRevision.hacer([trozo], modo: modo, enteras: [sitio])
            let visto = entera.compactMap { fila -> LineaRevision? in
                switch fila {
                case .linea(let linea): linea
                case .pareja(_, let ahora): ahora
                default: nil
                }
            }
            #expect(visto.map(\.visible.texto).joined() == texto)
            #expect(entera.compactMap(\.sitio) == [sitio], "solo la primera parte es la línea")
        }
    }

    @Test("Lo que no se ve o cambia el orden se escribe con su código")
    func invisibles() {
        let linea = LineaVisible("if x {\u{202E} // }")
        #expect(linea.texto == "if x {‹U+202E› // }")
        #expect(linea.marcas == [6..<14])
        #expect(LineaVisible("👩‍💻").marcas.isEmpty, "los que unen letras no engañan")
        // La misma lista que mira el programa al avisar.
        for bien in ["👩\u{200D}💻", "❤\u{FE0F}\u{200D}🔥", "1\u{FE0F}\u{20E3}", "☀\u{FE0F}", "میخواهم\u{200C}"] { #expect(LineaVisible(bien).marcas.isEmpty, "\(bien)") }
        for mal in ["ad\u{200D}min", "let \u{3164} = 1", "a\u{AD}b", "x\u{FE01}", "ñ\u{200D}a", "1\u{FE01}", "1\u{FE0F}2", "👩\u{200D}\u{200D}💻", "☀\u{FE0F}\u{FE01}", "a\u{E0101}", "a\u{2028}b"] {
            #expect(LineaVisible(mal).marcas.count == 1, "\(mal.debugDescription)")
        }
        #expect(LineaVisible("é\u{200D}\u{200C}\u{200D}").texto == "é‹U+200D›‹U+200C›‹U+200D›")
        #expect(LineaVisible("\ta\tb").texto == "    a   b")
        #expect(LineaVisible("p\u{430}ypal").texto == "p\u{430}‹U+0430›ypal", "una letra rusa entre latinas")
        for mal in ["x_\u{430} = 1", "\u{430}1b", "\u{441}\u{43E}\u{440}\u{443}(x)"] { #expect(!LineaVisible(mal).marcas.isEmpty, "\(mal)") }
        for bien in ["Привет, мир", "let Δt = 2", "año", "// оса и copy"] { #expect(LineaVisible(bien).marcas.isEmpty, "\(bien)") }
        #expect(LineaVisible.deIzquierdaADerecha("a = \"אב\" == 1") == [0..<5, 7..<13], "ni las comillas ni el número se dan la vuelta")
        #expect(LineaVisible.deIzquierdaADerecha("a == 1").isEmpty)
        // Y así se dibuja, leído de izquierda a derecha: solo la palabra hebrea va al revés.
        for (codigo, dibujado) in [("const a = \"אבג\" == 1;", "const a = \"גבא\" == 1;"), ("אב + 1", "בא + 1"), ("f(\"אב\", \"גד\")", "f(\"בא\", \"דג\")")] {
            let renglon = CTLineCreateWithAttributedString(CeldaCodigo.enOrden(codigo, fuente: .monospacedSystemFont(ofSize: 12, weight: .regular), color: .textColor))
            var letras: [(x: CGFloat, letra: String)] = []
            for tramo in CTLineGetGlyphRuns(renglon) as? [CTRun] ?? [] {
                let cuantas = CTRunGetGlyphCount(tramo)
                var sitios = [CGPoint](repeating: .zero, count: cuantas), indices = [CFIndex](repeating: 0, count: cuantas)
                CTRunGetPositions(tramo, CFRange(), &sitios)
                CTRunGetStringIndices(tramo, CFRange(), &indices)
                letras += zip(sitios, indices).map { ($0.x, (codigo as NSString).substring(with: NSRange(location: $1, length: 1))) }
            }
            #expect(letras.sorted { $0.x < $1.x }.map(\.letra).joined() == dibujado)
        }
        #expect(LineaVisible("fin\r").texto == "fin‹U+000D›")
        #expect(PresentacionComentario.nombreVisible("foto.png\n+9.txt") == "foto.png‹U+000A›+9.txt", "un nombre no se parte en dos")
    }

    private static func cambio(_ antes: String, _ ahora: String, sinSalto: Bool = false) -> [TrozoCambio] {
        [TrozoCambio(lineas: [LineaCambio(tipo: .menos, antes: 1, despues: nil, texto: antes, sinSalto: sinSalto),
                              LineaCambio(tipo: .mas, antes: nil, despues: 1, texto: ahora)])]
    }

    private static func textos(_ filas: [FilaRevision]) -> [String] {
        filas.compactMap { if case .linea(let linea) = $0 { linea.visible.texto } else { nil } }
    }

    @Test("Un archivo de Windows se lee limpio, y lo que cambia sin verse se dice")
    func finales() {
        #expect(Self.textos(FilasRevision.hacer(Self.cambio("uno\r", "dos\r"), modo: .seguido)) == ["uno", "dos"])
        let finales = FilasRevision.hacer(Self.cambio("uno", "uno\r"), modo: .seguido)
        #expect(finales.first == .soloFinales)
        #expect(Self.textos(finales) == ["uno ‹fin de línea corriente›", "uno ‹fin de línea de Windows›"])
        let salto = FilasRevision.hacer(Self.cambio("uno", "uno", sinSalto: true), modo: .seguido)
        #expect(Self.textos(salto) == ["uno ‹sin salto al final›", "uno"])
        let tildes = FilasRevision.hacer(Self.cambio("ñ", "n\u{303}"), modo: .seguido)
        #expect(tildes.first != .soloFinales && Self.textos(tildes).allSatisfy { $0.contains("mismas letras") })
        let ilegible = FilasRevision.hacer(Self.cambio("ma\u{FFFD}ana", "ma\u{FFFD}ana"), modo: .seguido)
        #expect(ilegible.first != .soloFinales && Self.textos(ilegible).allSatisfy { $0.contains("no puede leer") })
        let otra = FilasRevision.hacer(Self.cambio("uno", "dos\r"), modo: .seguido)
        #expect(otra.first != .soloFinales && Self.textos(otra).last == "dos ‹fin de línea de Windows›")
        // Una añadida sin pareja se compara con las del archivo; en uno nuevo no hay con qué.
        func anadir(_ igual: String?, _ nueva: String, sinSalto: Bool = false) -> String? {
            let antes = igual.map { [LineaCambio(tipo: .igual, antes: 1, despues: 1, texto: $0)] } ?? []
            return Self.textos(FilasRevision.hacer([TrozoCambio(lineas: antes + [
                LineaCambio(tipo: .mas, antes: nil, despues: 2, texto: nueva, sinSalto: sinSalto)])], modo: .seguido)).last
        }
        #expect(anadir("a", "e\r") == "e ‹fin de línea de Windows›")
        #expect(anadir("a\r", "e") == "e ‹fin de línea corriente›")
        #expect(anadir("a\r", "e\r") == "e" && anadir(nil, "e\r") == "e")
        #expect(anadir("a", "e", sinSalto: true) == "e ‹sin salto al final›")
    }

    @Test("Los números caben aunque el archivo mengüe")
    func numerosAlMenguar() {
        let lineas = (1...12_000).map { LineaCambio(tipo: .menos, antes: $0, despues: nil, texto: "x") }
            + [LineaCambio(tipo: .mas, antes: nil, despues: 1, texto: "y")]
        for modo in ModoRevision.allCases {
            #expect(TablaCambios.Coordinador.medir(FilasRevision.hacer([TrozoCambio(lineas: lineas)], modo: modo)).cifras == 5)
        }
    }

    @Test("Los renglones caben en su ancho y juntos son la línea entera", arguments: [
        "let resultado = calcular(primero, segundo, tercero, cuarto)", String(repeating: "a", count: 95), "中文字符" + String(repeating: "很长", count: 30),
    ])
    func renglones(_ texto: String) {
        let linea = LineaVisible(texto), letras = Array(linea.texto)
        let renglones = linea.renglones(ancho: 20)
        #expect(renglones.flatMap { letras[$0] } == letras)
        for (n, renglon) in renglones.enumerated() {
            #expect(letras[renglon].reduce(0) { $0 + LineaVisible.ancho($1) } <= (n == 0 ? 20 : 18))
        }
        #expect(linea.alto(ancho: 20) == renglones.count)
    }

    @Test("Dos líneas que no se parecen no se señalan por dentro")
    func diferencias() {
        #expect(DiferenciaLinea.tramos(antes: "    return es;", ahora: "    const elegido = catalogo[idioma];") == nil)
        let cambio = DiferenciaLinea.tramos(antes: "precio(valor)", ahora: "precio(valor, idioma)")
        #expect(cambio?.antes == 12..<12 && cambio?.ahora == 12..<20)
    }

    @Test("Los archivos se agrupan por carpeta, primero los de la raíz")
    func grupos() throws {
        let grupos = GrupoArchivos.agrupar(try Fixture.decodificar(CambiosAgentes.self, "revision_cambios").archivos)
        #expect(grupos.map(\.carpeta) == ["", ".github/workflows", ".husky", ".vscode", "publico", "src/paginas", "src/textos"])
        #expect(grupos.last?.archivos.map(\.ruta) == ["src/textos/en.json", "src/textos/idioma.ts"])
    }
}

@Suite("Revisar cambios: los comentarios siguen a su línea", .estadoDePruebaPropio)
struct RevisionComentariosTests {
    private static let codigo = ["func a() {", "  let x = 1", "}", "func b() {", "  let y = 2", "}"]

    private func ancla(_ desde: Int, _ hasta: Int) throws -> ComentarioRevision.Ancla {
        try #require(AnclajeComentario.anclar(.ahora, desde: desde, hasta: hasta,
                                              en: [TrozoCambio(lineas: MuestraRevision.lineas(Self.codigo))]))
    }

    private func seguir(_ ancla: ComentarioRevision.Ancla, _ textos: [String], recortado: Bool = false) -> SituacionComentario {
        AnclajeComentario.seguir(ancla, en: [TrozoCambio(lineas: MuestraRevision.lineas(textos))], recortado: recortado).situacion
    }

    @Test("Baja con su línea, y entre líneas iguales elige la que tiene lo mismo alrededor")
    func sigue() throws {
        let cabecera = ["// uno", "// dos", "// tres"]
        #expect(seguir(try ancla(2, 2), cabecera + Self.codigo) == .lineas(desde: 5, hasta: 5))
        #expect(seguir(try ancla(4, 6), cabecera + Self.codigo) == .lineas(desde: 7, hasta: 9))
        // La última llave: hay dos, y la primera está ahora justo donde estaba la comentada.
        let segunda = try ancla(6, 6)
        #expect(seguir(segunda, cabecera + Self.codigo) == .lineas(desde: 9, hasta: 9))
    }

    @Test("Si la línea cambia o desaparece, lo dice; si el archivo no está entero, no la da por perdida")
    func pierde() throws {
        #expect(seguir(try ancla(5, 5), Array(Self.codigo[..<4]) + ["  let y = 3", "}"]) == .cambiada(cerca: 5))
        let entreLlaves = try #require(AnclajeComentario.anclar(.ahora, desde: 2, hasta: 2,
                                                                en: [TrozoCambio(lineas: MuestraRevision.lineas(["{", "x", "}"]))]))
        #expect(seguir(entreLlaves, ["{", "y", "}"]) == .desaparecida, "dos llaves no bastan para saber cuál es")
        let larga = ["let a = 1", "let b = 2", "let c = 3"]
        let enMedio = try #require(AnclajeComentario.anclar(.ahora, desde: 2, hasta: 2,
                                                            en: [TrozoCambio(lineas: MuestraRevision.lineas(larga))]))
        #expect(seguir(enMedio, ["// nueva", "let a = 1", "let b = 20", "let c = 3"]) == .cambiada(cerca: 3))
        #expect(seguir(enMedio, ["let a = 1", "let c = 3"]) == .desaparecida)
        #expect(seguir(enMedio, ["let a = 1"], recortado: true) == .sinVer)
        #expect(AnclajeComentario.buscarEnArchivo(enMedio, lineas: ["x", "let b = 2"]) == 2)
    }

    @Test("Pasar el archivo a los finales de Windows no pierde el comentario")
    func siguenEnWindows() throws {
        let suya = try ancla(2, 2)
        #expect(seguir(suya, Self.codigo.map { $0 + "\r" }) == .lineas(desde: 2, hasta: 2))
        let raiz = FileManager.default.temporaryDirectory.appending(path: "revision-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: raiz) }
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        try Data(Self.codigo.joined(separator: "\r\n").utf8).write(to: raiz.appending(path: "x"))
        let lineas = try #require(LectorArchivoRevision.lineas(raiz: raiz.path, ruta: "x"))
        #expect(lineas == Self.codigo && AnclajeComentario.buscarEnArchivo(suya, lineas: lineas) == 2)
    }

    @Test("Se guardan al momento, vuelven al abrir otra vez, y ⌘Z devuelve uno borrado")
    @MainActor
    func guarda() async throws {
        let carpeta = FileManager.default.temporaryDirectory.appending(path: "revision-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let pila = PilaDeshacer()
        let registro = RegistroComentarios(clave: "/w", directorio: carpeta, deshacer: pila)
        let comentario = ComentarioRevision(archivo: "a.ts", ancla: try ancla(2, 2), texto: "Mejor en español",
                                            creado: Date(timeIntervalSince1970: 1_000))
        #expect(registro.poner(comentario))
        #expect(RegistroComentarios(clave: "/w", directorio: carpeta).comentarios == [comentario])
        #expect(RegistroComentarios(clave: "/otra", directorio: carpeta).comentarios.isEmpty)
        let archivo = try #require(FileManager.default.contentsOfDirectory(atPath: carpeta.appending(path: "revisar").path).first)
        let ruta = carpeta.appending(path: "revisar").appending(path: archivo)
        #expect(try FileManager.default.attributesOfItem(atPath: ruta.path)[.posixPermissions] as? Int == 0o600)
        registro.borrar(comentario.id)
        #expect(registro.comentarios.isEmpty && !FileManager.default.fileExists(atPath: ruta.path))
        #expect(await pila.deshacer())
        #expect(RegistroComentarios(clave: "/w", directorio: carpeta).comentarios == [comentario])

        // Uno ilegible no se pisa.
        try Data("{".utf8).write(to: ruta)
        let roto = RegistroComentarios(clave: "/w", directorio: carpeta)
        #expect(roto.fallo != nil && !roto.poner(comentario))
        #expect(try Data(contentsOf: ruta) == Data("{".utf8))
    }

    @Test("Leer el archivo de ahora no sigue enlaces ni sale de la carpeta")
    func lector() throws {
        let raiz = FileManager.default.temporaryDirectory.appending(path: "revision-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let dentro = raiz.appending(path: "web")
        try FileManager.default.createDirectory(at: dentro, withIntermediateDirectories: true)
        try "a\nb".write(to: dentro.appending(path: "x"), atomically: true, encoding: .utf8)
        try "fuera".write(to: raiz.appending(path: "y"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: dentro.appending(path: "enlace"), withDestinationURL: raiz.appending(path: "y"))
        try FileManager.default.createSymbolicLink(at: dentro.appending(path: "atajo"), withDestinationURL: raiz)
        #expect(LectorArchivoRevision.lineas(raiz: dentro.path, ruta: "x") == ["a", "b"])
        for ruta in ["enlace", "atajo/y", "../y", "/x", "no", ""] {
            #expect(LectorArchivoRevision.lineas(raiz: dentro.path, ruta: ruta) == nil, "«\(ruta)»")
        }
    }
}

@Suite("Revisar cambios: el almacén", .estadoDePruebaPropio)
@MainActor
struct RevisionAlmacenTests {
    private let carpeta = FileManager.default.temporaryDirectory.appending(path: "revision-\(UUID().uuidString)")

    private func almacen(_ doble: EjecutorAgentesDoble) -> AlmacenRevision {
        AlmacenRevision(origen: .carpeta("/w"), cliente: AgentesCliente(ejecutor: doble),
                        registro: RegistroComentarios(clave: "/w", directorio: carpeta, deshacer: PilaDeshacer()),
                        defaults: DefaultsDePrueba.nuevo()).unoAUno()
    }

    private func hasta(_ que: String, _ condicion: () -> Bool) async throws {
        for _ in 0..<500 where !condicion() { try await Task.sleep(for: .milliseconds(4)) }
        #expect(condicion(), "\(que)")
    }

    @Test("Todos los archivos llegan en una lectura, y pasar de uno a otro no pide nada")
    func unaLectura() async throws {
        let datos = try Fixture.datos("revision_cambios")
        let doble = EjecutorAgentesDoble { _ in datos }
        let almacen = almacen(doble)
        await almacen.cargar()
        #expect(almacen.fase == .lista && almacen.elegido == ".envrc" && almacen.posicion == 1)
        for _ in 0..<6 { almacen.mover(1) }
        #expect(almacen.elegido == "preparar.js")
        almacen.mover(-100)
        #expect(almacen.elegido == ".envrc")
        almacen.filtro = "idioma"
        almacen.mover(1)
        #expect(almacen.elegido == "src/textos/idioma.ts", "se pasa por los que se ven en la lista")
        #expect(!almacen.filas.isEmpty)
        #expect(await doble.ordenes == [.verCarpeta("/w", .conLineas)])
    }

    @Test("Uno enorme se abre cuando se pide; entero, solo si se vuelve a pedir")
    func enorme() async throws {
        let doble = EjecutorAgentesDoble { orden in
            switch orden {
            case .verCarpeta(_, .conLineas):
                MuestraRevision.sobre(#""archivos":[\#(MuestraRevision.archivo("grande.txt", mas: 130_000))]"#)
            default:
                Data(String(decoding: MuestraRevision.sobre(
                    String(MuestraRevision.archivo("grande.txt", mas: 130_000, trozos: MuestraRevision.trozo(["a", "b"])).dropFirst().dropLast())),
                    as: UTF8.self).replacingOccurrences(of: "\"recortado\":false", with: "\"recortado\":true").utf8)
            }
        }
        let almacen = almacen(doble)
        await almacen.cargar()
        #expect(almacen.detalle == .enorme(lineas: 130_000))
        almacen.abrirEnorme()
        try await hasta("se abre") { !almacen.filas.isEmpty }
        #expect(almacen.filas.last == .restoDeArchivo(vistas: 2))
        let version = almacen.version
        almacen.verEntero()
        #expect(!almacen.filas.isEmpty, "lo que ya se veía sigue a la vista mientras llega el resto")
        try await hasta("lo pide entero") { almacen.version > version }
        #expect(await doble.ordenes.dropFirst() == [.verCarpeta("/w", .archivo("grande.txt", todo: false)),
                                                     .verCarpeta("/w", .archivo("grande.txt", todo: true))])
    }

    @Test("Con una lectura en marcha, de las que se piden después solo se hace la última")
    func turnos() async throws {
        let archivos = (1...5).map { MuestraRevision.archivo("f\($0).bin", mas: 1).replacingOccurrences(of: "\"texto\"", with: "\"binario\"") }
        let doble = EjecutorAgentesDoble { orden in
            if case .verCarpeta(_, .archivo(let ruta, _)) = orden {
                return MuestraRevision.sobre(String(MuestraRevision.archivo(ruta, mas: 1)
                    .replacingOccurrences(of: "\"texto\"", with: "\"binario\"").dropFirst().dropLast()))
            }
            return MuestraRevision.sobre(#""archivos":[\#(archivos.joined(separator: ","))]"#)
        }
        let almacen = almacen(doble)
        await almacen.cargar()
        try await hasta("abre el primero") { if case .binario = almacen.detalle { true } else { false } }
        await doble.parar()
        for _ in 0..<4 {
            almacen.mover(1)
            try await Task.sleep(for: .milliseconds(10))
        }
        await doble.soltar()
        try await hasta("abre el último") { if case .binario(let a) = almacen.detalle { a.ruta == "f5.bin" } else { false } }
        let pedidos = await doble.ordenes.compactMap { orden -> String? in
            if case .verCarpeta(_, .archivo(let ruta, _)) = orden { ruta } else { nil }
        }
        #expect(pedidos == ["f1.bin", "f2.bin", "f5.bin"])
    }

    @Test("Volver a la app mientras se espera un archivo no lo deja cargando para siempre", arguments: [false, true])
    func turnoPerdido(falla: Bool) async throws {
        let binario = MuestraRevision.archivo("b.bin", mas: 1).replacingOccurrences(of: "\"texto\"", with: "\"binario\"")
        let lista = MuestraRevision.sobre(#""archivos":[\#(MuestraRevision.archivo("a.ts", mas: 1, trozos: MuestraRevision.trozo(["a"]))),\#(binario)]"#)
        let uno = MuestraRevision.sobre(String(binario.dropFirst().dropLast()))
        let doble = EjecutorAgentesDoble { orden in if case .verCarpeta(_, .archivo) = orden { uno } else { lista } }
        let almacen = almacen(doble)
        await almacen.cargar()
        await doble.parar()
        // Una lectura en marcha; se elige el archivo, que se queda esperando, y otra lectura le quita el turno.
        let primera = Task { await almacen.cargar() }
        try await hasta("empieza la lectura") { almacen.actualizando }
        almacen.elegir("b.bin")
        try await Task.sleep(for: .milliseconds(20))
        await almacen.cargar()
        if falla {
            await doble.cambiar { orden in
                if case .verCarpeta(_, .archivo) = orden { return uno }
                throw RunnerError.tiempoAgotado
            }
        }
        await doble.soltar()
        await primera.value
        try await hasta("se abre") { if case .binario = almacen.detalle { true } else { false } }
        #expect(await doble.ordenes.count { if case .verCarpeta(_, .archivo) = $0 { true } else { false } } == 1)
    }

    @Test("Un archivo que deja de cambiar mientras se mira pone al día la lista, no da un error")
    func dejaDeCambiar() async throws {
        let doble = EjecutorAgentesDoble { orden in
            if case .verCarpeta(_, .archivo) = orden {
                return Data(#"{"version_contrato":1,"estado":"error","error":{"codigo":"no_ha_cambiado","mensaje":"x"}}"#.utf8)
            }
            return MuestraRevision.sobre(#""archivos":[\#(MuestraRevision.archivo("a.ts", mas: 9_000))]"#)
        }
        let almacen = almacen(doble)
        await almacen.cargar()
        await doble.cambiar { orden in
            if case .verCarpeta(_, .archivo) = orden {
                return Data(#"{"version_contrato":1,"estado":"error","error":{"codigo":"no_ha_cambiado","mensaje":"x"}}"#.utf8)
            }
            return MuestraRevision.sobre(#""archivos":[]"#)
        }
        almacen.abrirEnorme()
        try await hasta("la lista queda vacía") { almacen.archivos.isEmpty }
        #expect(almacen.fase == .lista && almacen.detalle == .nada)
    }

    @Test("Comentar una línea la deja debajo de ella; al cambiar el archivo la sigue, y al desaparecer lo dice")
    func comentar() async throws {
        let ver: @Sendable ([String]) -> Data = { textos in
            MuestraRevision.sobre(#""archivos":[\#(MuestraRevision.archivo("a.ts", mas: textos.count, trozos: MuestraRevision.trozo(textos)))]"#)
        }
        let doble = EjecutorAgentesDoble { _ in ver(["uno", "dos", "tres"]) }
        let almacen = almacen(doble)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        await almacen.cargar()
        almacen.senaladas = [SitioLinea(lado: .ahora, numero: 2)]
        almacen.comentar()
        #expect(almacen.filas[2] == .redactando)
        almacen.escribir("   ")
        almacen.guardarBorrador()
        #expect(almacen.borrador != nil, "vacío no se guarda")
        almacen.escribir("¿Por qué dos?")
        almacen.guardarBorrador()
        let id = try #require(almacen.registro.comentarios.first?.id)
        #expect(almacen.borrador == nil && almacen.filas[2] == .comentario(id))

        await doble.cambiar { _ in ver(["cero", "uno", "dos", "tres"]) }
        await almacen.cargar()
        #expect(almacen.filas[3] == .comentario(id) && almacen.situaciones[id] == .lineas(desde: 3, hasta: 3))
        #expect(almacen.comentariosEnTexto.contains("> dos\n¿Por qué dos?"))

        await doble.cambiar { _ in ver(["cero", "uno", "tres"]) }
        await almacen.cargar()
        #expect(almacen.situaciones[id] == .desaparecida && almacen.filas.first == .comentario(id))
        almacen.registro.borrar(id)
        #expect(!almacen.filas.contains(.comentario(id)))
    }

    @Test("Si falla al volver a leer, se queda lo que había y se dice")
    func falloAlActualizar() async throws {
        let datos = try Fixture.datos("revision_cambios")
        let doble = EjecutorAgentesDoble { _ in datos }
        let almacen = almacen(doble)
        await almacen.cargar()
        await doble.cambiar { _ in throw RunnerError.tiempoAgotado }
        await almacen.cargar()
        #expect(almacen.fase == .lista && almacen.archivos.count == 17 && almacen.falloAlActualizar != nil)
    }
}

@Suite("La carpeta de un proyecto", .estadoDePruebaPropio)
@MainActor
struct CarpetaProyectoTests {
    @Test("Un proyecto antiguo se abre igual; con carpeta, la recuerda, no la exporta y no la comparte")
    func carpeta() throws {
        let directorio = FileManager.default.temporaryDirectory.appending(path: "revision-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directorio) }
        try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
        let archivo = directorio.appending(path: "proyectos.json")
        try Data(#"{"version_contrato":1,"proyectos":[{"id":"11111111-1111-4111-8111-111111111111","nombre":"Web","descripcion":"","color":"grafito","preferencias":{},"conversaciones":[],"coleccionesDocumentos":[],"recetas":[],"trabajos":[],"artefactos":[],"archivado":false,"creado":"2026-01-01T00:00:00Z","actualizado":"2026-01-01T00:00:00Z"}]}"#.utf8).write(to: archivo)
        func abrir() -> AlmacenProyectos { AlmacenProyectos(repositorio: RepositorioProyectosLocal(archivo: archivo), deshacer: PilaDeshacer()) }
        let almacen = abrir()
        let web = try #require(almacen.proyectos.first)
        #expect(web.carpeta == nil && web.nombre == "Web")
        try almacen.ponerCarpeta(URL(fileURLWithPath: "/tmp/tienda/", isDirectory: true), a: web.id)
        #expect(abrir().proyectos.first?.carpeta == "/tmp/tienda")
        #expect(!String(decoding: try almacen.exportar(web.id, historial: nil), as: UTF8.self).contains("tienda"))
        let copia = try almacen.duplicar(web.id)
        #expect(copia.carpeta == nil)
        #expect(throws: ErrorProyectoLocal.carpetaDeOtroProyecto("Web")) {
            try almacen.ponerCarpeta(URL(fileURLWithPath: "/tmp/tienda"), a: copia.id)
        }
        try almacen.ponerCarpeta(nil, a: web.id)
        #expect(abrir().proyecto(id: web.id)?.carpeta == nil)
    }
}

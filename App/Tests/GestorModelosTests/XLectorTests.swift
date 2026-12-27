//
//  XLectorTests.swift — buscar y leer en X con el navegador de Brida, el buzón por el que lo pide el servicio y Descubrir
//

import Foundation
@testable import GestorModelos
@testable import GestorModelosCore
import Testing

/// Un navegador inventado: contesta con los pasos que se le dan.
@MainActor
private final class PaginaLectura: PaginaLecturaX {
    var turno = 0
    var libre = true
    var apartada = false
    var fallo: String?
    var sesion = true
    var entrar = false
    var pasos: [Data?] = []
    var despues: Data?
    var cabecera: Data?
    var abiertas: [PeticionX] = []
    var terminadas = 0, alInicio = 0
    var alPaso: (() -> Void)?

    func haySesion() async -> Bool { sesion }
    func abrirLectura(_ peticion: PeticionX) { abiertas.append(peticion) }
    func apartar() { apartada = true }
    func paso() async -> Data? {
        await Task.yield()
        alPaso?()
        return pasos.isEmpty ? despues : pasos.removeFirst()
    }
    func perfil() async -> Data? { cabecera }
    func pideEntrar() async -> Bool { entrar }
    func importacionTerminada() { apartada = false; terminadas += 1 }
    func irAInicio() { alInicio += 1 }
}

private func paso(_ ids: [Int], en ruta: String, conPermalink: Int = 1) -> Data {
    let publicaciones = ids.map { id -> [String: Any] in
        ["url": "https://x.com/prueba/status/\(id)", "usuario": "prueba", "texto": "Publicación \(id)", "medios": [], "enlaces": [], "cifras": ["meGusta": id * 10]]
    }
    return try! JSONSerialization.data(withJSONObject: [
        "version": "x", "paginaOrigen": "https://x.com\(ruta)", "diagnostico": ["articulos": 1, "conPermalink": conPermalink],
        "publicaciones": publicaciones, "alFinal": false, "cargando": false] as [String: Any])
}

@Suite("X · leer sin guardar", .estadoDePruebaPropio)
@MainActor
struct XLectorTests {
    private func lector(_ pagina: PaginaLectura, plazo: Duration = .seconds(3600), turno: Duration = .zero, ahora: @escaping () -> Date = { .now }) -> LectorX {
        LectorX(pagina: pagina, pausa: .zero, plazo: plazo, turno: turno, cupo: CupoLecturasX(ahora: ahora))
    }

    @Test("Lo escrito en la caja se entiende: palabras, una cuenta o el enlace de una publicación")
    func escrito() {
        #expect(PeticionX.escrita(" blood   lang ", recientes: true) == .buscar("blood lang", recientes: true))
        #expect(PeticionX.escrita("@anomaly", recientes: false) == .publicaciones("anomaly"))
        #expect(PeticionX.escrita("https://twitter.com/a/status/20?s=1", recientes: true) == .hilo("20"))
        #expect(PeticionX.escrita("  ", recientes: true) == nil && PeticionX.busqueda(String(repeating: "a", count: 301)) == nil)
        #expect(PeticionX.perfil(de: "https://x.com/anomaly/with_replies") == .perfil("anomaly"))
        for mala in ["../home", "a b", "https://example.com/anomaly", "home", "demasiado_largo_para_ser_un_usuario"] { #expect(PeticionX.perfil(de: mala) == nil, "\(mala)") }
        #expect(PeticionX.hilo(de: "20/../../home") == nil)
    }

    @Test("La dirección que se abre siempre es de X y lleva la búsqueda entera")
    func direcciones() throws {
        let url = try #require(PeticionX.busqueda("from:a c++ & rust #1")).direccion
        #expect(url.host == "x.com" && url.path == "/search")
        #expect(url.absoluteString.contains("c%2B%2B%20%26%20rust%20%231") && url.absoluteString.hasSuffix("&f=live"))
        #expect(PeticionX.hilo("20").direccion.absoluteString == "https://x.com/i/status/20")
        #expect(PeticionX.hilo("20").es(ruta: "/jack/status/20") && !PeticionX.hilo("20").es(ruta: "/jack/status/21"))
        #expect(PeticionX.publicaciones("Jack").es(ruta: "/jack") && !PeticionX.publicaciones("jack").es(ruta: "/jack/following"))
    }

    @Test("Junta varios pasos, no repite, para en el límite, trae las cifras y deja libre el navegador")
    func busca() async throws {
        let pagina = PaginaLectura()
        // El primer paso es de la página anterior: no vale.
        pagina.pasos = [paso([9], en: "/home"), nil, paso([1, 2], en: "/search"), paso([2, 3, 4], en: "/search")]
        let leida = try await lector(pagina).leer(.buscar("blood", recientes: true), limite: 3).get()
        #expect(leida.publicaciones.map(\.id) == ["1", "2", "3"])
        #expect(leida.publicaciones[1].cifras.meGusta == 20)
        #expect(pagina.terminadas == 1 && !pagina.apartada)
    }

    @Test("Con pocos resultados acaba cuando deja de haber más")
    func pocos() async throws {
        let pagina = PaginaLectura()
        pagina.pasos = [paso([1], en: "/search")]
        pagina.despues = paso([], en: "/search")
        #expect(try await lector(pagina).leer(.buscar("a", recientes: true)).get().publicaciones.count == 1)
    }

    @Test("Cada fallo dice lo que pasa y no deja la página abierta")
    func fallos() async {
        let sinSesion = PaginaLectura()
        sinSesion.sesion = false
        #expect(await lector(sinSesion).leer(.buscar("a", recientes: true)) == .failure(.sinSesion))
        #expect(sinSesion.abiertas.isEmpty, "sin sesión no se abre X para nada")

        let ocupada = PaginaLectura()
        ocupada.libre = false
        #expect(await lector(ocupada).leer(.hilo("1")) == .failure(.ocupado))

        let vacia = PaginaLectura()
        vacia.despues = paso([], en: "/search")
        #expect(await lector(vacia, plazo: .milliseconds(1)).leer(.buscar("a", recientes: true)) == .failure(.vacia))

        let cambiada = PaginaLectura()
        cambiada.despues = paso([], en: "/search", conPermalink: 0)
        #expect(await lector(cambiada).leer(.buscar("a", recientes: true)) == .failure(.estructura))

        let acceso = PaginaLectura()
        acceso.entrar = true
        #expect(await lector(acceso, plazo: .zero).leer(.hilo("1")) == .failure(.sinSesion))
        for pagina in [vacia, cambiada, acceso] { #expect(pagina.terminadas == 1) }
    }

    @Test("Si la persona abre el navegador a media lectura, se le deja")
    func seLeDeja() async {
        let pagina = PaginaLectura()
        pagina.despues = paso([], en: "/search")
        pagina.alPaso = { pagina.apartada = false }
        #expect(await lector(pagina).leer(.buscar("a", recientes: true)) == .failure(.ocupado))
        #expect(pagina.terminadas == 0 && pagina.alInicio == 1)
    }

    @Test("Si otro lleva la página a otro sitio mientras se lee, no se le quita")
    func otroLaUsa() async {
        let pagina = PaginaLectura()
        pagina.alPaso = { pagina.turno += 1 }
        #expect(await lector(pagina).leer(.buscar("a", recientes: true)) == .failure(.ocupado))
        #expect(pagina.apartada && pagina.terminadas == 0 && pagina.alInicio == 0)
    }

    @Test("A las sesenta de una hora descansa, y a la hora siguiente sigue")
    func descansa() async {
        let pagina = PaginaLectura()
        pagina.despues = paso([1], en: "/search")
        var momento = Date(timeIntervalSince1970: 1_000_000)
        let lector = lector(pagina, ahora: { momento })
        for _ in 0..<CupoLecturasX.porHora { _ = await lector.leer(.buscar("a", recientes: true), limite: 1) }
        #expect(await lector.leer(.buscar("a", recientes: true), limite: 1) == .failure(.descanso))
        momento.addTimeInterval(3_700)
        #expect((try? await lector.leer(.buscar("a", recientes: true), limite: 1).get()) != nil)
    }

    // MARK: - Buzón

    private func pedir(_ cuerpo: String, en carpeta: URL, id: UUID = UUID()) throws -> UUID {
        try Data(cuerpo.utf8).write(to: carpeta.appending(path: "pedido-\(id.uuidString.lowercased()).json"))
        return id
    }

    private func respuesta(_ id: UUID, en carpeta: URL) throws -> [String: Any] {
        let archivo = carpeta.appending(path: "respuesta-\(id.uuidString.lowercased()).json")
        #expect(try FileManager.default.attributesOfItem(atPath: archivo.path)[.posixPermissions] as? Int == 0o600)
        return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: archivo)) as? [String: Any])
    }

    @Test("Un pedido se contesta una vez, con los nombres del contrato; lo que no se entiende, también se contesta")
    func buzon() async throws {
        let carpeta = FileManager.default.temporaryDirectory.appending(path: "x-lecturas-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let buzon = BuzonLecturasX(carpeta: carpeta)
        try buzon.preparar()
        let pagina = PaginaLectura()
        pagina.pasos = [paso([7], en: "/search")]
        let atencion = AtencionLecturasX(buzon: buzon, lector: lector(pagina))
        let bueno = try pedir(#"{"version_contrato":1,"accion":"buscar","valor":"rune","recientes":false,"limite":1}"#, en: carpeta)
        let malos = try [#"{"version_contrato":1,"accion":"publicar","valor":"hola"}"#, #"{"version_contrato":2,"accion":"buscar","valor":"a"}"#, "no es json",
                         #"{"version_contrato":1,"accion":"perfil","valor":"../../etc"}"#].map { try pedir($0, en: carpeta) }
        atencion.atender()
        await atencion.tarea?.value

        #expect(pagina.abiertas == [.buscar("rune", recientes: false)])
        let leida = try respuesta(bueno, en: carpeta)
        #expect(leida["estado"] as? String == "ok" && leida["version_contrato"] as? Int == 1)
        let primera = try #require((leida["publicaciones"] as? [[String: Any]])?.first)
        #expect(primera["me_gusta"] as? Int == 70 && primera["autor"] as? String == "prueba" && primera["enlace"] as? String == "https://x.com/prueba/status/7")
        for malo in malos { #expect(try respuesta(malo, en: carpeta)["estado"] as? String == "no_valida") }
        #expect(try buzon.recoger().isEmpty, "no queda ningún pedido")
    }

    @Test("Un enlace simbólico no se sigue, y lo que nadie espera ya se retira")
    func buzonSeguro() throws {
        let carpeta = FileManager.default.temporaryDirectory.appending(path: "x-lecturas-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let buzon = BuzonLecturasX(carpeta: carpeta)
        try buzon.preparar()
        let fuera = carpeta.appending(path: "fuera.txt")
        try Data(#"{"version_contrato":1,"accion":"buscar","valor":"a"}"#.utf8).write(to: fuera)
        try FileManager.default.createSymbolicLink(at: carpeta.appending(path: "pedido-\(UUID().uuidString.lowercased()).json"), withDestinationURL: fuera)
        #expect(try buzon.recoger().isEmpty)
        _ = try pedir(#"{"version_contrato":1,"accion":"buscar","valor":"a"}"#, en: carpeta)
        #expect(try buzon.recoger(ahora: .now.addingTimeInterval(600)).isEmpty)
        #expect(FileManager.default.fileExists(atPath: fuera.path), "solo toca lo suyo")

        let enorme = try pedir(String(repeating: " ", count: 20_000) + #"{"version_contrato":1,"accion":"buscar","valor":"a"}"#, en: carpeta)
        #expect(try buzon.recoger() == [.noValido(enorme)])
        for _ in 0 ..< 3 { _ = try pedir(#"{"version_contrato":1,"accion":"buscar","valor":"a"}"#, en: carpeta) }
        #expect(try buzon.recoger(maximo: 2).count == 2 && buzon.recoger().count == 1, "los demás esperan en la carpeta")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: carpeta.path)
        #expect(throws: (any Error).self) { try buzon.preparar() }
    }

    // MARK: - Descubrir

    private static func hallazgo(_ id: String, _ interes: String, decision: String? = nil, nuevo: Bool = true) -> DescubiertoX.Hallazgo {
        .init(id: id, clase: .repositorio, titulo: id, enlace: URL(string: "https://github.com/prueba/\(id)")!, fuente: "GitHub", interes: interes, nuevo: nuevo, decision: decision)
    }

    @Test("Lo encontrado se agrupa por interés, en su orden, y lo guardado va al final")
    func grupos() async {
        let novedades = DescubiertoX(intereses: [.init(nombre: "Blood", peso: 1, fijado: true), .init(nombre: "Rune", peso: 0.5, fijado: false)],
                                     hallazgos: [Self.hallazgo("a", "Rune"), Self.hallazgo("b", "Blood"), Self.hallazgo("c", "Blood", decision: "guardado", nuevo: false)])
        let descubridor = DescubridorX(servicio: .init(ver: { novedades }), deshacer: PilaDeshacer())
        await descubridor.cargar()
        #expect(descubridor.grupos.map(\.interes) == ["Blood", "Rune", nil])
        #expect(descubridor.grupos.last?.hallazgos.map(\.id) == ["c"] && descubridor.nuevas == 2)
        #expect(descubridor.enPantalla?.cuantas == 3)
    }

    @Test("Lo descartado vuelve con ⌘Z, y al salir se dan por vistas de una vez")
    func descartar() async throws {
        var decisiones: [DecisionNovedadX] = []
        let pila = PilaDeshacer()
        let uno = Self.hallazgo("a", "Blood")
        let descubridor = DescubridorX(servicio: .init(ver: { DescubiertoX(hallazgos: [uno]) }, decidir: { decisiones.append($0); return DescubiertoX(hallazgos: [uno]) }),
                                       deshacer: pila)
        await descubridor.cargar()
        #expect(await descubridor.descartar(uno))
        _ = await pila.deshacer()
        await descubridor.darPorVistas()
        #expect(decisiones == [.hallazgo("a", .descartado), .hallazgo("a", .ninguna), .vistos(["a"])])
    }

    @Test("De unos resultados se abre una conversación y se vuelve a ellos")
    func ida() async throws {
        let lectura = LecturaX(publicaciones: [])
        let descubridor = DescubridorX(servicio: .init(ver: { DescubiertoX() }), deshacer: PilaDeshacer(), leer: { _ in .success(lectura) })
        descubridor.texto = "rune"
        descubridor.buscarEnX()
        while case .leyendo = descubridor.busqueda { await Task.yield() }
        let resultados = descubridor.busqueda
        descubridor.abrir(.hilo("20"))
        while case .leyendo = descubridor.busqueda { await Task.yield() }
        #expect(descubridor.busqueda.peticion == .hilo("20"))
        descubridor.volver()
        #expect(descubridor.busqueda == resultados)
        descubridor.volver()
        #expect(descubridor.busqueda == .ninguna && descubridor.texto.isEmpty)
    }

    @Test("El contrato de x-descubrir se entiende, también con una clase o unos datos que aún no existen")
    func contrato() throws {
        let datos = Data(#"{"version_contrato":1,"estado":"ok","error":null,"activo":true,"actualizado":"2026-12-27T10:00:00Z","buscando":false,"aviso":null,"proximo_permitido":null,"intereses":[{"nombre":"Blood","peso":0.9,"fijado":true}],"silenciados":[],"hallazgos":[{"id":"gh:1","clase":"video","titulo":"t","descripcion":null,"enlace":"https://github.com/a/b","fuente":"GitHub","fecha":null,"datos":{"estrellas":5,"otra":"x"},"interes":"Blood","nuevo":true,"decision":null}],"sin_respuesta":["Hugging Face"]}"#.utf8)
        let leido = try JSONDecoder().decode(DescubiertoX.self, from: datos)
        #expect(leido.hallazgos.first?.clase == .otra && leido.hallazgos.first?.datos?.estrellas == 5)
        for orden in [OrdenBackend.xDescubrirVer, .xDescubrirRefrescar, .xDescubrirDecidir] { #expect(orden.usaStdinJSON) }
    }
}

extension XWebKitAlmacenReal {
    @Suite("X · lo que se lee de un perfil", .serialized, .estadoDePruebaPropio)
    @MainActor
    struct XPerfilWebTests {
        private func abierta() async throws -> SesionWebX {
            let sesion = SesionWebX(identificador: UUID(), almacenWebKit: .nonPersistent())
            sesion.web.frame = NSRect(x: 0, y: 0, width: 800, height: 700)
            try await PruebasWebX.cargar(sesion.web, html: try PruebasWebX.fixture("x-perfil"), base: "https://x.com/cuenta_prueba")
            try await PruebasWebX.esperarAsync(30) {
                (try? await sesion.web.evaluateJavaScript("document.querySelectorAll('[data-brida-x]').length") as? Int) == 1
            }
            return sesion
        }

        @Test("La cabecera del perfil y las cifras de cada publicación")
        func cabecera() async throws {
            let sesion = try await abierta()
            let perfil = try #require(await sesion.perfil().flatMap(PerfilX.init(datos:)))
            #expect(perfil.usuario == "cuenta_prueba" && perfil.nombre == "Cuenta de prueba")
            #expect(perfil.biografia == "Escribo sobre lenguajes. otro.example")
            #expect(perfil.siguiendo == "3" && perfil.seguidores == "12,4\u{a0}M")
            #expect(perfil.enlace?.absoluteString == "https://prueba.example/blog")
            #expect(perfil.foto?.path == "/profile_images/1/foto_400x400.jpg")
            let leido = try #require(await sesion.paso().flatMap(ValidadorCapturaX.validarPaso))
            #expect(leido.cifras["2005000000000000001"] == CifrasX(respuestas: 4255, reposts: 5553, meGusta: 0, vistas: 9_565_280))
        }

        @Test("Añadir a marcadores en X lo guarda; el resto de botones, no")
        func marcar() async throws {
            let sesion = try await abierta()
            let buzon = BuzonCapturasPrueba()
            sesion.alRecibirCaptura = { buzon.recibir($0) }
            let ventana = try await PruebasWebX.pulsarConRaton(sesion.web, selector: "'#marcar'")
            defer { ventana.close() }
            try await PruebasWebX.esperar(30) { !buzon.datos.isEmpty }
            let cuerpo = try #require(try JSONSerialization.jsonObject(with: buzon.datos[0]) as? [String: Any])
            #expect(cuerpo["gesto"] as? String == SelectoresX.gestoMarcador)
            #expect(try ValidadorCapturaX.validar(cuerpo).get().raiz.identificador == "2005000000000000001")
        }
    }
}

@Suite("X · avisos fuera de la sección", .estadoDePruebaPropio)
@MainActor
struct XAvisosTests {
    @Test("Cada novedad se avisa una vez, todas juntas, y nada si se está viendo Descubrir")
    func novedades() async throws {
        let defaults = DefaultsDePrueba.nuevo()
        var hay = ["b", "a"], avisos: [[String]] = []
        let avisosX = AvisosX(defaults: defaults, novedades: { hay }, avisarNovedades: { avisos.append($0) }, avisarAtencion: { _ in })
        await avisosX.mirarNovedades()
        await avisosX.mirarNovedades()
        #expect(avisos == [["a", "b"]])
        hay = ["b", "c"]
        await avisosX.mirarNovedades()
        #expect(avisos.last == ["c"])
        avisosX.viendoDescubrir = true
        hay = ["d"]
        await avisosX.mirarNovedades()
        avisosX.viendoDescubrir = false
        await avisosX.mirarNovedades()
        #expect(avisos.count == 2)
    }

    @Test("Los marcadores solo avisan si los puso en marcha Brida, y el aviso se retira al arreglarse")
    func marcadores() async throws {
        var avisos: [Bool] = []
        let avisosX = AvisosX(novedades: { [] }, avisarNovedades: { _ in }, avisarAtencion: { avisos.append($0) })
        avisosX.marcadores(pidenAtencion: true, automatica: false)
        avisosX.marcadores(pidenAtencion: true, automatica: true)
        avisosX.marcadores(pidenAtencion: true, automatica: true)
        while avisos.isEmpty { await Task.yield() }
        avisosX.marcadores(pidenAtencion: false, automatica: false)
        while avisos.count < 2 { await Task.yield() }
        #expect(avisos == [true, false])
    }

    @Test("Los dos avisos abren su sitio, y cada modo de X tiene enlace")
    func enlaces() throws {
        for tipo in [TipoAvisoBrida.novedadesX, .atencionX] {
            let url = try #require(NotificacionesBridaMapa.enlace(tipo: tipo, accion: .abrir))
            guard case .success = EnlaceBrida.parsear(url) else { Issue.record("\(url)"); continue }
        }
        for modo in VistaX.Modo.allCases {
            guard case .success = EnlaceBrida.parsear("brida://seccion/x?pestana=\(modo.rawValue)") else { Issue.record("\(modo)"); continue }
        }
    }
}

//
//  EncajeExploradorTests.swift — cada fila acaba en «Cabe», «No cabe» o «Sin comprobar»
//
//  La lista sale en cuanto llega y el encaje después, por grupos. Sin red: el gestor es un doble.
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

/// Contesta la búsqueda con la plantilla real de `explorar` y el encaje según una tabla. Anota cada
/// petición.
private actor GestorEncajes: EjecutorBackend {
    private(set) var pedidos: [[String]] = []
    /// De cada petición, si pedía solo el veredicto.
    private(set) var soloVeredicto: [Bool] = []
    private var versiones: [String: VersionQueCabe] = [:]
    private var encajes: [String: EncajeCatalogo]
    private var fallos: Int
    private let ids: [String]

    init(ids: [String], encajes: [String: EncajeCatalogo] = [:], fallos: Int = 0) {
        self.ids = ids
        self.encajes = encajes
        self.fallos = fallos
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        guard orden == .explorar else { throw DobleAlmacenError.sinRespuesta(orden) }
        let peticion = try JSONDecoder().decode(SolicitudExplorar.self, from: jsonStdin ?? Data())
        switch peticion.operacion {
        case .encaje:
            let repos = (peticion.referencia.repos ?? []).map(\.repo)
            let rapida = peticion.referencia.sinVersiones == true
            pedidos.append(repos)
            soloVeredicto.append(rapida)
            if fallos > 0 { fallos -= 1; throw RunnerError.tiempoAgotado }
            return try Self.respuesta(repos.map { repo in
                var encaje = encajes[repo]
                // Como el servicio: primero solo dice que falta mirar; la versión llega al preguntar por ella.
                if encaje?.noCabeNinguna == true {
                    if rapida { encaje?.buscaVersion = true } else { encaje?.version = versiones[repo] }
                }
                return (repo, encaje)
            }, .encaje)
        case .ficha:
            let repo = peticion.referencia.repo ?? ""
            return try Self.respuesta([(repo, encajes[repo])], .ficha)
        default:
            return try Self.respuesta(ids.map { ($0, nil) }, peticion.operacion)
        }
    }

    func ofrece(_ version: VersionQueCabe, para id: String) { versiones[id] = version }

    func cambia(_ id: String, a encaje: EncajeCatalogo) { encajes[id] = encaje }

    private nonisolated static func respuesta(
        _ filas: [(id: String, encaje: EncajeCatalogo?)], _ operacion: OperacionExplorar
    ) throws -> RespuestaRunner {
        var cuerpo = try Fixture.objeto("hf_buscar_exito")
        let plantilla = (cuerpo["items"] as? [[String: Any]])?.first ?? [:]
        cuerpo["operacion"] = operacion.rawValue
        cuerpo["siguiente_cursor"] = NSNull()
        cuerpo["items"] = try filas.map { fila -> [String: Any] in
            var item = plantilla
            item["id"] = fila.id
            item["nombre"] = fila.id
            item["encaje"] = try fila.encaje.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) } ?? NSNull()
            return item
        }
        return RespuestaRunner(orden: .explorar, codigoSalida: 0, datos: try Fixture.datos(cuerpo))
    }
}

private nonisolated func encaje(_ cabe: Bool?, gib: Double = 10, _ razon: String) -> EncajeCatalogo {
    EncajeCatalogo(cabe: cabe, bytes: Int(gib * 1_073_741_824), memoriaGib: gib + 2, topeGib: 99.7, razon: razon)
}

@Suite("Encaje en la lista de Hugging Face", .estadoCompartidoEnSerie)
@MainActor
struct EncajeExploradorTests {
    private func almacen(_ gestor: GestorEncajes, esperas: [Duration] = []) -> AlmacenExplorador {
        let almacen = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: gestor))
        almacen.esperasEncaje = esperas
        return almacen
    }

    private func buscar(_ almacen: AlmacenExplorador, filtros: FiltrosExplorador = FiltrosExplorador()) async {
        await almacen.buscar(proveedor: .hf, consulta: "", filtros: filtros)
    }

    @Test("La lista no espera al encaje; llega después, por grupos y en el orden en que se ve")
    func porGrupos() async throws {
        let ids = (1...23).map { "org/m\($0)" }
        let encajes = Dictionary(uniqueKeysWithValues: ids.map { ($0, encaje(true, "cabe")) })
        let gestor = GestorEncajes(ids: ids, encajes: encajes)
        let almacen = almacen(gestor)
        await buscar(almacen)
        #expect(almacen.hf.fase == .listo && almacen.hf.items.allSatisfy { $0.encaje == nil })
        await almacen.comprobacionEncajes?.value
        // Los dos primeros grupos se preguntan a la vez: llenan la pantalla sin que uno espere al otro.
        let pedidos = await gestor.pedidos
        #expect(Set(pedidos.prefix(2)) == [Array(ids[0..<8]), Array(ids[8..<16])] && pedidos.dropFirst(2) == [Array(ids[16...])])
        #expect(await gestor.soloVeredicto == [true, true, true])
        #expect(almacen.hf.items.allSatisfy { $0.cabeAhora == true && $0.bytesTotal == 10 * 1_073_741_824 })
        // Lo ya comprobado no se vuelve a preguntar: la fila lo dice al momento.
        await buscar(almacen)
        #expect(almacen.hf.items.allSatisfy { $0.encaje?.cabe == true })
        await almacen.comprobacionEncajes?.value
        #expect(await gestor.pedidos.count == 3)
    }

    @Test("Toda fila acaba con respuesta, también si el gestor no contesta o se deja una")
    func siempreAcaba() async throws {
        let gestor = GestorEncajes(ids: ["org/si", "org/no", "org/olvidado"],
                                   encajes: ["org/si": encaje(true, "cabe"),
                                             "org/no": encaje(false, gib: 300, "no_cabe")])
        let almacen = almacen(gestor)
        await buscar(almacen)
        #expect(PresentacionEncaje.veredicto(almacen.hf.items[0].encaje) == "Comprobando…")
        await almacen.comprobacionEncajes?.value
        #expect(almacen.hf.items.map { PresentacionEncaje.etiqueta($0.encaje) }
            == ["10,7 GB, Cabe", "322,1 GB, No cabe", "Sin respuesta"])

        let caido = GestorEncajes(ids: ["org/si"], fallos: 1)
        let sinRed = self.almacen(caido)
        await buscar(sinRed)
        await sinRed.comprobacionEncajes?.value
        #expect(sinRed.hf.items.first?.encaje == .sinRespuesta)
        #expect(sinRed.reintentoEncajes == nil, "agotados los intentos no se queda insistiendo")
    }

    @Test("Lo que no contestó se vuelve a preguntar solo")
    func reintento() async throws {
        let gestor = GestorEncajes(ids: ["org/si"], encajes: ["org/si": encaje(true, "cabe")], fallos: 1)
        let almacen = almacen(gestor, esperas: [.zero])
        await buscar(almacen)
        await almacen.comprobacionEncajes?.value
        await almacen.reintentoEncajes?.value
        await almacen.comprobacionEncajes?.value
        #expect(almacen.hf.items.first?.cabeAhora == true)
        #expect(await gestor.pedidos.count == 2)
    }

    @Test("Con «Solo lo que cabe», lo que no cabe sale de la lista y lo que no se sabe se queda")
    func filtro() async throws {
        let gestor = GestorEncajes(ids: ["org/si", "org/no", "org/duda"],
                                   encajes: ["org/si": encaje(true, "cabe"),
                                             "org/no": encaje(false, "no_cabe"),
                                             "org/duda": encaje(nil, "sin_medida")])
        let almacen = almacen(gestor)
        var filtros = FiltrosExplorador()
        filtros.cabeAhora = true
        await buscar(almacen, filtros: filtros)
        #expect(almacen.hf.filtradaPorEncaje().items.count == 3)
        await almacen.comprobacionEncajes?.value
        #expect(almacen.hf.filtradaPorEncaje().items.map(\.id) == ["org/si", "org/duda"])
        filtros.cabeAhora = nil
        await buscar(almacen, filtros: filtros)
        #expect(almacen.hf.filtradaPorEncaje().items.count == 3)
    }

    @Test("La fila y la ficha no se contradicen: al abrirla, manda lo que acaba de leer")
    func filaYFicha() async throws {
        let gestor = GestorEncajes(ids: ["org/m"], encajes: ["org/m": encaje(true, "cabe")])
        let almacen = almacen(gestor)
        await buscar(almacen)
        await almacen.comprobacionEncajes?.value
        await gestor.cambia("org/m", a: encaje(false, gib: 200, "no_cabe"))
        await almacen.abrirFicha(proveedor: .hf, item: almacen.hf.items[0])
        #expect(almacen.ficha.item?.encaje?.cabe == false)
        #expect(almacen.hf.items[0].encaje == almacen.ficha.item?.encaje)
        #expect(almacen.hf.items[0].bytesTotal == 200 * 1_073_741_824)
    }

    @Test("Cada motivo tiene su frase en los tres idiomas, y ninguna enseña la clave ni un hueco")
    func motivos() {
        let razones = ["cabe", "no_cabe", "justo", "complemento", "piezas_sueltas", "sin_motor", "sin_medida",
                       "sin_archivos", "no_descargable", "cuenta", "limite", "sin_respuesta"]
        for razon in razones {
            let frase = PresentacionEncaje.explicacion(encaje(nil, razon)) ?? ""
            #expect(frase.count > 15 && !frase.contains("encaje.") && !frase.contains("%@"), "\(razon): \(frase)")
            let corto = PresentacionEncaje.veredicto(encaje(nil, razon))
            #expect(!corto.contains("encaje.") && corto != "Sin comprobar", "«\(razon)» sí se ha comprobado")
        }
    }

    @Test("«Muy justo» dice por qué: cabe solo, o faltan por contar sus piezas aparte")
    func justoPorQue() throws {
        func frase(_ memoria: Double, _ tope: Double) throws -> String {
            try #require(PresentacionEncaje.explicacion(
                EncajeCatalogo(cabe: nil, bytes: 1, memoriaGib: memoria, topeGib: tope, razon: "justo")))
        }
        let solo = try frase(7.3, 6.8), piezas = try frase(20, 28)
        #expect(solo.contains("único") && !solo.contains("piezas"))
        #expect(piezas.contains("piezas"))
    }

    @Test("Si el original no cabe y otra versión sí, la fila enseña y descarga esa, y dice de quién es")
    func versionQueCabe() async throws {
        var original = encaje(false, gib: 105, "no_cabe")
        original.version = VersionQueCabe(repo: "unsloth/m-GGUF", bytes: 61 * 1_073_741_824, memoriaGib: 80)
        let gestor = GestorEncajes(ids: ["org/m", "org/enorme"],
                                   encajes: ["org/m": original, "org/enorme": encaje(false, gib: 500, "no_cabe")])
        let almacen = almacen(gestor)
        var filtros = FiltrosExplorador()
        filtros.cabeAhora = true
        await buscar(almacen, filtros: filtros)
        await almacen.comprobacionEncajes?.value
        let item = try #require(almacen.hf.items.first)
        #expect(PresentacionEncaje.etiqueta(item.encaje) == "65,5 GB, Cabe")
        #expect(LecturaResultadoHF.aviso(item) == "Se descarga la versión de unsloth, que sí cabe. La original ocupa 112,7 GB.")
        #expect(item.encaje?.admiteDescarga == true)
        #expect(almacen.hf.filtradaPorEncaje().items.map(\.id) == ["org/m"], "«Solo lo que cabe» no la esconde")
        // La ficha pregunta solo por el original; la versión que ya se encontró no se pierde.
        await gestor.cambia("org/m", a: encaje(false, gib: 105, "no_cabe"))
        await almacen.abrirFicha(proveedor: .hf, item: item)
        #expect(almacen.ficha.item?.encaje?.version?.repo == "unsloth/m-GGUF")
        #expect(almacen.hf.items.first?.encaje?.version?.repo == "unsloth/m-GGUF")
    }

    @Test("Cada fila dice si cabe sin esperar a que se busque otra versión, y lo que falte se añade después")
    func veredictoAntesQueVersion() async throws {
        let gestor = GestorEncajes(ids: ["org/grande", "org/enorme", "org/si"],
                                   encajes: ["org/grande": encaje(false, gib: 105, "no_cabe"), "org/enorme": encaje(false, gib: 900, "no_cabe"),
                                             "org/si": encaje(true, "cabe")])
        await gestor.ofrece(VersionQueCabe(repo: "unsloth/grande-GGUF", bytes: 61 * 1_073_741_824, memoriaGib: 80), para: "org/grande")
        let almacen = almacen(gestor)
        var filtros = FiltrosExplorador()
        filtros.cabeAhora = true
        var alSaberse: [String?] = []
        await buscar(almacen, filtros: filtros)
        let vigia = Task {
            while alSaberse.isEmpty, !Task.isCancelled {
                if almacen.hf.items.first?.encaje?.buscaVersion == true {
                    alSaberse = almacen.hf.items.map { "\(PresentacionEncaje.veredicto($0.encaje)) \(LecturaResultadoHF.aviso($0) ?? "")" }
                    #expect(almacen.hf.filtradaPorEncaje().items.count == 3, "lo que aún puede tener una versión que cabe no se quita")
                }
                await Task.yield()
            }
        }
        await almacen.comprobacionEncajes?.value
        vigia.cancel()
        #expect(alSaberse == ["No cabe Buscando otra versión que sirva en este Mac…", "No cabe Buscando otra versión que sirva en este Mac…", "Cabe "])
        #expect(await gestor.soloVeredicto == [true, false])
        #expect(await gestor.pedidos.last == ["org/grande", "org/enorme"])
        #expect(almacen.hf.items.map { PresentacionEncaje.veredicto($0.encaje) } == ["Cabe", "No cabe", "Cabe"])
        #expect(LecturaResultadoHF.aviso(almacen.hf.items[1]) == nil && almacen.hf.filtradaPorEncaje().items.map(\.id) == ["org/grande", "org/si"])
    }

    @Test("Si buscar otra versión falla, la fila se queda con lo que ya se sabía")
    func versionSinRespuesta() async throws {
        final class Cortado: EjecutorBackend, @unchecked Sendable {
            let gestor = GestorEncajes(ids: ["org/grande"], encajes: ["org/grande": encaje(false, gib: 105, "no_cabe")])
            func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
                let peticion = try JSONDecoder().decode(SolicitudExplorar.self, from: jsonStdin ?? Data())
                if peticion.operacion == .encaje, peticion.referencia.sinVersiones == nil { throw RunnerError.tiempoAgotado }
                return try await gestor.ejecutar(orden, jsonStdin: jsonStdin)
            }
        }
        let almacen = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: Cortado()))
        await buscar(almacen)
        await almacen.comprobacionEncajes?.value
        #expect(almacen.hf.items.first?.encaje == encaje(false, gib: 105, "no_cabe"))
    }

    @Test("Lo que no cabe no se descarga desde la fila: lleva a su ficha, donde se descarga con su aviso")
    func noCabeLlevaALaFicha() async throws {
        var conVersion = encaje(false, gib: 105, "no_cabe")
        conVersion.version = VersionQueCabe(repo: "unsloth/m", bytes: 1, memoriaGib: 1)
        let casos = [(encaje(false, gib: 105, "no_cabe"), "Ver ficha"), (conVersion, "Descargar"), (encaje(true, "cabe"), "Descargar"),
                     (encaje(nil, "justo"), "Descargar")]
        for (veredicto, boton) in casos {
            let gestor = GestorEncajes(ids: ["org/m"], encajes: ["org/m": veredicto])
            let almacen = almacen(gestor)
            await buscar(almacen)
            await almacen.comprobacionEncajes?.value
            var item = try #require(almacen.hf.items.first)
            item.encaje?.version = veredicto.version
            var abierta = false
            let app = AlmacenApp(cliente: BackendCliente(ejecutor: gestor), lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
                                 ahora: Date.init, firmador: FirmadorFalsoBrida())
            let escena = EscenaArbol(AccionResultadoHF(item: item) { abierta = true }.environment(app), ancho: 200, alto: 40)
            defer { escena.cerrar() }
            let otro = boton == "Descargar" ? "Ver ficha" : "Descargar"
            #expect(await escena.esperar { escena.textos.contains { $0.hasPrefix(boton) } }, "\(veredicto.razon): \(escena.textos)")
            #expect(!escena.textos.contains { $0.hasPrefix(otro) })
            if boton == "Ver ficha" { #expect(escena.pulsar(boton) && abierta) }
            #expect(item.encaje?.admiteDescarga == true, "la ficha sí deja descargarlo")
        }
    }

    @Test("En Civitai tampoco: la tarjeta lleva a la ficha, que avisa de la versión que no cabe y solo de esa")
    func civitaiNoCabe() async throws {
        let gestor = GestorEncajes(ids: [], encajes: [:])
        let app = AlmacenApp(cliente: BackendCliente(ejecutor: gestor), lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
                             ahora: Date.init, firmador: FirmadorFalsoBrida())
        let url = try #require(Bundle.module.url(forResource: "civitai-ficha-4384", withExtension: "json"))
        let real = try #require(try JSONDecoder().decode(RespuestaExplorar.self, from: Data(contentsOf: url)).items.first)
        let actual = try #require(real.versionActual), otra = try #require(real.versionesCivitai.first { $0.id != actual.id })
        let aviso = "Puedes descargarlo, pero no podrás encenderlo en este Mac."
        for (veredicto, boton) in [(encaje(false, gib: 105, "no_cabe"), "Ver ficha"), (encaje(true, "cabe"), "Descargar")] {
            let item = real.con(encaje: veredicto)
            var abierta = false
            let tarjeta = EscenaArbol(TarjetaSuelta(item: item) { abierta = true }.environment(app).environment(PreferenciasApp())
                .environment(AlmacenFavoritos(directorio: FileManager.default.temporaryDirectory)), ancho: 320, alto: 520)
            defer { tarjeta.cerrar() }
            func acciones() -> [NSAccessibilityCustomAction] {
                tarjeta.descendientes().filter { $0.responds(to: NSSelectorFromString("accessibilityCustomActions")) }
                    .flatMap { $0.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? [] }
            }
            // Los botones de la tarjeta se alcanzan uno a uno; las acciones repiten los que no abren la ficha.
            #expect(await tarjeta.esperar { tarjeta.textos.contains { $0.hasPrefix(boton) } }, "\(tarjeta.textos)")
            let otro = boton == "Descargar" ? "Ver ficha" : "Descargar"
            #expect(!(acciones().map(\.name) + tarjeta.textos).contains { $0.hasPrefix(otro) }, "\(acciones().map(\.name)) \(tarjeta.textos)")
            if boton == "Ver ficha" {
                #expect(tarjeta.pulsar(boton) && abierta)
            }
            for (version, avisa) in [(actual, boton == "Ver ficha"), (otra, false)] {
                let ficha = EscenaArbol(PlanFichaCivitai(item: item, version: version, archivo: version.archivoPrincipal, cerrar: {})
                    .environment(app).environment(almacen(gestor))
                    .environment(AlmacenDescargas(cliente: app.cliente, firmador: FirmadorFalsoBrida())).environment(EstadoSecciones())
                    .environment(SuperposicionesBrida()).environment(PreferenciasApp()), ancho: 420, alto: 600)
                defer { ficha.cerrar() }
                #expect(await ficha.esperar { !ficha.textos.isEmpty })
                #expect(ficha.textos.contains(aviso) == avisa, "\(version.id): \(ficha.textos)")
            }
        }
    }

    private struct TarjetaSuelta: View {
        let item: ItemCatalogo
        let abrir: () -> Void
        @FocusState private var foco: String?

        var body: some View {
            TarjetaCivitai(item: item, elegida: false, retrasoEntrada: nil, focoResultado: $foco, abrir: abrir)
        }
    }

    @Test("Los dos botones del recomendado dicen cosas distintas en los tres idiomas", arguments: ["es", "en", "zh-Hans"])
    func recomendadoSinRepetir(codigo: String) {
        let locale = Locale(identifier: codigo)
        let otros = TextosZona02d.t("recomendado.ver-mas", locale: locale), ficha = TextosZona02d.t("recomendado.ver-ficha", locale: locale)
        let esperado = ["es": "Otros recomendados", "en": "Other recommendations", "zh-Hans": "其他推荐"][codigo]
        #expect(otros == esperado && otros != ficha)
    }

    @Test("«Otros recomendados» lleva a los demás y «Ver ficha», a la suya")
    func recomendadoCadaBotonLoSuyo() async throws {
        let candidato = try #require(try RecomendadosDoble.cache().candidatos.first)
        var pulsados: [String] = []
        let escena = EscenaArbol(RecomendadoParaEsteMac(candidato: candidato, contexto: ContextoRecomendados(), evaluados: 25,
                                                        verFicha: { pulsados.append("ficha") }, verMas: { pulsados.append("otros") }) {}, ancho: 1000, alto: 300)
        defer { escena.cerrar() }
        #expect(await escena.esperar { escena.pulsar("Otros recomendados") }, "\(escena.textos)")
        let ficha = try #require(escena.textos.first { $0.hasPrefix("Ver ficha: ") })
        #expect(escena.pulsar(ficha) && pulsados.last == "ficha" && Set(pulsados) == ["otros", "ficha"])
    }

    @Test("Cada fila dice de quién es, y la que no se puede descargar dice por qué sin un botón apagado")
    func autorYMotivo() async throws {
        let gestor = GestorEncajes(ids: ["meta/Muse", "unsloth/Muse"],
                                   encajes: ["meta/Muse": encaje(nil, "sin_motor"), "unsloth/Muse": encaje(true, "cabe")])
        let almacen = almacen(gestor)
        await buscar(almacen)
        await almacen.comprobacionEncajes?.value
        let filas = almacen.hf.items
        #expect(filas.map { LecturaResultadoHF.datos($0).components(separatedBy: " · ").first } == ["de meta", "de unsloth"])
        #expect(LecturaResultadoHF.aviso(filas[0]) == "Brida no puede descargar esta versión todavía.")
        #expect(LecturaResultadoHF.aviso(filas[1]) == nil)
        var abierta = false
        let escena = EscenaArbol(AccionResultadoHF(item: filas[0]) { abierta = true }, ancho: 200, alto: 40)
        defer { escena.cerrar() }
        #expect(await escena.esperar { escena.pulsar("Ver ficha") } && abierta)
    }

    @Test("Civitai abre con lo de hoy; lo antiguo sale al buscarlo, al elegir época o al elegir su modelo base")
    func civitaiDeHoy() async throws {
        final class Pedidos: EjecutorBackend, @unchecked Sendable {
            var filtros: [FiltrosCivitai] = []
            func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
                let peticion = try JSONDecoder().decode(SolicitudExplorar.self, from: jsonStdin ?? Data())
                if peticion.operacion == .buscar { filtros.append(peticion.filtrosCivitai) }
                throw RunnerError.tiempoAgotado
            }
        }
        let pedidos = Pedidos()
        let almacen = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: pedidos))
        await almacen.buscar(proveedor: .civitai, consulta: "", filtros: FiltrosExplorador())
        await almacen.buscar(proveedor: .civitai, consulta: "DreamShaper", filtros: FiltrosExplorador())
        await almacen.buscar(proveedor: .civitai, consulta: "", filtros: FiltrosExplorador(periodoCivitai: .allTime))
        await almacen.buscar(proveedor: .civitai, consulta: "", filtros: FiltrosExplorador(baseModel: "SD 1.5"))
        #expect(pedidos.filtros.map(\.vigentes) == [true, nil, nil, nil])
        #expect(pedidos.filtros.map(\.period) == ["Month", "AllTime", "AllTime", "AllTime"])
        // Lo de hoy son imagen y vídeo: con otro uso, u otro tipo de archivo, la lista saldría vacía.
        func hoy(tipo: String? = nil, _ modalidades: [String] = []) -> Bool {
            SolicitudesCatalogo.convieneLoVigente(consulta: "", filtros: FiltrosExplorador(tipoCivitai: tipo), modalidades: modalidades)
        }
        #expect(hoy() && hoy(tipo: "LORA") && hoy(["imagen"]) && hoy(["video"]))
        #expect(!hoy(["musica"]) && !hoy(["3d"]) && !hoy(["texto"]) && !hoy(tipo: "LLM") && !hoy(tipo: "Upscaler"))
    }
}

@Suite("Qué hace cada modelo, en una frase", .estadoCompartidoEnSerie)
@MainActor
struct ParaQueSirveTests {
    private func item(tarea: String? = nil, modalidad: String? = nil, tipo: String? = nil) throws -> ItemCatalogo {
        var objeto = try #require((try Fixture.objeto("hf_buscar_exito")["items"] as? [[String: Any]])?.first)
        objeto["tarea"] = tarea ?? NSNull()
        objeto["modalidad"] = modalidad ?? NSNull()
        objeto["tipo"] = tipo ?? NSNull()
        return try JSONDecoder().decode(ItemCatalogo.self, from: Fixture.datos(objeto))
    }

    @Test("La tarea manda sobre la modalidad, y lo que no se sabe se dice")
    func frases() throws {
        #expect(ParaQueSirve.frase(try item(tarea: "image-to-image", modalidad: "imagen"), proveedor: .hf)
            == "Cambia una imagen como le pidas.")
        #expect(ParaQueSirve.frase(try item(tarea: "automatic-speech-recognition", modalidad: "audio"), proveedor: .hf)
            == "Pasa a texto lo que se dice en un audio.")
        #expect(ParaQueSirve.frase(try item(tarea: "text-generation", modalidad: "codigo"), proveedor: .hf)
            == "Escribe, explica y corrige código.")
        #expect(ParaQueSirve.frase(try item(), proveedor: .hf) == "Su autor no dice para qué sirve.")
        #expect(ParaQueSirve.frase(try item(modalidad: "imagen", tipo: "LORA"), proveedor: .civitai)
            == "Añade un estilo, un personaje o un objeto a otro modelo.")
        #expect(ParaQueSirve.frase(try item(modalidad: "imagen", tipo: "Checkpoint"), proveedor: .civitai)
            == "Crea imágenes a partir de lo que describes.")
    }

    @Test("Toda modalidad de Brida tiene la suya")
    func modalidades() {
        let otro = ParaQueSirve.frase(modalidad: nil)
        for modalidad in ModalidadBrida.allCases where modalidad != .otro {
            #expect(ParaQueSirve.frase(modalidad: modalidad.rawValue) != otro, "\(modalidad)")
        }
    }
}

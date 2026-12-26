//
//  EncendidoInventarioTests.swift — el resumen, las etiquetas y las filas del Inventario dicen lo mismo
//

import Foundation
import SwiftUI
@testable import GestorModelosCore
import Synchronization
import Testing
@testable import GestorModelos

@Suite("Lo encendido en el Inventario", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct EncendidoInventarioTests {
    /// Dos modelos cargados, un servicio de búsqueda en marcha y el resto, parado.
    static func estado() throws -> RespuestaEstadoApp {
        var raiz = try Fixture.objeto("estado_app")
        raiz["modelos"] = (raiz["modelos"] as? [[String: Any]] ?? []).map { modelo in
            let memoria = ["inkling-2-mini": 37.9, "hy4-flash": 13.8][modelo["id"] as? String ?? ""]
            return modelo.merging(["activo": memoria != nil, "ram_gib": memoria as Any? ?? NSNull()]) { $1 }
        }
        raiz["modelos_servicio"] = (raiz["modelos_servicio"] as? [[String: Any]] ?? []).map {
            $0.merging($0["activo"] as? Bool == true ? ["memoria_gib": 0.6] : [:]) { $1 }
        }
        return try JSONDecoder().decode(RespuestaEstadoApp.self, from: Fixture.datos(raiz))
    }

    static func filas(_ estado: RespuestaEstadoApp) throws -> [FilaModelo] {
        var raiz = try Fixture.objeto("modelos_servicios_motores")
        var motor = try #require((raiz["motores"] as? [[String: Any]])?.first)
        motor.merge(["id": "embeddinggemma", "version_instalada": "1.0", "modelos": [
            ["id": "embeddinggemma-2", "nombre": "EmbeddingGemma 2", "modalidad": "embeddings", "modalidades": ["embeddings"]]]]) { $1 }
        raiz["motores"] = [motor]
        let motores = try JSONDecoder().decode(RespuestaMotores.self, from: Fixture.datos(raiz)).motores
        return InventarioModelos.construir(FuentesInventario(estado: estado, motores: motores))
    }

    private static func etiqueta(_ fila: FilaModelo) -> String {
        TextosZona02c.etiquetaCarga(EstadoCargaModelo(activo: fila.modelo.activo, carga: nil), servicio: fila.esServicioEnMarcha)
    }

    @Test("Los «Cargado» de la lista son los que cuenta el resumen, y sus memorias suman la de arriba")
    func mismaCuenta() throws {
        let estado = try Self.estado()
        let filas = try Self.filas(estado)
        let resumen = ResumenEnMarcha(ModelosEnMarcha(estado))
        #expect(ResumenEnMarchaVista.titulo(resumen) == "2 cargados")
        #expect(filas.filter { Self.etiqueta($0) == "Cargado" }.map(\.id).sorted() == ["hy4-flash", "inkling-2-mini"])
        #expect(filas.filter { Self.etiqueta($0) == "En marcha" }.map(\.id) == ["embeddinggemma-2"], "un servicio no conversa: lleva otra etiqueta")
        #expect(abs(filas.compactMap(\.modelo.ramGib).reduce(0, +) - resumen.memoriaGib) < 0.001)
        // Los filtros cuentan con las mismas palabras.
        let porEstado = Dictionary(grouping: filas, by: { EstadoFacetaInventario($0).titulo }).mapValues(\.count)
        #expect(porEstado["Cargado"] == 2 && porEstado["En marcha"] == 1 && porEstado["Parado"] == filas.count - 3)
    }

    @Test("La lista dice la memoria que usa cada uno y, con «≈», la que pediría uno parado")
    func memoriaEnLaLista() throws {
        func fila(ram: Double?, prevista: Double?, activo: Bool? = nil) -> FilaModelo {
            FilaModelo(resumen: ResumenModelo.construir(modelo: ModeloSnapshot(
                idBackend: "m", nombre: "M", motor: nil, servidorPropio: false, activo: activo ?? (ram != nil), trabajando: false, ramGib: ram,
                usuarios: [], contexto: nil, vision: false, opcionesContexto: [], razonamiento: nil, razonamientoForzar: false,
                nivelesRazonamiento: [], motores: [], motorElegido: nil, tokS: nil), medidas: nil, pruebas: []), memoriaPrevistaGib: prevista)
        }
        #expect(PresentacionTarjetaModelo.memoriaDeLista(fila(ram: 37.9, prevista: 40)) == "37,9 GB")
        #expect(PresentacionTarjetaModelo.memoriaDicha(fila(ram: 37.9, prevista: 40)) == "usa 37,9 GB de memoria")
        #expect(PresentacionTarjetaModelo.memoriaDeLista(fila(ram: nil, prevista: 66.8)) == "≈66,8 GB")
        #expect(PresentacionTarjetaModelo.memoriaDicha(fila(ram: nil, prevista: 66.8)) == "memoria, máximo previsto 66,8 GB")
        #expect(PresentacionTarjetaModelo.memoriaDeLista(fila(ram: nil, prevista: nil)) == nil)
        #expect(PresentacionTarjetaModelo.memoriaDeLista(fila(ram: nil, prevista: 40, activo: true)) == "sin medir", "como en el resumen")
    }

    @Test("Lo cargado se para desde su fila y desde su tarjeta; un servicio dice que se apaga solo", arguments: [ModoVistaBrida.lista, .rejilla])
    func pararDesdeSuSitio(modo: ModoVistaBrida) async throws {
        let estado = try Self.estado()
        let filas = try Self.filas(estado)
        let pedidas = Mutex<[[String]]>([])
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("encendido-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta); RegistroIdiomaActivo.compartido.restablecer() }
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: carpeta, ejecutor: EjecutorDoble { orden in
            pedidas.withLock { $0.append(orden.argumentos) }
            return nil
        })
        entorno.almacen.inventario.valor = filas
        entorno.almacen.enMarcha = ModelosEnMarcha(estado)
        PreferenciaVista.guardar(modo: modo, densidad: .comoda, en: "inventario", defaults: entorno.defaults)
        let escena = EscenaArbol(entorno.raiz { VistaInventario(defaults: entorno.defaults) }, ancho: 1_100, alto: 2_400)
        defer { escena.cerrar() }
        let inkling = try #require(filas.first { $0.id == "inkling-2-mini" }).modelo.nombreVisible
        let parar = EtiquetasAccionesModelo.liberar(inkling)
        #expect(await escena.esperar { escena.nodo(etiqueta: parar) != nil }, "\(escena.textos)")
        #expect(escena.nodo(etiqueta: EtiquetasAccionesModelo.liberar("EmbeddingGemma 2")) == nil, "Brida no lo enciende ni lo apaga")
        #expect(escena.textos.contains { $0.contains(EncendidoModelo.servicio) }, "y su sitio dice por qué no hay botón")
        let deLaBusqueda = escena.textos.filter { $0.hasPrefix("EmbeddingGemma 2, ") }
        #expect(deLaBusqueda.contains { $0.contains("En marcha") && $0.contains("0,6 GB") }, "\(deLaBusqueda)")
        if modo == .lista {
            let enOrden = escena.textos.filter { $0.contains(", motor ") }.compactMap { $0.split(separator: ",").first.map(String.init) }
            #expect(Array(enOrden.prefix(3)) == ["Hy4 Flash", "Inkling 2 Mini", "EmbeddingGemma 2"], "lo cargado, delante de los servicios: \(enOrden)")
        }
        #expect(escena.pulsar(parar))
        #expect(await escena.esperar { pedidas.withLock { $0 }.contains { $0.contains("liberar") && $0.contains("inkling-2-mini") } },
                "\(pedidas.withLock { $0 })")
    }

    /// El servicio tarda en contestar hasta que se le deja, como cuando comprueba quién usa el modelo.
    private actor ServicioLento: EjecutorBackend {
        private let servicio = ServicioEnUso([ServicioEnUso.codex])
        private(set) var preguntas = 0
        private var abierto = false
        var paradas: Int { get async { await servicio.cuantas } }
        func dejar() { abierto = true }
        func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
            if case .modeloLiberar = orden { preguntas += 1 }
            while !abierto { try await Task.sleep(for: .milliseconds(5)) }
            return try await servicio.ejecutar(orden, jsonStdin: jsonStdin)
        }
    }

    @Test("Parar el que está contestando pregunta antes y dice a quién se corta; mientras se mira, los demás botones esperan",
          arguments: [ModoVistaBrida.lista, .rejilla])
    func pararElQueContesta(modo: ModoVistaBrida) async throws {
        let estado = try Self.estado()
        let filas = try Self.filas(estado)
        let servicio = ServicioLento()
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("encendido-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta); RegistroIdiomaActivo.compartido.restablecer() }
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: carpeta, ejecutor: servicio)
        entorno.almacen.inventario.valor = filas
        entorno.almacen.enMarcha = ModelosEnMarcha(estado)
        PreferenciaVista.guardar(modo: modo, densidad: .comoda, en: "inventario", defaults: entorno.defaults)
        let escena = EscenaArbol(entorno.raiz { ZStack { VistaInventario(defaults: entorno.defaults); CapaSuperposiciones() } }, ancho: 1_100, alto: 2_400)
        defer { escena.cerrar() }
        func parar(_ id: String) throws -> String {
            EtiquetasAccionesModelo.liberar(try #require(filas.first { $0.id == id }).modelo.nombreVisible)
        }
        let (uno, otro) = (try parar("inkling-2-mini"), try parar("hy4-flash"))
        func sePuede(_ etiqueta: String) -> Bool { escena.nodo(etiqueta: etiqueta).map(ArbolAccesible.habilitado) ?? false }
        #expect(await escena.esperar { sePuede(uno) && sePuede(otro) })
        #expect(escena.pulsar(uno))
        #expect(await escena.esperar { !sePuede(otro) }, "pulsarlo no haría nada")
        await servicio.dejar()
        let igualmente = TextosZona02a.t("confirmar.corte.parar")
        #expect(await escena.esperar { escena.textos.contains(ServicioEnUso.codex.mensaje) && sePuede(igualmente) }, "\(escena.textos)")
        #expect(await servicio.preguntas == 1)
        #expect(await servicio.paradas == 0, "preguntar no lo para")
        #expect(escena.pulsar(igualmente))
        let limite = ContinuousClock.now + .seconds(10)
        while await servicio.paradas == 0, ContinuousClock.now < limite { try await escena.asentar(1) }
        #expect(await servicio.paradas == 1)
    }
}

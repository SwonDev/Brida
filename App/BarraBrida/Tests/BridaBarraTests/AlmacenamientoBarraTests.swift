//
//  AlmacenamientoBarraTests.swift — bloque de almacenamiento, origen, destino y retención
//

import Foundation
import GestorModelosCore
import Testing
@testable import BarraBrida

@Suite("Almacenamiento y retención en la barra", .estadoDePruebaPropio)
struct AlmacenamientoBarraTests {
    private enum ErrorFixture: Error {
        case estructuraInvalida
    }

    private static func datosInventario() throws -> (datos: Data, rutaRed: URL, rutaNoConectada: URL) {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-almacenamientos-\(UUID().uuidString)", isDirectory: true)
        let rutaRed = carpeta.appendingPathComponent("volumen-red-no-montado", isDirectory: true)
        let rutaNoConectada = carpeta.appendingPathComponent("volumen-no-conectado", isDirectory: true)
        let rutaRota = carpeta.appendingPathComponent("volumen-roto-no-montado", isDirectory: true)
        let rutaRara = carpeta.appendingPathComponent("volumen-futuro-no-montado", isDirectory: true)
        // La carpeta aleatoria tampoco se crea: ninguna ruta de fixture puede ser un punto de montaje.
        #expect(!FileManager.default.fileExists(atPath: carpeta.path))
        #expect(!FileManager.default.fileExists(atPath: rutaRed.path))
        #expect(!FileManager.default.fileExists(atPath: rutaNoConectada.path))
        #expect(!FileManager.default.fileExists(atPath: rutaRota.path))
        #expect(!FileManager.default.fileExists(atPath: rutaRara.path))

        guard var raiz = try JSONSerialization.jsonObject(with: Fixture.datos("almacenamientos")) as? [String: Any],
              var almacenamientos = raiz["almacenamientos"] as? [[String: Any]],
              almacenamientos.count >= 4 else {
            throw ErrorFixture.estructuraInvalida
        }
        almacenamientos[0]["ruta"] = rutaRed.path
        almacenamientos[2]["ruta"] = rutaRota.path
        almacenamientos[3]["ruta"] = rutaRara.path
        raiz["almacenamientos"] = almacenamientos
        if var modelos = raiz["modelos"] as? [String: Any],
           var remoto = modelos["remoto"] as? [String: Any] {
            remoto["ruta"] = rutaRed.appendingPathComponent("AI/x").path
            modelos["remoto"] = remoto
            raiz["modelos"] = modelos
        }
        let datos = try JSONSerialization.data(withJSONObject: raiz, options: [.sortedKeys])
        return (datos, rutaRed, rutaNoConectada)
    }

    private static func inventario() throws -> InventarioAlmacenamientos {
        try InventarioAlmacenamientos.decodificar(datosInventario().datos)
    }

    private static func modelo(_ id: String, propio: Bool = false, activo: Bool = true,
                               motor: String? = "splash") -> ModeloBarra {
        ModeloBarra(id: id, nombre: id, identificadorCompleto: id, motor: motor, motorElegido: nil,
                    servidorPropio: propio, activo: activo, trabajando: false, ramGib: nil, usuarios: [],
                    contexto: nil, contextoMax: nil, vision: false, opcionesContexto: [], razonamiento: "auto",
                    razonamientoForzar: false, nivelesRazonamiento: [], motores: [],
                    tokS: nil)
    }

    private static func descarga(destino: String?) -> DescargaBarra {
        DescargaBarra(id: "d", que: "org/repo", mensaje: nil, estado: "descargando", bytesTotal: nil,
                      bytesHechos: nil, destino: destino, archivo: nil, carpeta: nil, origen: nil,
                      creado: nil, actualizado: nil, pausable: true, motivoNoPausable: nil)
    }

    @Test("El contrato se decodifica y lo incompleto o desconocido se omite sin romper el resto")
    func contrato() throws {
        let inventario = try Self.inventario()
        #expect(inventario.almacenamientos.map(\.id) == ["red:smbfs://192.0.2.10/DatosPrueba", "interno"])
        let red = try #require(inventario.almacenamientos.first)
        #expect(red.tipoLegible == "red · 192.0.2.10")
        #expect(red.papelesTexto == "principal · imágenes")
        #expect(red.libreBytes == 25_769_803_776)
        let interno = inventario.almacenamientos[1]
        #expect(interno.tipoLegible == "interno")
        #expect(interno.papelesTexto == "modelos del Mac")
        #expect(inventario.conteoTexto == "2 conectados")
        #expect(inventario.fecha != nil)
        #expect(AlmacenamientoBarraVista.espacio(interno) == "870 GB libres de 2 TB")
        #expect(throws: InventarioAlmacenamientos.ErrorLectura.self) {
            try InventarioAlmacenamientos.decodificar(Data("[1, 2]".utf8))
        }
    }

    @Test("Sin almacenamientos.json la pasada sigue y el bloque no aparece")
    func bloqueOcultoSinArchivo() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let lector = LectorBarra(rutas: prueba.rutas, procesos: ProcesosFake(), red: RedFake())
        guard case let .viva(sinArchivo) = await lector.leer() else {
            Issue.record("Se esperaba una instantánea viva")
            return
        }
        #expect(sinArchivo.almacenamientos == nil)
        #expect(AlmacenamientoBarraVista.filas(sinArchivo).isEmpty)

        try Self.datosInventario().datos.write(to: prueba.rutas.estado("almacenamientos.json"))
        guard case let .viva(conArchivo) = await lector.leer() else {
            Issue.record("Se esperaba una instantánea viva")
            return
        }
        let montadas = AlmacenamientoBarraVista.filas(conArchivo)
        // Solo lo montado se pinta: la ruta del interno («/») existe siempre.
        #expect(montadas.map(\.id) == ["interno"])
        // Con inventario, la fila suelta de `disco.json` (sin ruta) deja de dibujarse: solo lo conectado.
        #expect((SubpanelMantenimientoBarra.discoLegado(sinArchivo) == nil) == (sinArchivo.discoLibreGib == nil))
        #expect(SubpanelMantenimientoBarra.discoLegado(conArchivo) == nil)
        // Las variantes de captura conservan el bloque.
        #expect(conArchivo.paraCapturaVacia().almacenamientos == conArchivo.almacenamientos)

        try Data("no es json".utf8).write(to: prueba.rutas.estado("almacenamientos.json"))
        guard case let .viva(ilegible) = await lector.leer() else {
            Issue.record("Un archivo ilegible no puede tumbar la pasada")
            return
        }
        #expect(AlmacenamientoBarraVista.filas(ilegible).isEmpty)
    }

    @Test("Un volumen cuya ruta ya no existe no enseña inventario")
    func volumenMuertoSinInventario() throws {
        let vivo = AlmacenamientoConectado(id: "interno", nombre: "Disco del Mac", tipo: .interno,
                                           detalle: nil, ruta: "/", papeles: [],
                                           libreBytes: 10, totalBytes: 20)
        let rutaMuerta = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-volumen-muerto-\(UUID().uuidString)", isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: rutaMuerta.path))
        let muerto = AlmacenamientoConectado(id: "muerto", nombre: "Muerto", tipo: .interno, detalle: nil,
                                             ruta: rutaMuerta.path, papeles: [],
                                             libreBytes: 10, totalBytes: 20)
        var instancia = InstantaneaBarra(capturado: Date(timeIntervalSince1970: 0), modelos: [], sueltos: [],
                                         wiredGib: 0, ramTotalGib: 128, descargas: [], avisos: [],
                                         historialAvisos: [], detectados: [], modelosImagen: [],
                                         cuentas: [],
                                         discoLibreGib: nil, discoTotalGib: nil, actualizandoMotores: false,
                                         vigilanteUltima: nil)
        instancia.almacenamientos = InventarioAlmacenamientos(almacenamientos: [muerto, vivo])
        #expect(AlmacenamientoBarraVista.filas(instancia).map(\.id) == ["interno"])
    }

    @Test("disco.json con su nombre; detectados y versiones de lo desconectado no aparecen")
    func discoYFiltros() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let estado = prueba.rutas.estado("x").deletingLastPathComponent()
        try FileManager.default.createDirectory(at: estado, withIntermediateDirectories: true)
        try Data(#"{"conectado":false,"nombre":"DatosPrueba","libre_gib":870,"total_gib":2000,"fecha":1}"#.utf8)
            .write(to: prueba.rutas.estado("disco.json"))
        let fixture = try Self.datosInventario()
        // Simula un volumen conectado con una carpeta local aleatoria; no monta nada.
        try FileManager.default.createDirectory(at: fixture.rutaRed, withIntermediateDirectories: true)
        defer {
            do {
                try FileManager.default.removeItem(at: fixture.rutaRed.deletingLastPathComponent())
            } catch {
                Issue.record("No se pudo limpiar el almacenamiento simulado: \(error)")
            }
        }
        // El volumen desconectado usa un nombre UUID neutro y se comprueba que no está montado.
        let nombreVolumenNoConectado = "NoConectado-\(UUID().uuidString)"
        let rutaVolumenNoConectado = URL(fileURLWithPath: "/Volumes", isDirectory: true)
            .appendingPathComponent(nombreVolumenNoConectado, isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: rutaVolumenNoConectado.path))
        let detectados: [[String: Any]] = [
            ["repo": "org/en-disco-no-conectado",
             "ruta": rutaVolumenNoConectado.appendingPathComponent("AI/huggingface/hub/x").path,
             "gib": 1, "formato": "hf"],
            ["repo": "org/en-datosprueba",
             "ruta": fixture.rutaRed.appendingPathComponent("AI/huggingface/hub/y").path,
             "gib": 1, "formato": "hf"],
            ["repo": "org/en-el-mac", "ruta": "/Users/prueba/AI/modelos-mac/z", "gib": 1, "formato": "hf"]
        ]
        try JSONSerialization.data(withJSONObject: detectados, options: [.sortedKeys])
            .write(to: prueba.rutas.estado("detectados.json"))
        let lector = LectorBarra(rutas: prueba.rutas, procesos: ProcesosFake(), red: RedFake())
        guard case let .viva(sinInventario) = await lector.leer() else {
            Issue.record("Se esperaba una instantánea viva")
            return
        }
        // Sin inventario: nada se filtra, pero un disco no conectado no da cifras ni el nombre del troncal.
        #expect(sinInventario.detectados.count == 3)
        #expect(sinInventario.discoConectado == false && sinInventario.discoLibreGib == nil)
        #expect(SubpanelMantenimientoBarra.discoLegado(sinInventario) == nil)
        #expect(SubpanelMantenimientoBarra.rotuloDisco(sinInventario) == "DatosPrueba")

        try fixture.datos.write(to: prueba.rutas.estado("almacenamientos.json"))
        guard case let .viva(conInventario) = await lector.leer() else {
            Issue.record("Se esperaba una instantánea viva")
            return
        }
        #expect(conInventario.detectados.map(\.repo) == ["org/en-datosprueba", "org/en-el-mac"])
        #expect(conInventario.paraCapturaVacia().discoNombre == "DatosPrueba")

        try Data(#"{"conectado":true,"nombre":"Disco del Mac","libre_gib":870,"total_gib":2000,"fecha":1}"#.utf8)
            .write(to: prueba.rutas.estado("disco.json"))
        try FileManager.default.removeItem(at: prueba.rutas.estado("almacenamientos.json"))
        guard case let .viva(ajeno) = await lector.leer() else {
            Issue.record("Se esperaba una instantánea viva")
            return
        }
        #expect(SubpanelMantenimientoBarra.rotuloDisco(ajeno) == "Disco del Mac")
        #expect(SubpanelMantenimientoBarra.discoLegado(ajeno) != nil)
    }

    @Test("Una ruta se asigna al almacenamiento de montaje más largo, por componentes")
    func rutaAAlmacenamiento() throws {
        let fixture = try Self.datosInventario()
        let inventario = try InventarioAlmacenamientos.decodificar(fixture.datos)
        let rutaRed = fixture.rutaRed.path
        #expect(inventario.almacenamiento(paraRuta: "\(rutaRed)/AI/huggingface")?.id
                == "red:smbfs://192.0.2.10/DatosPrueba")
        #expect(inventario.almacenamiento(paraRuta: rutaRed)?.id == "red:smbfs://192.0.2.10/DatosPrueba")
        // Una ruta con el mismo prefijo textual no está bajo el montaje: cae en el interno («/»).
        #expect(inventario.almacenamiento(paraRuta: "\(rutaRed)-Viejo/x")?.id == "interno")
        #expect(inventario.almacenamiento(paraRuta: "/Users/prueba/AI")?.id == "interno")
        #expect(inventario.almacenamiento(paraRuta: "relativa/x") == nil)
        let sinInterno = InventarioAlmacenamientos(almacenamientos: [inventario.almacenamientos[0]])
        #expect(sinInterno.almacenamiento(paraRuta: "/Users/prueba/AI") == nil)
    }

    @Test("La descarga muestra el almacenamiento destino por nombre, nunca la ruta cruda")
    func destinoDeDescarga() throws {
        let fixture = try Self.datosInventario()
        let inventario = try InventarioAlmacenamientos.decodificar(fixture.datos)
        let troncal = NombreAlmacenamiento(nombreTroncal: "DatosPrueba")
        #expect(Self.descarga(destino: fixture.rutaRed.appendingPathComponent("AI/huggingface/hub").path)
                .destinoVisible(en: inventario, troncal: troncal) == "a DatosPrueba")
        let sinInterno = InventarioAlmacenamientos(almacenamientos: [inventario.almacenamientos[0]])
        let rutaNoConectada = fixture.rutaNoConectada.appendingPathComponent("AI/huggingface").path
        #expect(Self.descarga(destino: rutaNoConectada)
                .destinoVisible(en: sinInterno, troncal: troncal) == "a un almacenamiento no conectado")
        // Sin inventario, lo de antes.
        #expect(Self.descarga(destino: "/Volumes/Simulado/AI/huggingface/hub")
                .destinoVisible(en: nil, troncal: troncal) == "Simulado/AI/huggingface")
        #expect(Self.descarga(destino: nil).destinoVisible(en: inventario, troncal: troncal) == nil)
    }

    @Test("Línea de origen de un modelo cargado; omite lo que no se sabe")
    func origenDeModelo() throws {
        let inventario = try Self.inventario()
        let troncal = NombreAlmacenamiento(nombreTroncal: "Datos del EquipoRemoto")
        #expect(inventario.lineaOrigen(modelo: "qwen4-35b-a3b", motor: "splash", troncal: troncal)
                == "Desde Disco del Mac · motor en Disco del Mac")
        // El troncal toma su nombre de NombreAlmacenamiento; el id `red:` casa en forma canónica.
        #expect(inventario.lineaOrigen(modelo: "remoto", motor: nil, troncal: troncal) == "Desde Datos del EquipoRemoto")
        #expect(inventario.lineaOrigen(modelo: "desconocido", motor: "splash", troncal: troncal)
                == "Motor en Disco del Mac")
        #expect(inventario.lineaOrigen(modelo: "desconocido", motor: "otro", troncal: troncal) == nil)
    }

    @Test("Texto de retención derivado de la configuración real")
    func textoRetencion() throws {
        let qwen = Self.modelo("qwen4-35b-a3b")
        let otro = Self.modelo("qwen4-35b-a3b-uncensored")
        let propio = Self.modelo("servicio", propio: true)
        let cliente = Self.modelo("cliente")
        let retencion = RetencionBarra(ajustes: [
            "qwen4-35b-a3b": .init(ttlS: 60, mantener: false),
            "qwen4-35b-a3b-uncensored": .init(ttlS: 60, mantener: false),
            "fijo": .init(ttlS: nil, mantener: true),
        ])
        #expect(RetencionBarra.textoPie(retencion: retencion, cargados: [qwen, otro], todos: [])
                == "Los modelos sin uso salen de la memoria a los 60 s")
        #expect(RetencionBarra.textoPie(retencion: retencion, cargados: [qwen, propio], todos: [])
                == "Los modelos sin uso salen de la memoria entre 60 s y 30 min")
        // Sin cargados, se resume la configuración de todos.
        #expect(RetencionBarra.textoPie(retencion: retencion, cargados: [],
                                        todos: [Self.modelo("qwen4-35b-a3b", activo: false)])
                == "Los modelos sin uso salen de la memoria a los 60 s")
        // Plazo del gestor (depende del cliente) o mantener mezclado: sin cifra inventada.
        #expect(RetencionBarra.textoPie(retencion: retencion, cargados: [qwen, cliente], todos: [])
                == "Los modelos sin uso salen solos de la memoria")
        #expect(RetencionBarra.textoPie(retencion: retencion, cargados: [qwen, Self.modelo("fijo")], todos: [])
                == "Cada modelo sin uso sale de la memoria según su ajuste")
        #expect(RetencionBarra.textoPie(retencion: retencion, cargados: [Self.modelo("fijo")], todos: [])
                == "Los modelos cargados se mantienen en memoria")
        // Sin poder leer la configuración: nunca una cifra.
        #expect(RetencionBarra.textoPie(retencion: nil, cargados: [qwen], todos: [])
                == "Los modelos sin uso salen solos de la memoria")
        #expect(RetencionBarra.duracion(7200) == "2 h")
    }

    @Test("retencion.json: valores fuera de rango se ignoran y un archivo ilegible no da cifra")
    func lecturaRetencion() throws {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("retencion-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let url = carpeta.appendingPathComponent("retencion.json")
        #expect(RetencionBarra.leer(url) == RetencionBarra())
        try Data(#"{"a":{"ttl_s":60},"b":{"ttl_s":5},"c":{"mantener":true},"d":"x","e":{"ttl_s":true}}"#.utf8)
            .write(to: url)
        let leida = try #require(RetencionBarra.leer(url))
        #expect(leida.plazo(modelo: "a", servidorPropio: false) == .segundos(60))
        #expect(leida.plazo(modelo: "b", servidorPropio: true) == .segundos(1800))
        #expect(leida.plazo(modelo: "c", servidorPropio: false) == .mantener)
        #expect(leida.plazo(modelo: "e", servidorPropio: false) == .variable)
        try Data("{roto".utf8).write(to: url)
        #expect(RetencionBarra.leer(url) == nil)
    }

    @Test("En una copia de pruebas la retención se lee de GESTOR_PRUEBA, no del HOME real")
    func retencionAislada() {
        let rutas = RutasBarra(entorno: ["GESTOR_PRUEBA": "/tmp/prueba-brida"], appContenedora: nil)
        #expect(rutas.retencion.path == "/tmp/prueba-brida/retencion.json")
    }
}

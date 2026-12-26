// portabilidad: fixture sintético — direcciones de una red y una clave inventadas
//
//  PuertosYRedTests.swift — Ajustes › Puertos y Ajustes › Red local
//
//  Las capturas solo corren con BRIDA_CAPTURAS_RED=<carpeta> y `--filter PuertosYRedTests`: cambian el idioma de toda
//  la app. Nada llama al backend.
//

import AppKit
@testable import GestorModelos
@testable import GestorModelosCore
import SwiftUI
import Testing

/// Backend de puertos que falla la primera lectura y contesta bien la segunda.
private actor BackendPuertosFallaUnaVez: EjecutorBackend {
    private var lecturas = 0

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        lecturas += 1
        if lecturas == 1 { throw CancellationError() }
        let datos: [String: Any] = [
            "rango": ["inicio": 8810, "fin": 8889],
            "rango_de_fabrica": ["inicio": 8810, "fin": 8889],
            "programas": [
                ["id": "mcode", "nombre": "MiniMax Code · OpenCode", "puerto": 8790, "de_fabrica": 8790, "pendiente": false],
            ],
            "error": NSNull(),
        ]
        return RespuestaRunner(orden: orden, codigoSalida: 0,
                               datos: try JSONSerialization.data(withJSONObject: datos))
    }
}

@Suite("Puertos y red local en Ajustes", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct PuertosYRedTests {
    nonisolated static let avisos = [
        "es": "Los equipos conectados a tu misma red podrán usar tus modelos con la dirección y la clave que te dará Brida. Lo que envíen y reciban viaja sin cifrar: ábrela solo en una red de confianza. Sigue abierta hasta que la cierres.",
        "en": "Devices on your network will be able to use your models with the address and key Brida gives you. What they send and receive travels unencrypted: open it only on a network you trust. It stays open until you close it.",
        "zh-Hans": "与你在同一网络的设备可以使用 Brida 提供的地址和密钥来使用你的模型。收发的内容未加密：请仅在可信网络中开放。开放状态会一直保持，直到你关闭。",
    ]

    /// Una Brida de mentira: recuerda si la red está abierta y qué rango hay, y apunta cada orden con su entrada.
    actor Backend: EjecutorBackend {
        private(set) var recibido: [(orden: OrdenBackend, entrada: Data?)] = []
        private var abierta = false
        private var leido = false
        private var rango = RangoPuertos(inicio: 8810, fin: 8889)
        let idioma: String
        let mudado: Int
        let pendiente: Bool

        init(idioma: String = "es", mudado: Int = 8792, pendiente: Bool = false) {
            self.idioma = idioma
            self.pendiente = pendiente
            self.mudado = mudado
        }

        func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
            recibido.append((orden, jsonStdin))
            var error: [String: String]?
            var datos: Any
            switch orden {
            case .redLocalClave:
                return RespuestaRunner(orden: orden, codigoSalida: abierta ? 0 : 1, datos: Data(abierta ? "clave-inventada\n".utf8 : "".utf8))
            case .redLocalEstado, .redLocalAbrir, .redLocalCerrar:
                if orden == .redLocalAbrir {
                    let entrada = try JSONDecoder().decode([String: Bool].self, from: jsonStdin ?? Data())
                    if leido || entrada["entendido"] == true { abierta = true; leido = true }
                }
                if orden == .redLocalCerrar { abierta = false }
                datos = ["abierta": abierta, "atiende": abierta, "desde": abierta ? "2026-12-23 22:40:00" : NSNull(),
                         "direcciones": abierta ? ["http://192.168.1.20:8929/v1", "http://mi-mac.local:8929/v1"] : [],
                         "aviso": leido ? NSNull() : PuertosYRedTests.avisos[idioma]!, "error": NSNull()] as [String: Any]
            case .puertos, .puertosRango:
                if case let .puertosRango(pedido) = orden {
                    if pedido?.fin == 50_000 {
                        error = ["codigo": "rango", "mensaje": "el final del rango no puede pasar de 45535"]
                    } else {
                        rango = pedido ?? RangoPuertos(inicio: 8810, fin: 8889)
                    }
                }
                datos = ["rango": ["inicio": rango.inicio, "fin": rango.fin], "rango_de_fabrica": ["inicio": 8810, "fin": 8889],
                         "programas": [["id": "mcode", "nombre": "MiniMax Code · OpenCode", "puerto": 8790, "de_fabrica": 8790, "pendiente": false],
                                       ["id": "omp", "nombre": "OMP", "puerto": mudado, "de_fabrica": 8792, "pendiente": pendiente],
                                       ["id": "gentle-shell", "nombre": "Gentle Shell", "puerto": 8794, "de_fabrica": 8794, "pendiente": false],
                                       ["id": "programar", "nombre": "Hermes", "puerto": 8796, "de_fabrica": 8796, "pendiente": false],
                                       ["id": "dsh", "nombre": "DeepSeek Harness", "puerto": 8798, "de_fabrica": 8798, "pendiente": false]],
                         "error": error ?? NSNull()] as [String: Any]
            default: throw DobleAlmacenError.sinRespuesta(orden)
            }
            return RespuestaRunner(orden: orden, codigoSalida: error == nil ? 0 : 1,
                                   datos: try JSONSerialization.data(withJSONObject: datos))
        }

        var ordenes: [OrdenBackend] { recibido.map(\.orden) }
        var entradas: [Data?] { recibido.map(\.entrada) }
    }

    // MARK: Órdenes

    @Test("Las órdenes se analizan solo en su forma exacta", arguments: [
        ["puertos", "--json"], ["puertos", "rango", "auto", "--json"], ["puertos", "rango", "9000", "9099", "--json"],
        ["red-local", "estado", "--json"], ["red-local", "abrir", "--json-stdin"], ["red-local", "cerrar", "--json"],
        ["red-local", "clave"],
    ])
    func ordenes(argv: [String]) throws { #expect(try #require(OrdenBackend(argv: argv)).argumentos == argv) }

    @Test("Lo que no es una de ellas no pasa", arguments: [
        ["puertos"], ["puertos", "rango", "9000", "--json"], ["puertos", "rango", "09000", "9099", "--json"],
        ["puertos", "rango", "-1", "9099", "--json"], ["red-local", "abrir", "--json"], ["red-local", "clave", "--json"],
    ])
    func rechazadas(argv: [String]) { #expect(OrdenBackend(argv: argv) == nil) }

    // MARK: Red local

    @Test("La primera vez se lee el aviso antes de abrir; cancelarlo no abre nada")
    func avisoPrimero() async {
        let backend = Backend(), almacen = AlmacenRedLocal(cliente: BackendCliente(ejecutor: backend))
        await almacen.cargar()
        #expect(!almacen.abierta)
        await almacen.alternar(true)
        #expect(almacen.avisoPendiente == Self.avisos["es"] && !almacen.abierta)
        almacen.cancelarAviso()
        #expect(almacen.avisoPendiente == nil)
        #expect(await backend.ordenes == [.redLocalEstado])
    }

    @Test("Se abre al aceptar, se cierra con un clic y la segunda vez no se vuelve a preguntar")
    func abrirYCerrar() async throws {
        let backend = Backend(), almacen = AlmacenRedLocal(cliente: BackendCliente(ejecutor: backend))
        await almacen.cargar()
        await almacen.alternar(true)
        await almacen.aceptarAviso()
        #expect(almacen.abierta && almacen.avisoPendiente == nil && almacen.fallo == nil)
        #expect(try JSONDecoder().decode([String: Bool].self, from: #require(await backend.entradas.last!)) == ["entendido": true])
        await almacen.alternar(false)
        #expect(!almacen.abierta)
        await almacen.alternar(true)
        #expect(almacen.abierta && almacen.avisoPendiente == nil)
        #expect(await backend.ordenes == [.redLocalEstado, .redLocalAbrir, .redLocalCerrar, .redLocalAbrir])
    }

    @Test("La clave solo se pide al copiarla y va marcada para que no se guarde en historiales")
    func copiarClave() async {
        let backend = Backend(), almacen = AlmacenRedLocal(cliente: BackendCliente(ejecutor: backend))
        let portapapeles = NSPasteboard(name: NSPasteboard.Name("brida-prueba-\(UUID().uuidString)"))
        defer { portapapeles.releaseGlobally() }
        await almacen.copiarClave(en: portapapeles)
        #expect(!almacen.claveCopiada && almacen.fallo != nil, "cerrada no hay clave")
        await almacen.cargar()
        await almacen.aceptarAviso()
        #expect(await !backend.ordenes.dropFirst().contains(.redLocalClave))
        await almacen.copiarClave(en: portapapeles)
        #expect(almacen.claveCopiada && portapapeles.string(forType: .string) == "clave-inventada")
        #expect(portapapeles.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) == true)
        await almacen.alternar(false)
        #expect(!almacen.claveCopiada)
    }

    // MARK: Puertos

    @Test("El rango se cambia, se dice por qué no vale otro y se vuelve al de fábrica")
    func rango() async {
        let backend = Backend(), almacen = AlmacenPuertos(cliente: BackendCliente(ejecutor: backend))
        await almacen.cargar()
        #expect(almacen.puertos?.rango == RangoPuertos(inicio: 8810, fin: 8889))
        for (inicio, fin) in [("", "9000"), ("9000", "8000"), ("x", "9000")] {
            #expect(await !almacen.cambiar(inicio: inicio, fin: fin) && almacen.avisoEsError)
        }
        #expect(await backend.ordenes == [.puertos])
        #expect(await almacen.cambiar(inicio: "9000", fin: " 9099 ") && !almacen.avisoEsError)
        #expect(almacen.puertos?.rango == RangoPuertos(inicio: 9000, fin: 9099))
        #expect(await !almacen.cambiar(inicio: "9000", fin: "50000"))
        #expect(almacen.aviso == "el final del rango no puede pasar de 45535")
        #expect(almacen.puertos?.rango == RangoPuertos(inicio: 9000, fin: 9099))
        await almacen.volverAlDeFabrica()
        #expect(almacen.puertos?.rango == almacen.puertos?.rangoDeFabrica)
    }

    @Test("Puertos limpia el aviso de error cuando una lectura posterior va bien")
    func cargaPosteriorBorraAvisoDeError() async {
        let almacen = AlmacenPuertos(cliente: BackendCliente(ejecutor: BackendPuertosFallaUnaVez()))
        await almacen.cargar()
        #expect(almacen.aviso != nil && almacen.avisoEsError)
        await almacen.cargar()
        #expect(almacen.puertos != nil)
        #expect(almacen.aviso == nil && !almacen.avisoEsError)
    }

    @Test("Se sabe qué programa sigue con el puerto anterior")
    func pendiente() async {
        let almacen = AlmacenPuertos(cliente: BackendCliente(ejecutor: Backend(mudado: 8930, pendiente: true)))
        await almacen.cargar()
        #expect(almacen.puertos?.programas.filter(\.pendiente).map(\.nombre) == ["OMP"])
    }

    // MARK: Capturas

    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_RED"]

    @Test("Capturas en los dos temas y los tres idiomas", .enabled(if: Self.ruta != nil))
    func capturar() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("red-\(UUID().uuidString)", isDirectory: true)
        for carpeta in [salida, temporal] { try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true) }
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for (idioma, codigo) in [(SeleccionIdiomaApp.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh-Hans")] {
            let entorno = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: temporal, ejecutor: Backend(idioma: codigo))
            func red() -> AlmacenRedLocal { AlmacenRedLocal(cliente: BackendCliente(ejecutor: Backend(idioma: codigo))) }
            let cerrada = red(), avisando = red(), abierta = red()
            for almacen in [cerrada, avisando, abierta] { await almacen.cargar() }
            await avisando.alternar(true)
            await abierta.aceptarAviso()
            let quietos = AlmacenPuertos(cliente: BackendCliente(ejecutor: Backend(idioma: codigo)))
            let atrasado = AlmacenPuertos(cliente: BackendCliente(ejecutor: Backend(idioma: codigo, mudado: 8930, pendiente: true)))
            await atrasado.cargar()
            let mudados = AlmacenPuertos(cliente: BackendCliente(ejecutor: Backend(idioma: codigo, mudado: 8930)))
            await quietos.cargar()
            _ = await mudados.cambiar(inicio: "9000", fin: "9099")
            for oscuro in [false, true] {
                let vista = entorno.raiz {
                    RejillaFilasIguales(minimo: Estilo.anchoPanelIdeal, espacio: Estilo.espacioTarjeta, maximoColumnas: 2) {
                        PuertosAjustesVista(almacen: quietos)
                        PuertosAjustesVista(almacen: mudados)
                        PuertosAjustesVista(almacen: atrasado)
                        RedLocalAjustesVista(almacen: cerrada)
                        RedLocalAjustesVista(almacen: avisando)
                        RedLocalAjustesVista(almacen: abierta)
                    }
                    .padding(Estilo.margenContenido).frame(maxHeight: .infinity, alignment: .top)
                }
                try await CapturasInterfazTests.fotografiar(
                    vista.environment(\.locale, entorno.idioma.locale), ancho: 1_100, alto: 1_060, oscuro: oscuro,
                    en: salida.appendingPathComponent("puertos-y-red-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
    }
}

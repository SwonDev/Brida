//
//  ComponentesTests.swift — contrato `componentes` y flujo del Estudio.
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Componentes automáticos del Estudio", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct ComponentesTests {
    private let modeloSDXL = "checkpoints/SDXL Lightning/DreamShaperXL_Turbo-Lightning.safetensors"

    @Test("Las salidas reales `componentes` conservan preparación por archivo, aceptación y estados terminales")
    func salidasRealesB29() throws {
        let preparada = try Fixture.decodificar(RespuestaComponentes.self, "componentes_preparado_real")
        #expect(preparada.estado == .preparado)
        #expect(preparada.modelo == modeloSDXL)
        #expect(preparada.clase == "SDXL")
        #expect(preparada.faltan.count == 2)
        #expect(preparada.planes.count == 2)
        #expect(preparada.planes.map(\.carpeta) == ["text_encoders", "vae"])
        #expect(preparada.planes.allSatisfy { $0.bytes > 0 && !$0.huella.isEmpty })
        #expect(preparada.confirmacion?.requerida == true)
        #expect(preparada.confirmacion?.confirmado == false)
        #expect(preparada.confirmacion?.huella?.hasPrefix("sha256:") == true)

        let aceptada = try Fixture.decodificar(RespuestaComponentes.self, "componentes_aceptado_real")
        #expect(aceptada.estado == .aceptado)
        #expect(aceptada.trabajos.map(\.jobId) == ["b29-job-text_encoders", "b29-job-vae"])
        #expect(aceptada.trabajos.allSatisfy { $0.error == .ninguno })

        let completa = try Fixture.decodificar(RespuestaComponentes.self, "componentes_completo_real")
        #expect(completa.estado == .completo)
        #expect(completa.faltan.isEmpty)
        #expect(completa.necesarios.count == 3)

        let sinPlantilla = try Fixture.decodificar(RespuestaComponentes.self, "componentes_sin_plantilla_real")
        #expect(sinPlantilla.estado == .sinPlantilla)
        #expect(sinPlantilla.clase == "FLUX.2 Klein 4B")
        #expect(sinPlantilla.modo == "diffusion_model")
        #expect(sinPlantilla.plantillas.isEmpty)
        #expect(sinPlantilla.motivo?.contains("no se descarga nada que no se pueda usar") == true)
    }

    @Test("La allowlist `componentes` exige JSON por stdin y fija un límite acotado")
    func allowlistB29() throws {
        let orden = try #require(OrdenBackend(argv: ["generar", "componentes", "--json-stdin"]))
        #expect(orden == .generarComponentes)
        #expect(orden.argumentos == ["generar", "componentes", "--json-stdin"])
        #expect(orden.usaStdinJSON)
        #expect(orden.limiteStdin == 16 * 1024)
        #expect(OrdenBackend(argv: ["generar", "componentes", "--json"]) == nil)
    }

    @Test("El cliente envía primero resolver y luego una sola confirmación agrupada")
    func clienteResolverYConfirmar() async throws {
        let registro = RegistroComponentesFalso()
        let cliente = BackendCliente(ejecutor: EjecutorComponentesFalso(registro: registro) { orden, stdin in
            let nombre = stdin.flatMap(objetoH40)?["grupo_id"] == nil
                ? "componentes_preparado_real"
                : "componentes_aceptado_real"
            guard orden == .generarComponentes else { throw DobleAlmacenError.sinRespuesta(orden) }
            return try respuestaH40(orden, nombre)
        })

        let preparada = try await cliente.resolverComponentes(
            modelo: modeloSDXL,
            plantilla: PlantillaGenerar(id: "sdxl-txt2img", version: 1))
        #expect(preparada.estado == .preparado)
        let huella = try #require(preparada.confirmacion?.huella)
        let firma = DatosFirmaBrida(fecha: "2026-11-25T00:00:00Z", nonce: "nonce-0001", valor: "firma-de-prueba")
        let aceptada = try await cliente.confirmarComponentes(
            grupoId: try #require(preparada.grupoId), huella: huella, firma: firma)
        #expect(aceptada.estado == .aceptado)

        let llamadas = registro.snapshot()
        #expect(llamadas.ordenes == [.generarComponentes, .generarComponentes])
        #expect(llamadas.stdin.count == 2)
        let datosResolver = try #require(llamadas.stdin.first)
        let resolver = try #require(objetoH40(datosResolver))
        #expect(resolver["version_contrato"] as? Int == 1)
        #expect(resolver["modelo"] as? String == modeloSDXL)
        #expect((resolver["plantilla"] as? [String: Any])?["id"] as? String == "sdxl-txt2img")
        #expect(resolver["confirmacion"] == nil)

        let datosConfirmacion = try #require(llamadas.stdin.last)
        let confirmacion = try #require(objetoH40(datosConfirmacion))
        #expect(confirmacion["grupo_id"] as? String == preparada.grupoId)
        let cuerpo = try #require(confirmacion["confirmacion"] as? [String: Any])
        #expect(cuerpo["requerida"] as? Bool == true)
        #expect(cuerpo["confirmado"] as? Bool == true)
        #expect(cuerpo["huella"] as? String == huella)
        #expect((cuerpo["firma"] as? [String: Any])?["nonce"] as? String == firma.nonce)
    }

    @Test("El Estudio sigue cada trabajo `plan ejecutar` y vuelve a marcar listo al resolver `componentes`")
    func descargaAgrupadaHastaListo() async throws {
        let registro = RegistroComponentesFalso()
        let avance = AvanceDescargaFalso()
        let terminado = try Self.respuestaEjecucionCompletada()
        let cliente = BackendCliente(ejecutor: EjecutorComponentesFalso(registro: registro) { orden, stdin in
            switch orden {
            case .generarComponentes:
                let entrada = stdin.flatMap(objetoH40) ?? [:]
                if entrada["grupo_id"] != nil {
                    return try respuestaH40(orden, "componentes_aceptado_real")
                }
                let fixture = avance.trabajosTerminados >= 2
                    ? "componentes_completo_real"
                    : "componentes_preparado_real"
                return try respuestaH40(orden, fixture)
            case .trabajoEstado:
                avance.registrarTrabajoTerminado()
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: terminado)
            default:
                throw DobleAlmacenError.sinRespuesta(orden)
            }
        })
        let galeria = FileManager.default.temporaryDirectory
            .appendingPathComponent("galeria-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: galeria) }
        let almacen = AlmacenEstudio(
            cliente: cliente,
            raizGaleria: galeria,
            firmador: FirmadorFalsoBrida())
        almacen.recursos = try Fixture.decodificar(RespuestaRecursosGenerar.self, "generar_recursos_real")
        almacen.carga = .listo
        almacen.prompt = "faro al atardecer"

        almacen.elegirModelo(modeloSDXL)
        await almacen.tareaComponentes?.value
        #expect(almacen.respuestaComponentes?.estado == .preparado)
        #expect(almacen.motivoBloqueo?.contains("Faltan componentes") == true)

        let huella = try #require(almacen.respuestaComponentes?.confirmacion?.huella)
        await almacen.confirmarDescargaComponentes(confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.generarComponentes.rawValue, huella: huella))
        await almacen.tareaComponentes?.value

        #expect(almacen.trabajosComponentes.count == 2)
        #expect(almacen.trabajosComponentes.allSatisfy { $0.estado == "completado" })
        #expect(almacen.trabajosComponentes.allSatisfy { $0.fraccion == 1 })
        #expect(almacen.respuestaComponentes?.estado == .completo)
        #expect(almacen.motivoBloqueo == nil)
        #expect(registro.snapshot().ordenes.filter { $0 == .generarComponentes }.count == 3)
        #expect(registro.snapshot().ordenes.filter {
            if case .trabajoEstado = $0 { return true }
            return false
        }.count == 2)
    }

    @Test("Modelo diffusion_model expone clase detectada y bloqueo por falta de plantilla")
    func detectaModeloSinPlantilla() throws {
        var objeto = try Fixture.objeto("generar_recursos_real")
        var recursos = try #require(objeto["recursos"] as? [[String: Any]])
        recursos.append([
            "id": "diffusion_models/flux2-klein.safetensors",
            "carpeta": "diffusion_models",
            "motor": "comfyui",
            "nombre": "FLUX.2 Klein",
            "archivo": "flux2-klein.safetensors",
            "bytes": 4_000_000_000,
            "plantillas": [],
            "verificado": true
        ])
        objeto["recursos"] = recursos

        let galeria = FileManager.default.temporaryDirectory
            .appendingPathComponent("galeria-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: galeria) }
        let almacen = AlmacenEstudio(raizGaleria: galeria, firmador: FirmadorFalsoBrida())
        almacen.recursos = try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Fixture.datos(objeto))
        almacen.modeloId = "diffusion_models/flux2-klein.safetensors"
        almacen.respuestaComponentes = try Fixture.decodificar(
            RespuestaComponentes.self, "componentes_sin_plantilla_real")

        #expect(almacen.modelo?.id == "diffusion_models/flux2-klein.safetensors")
        #expect(almacen.modelo?.motor == "comfyui")
        #expect(almacen.plantilla == nil)
        #expect(almacen.motivoBloqueo?.contains("FLUX.2 Klein 4B") == true)
        #expect(almacen.motivoBloqueo?.contains("Sin plantilla para generar") == true)
    }

    @Test("Cada «Detalles» de `componentes` anuncia su componente, cerrado y abierto",
          arguments: [
            (#"{"nombre":"ae.safetensors"}"#, "ae.safetensors", "ae.safetensors"),
            (#"{}"#, "componente sin nombre", "Componente sin nombre"),
            (#"{"nombre":"   "}"#, "componente sin nombre", "Componente sin nombre"),
          ])
    func detallesNombranComponente(json: String, anunciado: String, visible: String) async throws {
        let componente = try JSONDecoder().decode(ComponenteGeneracion.self, from: Data(json.utf8))
        let arbol = ArbolAccesible(FilaDetalleComponente(componente: componente, plan: nil, falta: true))
        defer { arbol.cerrar() }
        let boton = try await arbol.nodo("Detalles de \(anunciado)")
        #expect(arbol.textos.contains(visible))
        #expect(ArbolAccesible.valor(boton) == "cerrado")
        ArbolAccesible.pulsar(boton)
        let abierto = try await arbol.nodo("Ocultar detalles de \(anunciado)")
        #expect(ArbolAccesible.valor(abierto) == "abierto")
    }

    @Test("Un desplegable sin etiqueta propia sigue anunciando su rótulo visible",
          arguments: [(String?.none, "Ver más"), ("Ver menos", "Ver menos")])
    func desplegableSinEtiquetaPropia(tituloAbierto: String?, alAbrir: String) async throws {
        let arbol = ArbolAccesible(DesplegableBrida("Ver más", tituloAbierto: tituloAbierto) { Text("Contenido") })
        defer { arbol.cerrar() }
        let boton = try await arbol.nodo("Ver más")
        ArbolAccesible.pulsar(boton)
        let abierto = try await arbol.nodo(alAbrir, valor: "abierto")
        #expect(ArbolAccesible.valor(abierto) == "abierto")
    }

    private static func respuestaEjecucionCompletada() throws -> Data {
        var objeto = try Fixture.objeto("ejecucion_exito")
        objeto["estado"] = "completado"
        objeto["paso"] = "alta"
        if var archivos = objeto["archivos"] as? [[String: Any]], !archivos.isEmpty {
            archivos[0]["bytes_hechos"] = archivos[0]["bytes_total"]
            archivos[0]["sha256_verificado"] = true
            objeto["archivos"] = archivos
        }
        return try Fixture.datos(objeto)
    }
}

nonisolated private func respuestaH40(_ orden: OrdenBackend, _ fixture: String) throws -> RespuestaRunner {
    RespuestaRunner(orden: orden, codigoSalida: 0, datos: try Fixture.datos(fixture))
}

nonisolated private func objetoH40(_ datos: Data) -> [String: Any]? {
    try? JSONSerialization.jsonObject(with: datos) as? [String: Any]
}

nonisolated private final class RegistroComponentesFalso: @unchecked Sendable {
    private let bloqueo = NSLock()
    private var ordenes: [OrdenBackend] = []
    private var stdin: [Data] = []

    func registrar(_ orden: OrdenBackend, _ datos: Data?) {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        ordenes.append(orden)
        if let datos { stdin.append(datos) }
    }

    func snapshot() -> (ordenes: [OrdenBackend], stdin: [Data]) {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        return (ordenes, stdin)
    }
}

nonisolated private struct EjecutorComponentesFalso: EjecutorBackend, Sendable {
    let registro: RegistroComponentesFalso
    let responder: @Sendable (OrdenBackend, Data?) throws -> RespuestaRunner

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        registro.registrar(orden, jsonStdin)
        return try responder(orden, jsonStdin)
    }
}

nonisolated private final class AvanceDescargaFalso: @unchecked Sendable {
    private let bloqueo = NSLock()
    private var terminados = 0

    var trabajosTerminados: Int {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        return terminados
    }

    func registrarTrabajoTerminado() {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        terminados += 1
    }
}

/// Árbol de accesibilidad real de una vista SwiftUI, en una ventana fuera de pantalla.
/// SwiftUI solo lo construye si la app declara un cliente de accesibilidad activo.
@MainActor
final class ArbolAccesible {
    private let ventana: NSWindow
    private let raiz: NSView

    init(_ vista: some View, ancho: CGFloat = 360, alto: CGFloat = 240) {
        Self.declararCliente(true)
        raiz = NSHostingView(rootView: vista.frame(width: ancho, height: alto, alignment: .topLeading))
        ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: ancho, height: alto),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.appearance = NSAppearance(named: .aqua)
        ventana.contentView = raiz
        ventana.orderBack(nil)
        raiz.layoutSubtreeIfNeeded()
    }

    func cerrar() {
        ventana.close()
        Self.declararCliente(false)
    }

    func foto(en url: URL) throws {
        let mapa = try #require(raiz.bitmapImageRepForCachingDisplay(in: raiz.bounds))
        raiz.cacheDisplay(in: raiz.bounds, to: mapa)
        try #require(mapa.representation(using: .png, properties: [:])).write(to: url)
    }

    var textos: [String] {
        Self.descendientes(raiz).flatMap { [Self.texto($0, "accessibilityLabel"), Self.valor($0)] }.compactMap { $0 }
    }

    /// Espera a que SwiftUI publique el nodo con esa etiqueta (y ese valor, si se pide).
    func nodo(_ etiqueta: String, valor: String? = nil) async throws -> NSObject {
        let limite = ContinuousClock.now + .seconds(120)
        while ContinuousClock.now < limite {
            if let nodo = Self.descendientes(raiz).first(where: {
                Self.texto($0, "accessibilityLabel") == etiqueta && (valor == nil || Self.valor($0) == valor)
            }) { return nodo }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("No hay nodo accesible «\(etiqueta)»; se anuncian: \(textos)")
        throw CancellationError()
    }

    /// Los textos se anuncian por su valor; los controles y grupos, por su etiqueta.
    func nodosPorValor(_ valor: String) -> [NSObject] {
        Self.descendientes(raiz).filter { Self.valor($0) == valor }
    }

    func nodos(_ etiqueta: String) -> [NSObject] {
        Self.descendientes(raiz).filter { Self.texto($0, "accessibilityLabel") == etiqueta }
    }

    func esperar(_ motivo: String, _ condicion: () -> Bool) async throws {
        let limite = ContinuousClock.now + .seconds(120)
        while !condicion() {
            guard ContinuousClock.now < limite else {
                Issue.record("\(motivo); se anuncian: \(textos)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    static func valor(_ nodo: NSObject) -> String? { texto(nodo, "accessibilityValue") }

    static func pista(_ nodo: NSObject) -> String? { texto(nodo, "accessibilityHelp") }

    static func habilitado(_ nodo: NSObject) -> Bool { nodo.value(forKey: "accessibilityEnabled") as? Bool ?? false }

    static func acciones(_ nodo: NSObject) -> [String] {
        (nodo.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []).map(\.name)
    }

    static func pulsar(_ nodo: NSObject) {
        _ = nodo.perform(NSSelectorFromString("accessibilityPerformPress"))
    }

    private static func texto(_ nodo: NSObject, _ clave: String) -> String? {
        nodo.responds(to: NSSelectorFromString(clave)) ? nodo.value(forKey: clave) as? String : nil
    }

    private static func descendientes(_ nodo: NSObject) -> [NSObject] {
        let selector = NSSelectorFromString("accessibilityChildren")
        let hijos = nodo.responds(to: selector) ? nodo.value(forKey: "accessibilityChildren") as? [NSObject] : nil
        return [nodo] + (hijos ?? []).flatMap(descendientes)
    }

    private static func declararCliente(_ activo: Bool) {
        ClienteAccesibilidadPrueba.declarar(activo)
    }
}

/// Cuenta común de pruebas que necesitan el árbol de accesibilidad de AppKit:
/// el ajuste es de toda la aplicación y solo se apaga cuando lo suelta la última.
@MainActor
enum ClienteAccesibilidadPrueba {
    private static var clientes = 0

    static func declarar(_ activo: Bool) {
        clientes += activo ? 1 : -1
        guard clientes == (activo ? 1 : 0) else { return }
        _ = NSApplication.shared.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"),
                                         with: NSNumber(value: activo), with: "AXEnhancedUserInterface")
    }
}

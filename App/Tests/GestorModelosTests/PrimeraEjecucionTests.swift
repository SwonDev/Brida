//
//  PrimeraEjecucionTests.swift — contrato del asistente de primera ejecución
//
//  Decodifica las respuestas con la forma real del backend y comprueba las reglas puras del
//  plan de raíces: validación previa, biblioteca derivada, impacto y fusión de «Revisar».
//  No abre ventana ni consulta el backend.
//

import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Asistente de primera ejecución", .estadoDePruebaPropio)
@MainActor
struct PrimeraEjecucionTests {
    private static let detectarJSON = """
    {"version_contrato": 1, "estado": "ok", "comprobaciones": ["mac", "raices", "disco"],
     "mac": {"modelo": "Mac15,14", "chip": "Apple M3 Ultra", "ram_gib": 512.0, "macos": "27.2"},
     "raices": {"origen": "predeterminado", "error": null,
       "actuales": [{"clave": "nvme", "ruta": "/Users/x/AI", "existe": true, "montado": true,
                     "volumen": null, "libre_gib": 120.5, "total_gib": 900.0, "escribible": true}],
       "propuesta": [{"clave": "nvme", "ruta": "/Volumes/Externo/AI", "existe": true, "montado": true,
                      "volumen": "/Volumes/Externo", "libre_gib": 800.0, "total_gib": 1000.0, "escribible": true}],
       "volumenes": ["/Volumes/Externo/AI"], "aviso_espacio_gib": 20},
     "disco": {"libre_gib": 120.5, "total_gib": 900.0, "escribible": true}}
    """

    private static let guardarErrorJSON = """
    {"version_contrato": 1, "estado": "error",
     "error": {"codigo": "volumen_no_montado",
               "mensaje": "el volumen /Volumes/Externo no está montado: conéctalo. No se ha guardado nada."}}
    """

    private func raiz(_ clave: String, _ ruta: String, montado: Bool = true, volumen: String? = nil) -> RaizPrimeraEjecucion {
        let json = """
        {"clave": "\(clave)", "ruta": "\(ruta)", "existe": true, "montado": \(montado),
         "volumen": \(volumen.map { "\"\($0)\"" } ?? "null"), "libre_gib": 10, "total_gib": 100, "escribible": true}
        """
        return try! JSONDecoder().decode(RaizPrimeraEjecucion.self, from: Data(json.utf8))
    }

    /// Raíces de una biblioteca en un volumen externo, tal como las devuelve el backend al elegirla.
    private func planExterno() -> PlanRaicesPrimeraEjecucion {
        PlanRaicesPrimeraEjecucion(rutas: [
            "nvme": "/Volumes/Externo/AI",
            "hf_hub": "/Volumes/Externo/AI/huggingface/hub",
            "runtimes": "/Users/x/AI/runtimes",
            "generaciones": "/Volumes/Externo/AI/generaciones",
            "estado": "/Users/x/.local/state/modelos-motores",
        ])
    }

    private func planValido() -> PlanRaicesPrimeraEjecucion {
        PlanRaicesPrimeraEjecucion(rutas: [
            "nvme": "/Volumes/Externo/AI",
            "hf_hub": "/Volumes/Externo/AI/huggingface/hub",
            "runtimes": "/Users/x/AI/runtimes",
            "generaciones": "/Volumes/Externo/AI/generaciones",
            "estado": "/Users/x/.local/state/modelos-motores",
        ])
    }

    @Test("La detección decodifica las claves snake_case del backend")
    func decodificaDeteccion() throws {
        let respuesta = try JSONDecoder().decode(RespuestaDetectarPrimeraEjecucion.self,
                                                 from: Data(Self.detectarJSON.utf8))
        #expect(respuesta.estado == "ok")
        #expect(respuesta.mac?.chip == "Apple M3 Ultra")
        #expect(respuesta.mac?.ramGib == 512.0)
        #expect(respuesta.raices?.avisoEspacioGib == 20)
        #expect(respuesta.raices?.propuesta.first?.volumen == "/Volumes/Externo")
        #expect(respuesta.disco?.libreGib == 120.5)
        #expect(respuesta.motores == nil, "Solo llega lo que se pidió")
    }

    @Test("Runner real intercambia detección y guardado con el CLI del borrador",
          .enabled(if: ProcessInfo.processInfo.environment["R505_BACKEND_LAUNCHER"] != nil))
    func runnerContraCliReal() async throws {
        let lanzador = try #require(ProcessInfo.processInfo.environment["R505_BACKEND_LAUNCHER"])
        let tmp = try #require(ProcessInfo.processInfo.environment["BRIDA_TMP"])
        #expect(!tmp.isEmpty)
        #expect(FileManager.default.isExecutableFile(atPath: lanzador))
        guard !tmp.isEmpty, FileManager.default.isExecutableFile(atPath: lanzador) else { return }
        let raiz = URL(fileURLWithPath: tmp, isDirectory: true)
            .appendingPathComponent("r505-runner-\(UUID().uuidString)", isDirectory: true)
        let home = raiz.appendingPathComponent("home", isDirectory: true)
        let temporal = raiz.appendingPathComponent("tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: temporal, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }

        let runner = BackendProcessRunner(configuracion: .init(
            binario: URL(fileURLWithPath: lanzador),
            entornoBase: ["HOME": home.path, "TMPDIR": temporal.path],
            limiteTiempo: .seconds(60), limiteBytesSalida: 64 * 1024,
            raizTrabajo: temporal))
        let cliente = BackendCliente(ejecutor: runner)
        let deteccion = try await cliente.detectarPrimeraEjecucion(
            [.raices, .disco], biblioteca: "/Volumes/Simulado/AI")
        #expect(deteccion.estado == "ok")
        #expect(deteccion.error == nil)
        #expect(deteccion.raices?.propuesta.first(where: { $0.clave == "nvme" })?.ruta == "/Volumes/Simulado/AI")
        #expect(deteccion.disco?.totalGib != nil)

        let plan = PlanRaicesPrimeraEjecucion(propuesta: deteccion.raices?.propuesta ?? [])
        let guardado = try await cliente.guardarPrimeraEjecucion(plan)
        #expect(guardado.estado == "ok")
        #expect(guardado.error == nil)
        let configuracion = try #require(guardado.guardado)
        #expect(FileManager.default.fileExists(atPath: configuracion))
        let permisos = try FileManager.default.attributesOfItem(atPath: configuracion)[.posixPermissions] as? NSNumber
        #expect(permisos?.intValue == 0o600)
        let rutasGuardadas = try #require(guardado.raices)

        let configurada = try await cliente.detectarPrimeraEjecucion([.raices])
        #expect(configurada.estado == "ok")
        #expect(configurada.error == nil)
        #expect(configurada.raices?.origen == "configuracion")

        // Configuración guardada con un volumen ausente: el proceso arranca, detecta y falla
        // cerrado solo al guardar; el archivo no cambia.
        let ausente = "/Volumes/brida-r505-no-montado"
        var desmontada = rutasGuardadas
        desmontada["nvme"] = ausente + "/AI"
        desmontada["hf_hub"] = ausente + "/AI/huggingface/hub"
        desmontada["generaciones"] = ausente + "/AI/generaciones"
        let datos = try JSONEncoder().encode(desmontada)
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: configuracion).deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try datos.write(to: URL(fileURLWithPath: configuracion))
        let antes = try Data(contentsOf: URL(fileURLWithPath: configuracion))

        let completa = try await cliente.detectarPrimeraEjecucion(
            [.mac, .disco, .raices, .motores, .modelos])
        #expect(completa.estado == "ok")
        #expect(completa.error == nil)
        #expect(completa.raices?.error == nil)
        #expect(completa.mac?.modelo != nil)
        let nvme = try #require(completa.raices?.actuales.first { $0.clave == "nvme" })
        #expect(nvme.montado == false)
        #expect(nvme.volumen == ausente)

        // El plan que representa la configuración guardada (no la propuesta de otro volumen).
        let actualesDesmontadas = try #require(completa.raices?.actuales)
        let planDesmontado = PlanRaicesPrimeraEjecucion(propuesta: actualesDesmontadas)
        #expect(!planDesmontado.problemas(volumenesNoMontados: [ausente]).isEmpty)
        let rechazo = try await cliente.guardarPrimeraEjecucion(planDesmontado)
        #expect(rechazo.estado == "error")
        #expect(rechazo.error?.codigo == "volumen_no_montado")
        #expect(rechazo.error?.mensaje.contains(ausente) == true)
        #expect(rechazo.error?.mensaje.contains("No se ha guardado nada") == true)
        #expect(try Data(contentsOf: URL(fileURLWithPath: configuracion)) == antes)

        // Una biblioteca en el disco del sistema se rechaza y tampoco toca el archivo.
        var interna = rutasGuardadas
        interna["nvme"] = "/Users/prueba/AI"
        interna["hf_hub"] = "/Users/prueba/AI/huggingface/hub"
        interna["generaciones"] = "/Users/prueba/AI/generaciones"
        let rechazoInterno = try await cliente.guardarPrimeraEjecucion(
            PlanRaicesPrimeraEjecucion(rutas: interna))
        #expect(rechazoInterno.estado == "error")
        #expect(rechazoInterno.error?.codigo == "biblioteca")
        #expect(rechazoInterno.error?.mensaje.contains("disco del Mac") == true)
        #expect(try Data(contentsOf: URL(fileURLWithPath: configuracion)) == antes)
    }

    @Test("Un error de guardado lleva el código y el mensaje accionable")
    func decodificaErrorDeGuardado() throws {
        let respuesta = try JSONDecoder().decode(RespuestaGuardarPrimeraEjecucion.self,
                                                 from: Data(Self.guardarErrorJSON.utf8))
        #expect(respuesta.estado == "error")
        #expect(respuesta.error?.codigo == "volumen_no_montado")
        #expect(respuesta.error?.mensaje.contains("No se ha guardado nada") == true)
        #expect(respuesta.guardado == nil)
    }

    @Test("Un plan válido no tiene problemas")
    func planValidoSinProblemas() {
        #expect(planValido().problemas(volumenesNoMontados: []).isEmpty)
    }

    @Test("La biblioteca puede estar en este Mac; en la raíz de un disco o sin elegir, no", arguments: [
        ("/Users/x/Brida/AI", true), ("/Users/x/../y/AI", false), ("/AI", false), ("", false), ("/Volumes/Externo", false),
    ])
    func bibliotecaEnEsteMac(ruta: String, valida: Bool) {
        var plan = planValido()
        plan.rutas["nvme"] = ruta
        #expect(plan.problemas(volumenesNoMontados: []).isEmpty == valida)
    }

    @Test("Una ruta vacía, relativa o con «..» impide guardar y se explica")
    func rutasInvalidasSeExplican() {
        var plan = planValido()
        plan.rutas["runtimes"] = "   "
        plan.rutas["estado"] = "relativa/estado"
        plan.rutas["generaciones"] = "/Users/x/../otro"
        let motivos = plan.problemas(volumenesNoMontados: [])
        #expect(motivos.count == 3)
        #expect(motivos.contains { $0.contains("carpeta de motores") && $0.contains("Falta") })
        #expect(motivos.contains { $0.contains("carpeta de estado") && $0.contains("completa") })
        #expect(motivos.contains { $0.contains("carpeta de generaciones") && $0.contains("..") })
        #expect(!motivos.contains { $0.contains("runtimes") || $0.contains("hf_hub") })
    }

    @Test("Una raíz dentro de un volumen no montado falla cerrado antes de la llamada")
    func volumenNoMontadoBloquea() {
        let plan = planExterno()
        let motivos = plan.problemas(volumenesNoMontados: ["/Volumes/Externo"])
        #expect(motivos.count == 1, "nvme, hf_hub y generaciones comparten volumen: un solo aviso")
        #expect(motivos[0].contains("/Volumes/Externo") && motivos[0].contains("no está conectado"))
    }

    @Test("La propuesta de una biblioteca elegida la deriva el backend y conserva runtimes y estado")
    func propuestaDeBibliotecaElegida() throws {
        let json = """
        {"estado": "ok", "raices": {"origen": "configuracion", "error": null, "actuales": [],
          "propuesta": [
            {"clave": "nvme", "ruta": "/Volumes/Externo/AI", "existe": false, "montado": true, "volumen": "/Volumes/Externo", "libre_gib": 1, "total_gib": 2, "escribible": true},
            {"clave": "hf_hub", "ruta": "/Volumes/Externo/AI/huggingface/hub", "existe": false, "montado": true, "volumen": "/Volumes/Externo", "libre_gib": 1, "total_gib": 2, "escribible": true},
            {"clave": "runtimes", "ruta": "/Users/x/AI/runtimes", "existe": false, "montado": true, "volumen": null, "libre_gib": 1, "total_gib": 2, "escribible": true},
            {"clave": "generaciones", "ruta": "/Volumes/Externo/AI/generaciones", "existe": false, "montado": true, "volumen": "/Volumes/Externo", "libre_gib": 1, "total_gib": 2, "escribible": true},
            {"clave": "estado", "ruta": "/Users/x/.local/state/modelos-motores", "existe": false, "montado": true, "volumen": null, "libre_gib": 1, "total_gib": 2, "escribible": true}],
          "preseleccion": "elegida", "volumenes": ["/Volumes/Externo/AI"], "aviso_espacio_gib": 20}}
        """
        let respuesta = try JSONDecoder().decode(RespuestaDetectarPrimeraEjecucion.self, from: Data(json.utf8))
        #expect(respuesta.raices?.preseleccion == "elegida")
        let plan = PlanRaicesPrimeraEjecucion(propuesta: respuesta.raices?.propuesta ?? [])
        #expect(plan.rutas["nvme"] == "/Volumes/Externo/AI")
        #expect(plan.rutas["hf_hub"] == "/Volumes/Externo/AI/huggingface/hub")
        #expect(plan.rutas["runtimes"] == "/Users/x/AI/runtimes")
        #expect(plan.rutas["estado"] == "/Users/x/.local/state/modelos-motores")
    }

    @Test("El impacto lista solo las raíces que cambian")
    func impactoSoloCambios() {
        let plan = planExterno()
        let actuales = [raiz("nvme", "/Users/x/AI"),
                        raiz("hf_hub", "/Users/x/AI/huggingface/hub"),
                        raiz("runtimes", "/Users/x/AI/runtimes"),
                        raiz("generaciones", "/Users/x/AI/generaciones"),
                        raiz("estado", "/Users/x/.local/state/modelos-motores")]
        let cambios = plan.cambios(frente: actuales)
        #expect(cambios.map(\.clave) == ["nvme", "hf_hub", "generaciones"])
        #expect(cambios.first?.anterior == "/Users/x/AI")
        #expect(cambios.first?.nueva == "/Volumes/Externo/AI")
    }

    @Test("«Revisar» con pocas comprobaciones conserva lo que no se repitió")
    func revisarParcialConservaRestos() throws {
        let completa = try JSONDecoder().decode(RespuestaDetectarPrimeraEjecucion.self,
                                                from: Data(Self.detectarJSON.utf8))
        let solo = """
        {"estado": "ok", "disco": {"libre_gib": 5.0, "total_gib": 900.0, "escribible": false}}
        """
        let parcial = try JSONDecoder().decode(RespuestaDetectarPrimeraEjecucion.self, from: Data(solo.utf8))
        let fusionada = completa.combinando(con: parcial)
        #expect(fusionada.disco?.libreGib == 5.0, "lo nuevo gana")
        #expect(fusionada.mac?.chip == "Apple M3 Ultra", "lo que no llegó se conserva")
        #expect(fusionada.raices?.avisoEspacioGib == 20)
    }

    // MARK: - Interfaz y vía real

    private static let deteccionCompletaJSON = """
    {"version_contrato": 1, "estado": "ok", "error": null,
     "comprobaciones": ["mac", "disco", "raices", "motores", "modelos"],
     "mac": {"modelo": "Mac17,14", "chip": "Apple M5 Max", "ram_gib": 128.0, "macos": "27.2.1"},
     "raices": {"origen": "configuracion", "error": null, "preseleccion": "actual",
       "actuales": [
         {"clave": "nvme", "ruta": "/Volumes/Externo/AI", "existe": true, "montado": true, "volumen": "/Volumes/Externo", "libre_gib": 812.4, "total_gib": 1907.5, "escribible": true},
         {"clave": "hf_hub", "ruta": "/Volumes/Externo/AI/huggingface/hub", "existe": true, "montado": true, "volumen": "/Volumes/Externo", "libre_gib": 812.4, "total_gib": 1907.5, "escribible": true},
         {"clave": "runtimes", "ruta": "/Users/x/AI/runtimes", "existe": true, "montado": true, "volumen": null, "libre_gib": 120.5, "total_gib": 900.0, "escribible": true},
         {"clave": "generaciones", "ruta": "/Volumes/Externo/AI/generaciones", "existe": true, "montado": true, "volumen": "/Volumes/Externo", "libre_gib": 812.4, "total_gib": 1907.5, "escribible": true},
         {"clave": "estado", "ruta": "/Users/x/.local/state/modelos-motores", "existe": true, "montado": true, "volumen": null, "libre_gib": 120.5, "total_gib": 900.0, "escribible": true}],
       "propuesta": [
         {"clave": "nvme", "ruta": "/Volumes/Externo/AI", "existe": true, "montado": true, "volumen": "/Volumes/Externo", "libre_gib": 812.4, "total_gib": 1907.5, "escribible": true},
         {"clave": "hf_hub", "ruta": "/Volumes/Externo/AI/huggingface/hub", "existe": true, "montado": true, "volumen": "/Volumes/Externo", "libre_gib": 812.4, "total_gib": 1907.5, "escribible": true},
         {"clave": "runtimes", "ruta": "/Users/x/AI/runtimes", "existe": true, "montado": true, "volumen": null, "libre_gib": 120.5, "total_gib": 900.0, "escribible": true},
         {"clave": "generaciones", "ruta": "/Volumes/Externo/AI/generaciones", "existe": true, "montado": true, "volumen": "/Volumes/Externo", "libre_gib": 812.4, "total_gib": 1907.5, "escribible": true},
         {"clave": "estado", "ruta": "/Users/x/.local/state/modelos-motores", "existe": true, "montado": true, "volumen": null, "libre_gib": 120.5, "total_gib": 900.0, "escribible": true}],
       "volumenes": ["/Volumes/Externo/AI"], "aviso_espacio_gib": 20},
     "disco": {"libre_gib": 812.4, "total_gib": 1907.5, "escribible": true},
     "motores": [{"ident": "llamacpp", "nombre": "llama.cpp", "instalado": true},
                 {"ident": "mlx", "nombre": "MLX", "instalado": false}],
     "modelos": {"repositorios": 93, "carpeta": "/Volumes/Externo/AI/huggingface/hub"}}
    """

    @Test("Sin ningún disco conectado se ofrece este Mac, y protegido no")
    func candidatasConEsteMac() {
        let casa = URL(fileURLWithPath: "/Users/x")
        func candidatas(_ volumenes: [String], protegido: Bool = false) -> [String] {
            BibliotecaPrimeraEjecucion.candidatas(volumenes: volumenes, actual: nil, carpetaPersonal: casa,
                                                  protegerDiscoInterno: protegido)
        }
        #expect(candidatas([]) == ["/Users/x/Brida/AI"])
        #expect(candidatas(["/Volumes/Externo/AI"]) == ["/Volumes/Externo/AI", "/Users/x/Brida/AI"])
        #expect(candidatas([], protegido: true).isEmpty)
        #expect(candidatas(["/Volumes/Externo/AI"], protegido: true) == ["/Volumes/Externo/AI"])
    }

    @Test("Quien guarda los modelos en el disco del Mac puede seguir así")
    func bibliotecaGuardadaEnEsteMac() async throws {
        let interna = Self.deteccionCompletaJSON
            .replacingOccurrences(of: "/Volumes/Externo/AI", with: "/Users/x/Mis modelos")
            .replacingOccurrences(of: "\"volumen\": \"/Volumes/Externo\"", with: "\"volumen\": null")
        let almacen = AlmacenPrimeraEjecucion(cliente: BackendCliente(ejecutor: EjecutorFijo(datos: Data(interna.utf8))),
                                              protegerDiscoInterno: false)
        await almacen.revisar()
        #expect(almacen.problemas.isEmpty && almacen.puedeGuardar && almacen.cambios.isEmpty)
        let actual = almacen.detectado?.raices?.actuales.first { $0.clave == "nvme" }
        #expect(BibliotecaPrimeraEjecucion.candidatas(volumenes: [], actual: actual, carpetaPersonal: URL(fileURLWithPath: "/Users/x"),
                                                      protegerDiscoInterno: false) == ["/Users/x/Mis modelos", "/Users/x/Brida/AI"])
    }

    @Test("El pie con Guardar cabe en la ventana mínima sin desplazar la hoja")
    func pieVisibleEnVentanaMinima() async throws {
        let ejecutor = EjecutorFijo(datos: Data(Self.deteccionCompletaJSON.utf8))
        let almacen = AlmacenPrimeraEjecucion(cliente: BackendCliente(ejecutor: ejecutor))
        await almacen.revisar()
        #expect(almacen.plan != nil)
        #expect(almacen.problemas.isEmpty)
        let medida = try MedidorBrida.medir(VistaAsistentePrimeraEjecucion(almacen: almacen),
                                            ancho: 680, alto: 1400)
        // Ventana mínima 600: la capa deja 0,86·600 = 516 y su marco añade 48 de relleno.
        #expect(medida.height <= 468,
                "la hoja mide \(medida.height); el pie quedaría fuera de la ventana")
    }

    @Test("El almacén real guarda y falla cerrado al desmontarse el volumen",
          .enabled(if: ProcessInfo.processInfo.environment["R505_BACKEND_LAUNCHER"] != nil))
    func almacenContraCliReal() async throws {
        let lanzador = try #require(ProcessInfo.processInfo.environment["R505_BACKEND_LAUNCHER"])
        let tmp = try #require(ProcessInfo.processInfo.environment["BRIDA_TMP"])
        #expect(!tmp.isEmpty)
        #expect(FileManager.default.isExecutableFile(atPath: lanzador))
        guard !tmp.isEmpty, FileManager.default.isExecutableFile(atPath: lanzador) else { return }
        let raiz = URL(fileURLWithPath: tmp, isDirectory: true)
            .appendingPathComponent("r505-almacen-\(UUID().uuidString)", isDirectory: true)
        let home = raiz.appendingPathComponent("home", isDirectory: true)
        let temporal = raiz.appendingPathComponent("tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: temporal, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let runner = BackendProcessRunner(configuracion: .init(
            binario: URL(fileURLWithPath: lanzador),
            entornoBase: ["HOME": home.path, "TMPDIR": temporal.path],
            limiteTiempo: .seconds(60), limiteBytesSalida: 64 * 1024,
            raizTrabajo: temporal))

        let almacen = AlmacenPrimeraEjecucion(cliente: BackendCliente(ejecutor: runner))
        await almacen.revisar()
        #expect(almacen.detectado?.estado == "ok")
        #expect(almacen.plan != nil)
        await almacen.elegirBiblioteca("/Volumes/Simulado/AI")
        #expect(almacen.plan?.rutas["nvme"] == "/Volumes/Simulado/AI")
        #expect(almacen.puedeGuardar)
        await almacen.guardar()
        if case .guardado = almacen.fase {} else {
            Issue.record("el guardado real no terminó en «Biblioteca guardada»: \(almacen.fase)")
        }
        let config = home.appendingPathComponent(".config/brida/raices.json")
        #expect(FileManager.default.fileExists(atPath: config.path))
        let permisos = try FileManager.default.attributesOfItem(atPath: config.path)[.posixPermissions] as? NSNumber
        #expect(permisos?.intValue == 0o600)
        let guardadas = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: config))

        // Se guarda una configuración con el volumen ausente y se abre un almacén nuevo,
        // como al volver a la app: detecta, avisa y no permite guardar.
        let ausente = "/Volumes/brida-r505-no-montado"
        var desmontada = guardadas
        desmontada["nvme"] = ausente + "/AI"
        desmontada["hf_hub"] = ausente + "/AI/huggingface/hub"
        desmontada["generaciones"] = ausente + "/AI/generaciones"
        try JSONEncoder().encode(desmontada).write(to: config)
        let antes = try Data(contentsOf: config)

        let reabierto = AlmacenPrimeraEjecucion(cliente: BackendCliente(ejecutor: runner))
        await reabierto.revisar()
        #expect(reabierto.detectado?.estado == "ok")
        // La biblioteca guardada se conserva aunque su volumen no esté: aviso y bloqueo, sin elegir nada.
        #expect(reabierto.plan?.rutas["nvme"] == ausente + "/AI")
        #expect(reabierto.volumenesGuardadosNoMontados.contains(ausente))
        #expect(reabierto.volumenesNoMontadosDelPlan.contains(ausente))
        #expect(reabierto.problemas.contains { $0.contains(ausente) && $0.contains("no está conectado") })
        #expect(!reabierto.puedeGuardar)
        await reabierto.guardar()
        #expect(try Data(contentsOf: config) == antes, "Guardar bloqueado no puede escribir")
    }

    @Test("Una biblioteca guardada sin montar bloquea Guardar aunque haya otro volumen conectado")
    func bibliotecaGuardadaDesmontadaBloquea() async throws {
        let ausente = "/Volumes/Ausente"
        let json = """
        {"estado": "ok", "error": null,
         "raices": {"origen": "configuracion", "error": null, "preseleccion": "actual",
           "actuales": [
             {"clave": "nvme", "ruta": "\(ausente)/AI", "existe": false, "montado": false, "volumen": "\(ausente)", "libre_gib": null, "total_gib": null, "escribible": false},
             {"clave": "hf_hub", "ruta": "\(ausente)/AI/hub", "existe": false, "montado": false, "volumen": "\(ausente)", "libre_gib": null, "total_gib": null, "escribible": false},
             {"clave": "runtimes", "ruta": "/Users/x/AI/runtimes", "existe": true, "montado": true, "volumen": null, "libre_gib": 1, "total_gib": 2, "escribible": true},
             {"clave": "generaciones", "ruta": "\(ausente)/AI/generaciones", "existe": false, "montado": false, "volumen": "\(ausente)", "libre_gib": null, "total_gib": null, "escribible": false},
             {"clave": "estado", "ruta": "/Users/x/.local/state/modelos-motores", "existe": true, "montado": true, "volumen": null, "libre_gib": 1, "total_gib": 2, "escribible": true}],
           "propuesta": [
             {"clave": "nvme", "ruta": "\(ausente)/AI", "existe": false, "montado": false, "volumen": "\(ausente)", "libre_gib": null, "total_gib": null, "escribible": false},
             {"clave": "hf_hub", "ruta": "\(ausente)/AI/hub", "existe": false, "montado": false, "volumen": "\(ausente)", "libre_gib": null, "total_gib": null, "escribible": false},
             {"clave": "runtimes", "ruta": "/Users/x/AI/runtimes", "existe": true, "montado": true, "volumen": null, "libre_gib": 1, "total_gib": 2, "escribible": true},
             {"clave": "generaciones", "ruta": "\(ausente)/AI/generaciones", "existe": false, "montado": false, "volumen": "\(ausente)", "libre_gib": null, "total_gib": null, "escribible": false},
             {"clave": "estado", "ruta": "/Users/x/.local/state/modelos-motores", "existe": true, "montado": true, "volumen": null, "libre_gib": 1, "total_gib": 2, "escribible": true}],
           "volumenes": ["/Volumes/Simulado/AI"], "aviso_espacio_gib": 20},
         "disco": {"libre_gib": null, "total_gib": null, "escribible": false}}
        """
        let almacen = AlmacenPrimeraEjecucion(
            cliente: BackendCliente(ejecutor: EjecutorFijo(datos: Data(json.utf8))))
        await almacen.revisar()
        #expect(almacen.detectado?.estado == "ok")
        #expect(almacen.volumenesGuardadosNoMontados == [ausente])
        #expect(almacen.plan?.rutas["nvme"] == ausente + "/AI")
        #expect(almacen.problemas.contains { $0.contains(ausente) && $0.contains("no está conectado") })
        #expect(!almacen.puedeGuardar)
    }

    @Test("Dos selecciones rápidas: gana la última elegida, no la respuesta más lenta")
    func dosSeleccionesGanaLaUltima() async throws {
        let ejecutor = EjecutorPorBiblioteca()
        let almacen = AlmacenPrimeraEjecucion(cliente: BackendCliente(ejecutor: ejecutor))
        // El orden de arranque de `async let` no está garantizado: la primera elección se lanza
        // y se espera a que esté en curso antes de emitir la segunda («última elegida»).
        let lenta = Task { await almacen.elegirBiblioteca("/Volumes/Lento/AI") }
        while almacen.fase != .revisando { await Task.yield() }
        let rapida = Task { await almacen.elegirBiblioteca("/Volumes/Rapido/AI") }
        _ = await (lenta.value, rapida.value)
        #expect(almacen.plan?.rutas["nvme"] == "/Volumes/Rapido/AI")
        #expect(almacen.fase == .lista)
    }

    @Test("Al guardar la biblioteca avisa a la app para que relea dónde está el almacén")
    func guardarAvisaDelCambioDeAlmacen() async {
        let almacen = AlmacenPrimeraEjecucion(
            cliente: BackendCliente(ejecutor: EjecutorQueGuarda(deteccion: Data(Self.deteccionCompletaJSON.utf8))))
        await almacen.revisar()
        await confirmation(expectedCount: 1...) { avisado in
            let testigo = NotificationCenter.default.addObserver(
                forName: BaseSegunTroncal.configuracionCambio, object: nil, queue: nil) { _ in avisado() }
            defer { NotificationCenter.default.removeObserver(testigo) }
            await almacen.guardar()
        }
        #expect(almacen.fase == .guardado("/Users/persona/.config/brida/raices.json"))
    }

    @Test("Con el disco del Mac protegido, el aviso sale en el idioma de la app y no con el texto del backend")
    func avisoDeDiscoProtegido() async {
        let rechazo = #"{"estado": "error", "error": {"codigo": "disco_interno_protegido", "mensaje": "texto del backend"}}"#
        let almacen = AlmacenPrimeraEjecucion(cliente: BackendCliente(
            ejecutor: EjecutorQueGuarda(deteccion: Data(Self.deteccionCompletaJSON.utf8), guardado: rechazo)))
        await almacen.revisar()
        await almacen.guardar()
        #expect(almacen.fase == .error(TextosZona02c.t("cambio.fallo-protegido")))
    }

    @Test("Al guardar otra biblioteca se relanzan los gestores que siguen con la anterior")
    func guardarPoneAlDiaLosGestores() async {
        let ejecutor = EjecutorGuardado()
        let almacen = AlmacenPrimeraEjecucion(cliente: BackendCliente(ejecutor: ejecutor))
        await almacen.revisar()
        await almacen.guardar()
        #expect(almacen.fase == .guardado("/config/raices.json"))
        #expect(await ejecutor.ordenes.suffix(2) == [.primeraEjecucionDetectar, .agentesAsegurar])
    }

    @Test("Mientras revisa, Guardar queda desactivado")
    func guardarDesactivadoMientrasRevisa() async throws {
        let ejecutor = EjecutorLento(datos: Data(Self.deteccionCompletaJSON.utf8),
                                     retraso: 400_000_000)
        let almacen = AlmacenPrimeraEjecucion(cliente: BackendCliente(ejecutor: ejecutor))
        await almacen.revisar()
        #expect(almacen.plan != nil)
        #expect(almacen.puedeGuardar)
        let revision = Task { await almacen.revisar() }
        _ = await esperarConPlazo(cada: .milliseconds(5)) { almacen.fase == .revisando }
        #expect(almacen.fase == .revisando)
        #expect(almacen.plan != nil)
        #expect(!almacen.puedeGuardar)
        await revision.value
        #expect(almacen.fase == .lista)
    }
}

/// Ejecutor de pruebas: devuelve la misma detección para «Revisar» y «Elegir biblioteca».
private struct EjecutorFijo: EjecutorBackend {
    let datos: Data

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}

/// Acepta el guardado y responde a lo demás con la misma detección.
private struct EjecutorQueGuarda: EjecutorBackend {
    let deteccion: Data
    var guardado = #"{"estado": "ok", "guardado": "/Users/persona/.config/brida/raices.json"}"#

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        RespuestaRunner(orden: orden, codigoSalida: 0,
                        datos: orden == .primeraEjecucionGuardar ? Data(guardado.utf8) : deteccion)
    }
}

/// Devuelve una detección para la biblioteca pedida; la lenta tarda más que la rápida.
private struct EjecutorPorBiblioteca: EjecutorBackend {
    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let objeto = (jsonStdin.flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any]
        let biblioteca = objeto?["biblioteca"] as? String ?? "/Volumes/Rapido/AI"
        if biblioteca.contains("Lento") { try? await Task.sleep(nanoseconds: 250_000_000) }
        else { try? await Task.sleep(nanoseconds: 20_000_000) }
        func raiz(_ clave: String, _ ruta: String) -> String {
            """
            {"clave": "\(clave)", "ruta": "\(ruta)", "existe": true, "montado": true,
             "volumen": "/Volumes/Simulado", "libre_gib": 100, "total_gib": 200, "escribible": true}
            """
        }
        let json = """
        {"estado": "ok", "error": null,
         "raices": {"origen": "elegida", "error": null, "preseleccion": "elegida",
           "actuales": [], "volumenes": ["\(biblioteca)"], "aviso_espacio_gib": 20,
           "propuesta": [\(raiz("nvme", biblioteca)), \(raiz("hf_hub", biblioteca + "/hub")),
                         \(raiz("runtimes", "/Users/x/AI/runtimes")),
                         \(raiz("generaciones", biblioteca + "/generaciones")),
                         \(raiz("estado", "/Users/x/.local/state/modelos-motores"))]},
         "disco": {"libre_gib": 100, "total_gib": 200, "escribible": true}}
        """
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8))
    }
}

/// Acepta el guardado y apunta lo que se pide después.
private actor EjecutorGuardado: EjecutorBackend {
    private(set) var ordenes: [OrdenBackend] = []

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        ordenes.append(orden)
        guard orden == .primeraEjecucionGuardar else {
            return try await EjecutorPorBiblioteca().ejecutar(orden, jsonStdin: jsonStdin)
        }
        let datos = Data(#"{"version_contrato":1,"estado":"ok","error":null,"guardado":"/config/raices.json"}"#.utf8)
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}

/// Retrasa la respuesta para observar el estado intermedio de «Revisar».
private struct EjecutorLento: EjecutorBackend {
    let datos: Data
    let retraso: UInt64

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        try? await Task.sleep(nanoseconds: retraso)
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}

/// La configuración del asistente llega al backend que lanza la app solo dentro del
/// aislamiento de la prueba. Son las mismas claves que `BackendProcessRunner` pasa al proceso.
@Suite("BRIDA_CONFIG_DIR llega al backend solo dentro del aislamiento de prueba", .estadoDePruebaPropio)
struct ConfiguracionPrimeraEjecucionAislamientoTests {
    private static let tmp = "/Volumes/Simulado/AI/.tmp"
    private static let prueba = tmp + "/pruebas-gestor/sandbox-r505"
    private static let cuenta = CuentaSistema(carpetaPersonal: "/Users/prueba", usuario: "prueba")
    private static let reales = "/Users/prueba/.config/brida"

    private static func entorno(_ extra: [String: String], pruebas: Bool = true) -> [String: String] {
        var base: [String: String] = ["HOME": "/Users/prueba", "BRIDA_TMP": tmp, "GESTOR_PRUEBA": prueba]
        base.merge(extra) { _, nuevo in nuevo }
        return EntornoProceso.construir(desde: base, cuenta: cuenta, reenviaPrueba: pruebas)
    }

    @Test("Dentro del aislamiento de prueba, BRIDA_CONFIG_DIR viaja tal cual al backend")
    func viajaDentro() {
        let config = Self.prueba + "/config"
        #expect(Self.entorno(["BRIDA_CONFIG_DIR": config])["BRIDA_CONFIG_DIR"] == config)
    }

    @Test("Fuera del aislamiento, nunca viaja la ruta real: viaja una imposible")
    func fueraNoViajaLaReal() {
        let valor = Self.entorno(["BRIDA_CONFIG_DIR": Self.reales])["BRIDA_CONFIG_DIR"]
        #expect(valor != nil)
        #expect(valor != Self.reales)
        #expect(valor?.hasPrefix("/dev/null/") == true)
    }

    @Test("Sin BRIDA_TMP válido, la configuración tampoco cae en la real")
    func sinTmpNoCaeEnReal() {
        let base: [String: String] = ["HOME": "/Users/prueba", "GESTOR_PRUEBA": Self.prueba,
                                      "BRIDA_CONFIG_DIR": Self.reales]
        let valor = EntornoProceso.construir(desde: base, cuenta: Self.cuenta, reenviaPrueba: true)["BRIDA_CONFIG_DIR"]
        #expect(valor != Self.reales)
        #expect(valor?.hasPrefix("/dev/null/") == true)
    }

    @Test("En producción no se reenvía BRIDA_CONFIG_DIR, aunque venga en el entorno")
    func produccionIgnora() {
        let base: [String: String] = ["HOME": "/Users/prueba", "BRIDA_CONFIG_DIR": Self.prueba + "/config"]
        let entorno = EntornoProceso.construir(desde: base, cuenta: Self.cuenta, reenviaPrueba: false)
        #expect(entorno["BRIDA_CONFIG_DIR"] == nil)
    }

    @Test("Sin configuración aislada, el entorno de prueba no añade BRIDA_CONFIG_DIR")
    func sinConfigNoAnade() {
        #expect(Self.entorno([:])["BRIDA_CONFIG_DIR"] == nil)
        #expect(Self.entorno([:])["GESTOR_PRUEBA"] == Self.prueba)
    }
}

/// «Cerrar» de la hoja del asistente retira solo su capa. `cerrarBrida` es el cierre propio de la
/// capa; `\.dismiss` cerraría la ventana y con ella la app.
@Suite("Cerrar la hoja del asistente retira solo su capa", .estadoDePruebaPropio)
@MainActor
struct CerrarHojaPrimeraEjecucionTests {
    @Test("CerrarBrida de la hoja quita su capa y deja las demás abiertas")
    func cerrarRetiraSoloSuCapa() {
        let superposiciones = SuperposicionesBrida()
        let otra = UUID()
        let propia = UUID()
        superposiciones.mostrar(.init(id: otra, tipo: .hoja, titulo: "Otra",
                                      contenido: AnyView(EmptyView()), cerrar: {}), en: nil)
        superposiciones.mostrar(.init(id: propia, tipo: .hoja, titulo: "Configurar biblioteca",
                                      contenido: AnyView(EmptyView()),
                                      cerrar: { superposiciones.quitar(propia) }), en: nil)
        CerrarBrida(capa: propia)()
        #expect(superposiciones.capas.map(\.id) == [otra])
    }
}

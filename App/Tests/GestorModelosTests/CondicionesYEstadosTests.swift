//
//  CondicionesYEstadosTests.swift — banda única y estados
//
//  Cada condición se prueba por el camino real: el doble de backend o el
//  fixture produce el error, `AlmacenApp` lo guarda en su sección y
//  `estadoCondiciones` decide la banda. Nada toca el portapapeles ni la red.
//

import Darwin
import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import GestorModelos

@Suite("Banda de condiciones globales", .serialized, .estadoDePruebaPropio)
@MainActor
struct BandaCondicionesTests {

    /// Almacén con volumen y red en orden: solo cuenta lo que falle el backend o lo que se fije.
    private func almacen(_ responder: @escaping @Sendable (OrdenBackend) -> EjecutorDoble.Respuesta?) -> AlmacenApp {
        let almacen = AlmacenApp(
            cliente: BackendCliente(ejecutor: EjecutorDoble(respuestas: responder)),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal }
        )
        almacen.condiciones.volumenMontado = true
        almacen.condiciones.redDisponible = true
        return almacen
    }

    // MARK: Un fixture por condición

    @Test("Fixture · backend ausente: el proceso no existe")
    func backendAusente() async {
        let almacen = almacen { _ in .failure(.procesoNoDisponible) }
        #expect(almacen.estadoCondiciones.banda == nil)
        await almacen.cargarInicio()
        #expect(almacen.estadoCondiciones.banda == .backendAusente)
    }

    @Test("Fixture · contrato incompatible: version_contrato 2")
    func contratoIncompatible() async {
        let almacen = almacen { orden in respuestaFixture(orden, "estado_app_contrato_incompatible") }
        await almacen.cargarInicio()
        #expect(almacen.estadoCondiciones.banda == .contratoIncompatible)
    }

    @Test("Fixture · contrato incompatible: sobre que el runner rechaza")
    func contratoInvalidoDelRunner() async {
        let almacen = almacen { _ in .failure(.contratoInvalido) }
        await almacen.cargarInventario()
        #expect(almacen.estadoCondiciones.banda == .contratoIncompatible)
    }

    @Test("Fixture · disco principal desconectado: el verbo almacenamiento responde no_montado")
    func almacenamientoDesmontadoPorBackend() async {
        let almacen = almacen { orden in respuestaFixture(orden, "almacenamiento_no_montado") }
        await almacen.cargarAlmacenamiento()
        #expect(almacen.estadoCondiciones.banda == .almacenamientoDesmontado)
    }

    @Test("Sin la carpeta de modelos en este Mac no se avisa de un disco desconectado")
    func almacenEnEsteMacSinSuCarpeta() {
        let esteMac = NombreAlmacenamiento(nombreTroncal: "Macintosh HD", rutaTroncal: "/")
        let externo = NombreAlmacenamiento(nombreTroncal: "DatosPrueba", rutaTroncal: "/Volumes/DatosPrueba")
        #expect(CondicionGlobal.desde(detalle: "fallo(codigo: no_montado)", almacenamiento: esteMac) == nil)
        #expect(CondicionGlobal.desde(detalle: "fallo(codigo: no_montado)", almacenamiento: externo) == .almacenamientoDesmontado)
    }

    @Test("Fixture · disco principal desconectado: el volumen no está en la lista de montados")
    func almacenamientoDesmontadoPorVolumen() async {
        let condiciones = CondicionesGlobales(forzada: nil, comprobarVolumen: { false })
        await condiciones.comprobarAhora()
        #expect(condiciones.volumenMontado == false)
        #expect(condiciones.estado(backend: []).banda == .almacenamientoDesmontado)
    }

    @Test("El init no toca el volumen; la comprobación va fuera del hilo principal y con plazo")
    func initSinEntradaSalida() async {
        let llamadas = ContadorLlamadas()
        let condiciones = CondicionesGlobales(forzada: nil, comprobarVolumen: {
            llamadas.sumar()
            #expect(!Thread.isMainThread)
            return true
        })
        #expect(llamadas.valor == 0)
        await condiciones.comprobarAhora()
        #expect(llamadas.valor == 1)
        #expect(condiciones.volumenMontado)
        // Un montaje colgado agota el plazo: cuenta como no verificado y la app sigue.
        // El montaje no contesta hasta el final de la prueba: si la app lo esperara, `comprobarAhora` no volvería.
        let montaje = DispatchSemaphore(value: 0)
        let colgada = CondicionesGlobales(forzada: nil, comprobarVolumen: {
            montaje.wait()
            return true
        }, plazoVolumen: 0.2)
        await colgada.comprobarAhora()
        #expect(!colgada.volumenMontado)
        #expect(!colgada.comprobandoVolumen)
        montaje.signal()
    }

    @Test("Fixture · sin red: la ruta de red no está disponible")
    func sinRed() {
        let almacen = almacen { _ in nil }
        almacen.condiciones.redDisponible = false
        #expect(almacen.estadoCondiciones.banda == .sinRed)
        almacen.condiciones.redDisponible = true
        #expect(almacen.estadoCondiciones.banda == nil)
    }

    @Test("El error de una sola sección no es una condición global")
    func errorDeSeccionNoEsGlobal() async {
        let almacen = almacen { _ in .failure(.tiempoAgotado) }
        await almacen.cargarInicio()
        #expect(almacen.inicio.fase != .listo)
        #expect(almacen.estadoCondiciones.banda == nil)
    }

    @Test("La banda desaparece sola cuando la lectura vuelve a funcionar")
    func seRecupera() async {
        let cierre = Cerrojo(fallo: true)
        let almacen = almacen { orden in
            cierre.fallo ? .failure(.procesoNoDisponible) : respuestaFixture(orden, "estado_app_exito")
        }
        await almacen.cargarInventario()
        #expect(almacen.estadoCondiciones.banda == .backendAusente)
        cierre.fallo = false
        await almacen.cargarInventario()
        #expect(almacen.estadoCondiciones.banda == nil)
    }

    // MARK: Nunca dos bandas

    @Test("Con cualquier combinación de las cuatro condiciones hay a lo sumo una banda, la de mayor prioridad")
    func nuncaDosBandas() {
        let todas = CondicionGlobal.allCases
        for mascara in 0..<(1 << todas.count) {
            let activas = Set(todas.enumerated().filter { mascara & (1 << $0.offset) != 0 }.map(\.element))
            let estado = EstadoCondiciones(activas: activas)
            if activas.isEmpty {
                #expect(estado.banda == nil && estado.otras.isEmpty)
            } else {
                #expect(estado.banda == todas.first(where: activas.contains))
                #expect(estado.otras.count == activas.count - 1)
                #expect(!estado.otras.contains(estado.banda!))
            }
        }
    }

    @Test("Disco principal y sin red a la vez: una banda y la otra citada")
    func dosCondicionesUnaBanda() async {
        let almacen = almacen { orden in respuestaFixture(orden, "almacenamiento_no_montado") }
        await almacen.cargarAlmacenamiento()
        almacen.condiciones.redDisponible = false
        let estado = almacen.estadoCondiciones
        #expect(estado.banda == .almacenamientoDesmontado)
        #expect(estado.otras == [.sinRed])
    }

    @Test("Una condición forzada para captura sustituye a todas las demás")
    func forzada() {
        let condiciones = CondicionesGlobales(forzada: .sinRed, comprobarVolumen: { false })
        condiciones.redDisponible = true
        let estado = condiciones.estado(backend: [.backendAusente])
        #expect(estado.activas == [.sinRed])
    }

    // MARK: Acciones deshabilitadas con su motivo

    @Test("Cada condición deshabilita solo lo que afecta y da su motivo")
    func motivos() {
        let nvme = EstadoCondiciones(activas: [.almacenamientoDesmontado])
        #expect(nvme.motivoBloqueo(para: .descargar) == "El disco principal está desconectado.")
        #expect(nvme.motivoBloqueo(para: .instalarMotor) == "El disco principal está desconectado.")
        #expect(nvme.motivoBloqueo(para: .buscarEnLinea) == nil)
        #expect(nvme.motivoBloqueo(para: .actuarSobreModelos) == nil)

        let red = EstadoCondiciones(activas: [.sinRed])
        #expect(red.motivoBloqueo(para: .buscarEnLinea) == "No hay conexión a internet.")
        #expect(red.motivoBloqueo(para: .refrescarRecomendaciones) == "No hay conexión a internet.")
        #expect(red.motivoBloqueo(para: .actuarSobreModelos) == nil)

        for condicion in [CondicionGlobal.backendAusente, .contratoIncompatible] {
            let estado = EstadoCondiciones(activas: [condicion])
            for accion in AccionAfectable.allCases {
                #expect(estado.motivoBloqueo(para: accion) == condicion.motivoBloqueo)
            }
        }
        #expect(EstadoCondiciones(activas: []).motivoBloqueo(para: .descargar) == nil)
    }

    @Test("Con varias condiciones, el motivo es el de la primera que afecta a esa acción")
    func motivoPorPrioridad() {
        let estado = EstadoCondiciones(activas: [.almacenamientoDesmontado, .sinRed])
        #expect(estado.motivoBloqueo(para: .descargar) == "El disco principal está desconectado.")
        #expect(estado.motivoBloqueo(para: .buscarEnLinea) == "No hay conexión a internet.")
    }

    @Test("AlmacenApp expone el motivo de bloqueo de la condición activa")
    func motivoDesdeAlmacen() async {
        let almacen = almacen { _ in .failure(.procesoNoDisponible) }
        #expect(almacen.motivoBloqueo(para: .descargar) == nil)
        await almacen.cargarInicio()
        #expect(almacen.motivoBloqueo(para: .descargar) == CondicionGlobal.backendAusente.motivoBloqueo)
    }

    @Test("Todas las condiciones tienen título, causa, motivo y acción en español")
    func textos() {
        for condicion in CondicionGlobal.allCases {
            #expect(!condicion.titulo.isEmpty && !condicion.causa.isEmpty)
            #expect(!condicion.motivoBloqueo.isEmpty && !condicion.rotuloAccion.isEmpty)
        }
        #expect(CondicionGlobal.almacenamientoDesmontado.titulo == "Disco principal desconectado: solo lectura")
    }

    @Test("Sin disco principal elegido no hay banda; elegido y no montado, la banda de solo lectura")
    func discoPrincipalConfigurado() async throws {
        let carpeta = FileManager.default.temporaryDirectory.standardizedFileURL
            .appendingPathComponent("condiciones-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("almacenamiento.json")
        func volumen(_ uuid: String, _ nombre: String) -> VolumenMontado {
            VolumenMontado(uuid: uuid, nombre: nombre, ruta: carpeta.path, libreBytes: 1, totalBytes: 2,
                           tipo: "APFS", externo: true)
        }
        let conDisco = DetectorCondiciones(volumenes: [volumen("UUID-T", "Troncal")])
        let sinDisco = DetectorCondiciones(volumenes: [])
        let conOtro = DetectorCondiciones(volumenes: [volumen("UUID-X", "Otro")])
        // Sin disco principal elegido: nada que avisar.
        #expect(CondicionesGlobales.volumenEstaMontado(configuracionURL: archivo, detector: sinDisco))
        var configuracion = ConfiguracionAlmacenamiento()
        configuracion.troncal = AsignacionVolumen(uuid: "UUID-T", nombre: "Troncal", ruta: carpeta.path)
        try configuracion.codificar().write(to: archivo, options: .atomic)
        // Elegido y no montado, o con otro disco en su ruta: solo lectura.
        #expect(!CondicionesGlobales.volumenEstaMontado(configuracionURL: archivo, detector: sinDisco))
        #expect(!CondicionesGlobales.volumenEstaMontado(configuracionURL: archivo, detector: conOtro,
                                                        dispositivoSistema: dev_t(-1)))
        #expect(CondicionesGlobales.volumenEstaMontado(configuracionURL: archivo, detector: conDisco,
                                                       dispositivoSistema: dev_t(-1)))
        let condiciones = CondicionesGlobales(forzada: nil, comprobarVolumen: {
            CondicionesGlobales.volumenEstaMontado(configuracionURL: archivo, detector: sinDisco)
        })
        await condiciones.comprobarAhora()
        #expect(condiciones.estado(backend: []).banda == .almacenamientoDesmontado)
        #expect(condiciones.estado(backend: []).banda?.titulo == "Disco principal desconectado: solo lectura")
    }

    @Test("un estado partido sin declarar es error, bloquea las acciones y se explica en lenguaje llano")
    func estadoPartido() {
        let estado = CondicionesGlobales(forzada: nil, comprobarVolumen: { true })
            .estado(backend: [], estadoPartido: true)
        #expect(estado.banda == .estadoPartido)
        #expect(CondicionGlobal.estadoPartido.esError)
        for accion in AccionAfectable.allCases {
            #expect(estado.motivoBloqueo(para: accion) == CondicionGlobal.estadoPartido.motivoBloqueo)
        }
        #expect(CondicionGlobal.estadoPartido.causa.contains("Terminal"))
        #expect(!CondicionGlobal.estadoPartido.causa.contains("/Users/"))
        let sinPartido = CondicionesGlobales(forzada: nil, comprobarVolumen: { true })
            .estado(backend: [], estadoPartido: false)
        #expect(sinPartido.banda == nil)
    }
}

/// Detector simulado para la comprobación del disco principal.
private struct DetectorCondiciones: DetectorVolumenes {
    let volumenes: [VolumenMontado]
    func montados() -> [VolumenMontado] { volumenes }
}

/// Interruptor compartido con el cierre `@Sendable` del doble.
private nonisolated final class Cerrojo: @unchecked Sendable {
    private let candado = NSLock()
    private var _fallo: Bool
    init(fallo: Bool) { _fallo = fallo }
    var fallo: Bool {
        get { candado.withLock { _fallo } }
        set { candado.withLock { _fallo = newValue } }
    }
}

@Suite("Estados con la forma del contenido", .estadoDePruebaPropio)
@MainActor
struct EstadosForma {

    // MARK: Esqueletos

    @Test("La pulsación solo late cargando y sin Reducir movimiento")
    func pulso() {
        #expect(PulsoEsqueleto.late(activo: true, reducirMovimiento: false))
        #expect(!PulsoEsqueleto.late(activo: false, reducirMovimiento: false))
        #expect(!PulsoEsqueleto.late(activo: true, reducirMovimiento: true))
        #expect(!PulsoEsqueleto.late(activo: false, reducirMovimiento: true))
    }

    @Test("La pulsación sale del token de entrada de MovimientoBrida")
    func pulsoUsaTokens() {
        #expect(PulsoEsqueleto.semiciclo == MovimientoBrida.Token.entrada.duracion * 4)
        #expect(PulsoEsqueleto.opacidadBaja < PulsoEsqueleto.opacidadAlta)
    }

    @Test("Sin argumentos de captura la fase real no se toca")
    func sinForzado() {
        #expect(ArgumentosEstados.fase(.listo, seccion: "inventario") == .listo)
        #expect(ArgumentosEstados.fase(.error("x"), seccion: "recomendados") == .error("x"))
    }

    // MARK: Diagnóstico

    private let casa = "/Users/ana"

    @Test("Las rutas del usuario pasan a «~»")
    func rutas() {
        let texto = DiagnosticoBrida.redactar(
            "No se lee /Users/ana/AI/modelos/x.gguf ni /Users/otra/.cache/hf/y; sí /volumen-simulado/AI/z",
            usuario: "ana", carpetaPersonal: casa)
        #expect(texto.contains("~/AI/modelos/x.gguf"))
        #expect(texto.contains("~/.cache/hf/y"))
        #expect(texto.contains("/volumen-simulado/AI/z"))
        #expect(!texto.contains("/Users/"))
        #expect(!texto.contains("ana"))
    }

    @Test("Los tokens y las claves no salen en el diagnóstico")
    func tokens() {
        let hf = "hf_" + String(repeating: "aB3dE", count: 7)
        let sk = "sk-ant-" + String(repeating: "x9Zq", count: 8)
        let hex = String(repeating: "0123abcd", count: 5)
        let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTYifQ.c2lnbmF0dXJlMTIzNDU2"
        let entrada = """
        Authorization: Bearer abcdef1234567890xyz
        token=\(hf) api_key: \(sk) {"password": "hunter2-hunter2"}
        url=https://civitai.com/api?token=SECRETO12345&page=2 hex \(hex) jwt \(jwt)
        """
        let texto = DiagnosticoBrida.redactar(entrada, usuario: "ana", carpetaPersonal: casa)
        for secreto in [hf, sk, hex, jwt, "abcdef1234567890xyz", "hunter2", "SECRETO12345"] {
            #expect(!texto.contains(secreto), "quedó «\(secreto)»")
        }
        #expect(texto.contains("page=2"))
    }

    @Test("Los nombres de modelo y las cifras normales se conservan")
    func conservaLoDemas() {
        let entrada = "Qwen3-Coder-480B-A35B-Instruct-1M-MLX-4bit usa 421,8 GB con 32K tokens: código 2"
        let texto = DiagnosticoBrida.redactar(entrada, usuario: "ana", carpetaPersonal: casa)
        #expect(texto == entrada)
    }

    @Test("El diagnóstico lleva sección, causa y condición, con todo redactado")
    func diagnosticoCompleto() {
        let texto = DiagnosticoBrida.texto(
            titulo: "Sin inventario", causa: "La lectura falló en /Users/ana/AI.",
            detalle: "ErrorBackend token=hf_\(String(repeating: "Q1", count: 14))",
            seccion: "Inventario", condicion: .backendAusente, usuario: "ana", carpetaPersonal: casa)
        #expect(texto.contains("Sección: Inventario"))
        #expect(texto.contains("Problema: Sin inventario"))
        #expect(texto.contains("Condición global: El servicio local no responde"))
        #expect(texto.contains("~/AI"))
        #expect(!texto.contains("/Users/ana"))
        #expect(!texto.contains("hf_Q1"))
    }
}

nonisolated private final class ContadorLlamadas: Sendable {
    private let cuenta = Mutex(0)
    func sumar() { cuenta.withLock { $0 += 1 } }
    var valor: Int { cuenta.withLock { $0 } }
}

// portabilidad: fixture sintético — valores de mentira para las pruebas de redacción.

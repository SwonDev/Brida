//
//  AutogenPolishProgresoVisibleTests.swift — El avance de la descarga
//  automática de componentes sigue visible mientras «Generar» está en fase de
//  envío.
//
// RED: con el código fusionado, `motivoBloqueo` calcula el texto pero las
// barras lo ocultan con `!enviando`. La aserción mira el `body` real de las
// barras, no solo el estado del almacén: es una prueba de presentación.
//

import Foundation
import SwiftUI
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("AUTOGEN-polish — progreso de componentes visible durante `plan ejecutar`", .estadoDePruebaPropio)
@MainActor
struct AutogenPolishProgresoVisibleTests {
    private let sdxlId = "checkpoints/SDXL Lightning/DreamShaperXL_Turbo-Lightning.safetensors"
    private let h3Id = "diffusion_models/huggingface/minimax_h3_fl2va_pruned_int8_convrot.safetensors"
    private let vaeAudioId = "vae/huggingface/minimax_h3_audio_vae_fp32.safetensors"
    private let avance = "Descargando componentes (1 de 2)."

    /// Inventario de vídeo al que falta el VAE de audio: así no hay receta
    /// completa y el bloqueo entra en la rama de progreso `plan ejecutar`.
    private func recursosVideoSinVaeAudio() throws -> RespuestaRecursosGenerar {
        var raiz = try Fixture.objeto("generar_recursos_video_real")
        var inventario = try #require(raiz["recursos"] as? [[String: Any]])
        inventario.removeAll { $0["id"] as? String == vaeAudioId }
        raiz["recursos"] = inventario
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Fixture.datos(raiz))
    }

    private func seguimiento(id: String, archivo: String, estado: String) -> SeguimientoComponenteEstudio {
        SeguimientoComponenteEstudio(
            id: id, archivo: archivo, carpeta: "vae", repo: "Comfy-Org/prueba",
            estado: estado, bytesHechos: estado == "completado" ? 10 : 4,
            bytesTotal: 10, sha256Esperado: nil,
            sha256Verificado: estado == "completado", error: nil)
    }

    /// Cadenas que la vista podría presentar, leídas del `body` real de SwiftUI.
    /// Solo cadenas dentro de un `Text` del `body`: el texto del tooltip se
    /// guarda en un modificador y no cuenta como contenido presentado.
    private func textosPresentes(_ vista: some View, profundidad: Int = 40) -> [String] {
        var resultado: [String] = []
        func contenidoDeTexto(_ valor: Any, _ nivel: Int) {
            guard nivel < 10 else { return }
            if let cadena = valor as? String {
                resultado.append(cadena)
                return
            }
            for hijo in Mirror(reflecting: valor).children {
                contenidoDeTexto(hijo.value, nivel + 1)
            }
        }
        func recorrer(_ valor: Any, _ nivel: Int, _ oculto: Bool = false) {
            guard nivel < profundidad else { return }
            let tipo = String(describing: type(of: valor))
            // La etiqueta de accesibilidad y el tooltip guardan el motivo como
            // texto, pero no lo presentan en la barra: no cuenta como visible.
            let ocultoAqui = oculto
                || tipo.contains("MutableBox<AccessibilityAttachment>")
                || tipo.contains("AccessibilityProperties")
            if let texto = valor as? Text {
                if !ocultoAqui { contenidoDeTexto(texto, 0) }
                return
            }
            for hijo in Mirror(reflecting: valor).children {
                recorrer(hijo.value, nivel + 1, ocultoAqui)
            }
        }
        recorrer(vista.body, 0)
        return resultado
    }

    @Test("La barra de Imagen muestra el avance de `plan ejecutar` aunque `enviando` esté activo")
    func imagenMuestraAvanceDuranteEnvio() throws {
        let almacen = AlmacenEstudio(
            raizGaleria: FileManager.default.temporaryDirectory
                .appendingPathComponent("autogen-polish-imagen-\(UUID().uuidString)"),
            firmador: FirmadorFalsoBrida())
        almacen.recursos = try Fixture.decodificar(RespuestaRecursosGenerar.self,
                                                   "generar_recursos_real")
        almacen.carga = .listo
        almacen.modeloId = sdxlId
        almacen.prompt = "Un faro sobre un acantilado al atardecer"
        almacen.respuestaComponentes = try Fixture.decodificar(
            RespuestaComponentes.self, "componentes_preparado_real")
        almacen.trabajosComponentes = [
            seguimiento(id: "b29-job-1", archivo: "clip_g.safetensors", estado: "completado"),
            seguimiento(id: "b29-job-2", archivo: "sdxl_vae.safetensors", estado: "descargando"),
        ]
        almacen.enviando = true
        #expect(almacen.motivoBloqueo == avance, "El cálculo del avance ya existe")

        let textos = textosPresentes(BarraAccionEstudio(almacen: almacen))
        #expect(textos.contains(avance),
                "Durante la descarga la barra debe mostrar «\(avance)», no ocultarlo tras «Enviando…»")
        almacen.detenerObservador()
    }

    @Test("La barra de Vídeo muestra el avance de `plan ejecutar` aunque `enviando` esté activo")
    func videoMuestraAvanceDuranteEnvio() throws {
        let almacen = AlmacenEstudio(
            raizGaleria: FileManager.default.temporaryDirectory
                .appendingPathComponent("autogen-polish-video-\(UUID().uuidString)"),
            firmador: FirmadorFalsoBrida())
        almacen.recursos = try recursosVideoSinVaeAudio()
        almacen.carga = .listo
        almacen.modoVideo = .txt2vid
        almacen.modeloVideoId = h3Id
        almacen.prompt = "Un faro con audio al amanecer"
        almacen.estadoComponentesVideo.respuesta = try Fixture.decodificar(
            RespuestaComponentes.self, "componentes_aceptado_real")
        almacen.estadoComponentesVideo.trabajos = [
            seguimiento(id: "b29-job-1", archivo: "clip_g.safetensors", estado: "completado"),
            seguimiento(id: "b29-job-2", archivo: "sdxl_vae.safetensors", estado: "descargando"),
        ]
        almacen.enviando = true
        #expect(almacen.motivoBloqueoVideo == avance, "El cálculo del avance ya existe")

        let textos = textosPresentes(BarraAccionVideo(almacen: almacen))
        #expect(textos.contains(avance),
                "Durante la descarga la barra debe mostrar «\(avance)», no ocultarlo tras «Enviando…»")
        almacen.detenerObservador()
    }

    @Test("El clic en «Generar» muestra el avance mientras avanza el seguimiento `plan ejecutar`")
    func clicMuestraAvanceMientrasAvanzaB8() async throws {
        let registro = RegistroPresentacionPolish()
        let caja = CajaAlmacenPolish()
        let avance = ContadorPolish()
        let terminado = try Self.ejecucionCompletada()
        let cliente = BackendCliente(ejecutor: EjecutorPresentacionPolish(
            registro: registro,
            responder: { orden, stdin in
                switch orden {
                case .generarComponentes:
                    let entrada = stdin.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                    if entrada["grupo_id"] != nil {
                        return RespuestaRunner(orden: orden, codigoSalida: 0,
                                               datos: try Fixture.datos("componentes_aceptado_real"))
                    }
                    let estado = avance.terminados >= 2 ? "componentes_completo_real" : "componentes_preparado_real"
                    return RespuestaRunner(orden: orden, codigoSalida: 0, datos: try Fixture.datos(estado))
                case let .trabajoEstado(jobId):
                    if jobId.hasPrefix("b29-job") {
                        avance.marcar()
                        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: terminado)
                    }
                    return RespuestaRunner(orden: orden, codigoSalida: 0,
                                           datos: try Fixture.datos("generar_estado_provisional"))
                case .generarRecursos:
                    return RespuestaRunner(orden: orden, codigoSalida: 0,
                                           datos: try Fixture.datos("generar_recursos_real"))
                case .generar:
                    return RespuestaRunner(orden: orden, codigoSalida: 0,
                                           datos: try Fixture.datos("generar_aceptado_provisional"))
                default:
                    throw DobleAlmacenError.sinRespuesta(orden)
                }
            },
            presentacionDuranteB8: { [caja] in
                guard let actual = caja.almacen else { return false }
                let textos = textosPresentes(BarraAccionEstudio(almacen: actual))
                return textos.contains { $0.hasPrefix("Descargando componentes") }
            }))
        let almacen = AlmacenEstudio(
            cliente: cliente,
            raizGaleria: FileManager.default.temporaryDirectory
                .appendingPathComponent("autogen-polish-clic-\(UUID().uuidString)"),
            firmador: FirmadorFalsoBrida())
        caja.almacen = almacen
        almacen.recursos = try Fixture.decodificar(RespuestaRecursosGenerar.self,
                                                   "generar_recursos_real")
        almacen.carga = .listo
        almacen.prompt = "Un faro sobre un acantilado al atardecer"
        almacen.elegirModelo(sdxlId)
        await almacen.tareaComponentes?.value
        #expect(almacen.respuestaComponentes?.estado == .preparado)
        #expect(almacen.accionAutomaticaComponentes == true)

        await almacen.generar()

        let vistos = await registro.snapshot()
        #expect(!vistos.isEmpty, "El seguimiento de la descarga debe haber consultado la presentación")
        #expect(vistos.allSatisfy { $0 },
                "Cada avance del seguimiento debe mostrarse en la barra mientras se envía")
        #expect(almacen.trabajo?.jobId == "gen-91")
        almacen.detenerObservador()
    }

    private static func ejecucionCompletada() throws -> Data {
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

@MainActor private final class CajaAlmacenPolish {
    var almacen: AlmacenEstudio?
}

nonisolated private final class ContadorPolish: @unchecked Sendable {
    private let bloqueo = NSLock()
    private var numero = 0

    var terminados: Int {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        return numero
    }

    func marcar() {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        numero += 1
    }
}

/// Guarda, desde el hilo del ejecutor, si la barra mostraba el avance en cada
/// consulta de estado de `plan ejecutar` del seguimiento disparado por el clic.
private actor RegistroPresentacionPolish {
    private var valores: [Bool] = []

    func registrar(_ valor: Bool) { valores.append(valor) }

    func snapshot() -> [Bool] { valores }
}

nonisolated private struct EjecutorPresentacionPolish: EjecutorBackend, Sendable {
    let registro: RegistroPresentacionPolish
    let responder: @Sendable (OrdenBackend, Data?) throws -> RespuestaRunner
    let presentacionDuranteB8: @MainActor @Sendable () -> Bool

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        if case let .trabajoEstado(jobId) = orden, jobId.hasPrefix("b29-job") {
            let visible = await presentacionDuranteB8()
            await registro.registrar(visible)
        }
        return try responder(orden, jsonStdin)
    }
}

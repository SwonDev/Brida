//
//  Prompt01PreviaDeshacerTests.swift — vista previa, deshacer por modalidad y
//  «traducir al inglés al generar» en Imagen y Vídeo
//
//  Todas las pruebas usan dobles de ejecución y preferencias en memoria: no tocan
//  las preferencias reales ni el disco de la persona.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

private final class EjecutorPrompt01Falso: EjecutorBackend, @unchecked Sendable {
    var responder: @Sendable (OrdenBackend, Data?) async throws -> RespuestaRunner

    init(responder: @escaping @Sendable (OrdenBackend, Data?) async throws -> RespuestaRunner) {
        self.responder = responder
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        try await responder(orden, jsonStdin)
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?,
                  alProgreso: (@Sendable (ProgresoBackend) -> Void)?) async throws -> RespuestaRunner {
        try await responder(orden, jsonStdin)
    }
}

private struct RepositorioGlosarioVacio: RepositorioGlosarioPromptProtocolo, Sendable {
    func cargar() throws -> DocumentoGlosarioPrompt? { nil }
    func guardar(_ documento: DocumentoGlosarioPrompt) throws {}
    func exportar(_ documento: DocumentoGlosarioPrompt, a url: URL) throws {}
    func importar(desde url: URL) throws -> DocumentoGlosarioPrompt {
        throw ErrorGlosarioPrompt.archivoInvalido
    }
}

private nonisolated func sobrePrompt01(operacion: String, estado: String, resultado: String?,
                          ident: String? = nil) -> String {
    let accion = ident.map { ",\"accion_sugerida\":{\"accion\":\"cargar_modelo\",\"ident\":\"\($0)\"}" } ?? ""
    return """
    {"version_contrato":1,"operacion":"\(operacion)","estado":"\(estado)",
     "texto_original":"original","texto_resultado":\(resultado.map { "\"\($0)\"" } ?? "null"),
     "protegidos_conservados":null,"error":null\(accion)}
    """
}

@MainActor
private func almacenPrompt01(responder: @escaping @Sendable (OrdenBackend, Data?) async throws -> RespuestaRunner,
                             preferencias: PreferenciasPromptEstudioMemoria = PreferenciasPromptEstudioMemoria(),
                             terminos: [TerminoGlosarioPrompt] = []) -> AlmacenEstudio {
    let glosario = AlmacenGlosarioPrompt(repositorio: RepositorioGlosarioVacio(), soloMemoria: true)
    for termino in terminos { _ = glosario.anadirTermino(termino) }
    return AlmacenEstudio(
        cliente: BackendCliente(ejecutor: EjecutorPrompt01Falso(responder: responder)),
        raizGaleria: FileManager.default.temporaryDirectory,
        glosarioPrompt: glosario,
        preferenciasPrompt: preferencias
    )
}

private let terminosPrompt01 = [
    TerminoGlosarioPrompt(termino: "Aethelgard", categoria: .nombrePropio, ambito: .ambas),
    TerminoGlosarioPrompt(termino: "ohwx_brida", categoria: .disparador, ambito: .ambas),
]

@Suite("Vista previa, deshacer y traducir al generar", .serialized, .estadoDePruebaPropio)
@MainActor
struct Prompt01PreviaDeshacerTests {

    @Test("«Traducir» y «Mejorar» muestran vista previa y no reemplazan el prompt hasta aplicar")
    func vistaPreviaConAplicarYDescartar() async throws {
        let almacen = almacenPrompt01(responder: { orden, _ in
            let json = sobrePrompt01(operacion: "traducir_ingles", estado: "ok",
                                     resultado: "Portrait of <<1>> with <<2>> in the rain")
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8), errorEstandar: Data())
        }, terminos: terminosPrompt01)

        almacen.prompt = "Retrato de Aethelgard con ohwx_brida"
        await almacen.traducirPromptAlIngles(para: .imagen)
        #expect(almacen.errorPromptGlosario == nil)
        #expect(almacen.prompt == "Retrato de Aethelgard con ohwx_brida", "la vista previa no pisa el prompt")
        let previa = try #require(almacen.previaPrompt)
        #expect(previa.operacion == .traducirIngles)
        #expect(previa.modalidad == .imagen)
        #expect(previa.textoOriginal == "Retrato de Aethelgard con ohwx_brida")
        #expect(previa.textoPropuesto == "Portrait of Aethelgard with ohwx_brida in the rain")
        #expect(previa.terminosProtegidos == ["Aethelgard", "ohwx_brida"])

        almacen.descartarPreviaPrompt()
        #expect(almacen.previaPrompt == nil)
        #expect(almacen.prompt == "Retrato de Aethelgard con ohwx_brida")
        #expect(almacen.puedeDeshacerPrompt(para: .imagen) == false)

        await almacen.mejorarPromptConGlosario(para: .imagen)
        let mejora = try #require(almacen.previaPrompt)
        #expect(mejora.operacion == .mejorar)
        #expect(almacen.prompt == "Retrato de Aethelgard con ohwx_brida")
        almacen.aplicarPreviaPrompt()
        #expect(almacen.previaPrompt == nil)
        #expect(almacen.prompt == "Portrait of Aethelgard with ohwx_brida in the rain")
        #expect(almacen.avisoPromptGlosario?.contains("Puedes deshacer") == true)
    }

    @Test("Deshacer restaura el texto original exacto y es independiente en Imagen y Vídeo")
    func deshacerIndependientePorModalidad() async throws {
        let almacen = almacenPrompt01(responder: { orden, _ in
            let json = sobrePrompt01(operacion: "traducir_ingles", estado: "ok",
                                     resultado: "A wide cinematic shot of <<1>> with <<2>> in the rain")
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8), errorEstandar: Data())
        }, terminos: terminosPrompt01)

        let originalImagen = "Retrato de Aethelgard con ohwx_brida"
        let originalVideo = "Plano de Aethelgard con ohwx_brida"

        almacen.prompt = originalImagen
        await almacen.traducirPromptAlIngles(para: .imagen)
        almacen.aplicarPreviaPrompt()
        #expect(almacen.prompt == "A wide cinematic shot of Aethelgard with ohwx_brida in the rain")

        almacen.prompt = originalVideo
        await almacen.traducirPromptAlIngles(para: .video)
        almacen.aplicarPreviaPrompt()
        #expect(almacen.prompt == "A wide cinematic shot of Aethelgard with ohwx_brida in the rain")

        #expect(almacen.puedeDeshacerPrompt(para: .imagen))
        #expect(almacen.puedeDeshacerPrompt(para: .video))

        #expect(almacen.deshacerPrompt(para: .video))
        #expect(almacen.prompt == originalVideo)
        #expect(almacen.puedeDeshacerPrompt(para: .imagen), "la pila de Imagen no se toca")

        #expect(almacen.deshacerPrompt(para: .imagen))
        #expect(almacen.prompt == originalImagen)
        #expect(almacen.puedeDeshacerPrompt(para: .imagen) == false)
        #expect(almacen.puedeDeshacerPrompt(para: .video) == false)
        #expect(almacen.deshacerPrompt(para: .imagen) == false)
    }

    @Test("«Traducir al inglés al generar» respeta el glosario en el texto que se envía y conserva el original")
    func traducirAlGenerarRespetaGlosario() async throws {
        let preferencias = PreferenciasPromptEstudioMemoria()
        let almacen = almacenPrompt01(responder: { orden, _ in
            let json = sobrePrompt01(operacion: "traducir_ingles", estado: "ok",
                                     resultado: "Portrait of <<1>> with <<2>> in the rain")
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8), errorEstandar: Data())
        }, preferencias: preferencias, terminos: terminosPrompt01)

        let original = "Retrato de Aethelgard con ohwx_brida"
        almacen.prompt = original

        // Sin la opción activa no se traduce nada.
        #expect(await almacen.prepararPromptParaGenerar(para: .imagen))
        #expect(almacen.promptEfectivo(para: .imagen) == original)

        almacen.fijarTraducirAlGenerar(true, para: .imagen)
        #expect(almacen.estaActivadoTraducirAlGenerar(para: .imagen))
        #expect(almacen.estaActivadoTraducirAlGenerar(para: .video) == false, "la opción es por modalidad")
        #expect(preferencias.leer(PreferenciasPromptEstudio.claveImagen))

        #expect(await almacen.prepararPromptParaGenerar(para: .imagen))
        #expect(almacen.errorPromptGlosario == nil)
        let enviado = almacen.promptEfectivo(para: .imagen)
        #expect(enviado == "Portrait of Aethelgard with ohwx_brida in the rain")
        #expect(enviado.contains("Aethelgard") && enviado.contains("ohwx_brida"))
        #expect(almacen.prompt == original, "el prompt de la persona no se pierde")
        #expect(almacen.previaPrompt == nil, "al generar no se abre vista previa")

        // Vídeo sigue sin la opción: su texto no se toca.
        #expect(await almacen.prepararPromptParaGenerar(para: .video))
        #expect(almacen.promptEfectivo(para: .video) == original)

        // Un almacén nuevo con las mismas preferencias arranca con la opción activa.
        let otro = almacenPrompt01(responder: { orden, _ in
            RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(), errorEstandar: Data())
        }, preferencias: preferencias)
        #expect(otro.estaActivadoTraducirAlGenerar(para: .imagen))
    }

    @Test("Sin modelo disponible, generar muestra un error accionable y no envía nada")
    func falloAccionableSinModelo() async throws {
        let almacen = almacenPrompt01(responder: { orden, _ in
            let json = sobrePrompt01(operacion: "traducir_ingles", estado: "requiere_carga",
                                     resultado: nil, ident: "qwen3-4b")
            return RespuestaRunner(orden: orden, codigoSalida: 1, datos: Data(json.utf8), errorEstandar: Data())
        }, terminos: terminosPrompt01)

        let original = "Retrato de Aethelgard con ohwx_brida"
        almacen.prompt = original
        almacen.fijarTraducirAlGenerar(true, para: .imagen)

        let listo = await almacen.prepararPromptParaGenerar(para: .imagen)
        #expect(listo == false, "no se lanza una generación con el prompt sin traducir")
        let error = try #require(almacen.errorPromptGlosario)
        #expect(error.contains("Carga primero el modelo"))
        #expect(error.contains("Traducir al inglés al generar"))
        #expect(almacen.prompt == original)
        #expect(almacen.textoPromptPreparado(para: .imagen) == nil)
        #expect(almacen.promptEfectivo(para: .imagen) == original)
    }
}

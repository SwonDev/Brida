//
//  AlmacenEstudio+GlosarioPrompt.swift — integración del glosario de términos fijados con la
//  traducción al inglés y la mejora de prompt en Imagen y Vídeo
//
//  Ambas operaciones usan los separadores de `SeparadoresTerminosFijados`: el modelo local no conserva
//  los marcadores del backend. Fuera de alcance la vista previa, deshacer y el modo sin red.
//

import Foundation
import GestorModelosCore

/// Operación activa de traducción o mejora sobre Imagen o Vídeo.
nonisolated enum OperacionPromptEstudio: Equatable, Sendable {
    case traducirIngles(ModalidadMejoraPrompt)
    case mejorar(ModalidadMejoraPrompt)

    var etiquetaProgreso: String {
        switch self {
        case .traducirIngles: TextosZona02a.t("zona02a.estudioalmacenestudioglosariopro.001")
        case .mejorar: TextosZona02a.t("zona02a.estudioalmacenestudioglosariopro.016")
        }
    }
}

extension ModalidadEstudio {
    /// Convierte Imagen o Vídeo a la modalidad del contrato `mejora-prompt`.
    /// Otras modalidades devuelven `nil` porque la mejora de prompts solo cubre
    /// Imagen y Vídeo.
    nonisolated var modalidadGlosarioPrompt: ModalidadMejoraPrompt? {
        switch self {
        case .imagen: .imagen
        case .video: .video
        case .voz, .musica, .sfx, .audio, .texto, .tresD: nil
        }
    }
}

/// Resultado de procesar un prompt con separadores: el texto montado o la confirmación de que no hacía falta cambio.
enum ResultadoProcesoPrompt {
    case cambiado(String)
    case sinCambios
}

extension AlmacenEstudio {
    /// Plan de protección actual para el texto redactado en Imagen o Vídeo.
    func planGlosarioActual(para modalidad: ModalidadEstudio) -> PlanProteccionGlosario {
        guard let mod = modalidad.modalidadGlosarioPrompt else {
            return .vacio(para: prompt)
        }
        return glosarioPrompt.planProteccion(para: prompt, modalidad: mod)
    }

    /// Cancela una traducción o mejora en curso sin alterar el prompt original.
    func cancelarOperacionPrompt() {
        guard operacionPromptEnCurso != nil else { return }
        tareaOperacionPrompt?.cancel()
        tareaOperacionPrompt = nil
        idOperacionPrompt = nil
        operacionPromptEnCurso = nil
        errorPromptGlosario = nil
        avisoPromptGlosario = TextosZona02a.t("zona02a.estudioalmacenestudioglosariopro.002")
    }

    /// Lanza la traducción al inglés del prompt en Imagen o Vídeo protegiendo el glosario.
    func lanzarTraduccionPrompt(para modalidad: ModalidadEstudio) {
        guard operacionPromptEnCurso == nil else { return }
        tareaOperacionPrompt = Task { [weak self] in
            guard let self else { return }
            await self.traducirPromptAlIngles(para: modalidad)
        }
    }

    /// Lanza la mejora de prompt en Imagen o Vídeo protegiendo el glosario.
    func lanzarMejoraPrompt(para modalidad: ModalidadEstudio) {
        guard operacionPromptEnCurso == nil else { return }
        tareaOperacionPrompt = Task { [weak self] in
            guard let self else { return }
            await self.mejorarPromptConGlosario(para: modalidad)
        }
    }

    /// Traduce el prompt al inglés protegiendo los términos fijados del glosario.
    func traducirPromptAlIngles(para modalidad: ModalidadEstudio) async {
        await ejecutarOperacionPrompt(.traducirIngles, para: modalidad)
    }

    /// Mejora el prompt de Imagen o Vídeo protegiendo los términos fijados del glosario.
    func mejorarPromptConGlosario(para modalidad: ModalidadEstudio) async {
        await ejecutarOperacionPrompt(.mejorar, para: modalidad)
    }

    private func ejecutarOperacionPrompt(_ operacion: OperacionMejoraPrompt,
                                         para modalidad: ModalidadEstudio) async {
        guard let mod = modalidad.modalidadGlosarioPrompt else {
            errorPromptGlosario = TextosZona02a.t("zona02a.estudioalmacenestudioglosariopro.003")
            return
        }
        guard operacionPromptEnCurso == nil else {
            errorPromptGlosario = TextosZona02a.t("zona02a.estudioalmacenestudioglosariopro.004")
            return
        }

        let promptInicial = prompt
        // Se valida el prompt crudo: `PlanEstudio.sanear` recorta a `maxPrompt` y ocultaría el exceso.
        guard promptInicial.count <= PlanEstudio.maxPrompt else {
            errorPromptGlosario = TextosZona02a.t("zona02a.estudioalmacenestudioglosariopro.005", String(describing: (PlanEstudio.maxPrompt)))
            return
        }
        let textoLimpio = PlanEstudio.sanear(promptInicial).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !textoLimpio.isEmpty else {
            errorPromptGlosario = TextosZona02a.t("zona02a.estudioalmacenestudioglosariopro.006")
            return
        }
        guard !textoLimpio.contains("⟦"), !textoLimpio.contains("⟧") else {
            errorPromptGlosario = TextosZona02a.t("zona02a.estudioalmacenestudioglosariopro.007")
            return
        }

        let plan = glosarioPrompt.planProteccion(para: textoLimpio, modalidad: mod)

        avisoPromptGlosario = nil
        errorPromptGlosario = nil
        previaPrompt = nil
        let identidad = UUID()
        idOperacionPrompt = identidad
        operacionPromptEnCurso = operacion == .traducirIngles
            ? .traducirIngles(mod)
            : .mejorar(mod)

        // Solo la operación vigente escribe en el estado. Cancelar retira la identidad en el acto, así que una
        // operación cancelada que termina tarde no borra el estado, el aviso ni el asa de la siguiente.
        func esVigente() -> Bool { idOperacionPrompt == identidad }
        defer {
            if esVigente() {
                operacionPromptEnCurso = nil
                tareaOperacionPrompt = nil
                idOperacionPrompt = nil
            }
        }

        do {
            let resultado = try await procesarConSeparadores(operacion, modalidad: mod, plan: plan)
            guard esVigente(), !Task.isCancelled else { return }
            presentarPreviaPrompt(resultado, operacion: operacion, modalidad: mod,
                                  promptInicial: promptInicial, plan: plan)
        } catch is CancellationError {
            // El aviso «cancelada» lo escribe cancelarOperacionPrompt; aquí no se toca el estado.
            return
        } catch {
            guard esVigente(), !Task.isCancelled else { return }
            errorPromptGlosario = Self.mensajeErrorPrompt(error)
        }
    }

    /// Envía el prompt con separadores numerados y devuelve el resultado con los términos literales.
    /// Prueba los formatos en orden: si el modelo pierde un separador o no devuelve una salida utilizable,
    /// pasa al siguiente (el backend ya reintenta con más presupuesto dentro de cada llamada).
    /// Sin términos fijados basta una llamada.
    func procesarConSeparadores(_ operacion: OperacionMejoraPrompt,
                                        modalidad: ModalidadMejoraPrompt,
                                        plan: PlanProteccionGlosario) async throws -> ResultadoProcesoPrompt {
        let formatos = plan.coincidencias.isEmpty
            ? [SeparadoresTerminosFijados.formatos[0]]
            : SeparadoresTerminosFijados.formatos
        for formato in formatos {
            try Task.checkCancellation()
            let respuesta: RespuestaMejoraPrompt
            do {
                respuesta = try await cliente.mejorarPrompt(EntradaMejoraPrompt(
                    operacion: operacion,
                    modalidad: modalidad,
                    texto: SeparadoresTerminosFijados.preparar(plan, formato: formato)
                ))
            } catch ErrorBackend.datosNoValidos(_) {
                continue
            }
            switch respuesta.estado {
            case "ok", "en_cache":
                guard let devuelto = respuesta.textoResultado,
                      let montado = SeparadoresTerminosFijados.reconstruir(devuelto, plan: plan, formato: formato) else {
                    continue
                }
                return .cambiado(montado)
            case "sin_cambios":
                return .sinCambios
            case "error" where respuesta.error?.codigo == "salida-no-valida":
                continue
            default:
                throw ErrorBackend.fallo(codigo: respuesta.estado, mensaje: Self.mensajeEstadoNoUtilizable(respuesta))
            }
        }
        throw ErrorBackend.datosNoValidos(TextosZona02a.t("zona02a.estudioalmacenestudioglosariopro.008"))
    }

    /// Presenta la propuesta como vista previa: el prompt solo cambia cuando la persona pulsa «Aplicar».
    private func presentarPreviaPrompt(_ resultado: ResultadoProcesoPrompt,
                                       operacion: OperacionMejoraPrompt,
                                       modalidad: ModalidadMejoraPrompt,
                                       promptInicial: String,
                                       plan: PlanProteccionGlosario) {
        guard prompt == promptInicial else {
            errorPromptGlosario = TextosZona02a.t("zona02a.estudioalmacenestudioglosariopro.009")
            return
        }
        switch resultado {
        case .cambiado(let texto):
            previaPrompt = PreviaPromptEstudio(
                operacion: operacion,
                modalidad: modalidad,
                textoOriginal: promptInicial,
                textoPropuesto: texto,
                terminosProtegidos: plan.terminosAplicados.map(\.termino)
            )
            avisoPromptGlosario = nil
        case .sinCambios:
            previaPrompt = nil
            avisoPromptGlosario = TextosZona02a.t("zona02a.estudioalmacenestudioglosariopro.010")
        }
        errorPromptGlosario = nil
    }

    private static func mensajeEstadoNoUtilizable(_ respuesta: RespuestaMejoraPrompt) -> String {
        if respuesta.estado == "requiere_carga" {
            if let ident = respuesta.accionSugerida?.ident, !ident.isEmpty {
                return TextosZona02a.t("zona02a.estudioalmacenestudioglosariopro.011", String(describing: (NombreModelo.presentable(ident))))
            }
            return TextosZona02a.t("zona02a.estudioalmacenestudioglosariopro.012")
        }
        return respuesta.error?.mensaje
            ?? respuesta.motivo
            ?? TextosZona02a.t("zona02a.estudioalmacenestudioglosariopro.013")
    }

    static func mensajeErrorPrompt(_ error: Error) -> String {
        if case let ErrorBackend.datosNoValidos(detalle) = error {
            return TextosZona02a.t("zona02a.estudioalmacenestudioglosariopro.014", String(describing: (detalle)))
        }
        if case let ErrorBackend.fallo(_, mensaje) = error {
            return mensaje
        }
        return TextosZona02a.t("zona02a.estudioalmacenestudioglosariopro.015")
    }
}

//
//  AlmacenEstudio+SFX.swift — selección de componentes y generación de efectos de sonido.
//

import Foundation
import GestorModelosCore

enum TextoEstudioSFX {
    private static let prefijo = "estudio.sfx."

    static func texto(_ clave: String, respaldo: String) -> String {
        TextosBrida.texto(prefijo + clave, respaldo: respaldo)
    }

    static func formato(_ clave: String, respaldo: String, _ argumentos: CVarArg...) -> String {
        String(format: texto(clave, respaldo: respaldo), locale: IdiomaApp.localeActiva,
               arguments: argumentos)
    }
}

extension AlmacenEstudio {
    var modelosSFX: [RecursoGenerar] {
        guard let recursos else { return [] }
        let familias = Set(recursos.plantillas
            .filter { $0.tipo == .sfx && $0.modo == .txt2sfx }
            .flatMap(\.familias))
        return recursos.recursos.filter { recurso in
            recurso.verificado != false && recurso.motor == "comfyui"
                && familias.contains(recurso.familia ?? "")
                && recurso.plantillas.contains { referencia in
                    guard let plantilla = recursos.plantilla(referencia) else { return false }
                    return plantilla.tipo == .sfx && plantilla.modo == .txt2sfx
                }
        }
    }

    var modeloSFX: RecursoGenerar? { modelosSFX.first { $0.id == modeloSFXId } }

    /// La receta que se haría con el modelo que aún no está.
    var plantillaPorInstalarSFX: PlantillaRecursoGenerar? { plantillaPorInstalar(.sfx, modoSFX) }

    func plantillaPorInstalar(_ tipo: TipoGeneracion, _ modo: ModoGeneracion) -> PlantillaRecursoGenerar? {
        let suyas = recursos?.plantillas.filter { $0.tipo == tipo && $0.modeloOficial?.seOfrece == true } ?? []
        return suyas.first { $0.modo == modo } ?? suyas.first
    }

    var plantillaSFX: PlantillaRecursoGenerar? {
        guard let modeloSFX, let recursos else { return nil }
        return modeloSFX.plantillas.lazy.compactMap { recursos.plantilla($0) }
            .first { $0.tipo == .sfx && $0.modo == modoSFX }
    }

    var codificadoresSFX: [RecursoGenerar] {
        guard let plantillaSFX, let recursos else { return [] }
        return PlanEstudio.candidatosComponente("codificador", plantilla: plantillaSFX, en: recursos)
    }

    var codificadorSFX: RecursoGenerar? {
        let candidatos = codificadoresSFX
        if let elegido = componentesElegidos["codificador"],
           let coincidencia = candidatos.first(where: { $0.id == elegido }) { return coincidencia }
        return candidatos.first
    }

    var motivoBloqueoSFX: String? { motivoBloqueoSFX(conTexto: false) }

    func motivoBloqueoSFX(conTexto: Bool) -> String? {
        switch carga {
        case .sinLeer, .cargando:
            return TextoEstudioSFX.texto("bloqueo.inventario.sfx", respaldo: "Espera a que termine la lectura del inventario SFX.")
        case .error:
            return TextoEstudioSFX.texto("bloqueo.inventario.reintentar", respaldo: "Reintenta la lectura del inventario SFX.")
        case .listo:
            break
        }
        guard let recursos else {
            return TextoEstudioSFX.texto("bloqueo.inventario", respaldo: "Espera un momento: Brida está mirando qué modelos tienes.")
        }
        guard recursos.motores["comfyui"]?.instalado == true else {
            return TextoEstudioSFX.texto("bloqueo.comfyui", respaldo: "Instala ComfyUI para generar efectos de sonido.")
        }
        guard modeloSFX != nil else {
            return modelosSFX.isEmpty
                ? TextoEstudioSFX.texto("bloqueo.modelo.instalar", respaldo: "Instala Stable Audio 3 Small-SFX.")
                : TextoEstudioSFX.texto("bloqueo.modelo.elegir", respaldo: "Elige un modelo de efectos de sonido.")
        }
        guard let plantillaSFX else {
            return TextoEstudioSFX.texto("bloqueo.receta", respaldo: "El modelo elegido no tiene una receta SFX compatible.")
        }
        if !conTexto && plantillaSFX.requierePrompt && promptEfectivo(para: .sfx)
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return TextoEstudioSFX.texto("bloqueo.descripcion", respaldo: "Describe el efecto de sonido.")
        }
        if plantillaSFX.componentes?["codificador"] != nil {
            guard !codificadoresSFX.isEmpty else {
                return TextoEstudioSFX.texto("bloqueo.codificador", respaldo: "Falta T5Gemma para Stable Audio 3 Small-SFX.")
            }
            if codificadoresSFX.count > 1, componentesElegidos["codificador"] == nil {
                return TextoEstudioSFX.texto("bloqueo.codificador.elegir", respaldo: "Elige un codificador de texto instalado.")
            }
        }
        if !colaEstudioCargada, let trabajo, !trabajo.terminado { return trabajo.mensajeEnCurso }
        if enviando { return TextoEstudioSFX.texto("enviando", respaldo: "Enviando…") }
        return nil
    }

    func elegirModeloSFX(_ id: String) {
        modeloSFXId = id
        if let primerCodificador = codificadoresSFX.first {
            componentesElegidos["codificador"] = primerCodificador.id
        } else {
            componentesElegidos["codificador"] = nil
        }
    }

    func componentesSFX() -> ComponentesGenerar? {
        guard plantillaSFX?.componentes?["codificador"] != nil,
              let codificador = codificadorSFX else { return nil }
        return ComponentesGenerar(codificador: ComponenteGenerar(id: codificador.id, sha256: codificador.sha256))
    }

    func generarSFX() async {
        if colaEstudioCargada {
            await encolarGeneracionEstudio(lote: 1)
            return
        }
        guard motivoBloqueoSFX == nil, let plantillaSFX, let modeloSFX else { return }
        enviando = true
        errorEnvio = nil
        defer { enviando = false }
        do {
            let semillaEnviada = semillaSFXFija ? semillaSFX : nil
            let parametros = try ParametrosGeneracion(
                pasos: pasosSFX, seed: semillaEnviada, lote: 1, duracion: duracionSFX).limitados(a: plantillaSFX.parametros)
            let entrada = EntradaGenerar(
                tipo: .sfx, modo: modoSFX, motorId: modeloSFX.motor,
                plantilla: PlantillaGenerar(id: plantillaSFX.id, version: plantillaSFX.version),
                modelo: ModeloGenerar(id: modeloSFX.id, sha256: modeloSFX.sha256, revision: modeloSFX.revision),
                prompt: promptEfectivo(para: .sfx),
                parametros: parametros,
                componentes: componentesSFX(), efimero: !guardarSiempreAutomaticamente)
            let respuesta = try await cliente.generar(entrada)
            guard let jobId = respuesta.jobId else {
                errorEnvio = TextoEstudioSFX.texto("error.trabajo.crear", respaldo: "El trabajo SFX no se pudo crear.")
                return
            }
            registrarHistorialGeneracion(modalidad: .sfx, semillaEnviada: semillaEnviada, jobId: jobId)
            alRegistrarUso?(IdentidadModeloRecomendados.repo(de: modeloSFX), ModalidadBrida.sfx.rawValue)
            var nuevo = TrabajoEstudio(jobId: jobId, estado: respuesta.estado,
                                       paso: TextoEstudioSFX.texto("estado.cola", respaldo: "En cola"),
                                       hechos: respuesta.progreso?.hechos, total: respuesta.progreso?.total,
                                       vistaPrevia: nil, salidas: [], semilla: nil, metricas: nil,
                                       error: nil, cancelable: respuesta.cancelable ?? true)
            nuevo.efimero = entrada.efimero
            nuevo.modalidad = .sfx
            trabajo = nuevo
            observar(jobId)
        } catch {
            errorEnvio = Self.texto(error)
        }
    }
}

//
//  AlmacenEstudio+Audio.swift — modalidad Audio: modos, entrada, componentes y generación.
//
//  Audio general (texto a audio), ambiente y transformación de un audio de entrada
//  (audio a audio) con las plantillas de audio instaladas que ejecuta ComfyUI.
//

import AppKit
import Foundation
import GestorModelosCore

/// Textos de la modalidad Audio (catálogo ES/EN/ZH con prefijo `estudio.audio.`).
nonisolated enum TextoEstudioAudio {
    private static let prefijo = "estudio.audio."

    static func texto(_ clave: String, respaldo: String) -> String {
        TextosBrida.texto(prefijo + clave, respaldo: respaldo)
    }

    static func formato(_ clave: String, respaldo: String, _ argumentos: CVarArg...) -> String {
        String(format: texto(clave, respaldo: respaldo), locale: IdiomaApp.localeActiva,
               arguments: argumentos)
    }
}

extension AlmacenEstudio {
    /// Modos de audio que declaran las plantillas instaladas: texto a audio y transformación.
    var modosAudioDisponibles: [ModoGeneracion] {
        guard let recursos else { return [] }
        return [.txt2audio, .audio2audio].filter { PlanEstudio.modoUtilizable(.audio, modo: $0, en: recursos) }
    }

    var modelosAudio: [RecursoGenerar] {
        guard let recursos else { return [] }
        let familias = Set(recursos.plantillas
            .filter { $0.tipo == .audio && $0.modo == modoAudio }
            .flatMap(\.familias))
        return recursos.recursos.filter { recurso in
            recurso.verificado != false && recurso.motor == "comfyui"
                && familias.contains(recurso.familia ?? "")
                && recurso.plantillas.contains { referencia in
                    guard let plantilla = recursos.plantilla(referencia) else { return false }
                    return plantilla.tipo == .audio && plantilla.modo == modoAudio
                }
        }
    }

    var modeloAudio: RecursoGenerar? { modelosAudio.first { $0.id == modeloAudioId } }

    var plantillaPorInstalarAudio: PlantillaRecursoGenerar? { plantillaPorInstalar(.audio, modoAudio) }

    var plantillaAudio: PlantillaRecursoGenerar? {
        guard let modeloAudio, let recursos else { return nil }
        return modeloAudio.plantillas.lazy.compactMap { recursos.plantilla($0) }
            .first { $0.tipo == .audio && $0.modo == modoAudio }
    }

    var codificadoresAudio: [RecursoGenerar] {
        guard let plantillaAudio, let recursos else { return [] }
        return PlanEstudio.candidatosComponente("codificador", plantilla: plantillaAudio, en: recursos)
    }

    var codificadorAudio: RecursoGenerar? {
        let candidatos = codificadoresAudio
        if let elegido = componentesElegidos["codificador"],
           let coincidencia = candidatos.first(where: { $0.id == elegido }) { return coincidencia }
        return candidatos.first
    }

    var motivoBloqueoAudio: String? { motivoBloqueoAudio(conTexto: false) }

    func motivoBloqueoAudio(conTexto: Bool) -> String? {
        switch carga {
        case .sinLeer, .cargando:
            return TextoEstudioAudio.texto("bloqueo.inventario.audio", respaldo: "Espera un momento: Brida está mirando qué modelos de audio tienes.")
        case .error:
            return TextoEstudioAudio.texto("bloqueo.inventario.reintentar", respaldo: "Brida no pudo ver qué modelos de audio tienes. Vuelve a intentarlo.")
        case .listo:
            break
        }
        guard let recursos else {
            return TextoEstudioAudio.texto("bloqueo.inventario", respaldo: "Espera un momento: Brida está mirando qué modelos tienes.")
        }
        guard recursos.motores["comfyui"]?.instalado == true else {
            return TextoEstudioAudio.texto("bloqueo.comfyui", respaldo: "Instala ComfyUI para generar audio.")
        }
        guard modeloAudio != nil else {
            return modelosAudio.isEmpty
                ? TextoEstudioAudio.texto("bloqueo.modelo.instalar", respaldo: "Instala Stable Audio 3 Small.")
                : TextoEstudioAudio.texto("bloqueo.modelo.elegir", respaldo: "Elige un modelo de audio.")
        }
        guard let plantillaAudio else {
            return TextoEstudioAudio.texto("bloqueo.receta", respaldo: "El modelo elegido no tiene una receta de audio compatible.")
        }
        if !conTexto && plantillaAudio.requierePrompt && promptEfectivo(para: .audio)
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return TextoEstudioAudio.texto("bloqueo.descripcion", respaldo: "Describe el audio o la transformación.")
        }
        if plantillaAudio.entradasRequeridas.contains("audio"), entradaAudioAudio == nil {
            return TextoEstudioAudio.texto("bloqueo.entrada", respaldo: "Elige el audio que quieres transformar.")
        }
        if plantillaAudio.componentes?["codificador"] != nil {
            guard !codificadoresAudio.isEmpty else {
                return TextoEstudioAudio.texto("bloqueo.codificador", respaldo: "Falta T5Gemma para Stable Audio 3.")
            }
            if codificadoresAudio.count > 1, componentesElegidos["codificador"] == nil {
                return TextoEstudioAudio.texto("bloqueo.codificador.elegir", respaldo: "Elige un codificador de texto instalado.")
            }
        }
        if let trabajo, !trabajo.terminado { return trabajo.mensajeEnCurso }
        if enviando { return TextoEstudioAudio.texto("enviando", respaldo: "Enviando…") }
        return nil
    }

    func elegirModoAudio(_ modo: ModoGeneracion) {
        guard modosAudioDisponibles.contains(modo) else { return }
        modoAudio = modo
        if !modelosAudio.contains(where: { $0.id == modeloAudioId }) {
            elegirModeloAudio(recursos?.inicial(de: modelosAudio, tipo: .audio, modo: modo)?.id ?? "")
        } else {
            aplicarDefectosAudio()
        }
        if modo != .audio2audio { entradaAudioAudio = nil }
    }

    func elegirModeloAudio(_ id: String) {
        modeloAudioId = id
        aplicarDefectosAudio()
        if let primerCodificador = codificadoresAudio.first {
            componentesElegidos["codificador"] = primerCodificador.id
        } else {
            componentesElegidos["codificador"] = nil
        }
    }

    private func aplicarDefectosAudio() {
        guard let plantillaAudio else { return }
        let p = plantillaAudio.parametros
        duracionAudio = p["duracion"]?.defecto?.numero ?? 8
        pasosAudio = Int((p["pasos"]?.defecto?.numero ?? 8).rounded())
        if let denoise = p["denoise"]?.defecto?.numero { denoiseAudio = denoise }
    }

    func componentesAudio() -> ComponentesGenerar? {
        guard plantillaAudio?.componentes?["codificador"] != nil,
              let codificador = codificadorAudio else { return nil }
        return ComponentesGenerar(codificador: ComponenteGenerar(id: codificador.id, sha256: codificador.sha256))
    }

    /// Copia el audio de entrada elegido para transformar (audio a audio).
    func confirmarArchivoAudio() {
        guard let url = archivoPorConfirmar else { return }
        do {
            entradaAudioAudio = try copiarEntradaAudio(url)
            errorEntrada = nil
        } catch {
            errorEntrada = ErrorLegible.causa(error)
        }
        archivoPorConfirmar = nil
    }

    func generarAudio() async {
        guard motivoBloqueoAudio == nil, let plantillaAudio, let modeloAudio else { return }
        enviando = true
        errorEnvio = nil
        defer { enviando = false }
        do {
            let semillaEnviada = semillaAudioFija ? semillaAudio : nil
            let parametros = try ParametrosGeneracion(
                pasos: plantillaAudio.parametros["pasos"] != nil ? pasosAudio : nil,
                seed: semillaEnviada,
                lote: 1,
                denoise: plantillaAudio.parametros["denoise"] != nil && modoAudio == .audio2audio ? denoiseAudio : nil,
                duracion: duracionAudio).limitados(a: plantillaAudio.parametros)
            var entradas: [EntradaImagenGenerar] = []
            if modoAudio == .audio2audio, let audio = entradaAudioAudio {
                entradas.append(EntradaImagenGenerar(rol: "audio", ruta: audio.ruta))
            }
            let entrada = EntradaGenerar(
                tipo: .audio, modo: modoAudio, motorId: modeloAudio.motor,
                plantilla: PlantillaGenerar(id: plantillaAudio.id, version: plantillaAudio.version),
                modelo: ModeloGenerar(id: modeloAudio.id, sha256: modeloAudio.sha256, revision: modeloAudio.revision),
                prompt: promptEfectivo(para: .audio),
                parametros: parametros, entradas: entradas, componentes: componentesAudio(),
                efimero: !guardarSiempreAutomaticamente)
            let respuesta = try await cliente.generar(entrada)
            guard let jobId = respuesta.jobId else {
                errorEnvio = TextoEstudioAudio.texto("error.trabajo.crear", respaldo: "El trabajo de audio no se pudo crear.")
                return
            }
            registrarHistorialGeneracion(modalidad: .audio, semillaEnviada: semillaEnviada, jobId: jobId)
            alRegistrarUso?(IdentidadModeloRecomendados.repo(de: modeloAudio), ModalidadBrida.audioVoz.rawValue)
            var nuevo = TrabajoEstudio(jobId: jobId, estado: respuesta.estado,
                                       paso: TextoEstudioAudio.texto("estado.cola", respaldo: "En cola"),
                                       hechos: respuesta.progreso?.hechos, total: respuesta.progreso?.total,
                                       vistaPrevia: nil, salidas: [], semilla: nil, metricas: nil,
                                       error: nil, cancelable: respuesta.cancelable ?? true)
            nuevo.efimero = entrada.efimero
            nuevo.modalidad = .audio
            trabajo = nuevo
            observar(jobId)
        } catch {
            errorEnvio = Self.texto(error)
        }
    }
}

//
//  AlmacenEstudio+PromptPrevia.swift — vista previa antes de reemplazar el prompt,
//  deshacer por modalidad y «traducir al inglés al generar» en Imagen y Vídeo
//
//  La vista previa nunca pisa el prompt: la propuesta espera a que la persona pulse
//  «Aplicar». Al aplicar, el texto anterior entra en la pila de deshacer de su modalidad.
//  «Traducir al inglés al generar» prepara el texto que viaja al backend sin tocar el
//  prompt redactado, de modo que el original se conserva siempre.
//

import Foundation
import GestorModelosCore

/// Propuesta de traducción o mejora pendiente de aplicar o descartar.
nonisolated struct PreviaPromptEstudio: Equatable, Sendable {
    let operacion: OperacionMejoraPrompt
    let modalidad: ModalidadMejoraPrompt
    let textoOriginal: String
    let textoPropuesto: String
    let terminosProtegidos: [String]

    var titulo: String {
        operacion == .traducirIngles ? TextosZona02a.t("zona02a.estudioalmacenestudiopromptprevi.001") : TextosZona02a.t("zona02a.estudioalmacenestudiopromptprevi.002")
    }
}

/// Texto ya preparado para enviarse al generar: solo vale mientras el prompt siga siendo el original.
nonisolated struct PromptPreparadoGenerar: Equatable, Sendable {
    let original: String
    let texto: String
    let traducido: Bool
}

nonisolated protocol PreferenciasPromptEstudioProtocolo: Sendable {
    func leer(_ clave: String) -> Bool
    func escribir(_ valor: Bool, clave: String)
}

nonisolated enum PreferenciasPromptEstudio {
    static let claveImagen = "estudio.prompt.traducirAlGenerar.imagen"
    static let claveVideo = "estudio.prompt.traducirAlGenerar.video"
}

/// Persistencia real: las mismas claves que usa el resto de preferencias del Estudio.
nonisolated struct PreferenciasPromptEstudioUserDefaults: PreferenciasPromptEstudioProtocolo {
    func leer(_ clave: String) -> Bool { UserDefaults.standard.bool(forKey: clave) }
    func escribir(_ valor: Bool, clave: String) { UserDefaults.standard.set(valor, forKey: clave) }
}

/// Doble en memoria para pruebas: no toca las preferencias reales de la persona.
nonisolated final class PreferenciasPromptEstudioMemoria: PreferenciasPromptEstudioProtocolo, @unchecked Sendable {
    private let lock = NSLock()
    private var valores: [String: Bool]

    init(valores: [String: Bool] = [:]) {
        self.valores = valores
    }

    func leer(_ clave: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return valores[clave] ?? false
    }

    func escribir(_ valor: Bool, clave: String) {
        lock.lock()
        defer { lock.unlock() }
        valores[clave] = valor
    }
}

extension AlmacenEstudio {
    // MARK: - Vista previa

    /// Aplica la propuesta pendiente: guarda antes el texto anterior en la pila de su modalidad.
    func aplicarPreviaPrompt() {
        guard let previa = previaPrompt else { return }
        guard prompt == previa.textoOriginal else {
            previaPrompt = nil
            errorPromptGlosario = TextosZona02a.t("zona02a.estudioalmacenestudiopromptprevi.003")
            avisoPromptGlosario = nil
            return
        }
        var pila = pilasDeshacerPrompt[previa.modalidad] ?? []
        pila.append(previa.textoOriginal)
        pilasDeshacerPrompt[previa.modalidad] = pila
        prompt = previa.textoPropuesto
        previaPrompt = nil
        avisoPromptGlosario = previa.operacion == .traducirIngles
            ? TextosZona02a.t("zona02a.estudioalmacenestudiopromptprevi.004")
            : TextosZona02a.t("zona02a.estudioalmacenestudiopromptprevi.005")
        errorPromptGlosario = nil
    }

    /// Descarta la propuesta: el prompt redactado no se toca.
    func descartarPreviaPrompt() {
        guard previaPrompt != nil else { return }
        previaPrompt = nil
        avisoPromptGlosario = TextosZona02a.t("zona02a.estudioalmacenestudiopromptprevi.010")
        errorPromptGlosario = nil
    }

    // MARK: - Deshacer por modalidad

    func puedeDeshacerPrompt(para modalidad: ModalidadEstudio) -> Bool {
        guard let mod = modalidad.modalidadGlosarioPrompt else { return false }
        return !(pilasDeshacerPrompt[mod] ?? []).isEmpty
    }

    /// Restaura literalmente el prompt anterior de la modalidad indicada.
    @discardableResult
    func deshacerPrompt(para modalidad: ModalidadEstudio) -> Bool {
        guard let mod = modalidad.modalidadGlosarioPrompt,
              var pila = pilasDeshacerPrompt[mod],
              let anterior = pila.popLast() else { return false }
        pilasDeshacerPrompt[mod] = pila
        prompt = anterior
        previaPrompt = nil
        avisoPromptGlosario = TextosZona02a.t("zona02a.estudioalmacenestudiopromptprevi.006")
        errorPromptGlosario = nil
        return true
    }

    // MARK: - Traducir al inglés al generar

    func estaActivadoTraducirAlGenerar(para modalidad: ModalidadEstudio) -> Bool {
        switch modalidad {
        case .imagen: traducirAlGenerarImagen
        case .video: traducirAlGenerarVideo
        case .voz, .musica, .sfx, .audio, .texto, .tresD: false
        }
    }

    func fijarTraducirAlGenerar(_ activo: Bool, para modalidad: ModalidadEstudio) {
        switch modalidad {
        case .imagen:
            traducirAlGenerarImagen = activo
            preferenciasPrompt.escribir(activo, clave: PreferenciasPromptEstudio.claveImagen)
        case .video:
            traducirAlGenerarVideo = activo
            preferenciasPrompt.escribir(activo, clave: PreferenciasPromptEstudio.claveVideo)
        case .voz, .musica, .sfx, .audio, .texto, .tresD:
            break
        }
    }

    /// Texto preparado que se enviará al generar: solo si el prompt sigue siendo el original.
    func textoPromptPreparado(para modalidad: ModalidadEstudio) -> String? {
        guard let mod = modalidad.modalidadGlosarioPrompt,
              let listo = promptPreparado[mod],
              listo.original == prompt else { return nil }
        return listo.texto
    }

    /// Prepara el prompt antes de generar. Devuelve `false` con un error visible cuando la
    /// traducción falla o no hay modelo disponible: así no se lanza una generación rota.
    func prepararPromptParaGenerar(para modalidad: ModalidadEstudio) async -> Bool {
        guard let mod = modalidad.modalidadGlosarioPrompt else { return true }
        guard estaActivadoTraducirAlGenerar(para: modalidad) else {
            promptPreparado[mod] = nil
            return true
        }
        guard prompt.count <= PlanEstudio.maxPrompt else {
            errorPromptGlosario = TextosZona02a.t("zona02a.estudioalmacenestudiopromptprevi.007", String(describing: (PlanEstudio.maxPrompt)))
            return false
        }
        let texto = PlanEstudio.sanear(prompt).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !texto.isEmpty else { return true }
        guard !texto.contains("⟦"), !texto.contains("⟧") else {
            errorPromptGlosario = TextosZona02a.t("zona02a.estudioalmacenestudiopromptprevi.008")
            return false
        }
        if let listo = promptPreparado[mod], listo.original == prompt { return true }
        if DetectorIdiomaPrompt.detectar(texto)?.codigo == "en" {
            promptPreparado[mod] = PromptPreparadoGenerar(original: prompt, texto: prompt, traducido: false)
            return true
        }

        let plan = glosarioPrompt.planProteccion(para: texto, modalidad: mod)
        do {
            let resultado = try await procesarConSeparadores(.traducirIngles, modalidad: mod, plan: plan)
            switch resultado {
            case .cambiado(let montado):
                promptPreparado[mod] = PromptPreparadoGenerar(original: prompt, texto: montado, traducido: true)
                avisoPromptGlosario = TextosZona02a.t("zona02a.estudioalmacenestudiopromptprevi.009")
            case .sinCambios:
                promptPreparado[mod] = PromptPreparadoGenerar(original: prompt, texto: prompt, traducido: false)
            }
            errorPromptGlosario = nil
            return true
        } catch {
            errorPromptGlosario = TextosZona02a.t("estudio.traduccion.error", Self.mensajeErrorPrompt(error))
            return false
        }
    }
}

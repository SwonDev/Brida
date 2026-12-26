//
//  ModelosIntegracion.swift — tipos puros de la integración con macOS
//
//  Todo lo que Atajos, Spotlight y la vista previa necesitan decidir sin abrir
//  ventanas: estado de memoria, resultados de descargas y chats, validación del
//  prompt y clasificación del archivo de una generación. Las pruebas recorren
//  estos tipos sin backend, sin Atajos y sin Quick Look.
//

import Foundation
import GestorModelosCore

// MARK: - Estado de memoria

/// Fotografía de memoria que devuelve «Estado de memoria». Solo lee lo que la
/// app ya publicó: nunca inventa cifras ni carga modelos.
nonisolated struct EstadoMemoriaIntentsBrida: Equatable, Sendable {
    let modelosCargados: [String]
    let memoriaEnUsoGib: Double?
    let ramTotalGib: Double?
    let libresGib: Double?
    let alertas: Int

    static let sinLectura = EstadoMemoriaIntentsBrida(
        modelosCargados: [], memoriaEnUsoGib: nil, ramTotalGib: nil, libresGib: nil, alertas: 0)

    /// Construye la respuesta desde la salud real de Inicio. Los modelos
    /// cargados salen de los resúmenes (activo y trabajando), no de suponer.
    static func desde(_ salud: SaludInicio) -> EstadoMemoriaIntentsBrida {
        let resumenes = salud.resumenes.filter(\.estado.estaCargado)
            .map { NombreModelo.visible($0.modelo.nombre.isEmpty ? $0.modelo.id : $0.modelo.nombre).nombre }
        var cargados = resumenes
        if cargados.isEmpty, let activo = salud.activo {
            cargados = [activo.nombre]
        }
        let libres = salud.memoriaUsadaGib.map { max(0, salud.ramTotalGib - $0) }
        return EstadoMemoriaIntentsBrida(
            modelosCargados: cargados,
            memoriaEnUsoGib: salud.memoriaUsadaGib,
            ramTotalGib: salud.ramTotalGib,
            libresGib: libres,
            alertas: salud.alertas.count)
    }

    var dialogo: String {
        guard let memoriaEnUsoGib, let ramTotalGib else {
            return TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.001")
        }
        var partes: [String] = []
        if modelosCargados.isEmpty {
            partes.append(TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.002"))
        } else {
            partes.append(TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.003", [String(describing: (modelosCargados.joined(separator: ", ")))]))
        }
        partes.append(TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.004", [FormatoNumeros.gib(memoriaEnUsoGib), FormatoNumeros.gib(ramTotalGib)]))
        if let libresGib {
            partes.append(TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.005", [FormatoNumeros.gib(libresGib)]))
        }
        if alertas > 0 {
            partes.append(FormatoNumeros.plural(alertas, TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.006"), TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.007")) + ".")
        }
        return partes.joined(separator: " ")
    }
}

// MARK: - Descargas

/// Resultado de pausar o reanudar la cola desde Atajos.
nonisolated struct ResultadoDescargasIntentsBrida: Equatable, Sendable {
    enum Accion: String, Sendable, Equatable {
        case pausar
        case reanudar

        var titulo: String {
            switch self {
            case .pausar: return TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.008")
            case .reanudar: return TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.009")
            }
        }

        var verboParticipio: String {
            switch self {
            case .pausar: return TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.010")
            case .reanudar: return TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.011")
            }
        }
    }

    let accion: Accion
    let afectadas: Int
    let fallo: String?

    static func sinApp(_ accion: Accion) -> ResultadoDescargasIntentsBrida {
        ResultadoDescargasIntentsBrida(
            accion: accion, afectadas: 0,
            fallo: TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.012", [String(describing: (accion == .pausar ? TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.024") : TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.025")))]))
    }

    static func sinFilas(_ accion: Accion, motivo: String) -> ResultadoDescargasIntentsBrida {
        ResultadoDescargasIntentsBrida(accion: accion, afectadas: 0, fallo: motivo)
    }

    var dialogo: String {
        if let fallo {
            return fallo
        }
        if afectadas == 0 {
            return accion == .pausar
                ? TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.013")
                : TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.014")
        }
        return TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.015", [String(describing: (afectadas)), String(describing: (FormatoNumeros.plural(afectadas, TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.026"), TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.027")))), String(describing: (accion.verboParticipio))])
    }
}

// MARK: - Chat

/// Resultado de «Nuevo chat». El chat real lo crea `AlmacenChatVLM`.
nonisolated struct ResultadoChatIntentsBrida: Equatable, Sendable {
    let creado: Bool
    let motivo: String?

    static let listo = ResultadoChatIntentsBrida(creado: true, motivo: nil)

    static func fallo(_ motivo: String) -> ResultadoChatIntentsBrida {
        ResultadoChatIntentsBrida(creado: false, motivo: motivo)
    }

    var dialogo: String {
        if creado {
            return TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.016")
        }
        return motivo ?? TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.017")
    }
}

// MARK: - Generación

/// Plan de una generación pedida desde Atajos. Parte siempre de texto→imagen:
/// no hereda el modo ni la imagen de entrada que el Estudio tenga abiertos.
nonisolated struct PlanGeneracionAtajosBrida: Equatable, Sendable {
    let modo: ModoGeneracion
    let entradaImagen: EntradaImagenEstudio?
    let prompt: String
    let modeloId: String?

    static func textoAImagen(prompt: String, modeloId: String? = nil) -> PlanGeneracionAtajosBrida {
        PlanGeneracionAtajosBrida(modo: .txt2img, entradaImagen: nil,
                                  prompt: prompt, modeloId: modeloId)
    }
}

/// Desenlace del envío real, antes de traducirlo al diálogo de Atajos.
nonisolated enum DesenlaceGeneracionAtajos: Equatable, Sendable {
    case iniciada(jobId: String, modelo: String)
    case bloqueada(String)
    case fallo(String)
}

/// Resultado de «Generar una imagen». El trabajo real lo lanza el Estudio con
/// su guardia, su plantilla y su firma; aquí solo se traduce el desenlace.
nonisolated enum ResultadoGeneracionIntentsBrida: Equatable, Sendable {
    case iniciada(jobId: String, modelo: String)
    case bloqueada(motivo: String)
    case fallo(motivo: String)

    var dialogo: String {
        switch self {
        case .iniciada(let jobId, let modelo):
            return TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.018", [String(describing: (modelo))])
        case .bloqueada(let motivo):
            return TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.019", [String(describing: (motivo))])
        case .fallo(let motivo):
            return TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.020", [String(describing: (motivo))])
        }
    }
}

/// Validación del prompt que llega de Atajos. Es la misma puerta para voz y
/// texto: sin prompt no se envía nada, y un texto con controles no se acepta.
nonisolated enum PromptGeneracionIntentsBrida {
    static let longitudMaxima = 2000

    static func normalizar(_ bruto: String) -> Result<String, ErrorPromptIntentsBrida> {
        let limpio = bruto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return .failure(.vacio) }
        guard limpio.count <= longitudMaxima else {
            return .failure(.demasiadoLargo(longitudMaxima))
        }
        guard !limpio.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return .failure(.control)
        }
        return .success(limpio)
    }
}

nonisolated enum ErrorPromptIntentsBrida: Error, LocalizedError, Equatable {
    case vacio
    case demasiadoLargo(Int)
    case control

    var errorDescription: String? {
        switch self {
        case .vacio:
            return TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.021")
        case .demasiadoLargo(let maximo):
            return TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.022", [String(describing: (maximo))])
        case .control:
            return TextosZona02b.texto("zona02b.intentsmodelosintegracionr608swi.023")
        }
    }
}

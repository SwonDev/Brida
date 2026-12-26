//
//  AlmacenEstudio+Tipos.swift — tipos de dominio y piezas del formulario del Estudio.
//
//  Troceo estructural de AlmacenEstudio.swift: mismos tipos, mismos campos y misma
//  documentación; solo cambia el fichero. Sin cambios de comportamiento.
//

import AppKit
import Foundation
import GestorModelosCore
import Observation


enum ClasificacionRevisionRecetaCivitai: String, Sendable {
    case exacta, adaptada, incompleta

    var titulo: String {
        switch self {
        case .exacta: TextosZona02a.t("zona02a.almacenestudiotiposswift.002")
        case .adaptada: TextosZona02a.t("zona02a.almacenestudiotiposswift.003")
        case .incompleta: TextosZona02a.t("zona02a.almacenestudiotiposswift.004")
        }
    }
}

struct ResultadoAplicacionRecetaCivitai {
    let clasificacion: ClasificacionRevisionRecetaCivitai
    let faltantes: [RecursoRecetaMuestra]
    let sinAplicar: [String]

    var resumen: String {
        var mensajes = [TextosZona02a.t("zona02a.almacenestudiotiposswift.005", String(describing: (clasificacion.titulo)))]
        if !sinAplicar.isEmpty {
            mensajes.append(TextosZona02a.t("zona02a.almacenestudiotiposswift.006"))
        }
        if !faltantes.isEmpty {
            mensajes.append(TextosZona02a.t("zona02a.almacenestudiotiposswift.007"))
        }
        mensajes.append(TextosZona02a.t("zona02a.almacenestudiotiposswift.008"))
        return mensajes.joined(separator: " ")
    }
}

// MARK: - Modalidades

/// Estado de una pestaña del Estudio según el inventario real del backend.
enum DisponibilidadModalidadEstudio: String, Sendable, Equatable {
    case disponible, sinMotor, sinDato

    var activa: Bool { self == .disponible }

    /// Lo que anuncia VoiceOver; distingue «no hay dato» de «falta el motor».
    var textoAccesible: String {
        switch self {
        case .disponible: TextosZona02c.t("estudio.disponible")
        case .sinMotor: TextosZona02a.t("zona02a.almacenestudiotiposswift.009")
        case .sinDato: TextosZona02a.t("zona02a.almacenestudiotiposswift.010")
        }
    }
}

nonisolated enum ModalidadEstudio: String, Codable, CaseIterable, Identifiable, Sendable {
    case imagen, video, voz, musica, sfx, audio, texto, tresD

    var id: String { rawValue }

    var titulo: String {
        switch self {
        case .imagen: TextosZona02a.t("zona02a.almacenestudiotiposswift.011")
        case .video: TextosZona02a.t("zona02a.almacenestudiotiposswift.012")
        case .voz: TextosZona02a.t("zona02a.almacenestudiotiposswift.024")
        case .musica: TextosZona02a.t("zona02a.almacenestudiotiposswift.013")
        case .sfx: TextosZona02a.t("estudio.modo.sfx")
        case .audio: TextosBrida.texto("estudio.modo.audio", respaldo: "Ambientes")
        case .texto: TextosBrida.texto("estudio.modo.texto", respaldo: "Texto")
        case .tresD: "3D"
        }
    }

    /// Dentro de una frase: «estilo de imagen», pero «estilo de 3D».
    var tituloEnFrase: String { self == .tresD ? titulo : titulo.lowercased(with: IdiomaApp.localeActiva) }

    var icono: IconoBrida {
        switch self {
        case .imagen: .generarImagen
        case .video: .generarVideo
        case .voz: .generarVoz
        case .musica: .generarMusica
        case .audio: .generarAudio
        case .texto: .generarTexto
        case .sfx: .generarSFX
        case .tresD: .generar3D
        }
    }

    /// Atajo ⌘⌥1…8.
    var atajo: Character { Character(String((ModalidadEstudio.allCases.firstIndex(of: self) ?? 0) + 1)) }

    /// Tipos de plantilla del backend que sirven esta modalidad. La voz se
    /// publica como `audio_voz`; `voz` es la clave de la galería y de la UI.
    var tiposPublicados: Set<TipoGeneracion> {
        switch self {
        case .imagen: [.imagen]
        case .video: [.video]
        case .voz: [.voz, .audioVoz]
        case .musica: [.musica]
        case .audio: [.audio]
        case .texto: []
        case .sfx: [.sfx]
        case .tresD: [.tresD]
        }
    }

    /// Disponibilidad real, calculada de lo que publica `generar-recursos`:
    /// la pestaña solo se anuncia como disponible si hay una plantilla de su
    /// tipo cuyo motor esté instalado. Sin lectura del backend se dice «sin
    /// dato», nunca «sin motor instalado».
    static func disponibilidad(_ modalidad: ModalidadEstudio, en recursos: RespuestaRecursosGenerar?,
                               hayTexto: Bool? = nil) -> DisponibilidadModalidadEstudio {
        // macOS trae voces: leer un texto en voz alta funciona sin instalar nada, conteste o no el servicio.
        if modalidad == .voz { return .disponible }
        // El texto lo escriben los modelos de conversación, que no salen en los recursos de generación: lo dice el Inventario.
        if modalidad == .texto { return hayTexto.map { $0 ? .disponible : .sinMotor } ?? .sinDato }
        guard let recursos else { return .sinDato }
        let instalados = Set(recursos.motores.filter(\.value.instalado).map(\.key))
        let sirve = recursos.plantillas.contains {
            modalidad.tiposPublicados.contains($0.tipo) && instalados.contains($0.motor)
        }
        return sirve ? .disponible : .sinMotor
    }

    /// Motores del catálogo que sirven LLM de texto locales; espejo de `MOTORES_TEXTO` de `texto_estudio.py`.
    static let motoresTexto: Set<String> = [
        "omlx", "mtplx", "mlx-serve", "llamacpp", "llamacpp-prism", "qwegn", "strata", "splash",
        "rapid-mlx", "sushi", "uzu", "atomic", "ollama", "megakernel", "nanoattention", "mlx-vlm", "vllm-mlx",
    ]

    /// Qué produce la modalidad, para su estado vacío.
    var descripcion: String {
        switch self {
        case .imagen: TextosZona02a.t("zona02a.almacenestudiotiposswift.014")
        case .video: TextosZona02a.t("zona02a.almacenestudiotiposswift.015")
        case .voz: TextosZona02a.t("zona02a.almacenestudiotiposswift.016")
        case .musica: TextosZona02a.t("zona02a.almacenestudiotiposswift.017")
        case .audio: TextoEstudioAudio.texto(
            "descripcion", respaldo: "El sonido de un lugar, como una cafetería, o un audio transformado.")
        case .texto: TextoEstudioTexto.texto(
            "descripcion", respaldo: "Generación de texto con los LLM locales instalados.")
        case .sfx: TextosZona02a.t("estudio.modo.sfx.detalle")
        case .tresD: TextosZona02a.t("zona02a.almacenestudiotiposswift.018")
        }
    }
}

// MARK: - Piezas del formulario

/// LoRA añadida a la pila: identidad del recurso y pesos MODEL y CLIP.
nonisolated struct LoRAEnPila: Identifiable, Equatable, Sendable {
    let id: String
    let nombre: String
    let familia: String?
    let base: String?
    let sha256: String?
    /// Plantillas donde el backend dice que se puede aplicar esta LoRA.
    var plantillas: [String] = []
    var bytes: Int?
    var compatibleCon: [String] = []
    var motivoCompatibilidad: String?
    var palabras: [String] = []
    var activo: Bool = true
    /// Solo una afirmación verificada permite confiar en N pasos del nombre.
    var verificado: Bool? = nil
    var pesoRecomendado: Double? = nil
    var pesoClipRecomendado: Double? = nil
    var aceleradora: Bool? = nil
    var pasosSugeridos: Int? = nil
    var cfgSugerido: Double? = nil
    var peso: Double = 1
    var pesoClip: Double = 1

    var esAceleradora: Bool { aceleradora ?? (pasosSugeridos != nil || cfgSugerido != nil) }
}

/// Revisión y licencia para la ficha de cada candidato musical.
nonisolated struct DatosCandidatoMusical: Equatable, Sendable {
    let revision: String?
    let huella: String?
    let licencia: String?
    let advertencia: String?
    /// Etiqueta de origen real del recurso («Hugging Face · repo»); nil si no la publica.
    let origen: String?
}

nonisolated enum PresentacionCandidatoMusical {
    static func datos(_ recurso: RecursoGenerar) -> DatosCandidatoMusical {
        // La revisión puede venir declarada en el recurso o resuelta por el
        // backend desde su ficha de procedencia (.hf.json / .civitai.json).
        let candidatas = [recurso.revision, recurso.procedencia?.revision]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        let revision = candidatas.first { !$0.isEmpty }
        let licenciaDeclarada = recurso.licencia?.trimmingCharacters(in: .whitespacesAndNewlines)
        let esPesoYuE2 = recurso.familia == "yue2" && recurso.carpeta == "checkpoints"
        let licencia = licenciaDeclarada.flatMap { $0.isEmpty ? nil : $0 }
            ?? (esPesoYuE2 ? "CC BY-NC 4.0" : nil)
        let requiereAviso = licencia?.lowercased().replacingOccurrences(of: " ", with: "-").contains("by-nc") == true
        return DatosCandidatoMusical(
            revision: revision,
            huella: recurso.sha256,
            licencia: licencia,
            advertencia: requiereAviso
                ? TextosZona02a.t("zona02a.almacenestudiotiposswift.019")
                : nil,
            origen: etiquetaOrigen(fuente: recurso.procedencia?.fuente ?? recurso.origen,
                                   repo: recurso.procedencia?.repo)
        )
    }

    /// Etiqueta legible del origen real del recurso. Sin dato de origen, nil:
    /// no se inventa una procedencia que el inventario no publicó.
    static func etiquetaOrigen(fuente: String?, repo: String?) -> String? {
        guard let fuente = fuente?.trimmingCharacters(in: .whitespacesAndNewlines), !fuente.isEmpty else {
            return nil
        }
        let nombre: String
        switch fuente.lowercased() {
        case "huggingface", "hf": nombre = "Hugging Face"
        case "civitai": nombre = "Civitai"
        case "local": nombre = TextosZona02a.t("zona02a.almacenestudiotiposswift.025")
        default: nombre = fuente
        }
        if let repo = repo?.trimmingCharacters(in: .whitespacesAndNewlines), !repo.isEmpty {
            return nombre + " · " + repo
        }
        return nombre
    }

    /// Ficha individual con los tres datos separados: revisión del peso,
    /// licencia del peso y runtime. Ni la licencia ni el runtime controlan la
    /// selección: son campos de datos, nunca avisos ni bloqueos.
    nonisolated struct Ficha: Equatable, Sendable, Identifiable {
        let familia: String
        let nombre: String
        let revision: String
        let licencia: String
        let runtime: String
        let advertenciaLicencia: String?
        /// Origen real del peso cuando el inventario lo publica.
        let origen: String?

        var id: String { familia }
    }

    /// Nombres de producto de cada familia musical; nunca se confunde ACE Music
    /// con ACE-Step (que es una ficha aparte).
    static func nombreProducto(_ familia: String) -> String {
        switch familia {
        case "ace_music_flash": "ACE Music v1 Flash"
        case "minimax_music3": "MiniMax Music 3"
        case "yue2": "YuE2"
        case "ace_step15": "ACE-Step 1.5"
        default: familia
        }
    }

    /// Fichas de los candidatos instalados y reales. ACE Music v1 Flash (ACE Music)
    /// ya tiene pesos verificables y encabeza la lista: es el principal de música.
    /// ACE-Step se conserva como ficha aparte (extra).
    static func fichas(_ recursos: [RecursoGenerar]) -> [Ficha] {
        let familias = ["ace_music_flash", "minimax_music3", "yue2", "ace_step15"]
        let carpetasDePeso: Set<String> = ["checkpoints", "diffusion_models", "huggingface"]
        return familias.compactMap { familia in
            guard let recurso = recursos.first(where: {
                $0.familia == familia && $0.verificado != false && !$0.esLoRA
                    && carpetasDePeso.contains($0.carpeta)
            }) else { return nil }
            let datos = datos(recurso)
            return Ficha(
                familia: familia,
                nombre: nombreProducto(familia),
                revision: datos.revision ?? TextosZona02a.t("zona02a.almacenestudiotiposswift.023"),
                licencia: datos.licencia ?? TextosZona02a.t("zona02a.almacenestudiotiposswift.001"),
                runtime: NombreModelo.motorPresentable(recurso.motor) ?? recurso.motor,
                advertenciaLicencia: datos.advertencia,
                origen: datos.origen
            )
        }
    }

}

/// Trabajo tal como lo muestra el Estudio.
nonisolated struct TrabajoEstudio: Equatable, Sendable {
    let jobId: String
    var estado: EstadoTrabajo
    var paso: String?
    var hechos: Int?
    var total: Int?
    var vistaPrevia: String?
    var salidas: [String]
    var semilla: Int?
    var metricas: MetricasGenerar?
    var error: String?
    var cancelable: Bool
    var espera: EsperaGenerar?
    /// Motivo por el que el backend aplazó la generación: no se ejecutó y no se desplazó a nadie.
    var aplazado: String?
    var efimero = false
    var guardada = false
    var descartada = false
    var efimeraHuella: String?
    var modalidad: ModalidadEstudio = .imagen
    /// Acompañamiento: la pista de la que parte, para oírla junto al resultado.
    var pista: String?

    var terminado: Bool { [.completado, .fallido, .cancelado, .error].contains(estado) }

    /// Texto del bloqueo mientras el trabajo no ha terminado: si está en cola, dice quién ocupa la memoria.
    var mensajeEnCurso: String {
        espera?.enLaCola ?? TextosZona02a.t("zona02a.almacenestudiotiposswift.020")
    }

    /// Fracción real solo si el motor aporta numerador y denominador.
    var fraccion: Double? {
        guard let hechos, let total, total > 0 else { return nil }
        return min(1, max(0, Double(hechos) / Double(total)))
    }

    /// Lleva a la pantalla lo que cuenta el backend. Las rutas de fuera de la galería se descartan.
    mutating func actualizar(con e: EstadoGenerar, raiz: URL) {
        estado = e.estado
        paso = e.paso ?? paso
        hechos = e.progreso?.hechos
        total = e.progreso?.total
        if let ruta = e.vistaPrevia?.ruta, GaleriaGeneraciones.dentro(ruta, raiz: raiz) != nil {
            vistaPrevia = ruta
        }
        salidas = e.salidas.compactMap(\.ruta).filter { GaleriaGeneraciones.dentro($0, raiz: raiz) != nil }
        semilla = e.receta?.parametros.seed ?? semilla
        metricas = e.metricas ?? metricas
        efimero = e.efimero || efimero
        guardada = e.guardada != nil
        descartada = e.descartada != nil
        efimeraHuella = e.efimeraHuella
        if descartada {
            vistaPrevia = nil
            salidas = []
        }
        cancelable = e.cancelable ?? false
        espera = e.espera
        aplazado = e.aplazado?.motivo
        if let err = e.error, e.estado != .completado, e.estado != .cancelado {
            error = err.mensaje ?? err.codigo
        }
    }
}

/// Parámetros editables, limitados a lo que declara la plantilla.
nonisolated struct ParametrosFormulario: Equatable, Sendable {
    var ancho: Int
    var alto: Int
    var pasos: Int
    /// Wan 2.2 A14B: pasos del experto de ruido alto; el resto los hace el bajo.
    var pasosAlto: Int = 10
    var cfg: Double?
    var guia: Double?
    var sampler: String?
    var scheduler: String?
    /// img2img / inpaint: cuánto se reescribe la imagen de entrada.
    var denoise: Double = 0.65
    /// upscale simple y con modelo.
    var factor: Double = 2
    var metodo: String = "lanczos"
    var escalaFinal: Double = 1
    /// Vídeo con MiniMax H3: fotogramas de la rejilla 5 + 17k.
    var fotogramas: Int = 124
    /// Ideogram 4.6: ampliar el texto antes de generar.
    var redactar = true
}

/// Copia reversible de los parámetros que una LoRA aceleradora ajustó al añadirse.
/// Los campos editados después por la persona se conservan al quitar la última aceleradora.
struct AjusteAceleradora: Equatable {
    var pasosOriginales: Int
    var pasosAltoOriginales: Int
    var cfgOriginal: Double?
    var guiaOriginal: Double?
}


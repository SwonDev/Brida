//
//  ArrastreUniversal.swift — qué acepta Brida al soltar y adónde va cada cosa
//
//  Clasificador puro y determinista: recibe el texto que llega de un arrastre
//  (ruta, carpeta o enlace), lo clasifica y decide el destino según la zona
//  donde se soltó. No copia, no mueve, no escribe ni consulta la red.
//
//  Los modelos y los enlaces de Hugging Face y Civitai conservan el camino que
//  ya existía (alta `identificar` y plan de `planificar`): este archivo solo
//  decide qué es cada cosa. Una malla 3D no se importa: el Estudio 3D la genera
//  desde una imagen.
//

import Foundation
import UniformTypeIdentifiers

/// Zona que recibe el arrastre. Estudio, Documentos y Galería tienen reglas
/// propias; el resto de la app comparte la regla universal.
nonisolated enum ZonaSoltarBrida: String, Equatable, Sendable, CaseIterable {
    case ventana
    case estudio
    case documentos
    case galeria
}

/// Qué es lo que se suelta.
nonisolated enum TipoSoltarBrida: Equatable, Sendable {
    case modelo
    case carpetaMLX
    case imagen
    case video
    case audio
    case tresD
    case documento
    case carpeta
    case enlaceModelo(URL)
    case enlaceWeb(URL)
    /// Extensión o forma que Brida no usa; el aviso enumera lo que sí acepta.
    case tipoDesconocido(String)
    /// Entrada mal formada con su causa exacta (esquema, ruta inexistente…).
    case noAdmitido(String)
}

/// Un elemento clasificado. `texto` es lo que llegó; `nombre` es lo legible.
nonisolated struct ElementoSoltarBrida: Equatable, Sendable {
    let texto: String
    let nombre: String
    let url: URL?
    let tipo: TipoSoltarBrida
}

/// Destino del Estudio al que va un medio.
nonisolated enum DestinoEstudioBrida: String, Equatable, Sendable, CaseIterable {
    case imagen
    case video
    case musica
    case tresD

    /// Pestaña que se pide al Estudio (`ModalidadEstudio.rawValue`).
    var pestana: String { rawValue }
}

/// Una entrada que se abre en el Estudio.
nonisolated struct EntradaEstudioSoltarBrida: Equatable, Sendable {
    let url: URL
    let destino: DestinoEstudioBrida
}

/// Acción que se ofrece junto al motivo de un rechazo.
nonisolated enum DestinoSugeridoBrida: String, Equatable, Sendable {
    case alta
    case estudio
    case documentos

    var titulo: String {
        switch self {
        case .alta: TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.001")
        case .estudio: TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.002")
        case .documentos: TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.003")
        }
    }
}

/// Por qué no se acepta un elemento. Los textos son visibles y nombran el
/// destino correcto; nunca dicen solo «no válido».
nonisolated enum MotivoRechazoBrida: Equatable, Sendable {
    case tipoNoAdmitido
    case motivoExterno(String)
    case modeloFueraDeSitio
    case documentoFueraDeSitio
    case medioEnDocumentos(String)
    case archivoEnGaleria(String)
    case enlaceAjeno(String)
    case mallaSinUso
    case audioSinCover
    case exceso(Int)

    func mensaje(nombre: String) -> String {
        switch self {
        case .tipoNoAdmitido:
            return TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.004", String(describing: (nombre)))
        case .motivoExterno(let motivo):
            return TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.005", String(describing: (nombre)), String(describing: (motivo)))
        case .modeloFueraDeSitio:
            return TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.006", String(describing: (nombre)))
        case .documentoFueraDeSitio:
            return TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.007", String(describing: (nombre)))
        case .medioEnDocumentos(let clase):
            return TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.008", String(describing: (nombre)), String(describing: (clase)), String(describing: (clase)))
        case .archivoEnGaleria(let clase):
            return TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.009", String(describing: (nombre)), String(describing: (clase)))
        case .enlaceAjeno(let host):
            let sitio = host.isEmpty ? TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.024") : TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.010", String(describing: (host)))
            return TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.011", String(describing: (sitio)))
        case .mallaSinUso:
            return TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.012", String(describing: (nombre)))
        case .audioSinCover:
            return TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.013", String(describing: (nombre)))
        case .exceso(let omitidos):
            return TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.014", String(describing: (ClasificadorSoltarBrida.maximoElementos)), String(describing: (omitidos)))
        }
    }
}

/// Un elemento rechazado con la acción que sí sirve. Conserva el elemento
/// entero para que la sugerencia pueda actuar sobre su ruta real.
nonisolated struct RechazoBrida: Equatable, Sendable {
    let elemento: ElementoSoltarBrida
    let motivo: MotivoRechazoBrida
    let sugerencia: DestinoSugeridoBrida?

    var nombre: String { elemento.nombre }
    var mensaje: String { motivo.mensaje(nombre: elemento.nombre) }
}

/// Resultado de clasificar y repartir un arrastre. Es puro: quien lo aplica
/// es el enrutador.
nonisolated struct PlanSoltarBrida: Equatable, Sendable {
    var altas: [URL] = []
    var descargas: [URL] = []
    var estudio: [EntradaEstudioSoltarBrida] = []
    var documentos: [URL] = []
    var rechazos: [RechazoBrida] = []
    var omitidos = 0

    var vacio: Bool {
        altas.isEmpty && descargas.isEmpty && estudio.isEmpty && documentos.isEmpty && rechazos.isEmpty
    }

    var aceptados: Int {
        altas.count + descargas.count + estudio.count + documentos.count
    }
}

/// Contexto del arrastre: zona y estado del Estudio que cambia el destino.
nonisolated struct ContextoSoltarBrida: Equatable, Sendable {
    var zona: ZonaSoltarBrida
    var modalidadEstudio: ModalidadEstudio = .imagen
    var admiteAudioCover = false
}

/// Clasificador puro de arrastres. Reutiliza `EntradaModelos` para modelos y
/// enlaces: no hay un segundo criterio de qué es un modelo.
nonisolated enum ClasificadorSoltarBrida {
    /// Tope por arrastre. Por encima, se acepta el primer lote y se avisa.
    static let maximoElementos = 20

    static let extensionesImagen: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "heif", "tiff", "tif", "bmp", "gif",
    ]
    static let extensionesVideo: Set<String> = [
        "mp4", "mov", "m4v", "webm", "mkv", "avi",
    ]
    static let extensionesAudio: Set<String> = [
        "wav", "mp3", "flac", "m4a", "aac", "aiff", "aif", "ogg", "opus",
    ]
    static let extensionesTresD: Set<String> = [
        "ply", "glb", "gltf", "usdz", "obj", "stl", "fbx",
    ]
    static let extensionesDocumento: Set<String> = [
        "pdf", "docx", "doc", "txt", "md", "markdown", "rtf", "rtfd", "epub",
        "odt", "pages", "html", "htm", "csv", "json", "tex", "xml", "yaml", "yml",
    ]

    // MARK: - Clasificación

    /// Clasifica una entrada. Todo texto devuelve un elemento; nunca lanza.
    static func clasificar(_ texto: String, fileManager: FileManager = .default) -> ElementoSoltarBrida {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = urlConEsquema(limpio) {
            return clasificarEnlace(url, texto: texto)
        }
        var esCarpeta: ObjCBool = false
        let existe = fileManager.fileExists(atPath: limpio, isDirectory: &esCarpeta)
        if existe {
            let url = URL(fileURLWithPath: limpio)
            if esCarpeta.boolValue {
                return clasificarCarpeta(url, texto: texto, fileManager: fileManager)
            }
            return clasificarArchivo(url, texto: texto, fileManager: fileManager)
        }
        // Ni enlace con esquema ni ruta existente: el motivo lo explica.
        if let motivo = motivoDeEntradaModelos(limpio, fileManager: fileManager) {
            return ElementoSoltarBrida(texto: texto, nombre: nombreDe(limpio), url: nil,
                                       tipo: .noAdmitido(motivo))
        }
        return ElementoSoltarBrida(texto: texto, nombre: nombreDe(limpio), url: nil,
                                   tipo: .noAdmitido(TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.015")))
    }

    /// Clasifica varias entradas en el orden en que llegaron.
    static func clasificar(_ textos: [String], fileManager: FileManager = .default) -> [ElementoSoltarBrida] {
        textos.map { clasificar($0, fileManager: fileManager) }
    }

    private static func clasificarEnlace(_ url: URL, texto: String) -> ElementoSoltarBrida {
        if url.isFileURL { return clasificar(url.path) }
        switch EntradaModelos.analizar(texto) {
        case .success(let destino):
            switch destino {
            case .hfURL, .civitaiURL:
                return ElementoSoltarBrida(texto: texto, nombre: url.host ?? url.absoluteString,
                                           url: url, tipo: .enlaceModelo(url))
            case .archivoLocal, .carpetaMLX:
                // `analizar` clasificó una ruta que no existe en disco: no se acepta.
                return ElementoSoltarBrida(texto: texto, nombre: nombreDe(texto), url: nil,
                                           tipo: .noAdmitido(TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.016")))
            }
        case .failure(let error):
            // Un enlace de los dos sitios admitidos que no cumple su contrato
            // se explica con su causa (http, host con www, ruta esperada),
            // nunca como si fuera de otro sitio.
            let host = (url.host ?? "").lowercased()
            if let base = ["huggingface.co", "civitai.com"].first(where: {
                host == $0 || host.hasSuffix(".\($0)")
            }) {
                let motivo = url.scheme?.lowercased() == "http"
                    ? TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.017", String(describing: (base)))
                    : (host == base ? error.motivo : TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.026", String(describing: (base))))
                return ElementoSoltarBrida(texto: texto, nombre: host, url: nil,
                                           tipo: .noAdmitido(motivo))
            }
            guard url.scheme == "https" || url.scheme == "http" else {
                return ElementoSoltarBrida(texto: texto, nombre: url.scheme ?? texto, url: nil,
                                           tipo: .noAdmitido(TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.027")))
            }
            return ElementoSoltarBrida(texto: texto, nombre: url.host ?? url.absoluteString,
                                       url: url, tipo: .enlaceWeb(url))
        }
    }

    private static func clasificarCarpeta(_ url: URL, texto: String, fileManager: FileManager) -> ElementoSoltarBrida {
        if case .success(.carpetaMLX) = EntradaModelos.analizar(url.path, fileManager: fileManager) {
            return ElementoSoltarBrida(texto: texto, nombre: url.lastPathComponent,
                                       url: url, tipo: .carpetaMLX)
        }
        return ElementoSoltarBrida(texto: texto, nombre: url.lastPathComponent,
                                   url: url, tipo: .carpeta)
    }

    private static func clasificarArchivo(_ url: URL, texto: String, fileManager: FileManager) -> ElementoSoltarBrida {
        let ext = url.pathExtension.lowercased()
        let nombre = url.lastPathComponent
        if EntradaModelos.extensionesPesos.contains(ext) {
            return ElementoSoltarBrida(texto: texto, nombre: nombre, url: url, tipo: .modelo)
        }
        if extensionesImagen.contains(ext) || conforma(ext, a: .image) {
            return ElementoSoltarBrida(texto: texto, nombre: nombre, url: url, tipo: .imagen)
        }
        if extensionesVideo.contains(ext) || conforma(ext, a: .movie) {
            return ElementoSoltarBrida(texto: texto, nombre: nombre, url: url, tipo: .video)
        }
        if extensionesAudio.contains(ext) || conforma(ext, a: .audio) {
            return ElementoSoltarBrida(texto: texto, nombre: nombre, url: url, tipo: .audio)
        }
        if extensionesTresD.contains(ext) {
            return ElementoSoltarBrida(texto: texto, nombre: nombre, url: url, tipo: .tresD)
        }
        if esDocumento(ext) {
            return ElementoSoltarBrida(texto: texto, nombre: nombre, url: url, tipo: .documento)
        }
        return ElementoSoltarBrida(texto: texto, nombre: nombre, url: url,
                                   tipo: .tipoDesconocido(ext.isEmpty ? TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.018") : ext))
    }

    // MARK: - Reparto por zona

    /// Decide qué hace cada elemento según la zona. El plan no ejecuta nada.
    static func plan(para elementos: [ElementoSoltarBrida],
                     contexto: ContextoSoltarBrida) -> PlanSoltarBrida {
        var plan = PlanSoltarBrida()
        let admitidos = Array(elementos.prefix(maximoElementos))
        plan.omitidos = max(0, elementos.count - admitidos.count)
        for elemento in admitidos {
            repartir(elemento, contexto: contexto, plan: &plan)
        }
        return plan
    }

    private static func repartir(_ elemento: ElementoSoltarBrida,
                                 contexto: ContextoSoltarBrida,
                                 plan: inout PlanSoltarBrida) {
        switch elemento.tipo {
        case .modelo, .carpetaMLX:
            guard let url = elemento.url else {
                plan.rechazos.append(RechazoBrida(elemento: elemento,
                                                  motivo: .motivoExterno(TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.019")),
                                                  sugerencia: nil))
                return
            }
            if contexto.zona == .documentos || contexto.zona == .estudio || contexto.zona == .galeria {
                plan.rechazos.append(RechazoBrida(elemento: elemento,
                                                  motivo: .modeloFueraDeSitio, sugerencia: .alta))
            } else {
                plan.altas.append(url)
            }

        case .imagen, .video, .audio:
            if contexto.zona == .documentos {
                plan.rechazos.append(RechazoBrida(elemento: elemento,
                                                  motivo: .medioEnDocumentos(claseMedia(elemento.tipo)),
                                                  sugerencia: .estudio))
                return
            }
            if contexto.zona == .galeria {
                plan.rechazos.append(RechazoBrida(elemento: elemento,
                                                  motivo: .archivoEnGaleria(claseMedia(elemento.tipo)),
                                                  sugerencia: .estudio))
                return
            }
            guard let url = elemento.url else { return }
            if elemento.tipo == .audio, !contexto.admiteAudioCover {
                plan.rechazos.append(RechazoBrida(elemento: elemento,
                                                  motivo: .audioSinCover, sugerencia: nil))
                return
            }
            plan.estudio.append(EntradaEstudioSoltarBrida(url: url,
                                                         destino: destinoEstudio(elemento.tipo,
                                                                                 modalidad: contexto.modalidadEstudio)))

        case .documento, .carpeta:
            guard let url = elemento.url else { return }
            if contexto.zona == .estudio || contexto.zona == .galeria {
                plan.rechazos.append(RechazoBrida(elemento: elemento,
                                                  motivo: .documentoFueraDeSitio,
                                                  sugerencia: .documentos))
            } else {
                plan.documentos.append(url)
            }

        case .tresD:
            plan.rechazos.append(RechazoBrida(elemento: elemento,
                                              motivo: .mallaSinUso, sugerencia: nil))

        case .enlaceModelo(let url):
            plan.descargas.append(url)

        case .enlaceWeb(let url):
            plan.rechazos.append(RechazoBrida(elemento: elemento,
                                              motivo: .enlaceAjeno(url.host ?? ""),
                                              sugerencia: nil))

        case .tipoDesconocido:
            plan.rechazos.append(RechazoBrida(elemento: elemento,
                                              motivo: .tipoNoAdmitido,
                                              sugerencia: nil))

        case .noAdmitido(let motivo):
            plan.rechazos.append(RechazoBrida(elemento: elemento,
                                              motivo: .motivoExterno(motivo),
                                              sugerencia: nil))
        }
    }

    /// Imagen va a Imagen salvo que el Estudio esté en 3D; vídeo a Vídeo y
    /// audio a Música (solo llega aquí si hay modo cover).
    static func destinoEstudio(_ tipo: TipoSoltarBrida,
                               modalidad: ModalidadEstudio) -> DestinoEstudioBrida {
        switch tipo {
        case .imagen: return modalidad == .tresD ? .tresD : .imagen
        case .video: return .video
        case .audio: return .musica
        default: return .imagen
        }
    }

    private static func claseMedia(_ tipo: TipoSoltarBrida) -> String {
        switch tipo {
        case .imagen: TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.020")
        case .video: TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.021")
        case .audio: TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.025")
        case .tresD: TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.022")
        default: TextosZona02a.t("zona02a.arrastrearrastreuniversalswift.023")
        }
    }

    // MARK: - Utilidades

    private static func urlConEsquema(_ texto: String) -> URL? {
        guard let url = URL(string: texto), let esquema = url.scheme, !esquema.isEmpty else { return nil }
        // Una ruta absoluta no tiene esquema; un nombre con «:» tampoco es un enlace.
        guard esquema.count > 1 else { return nil }
        return url
    }

    private static func nombreDe(_ texto: String) -> String {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = URL(fileURLWithPath: limpio)
        let nombre = url.lastPathComponent
        return nombre.isEmpty ? limpio : nombre
    }

    private static func conforma(_ ext: String, a tipo: UTType) -> Bool {
        guard !ext.isEmpty, let t = UTType(filenameExtension: ext) else { return false }
        return t.conforms(to: tipo)
    }

    private static func esDocumento(_ ext: String) -> Bool {
        if extensionesDocumento.contains(ext) { return true }
        guard !ext.isEmpty, let t = UTType(filenameExtension: ext) else { return false }
        return t.conforms(to: .text) || t.conforms(to: .pdf) || t.conforms(to: .spreadsheet)
            || t.conforms(to: .presentation) || t.conforms(to: .content)
    }

    /// Motivo del clasificador de modelos para rutas que no son de modelo.
    private static func motivoDeEntradaModelos(_ texto: String,
                                               fileManager: FileManager) -> String? {
        switch EntradaModelos.analizar(texto, fileManager: fileManager) {
        case .success: return nil
        case .failure(let error): return error.motivo
        }
    }
}

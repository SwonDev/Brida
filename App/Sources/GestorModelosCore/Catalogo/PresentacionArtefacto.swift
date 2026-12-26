//
//  PresentacionArtefacto.swift — ficha de artefacto sin inventar datos
//
//  Solo publica campos presentes en `explorar`. Lo ausente se dice «No
//  informado» en el campo exacto; la compatibilidad y la licencia son salidas
//  del backend, nunca una deduce del nombre del repositorio.
//

import Foundation

public struct FichaArchivoArtefacto: Sendable, Equatable {
    public let nombre: String
    public let rol: String
    public let formato: String
    public let cuantizacion: String
    public let tamano: String
    public let hash: String
    public let hashCompleto: String?
    public let escaneo: String

    public init(nombre: String, rol: String, formato: String, cuantizacion: String,
                tamano: String, hash: String, hashCompleto: String?, escaneo: String) {
        self.nombre = nombre
        self.rol = rol
        self.formato = formato
        self.cuantizacion = cuantizacion
        self.tamano = tamano
        self.hash = hash
        self.hashCompleto = hashCompleto
        self.escaneo = escaneo
    }
}

public struct FichaArtefacto: Sendable, Equatable {
    public let proveedor: String
    public let idRepositorio: String
    public let propietario: String
    public let modelo: String
    public let revision: String
    public let modalidad: String
    public let modalidadCanonica: String
    public let tarea: String
    public let tareaCanonica: String
    public let descripcion: String?
    public let licencia: String
    public let fuenteLicencia: String
    public let compatibilidad: String
    public let causaCompatibilidad: String?
    public let archivos: [FichaArchivoArtefacto]

    public init(
        proveedor: String, idRepositorio: String, propietario: String, modelo: String,
        revision: String, modalidad: String, modalidadCanonica: String, tarea: String,
        tareaCanonica: String, licencia: String, fuenteLicencia: String,
        compatibilidad: String, causaCompatibilidad: String?,
        archivos: [FichaArchivoArtefacto], descripcion: String? = nil
    ) {
        self.proveedor = proveedor
        self.idRepositorio = idRepositorio
        self.propietario = propietario
        self.modelo = modelo
        self.revision = revision
        self.modalidad = modalidad
        self.modalidadCanonica = modalidadCanonica
        self.tarea = tarea
        self.tareaCanonica = tareaCanonica
        self.descripcion = descripcion
        self.licencia = licencia
        self.fuenteLicencia = fuenteLicencia
        self.compatibilidad = compatibilidad
        self.causaCompatibilidad = causaCompatibilidad
        self.archivos = archivos
    }

    /// Texto para VoiceOver y detalle técnico: los IDs canónicos no se pierden.
    public var etiquetaAccesibilidad: String {
        TextosZona02e.t("core.presentacion-artefacto.revision", proveedor, modelo, modalidadCanonica, tareaCanonica, revision, FormatoNumeros.plural(archivos.count, TextosZona02e.t("core.presentacion-arbol-hf.archivo"), TextosZona02e.t("core.presentacion-arbol-hf.archivos")), compatibilidad)
    }

    /// Oculta solo la causa cuando repite el motivo de encaje ya mostrado en la ficha.
    public func causaCompatibilidadVisible(motivoEncaje: String?) -> String? {
        guard let causaCompatibilidad, causaCompatibilidad != motivoEncaje else { return nil }
        return causaCompatibilidad
    }
}

public enum FaseFichaArtefacto: String, Sendable, Equatable {
    case inicial, cargando, vacio, requiereCuenta, noDisponible, error, limite, listo
}

public enum PresentacionArtefacto {
    public static var noInformado: String { TextosZona02e.t("core.presentacion-artefacto.no-informado") }

    /// Etiquetas legibles; el identificador canónico sigue en los datos.
    public static func modalidad(_ valor: String?) -> String {
        switch valor?.lowercased() ?? "" {
        case "texto", "text", "llm": return TextosZona02e.t("core.adjuntos-asistente.texto")
        case "imagen", "image", "txt2img": return TextosZona02e.t("core.presentacion-artefacto.imagen")
        case "video": return TextosZona02e.t("core.presentacion-artefacto.video")
        case "audio": return "Audio"
        case "audio_voz", "voz": return "Audio/voz"
        case "musica", "music": return TextosZona02e.t("core.presentacion-artefacto.musica")
        case "vector", "svg": return TextosZona02e.t("core.presentacion-artefacto.vectorial")
        case "embeddings": return TextosZona02e.t("core.presentacion-artefacto.busqueda-significado")
        case "multimodal": return "Multimodal"
        case "decision", "decisión": return TextosZona02e.t("core.presentacion-artefacto.decision")
        case "otro", "other": return TextosZona02e.t("core.presentacion-artefacto.otro")
        default: return noInformado
        }
    }

    /// Nombres legibles para formatos que se listan aunque Brida aún no los ejecute.
    public static func formato(_ valor: String?) -> String {
        switch valor?.lowercased() ?? "" {
        case "onnx": return FormatoNumeros.textoCatalogo("formato.pasivo.onnx",
                                                        respaldo: "ONNX · todavía no se ejecuta")
        case "tflite": return FormatoNumeros.textoCatalogo("formato.pasivo.tflite",
                                                          respaldo: "TensorFlow Lite · todavía no se ejecuta")
        case "mlxfn": return FormatoNumeros.textoCatalogo("formato.pasivo.mlxfn",
                                                         respaldo: "MLX Function · todavía no se ejecuta")
        default: return texto(valor)
        }
    }

    public static func tarea(_ valor: String?, subtipo: String? = nil) -> String {
        switch subtipo?.lowercased() ?? "" {
        case "voz": return FormatoNumeros.textoCatalogo("subtipo.audio.voz", respaldo: "Voz")
        case "transcripcion": return FormatoNumeros.textoCatalogo("subtipo.audio.transcripcion",
                                                                 respaldo: "Transcripción")
        case "musica": return FormatoNumeros.textoCatalogo("subtipo.audio.musica", respaldo: "Música")
        case "effects": return FormatoNumeros.textoCatalogo("subtipo.audio.efectos",
                                                          respaldo: "Efectos de audio")
        case "separation": return FormatoNumeros.textoCatalogo("subtipo.audio.separacion",
                                                              respaldo: "Separación de audio")
        case "enhancement": return FormatoNumeros.textoCatalogo("subtipo.audio.mejora",
                                                               respaldo: "Mejora de audio")
        case "image-to-svg": return FormatoNumeros.textoCatalogo("subtipo.vector.imagen-a-svg",
                                                                respaldo: "Imagen a SVG")
        case "ocr": return FormatoNumeros.textoCatalogo("subtipo.ocr", respaldo: "OCR")
        case "audio", "audio-to-audio", "text-to-audio": return FormatoNumeros.textoCatalogo("modalidad.audio",
                                                                                            respaldo: "Audio")
        default: break
        }
        switch valor?.lowercased() ?? "" {
        case "text-to-image", "text2image", "txt2img": return TextosZona02e.t("core.presentacion-artefacto.texto-imagen")
        case "image-to-text", "image-text-to-text", "img2txt": return TextosZona02e.t("core.presentacion-artefacto.imagen-texto")
        case "text-generation", "text-generation-inference": return TextosZona02e.t("core.presentacion-artefacto.generacion-texto")
        case "feature-extraction", "sentence-similarity": return TextosZona02e.t("core.presentacion-artefacto.extraccion-rasgos")
        case "fill-mask": return TextosZona02e.t("core.presentacion-artefacto.relleno-mascara")
        case "image-classification": return TextosZona02e.t("core.presentacion-artefacto.clasificacion-imagenes")
        case "object-detection": return TextosZona02e.t("core.presentacion-artefacto.deteccion-objetos")
        case "automatic-speech-recognition": return TextosZona02e.t("core.presentacion-artefacto.transcripcion-voz")
        default: return texto(valor)
        }
    }

    private static func texto(_ valor: String?) -> String {
        guard let valor, !valor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return noInformado
        }
        return valor
    }

    private static func estadoEscaneo(_ valor: String?) -> String {
        guard let valor, !valor.isEmpty else { return TextosZona02e.t("core.presentacion-artefacto.no-disponible") }
        switch valor.lowercased() {
        case "success": return TextosZona02e.t("core.presentacion-artefacto.limpio")
        case "pending": return TextosZona02e.t("barra.descarga.estado.pendiente")
        case "danger": return TextosZona02e.t("core.presentacion-artefacto.peligroso")
        case "error": return TextosZona02e.t("core.presentacion-artefacto.con-error")
        default: return valor
        }
    }

    public static func archivos(_ item: ItemCatalogo) -> [FichaArchivoArtefacto] {
        item.archivos.map { archivo in
            let limpio = (archivo.pickleScan?.lowercased() == "success")
                && (archivo.virusScan?.lowercased() == "success")
            let escaneo = archivo.pickleScan == nil && archivo.virusScan == nil
                ? TextosZona02e.t("core.presentacion-artefacto.no-disponible")
                : "Pickle \(estadoEscaneo(archivo.pickleScan)) · virus \(estadoEscaneo(archivo.virusScan))"
                + (limpio ? "" : TextosZona02e.t("core.presentacion-artefacto.no-confirmado"))
            let sha = texto(archivo.sha256)
            return FichaArchivoArtefacto(
                nombre: texto(archivo.nombre),
                rol: archivo.principal == true ? TextosZona02e.t("core.presentacion-artefacto.principal") : TextosZona02e.t("core.presentacion-artefacto.funcion-no-confirmada"),
                formato: texto(archivo.formato),
                // El contrato `explorar` no publica cuantización por fichero: no se deduce del
                // nombre.
                cuantizacion: noInformado,
                tamano: archivo.bytes.map { FormatoNumeros.bytes($0) } ?? noInformado,
                hash: sha == noInformado ? sha : "\(sha.prefix(12))…\(sha.suffix(6))",
                hashCompleto: sha == noInformado ? nil : sha,
                escaneo: escaneo)
        }
    }

    public static func desde(_ item: ItemCatalogo, proveedor: ProveedorCatalogo) -> FichaArtefacto {
        let dueño = item.autorHF ?? item.creador?.nombre
        let esCivitai = proveedor == .civitai
        let revision = esCivitai
            ? (item.versionActual?.nombre ?? item.revision)
            : item.revision
        let licencia = esCivitai
            ? licenciaCivitai(item)
            : texto(item.licenciaHf)
        let fuente = esCivitai
            ? (item.licenciaHf == nil ? TextosZona02e.t("core.presentacion-artefacto.version-civitai") : TextosZona02e.t("core.presentacion-artefacto.version-civitai-repositorio"))
            : (item.licenciaHf == nil ? noInformado : TextosZona02e.t("core.presentacion-artefacto.repositorio-hugging-face"))
        let compatible: String
        let causa: String?
        switch item.cabeAhora {
        case true: compatible = "Compatible"; causa = nil
        case false:
            compatible = "Incompatible"
            causa = item.compatibilidadMotivo.map { texto($0) } ?? noInformado
        case nil:
            compatible = TextosZona02e.t("core.presentacion-artefacto.sin-confirmar")
            causa = item.compatibilidadMotivo.map { texto($0) }
        }
        return FichaArtefacto(
            proveedor: proveedor.titulo,
            idRepositorio: item.id,
            propietario: texto(dueño),
            modelo: texto(item.nombre),
            revision: texto(revision),
            modalidad: modalidad(item.modalidad),
            modalidadCanonica: texto(item.modalidad),
            tarea: tarea(item.tarea, subtipo: item.subtipoHF),
            tareaCanonica: texto(item.tarea),
            licencia: licencia,
            fuenteLicencia: fuente,
            compatibilidad: compatible,
            causaCompatibilidad: causa,
            archivos: archivos(item),
            descripcion: proveedor == .hf ? item.descripcion : nil)
    }

    private static func licenciaCivitai(_ item: ItemCatalogo) -> String {
        if let licencia = item.licenciaHf, !licencia.isEmpty { return licencia }
        return noInformado
    }

    /// Diferencia dato ausente de petición fallida o de acceso limitado.
    public static func estado(
        fase: FaseFichaArtefacto, archivos: Int, mensaje: String? = nil, segundos: Int? = nil,
        sinConexion: Bool, cacheFecha: String?
    ) -> (titulo: String, causa: String, accion: String?) {
        switch fase {
        case .inicial:
            return (TextosZona02e.t("core.presentacion-artefacto.elige-artefacto"), TextosZona02e.t("core.presentacion-artefacto.ficha-aparece-seleccionar-resultado"), nil)
        case .cargando:
            return (TextosZona02e.t("core.presentacion-artefacto.leyendo-ficha"), TextosZona02e.t("core.presentacion-artefacto.esta-consultando-fuente-autorizada"), nil)
        case .vacio:
            return (TextosZona02e.t("core.presentacion-artefacto.sin-ficha-publicada"), TextosZona02e.t("core.presentacion-artefacto.fuente-no-devolvio-datos-para-este"), TextosZona02e.t("barra.accion.reintentar"))
        case .requiereCuenta:
            return (TextosZona02e.t("core.presentacion-artefacto.necesita-acceso"), mensaje ?? TextosZona02e.t("core.presentacion-artefacto.proveedor-pide-credenciales"), TextosZona02e.t("barra.accion.reintentar"))
        case .noDisponible:
            return (TextosZona02e.t("core.presentacion-artefacto.fuente-no-disponible"), mensaje ?? TextosZona02e.t("core.presentacion-artefacto.proveedor-no-respondio"), TextosZona02e.t("barra.accion.reintentar"))
        case .error:
            return (TextosZona02e.t("core.presentacion-artefacto.no-pudo-leer-ficha"), mensaje ?? TextosZona02e.t("core.presentacion-artefacto.causa-no-informada"), TextosZona02e.t("barra.accion.reintentar"))
        case .limite:
            return (TextosZona02e.t("core.presentacion-artefacto.limite-consultas"),
                    segundos.map { TextosZona02e.t("core.presentacion-artefacto.vuelve-intentarlo-segundos", $0) } ?? TextosZona02e.t("core.presentacion-artefacto.vuelve-intentarlo-despues"),
                    TextosZona02e.t("barra.accion.reintentar"))
        case .listo:
            if sinConexion {
                let fecha = cacheFecha.map { TextosZona02e.t("core.presentacion-artefacto.ultima-cache", FormatoNumeros.fecha(texto: $0)) }
                    ?? TextosZona02e.t("core.presentacion-artefacto.no-consta-cuando-guardo-cache")
                return (TextosZona02e.t("core.presentacion-artefacto.sin-conexion"), TextosZona02e.t("core.presentacion-artefacto.muestra-ultima-cache", fecha), TextosZona02e.t("barra.accion.reintentar"))
            }
            if archivos == 0 {
                return (TextosZona02e.t("core.presentacion-artefacto.sin-ficheros-publicados"), TextosZona02e.t("core.presentacion-artefacto.fuente-no-informo-archivos-para-esta"), nil)
            }
            return (TextosZona02e.t("core.presentacion-artefacto.ficha-disponible"), TextosZona02e.t("core.presentacion-artefacto.datos-publicados-por-fuente"), nil)
        }
    }

}

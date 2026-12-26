import Foundation
import UniformTypeIdentifiers

/// Prepara el formulario existente de ampliación con una imagen de la Galería.
/// No copia la entrada: el almacén del Estudio ya contempla rutas de Galería.
@MainActor
enum PreparacionUpscaleGaleria {
    static func preparar(_ imagen: ImagenEditableGaleria,
                         en estudio: AlmacenEstudio = .compartido,
                         raiz: URL = GaleriaGeneraciones.raiz) -> Bool {
        guard let url = GaleriaGeneraciones.dentro(imagen.ruta, raiz: raiz),
              let atributos = try? FileManager.default.attributesOfItem(atPath: url.path),
              (atributos[.type] as? FileAttributeType) == .typeRegular,
              let bytes = (atributos[.size] as? NSNumber)?.intValue, bytes > 0,
              let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType,
              ["image/png", "image/jpeg", "image/webp"].contains(mime) else {
            return false
        }

        estudio.modalidad = .imagen
        estudio.modoImagen = .upscale
        estudio.entradaImagen = EntradaImagenEstudio(
            id: imagen.jobId, ruta: url.path, nombre: url.lastPathComponent,
            bytes: bytes, mime: mime, desdeGaleria: true)
        return true
    }
}

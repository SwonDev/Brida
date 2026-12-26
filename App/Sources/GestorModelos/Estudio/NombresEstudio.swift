//
//  NombresEstudio.swift — cómo se llaman en el Estudio los modelos y los archivos de la persona
//
//  El servicio publica el nombre del archivo de cada peso. Aquí se lee el nombre del modelo: el oficial si la
//  plantilla lo trae y es ese, o el legible. Dos variantes del mismo modelo se separan por su precisión y, si aún
//  coinciden, por su tamaño. El archivo exacto queda en «Avanzado» y en la ayuda emergente.
//

import Foundation
import GestorModelosCore

nonisolated enum NombresEstudio {
    /// Nombre visible de cada recurso, por su id.
    static func nombres(_ recursos: [RecursoGenerar], plantillas: [PlantillaRecursoGenerar]) -> [String: String] {
        let filas = recursos.map { recurso -> (id: String, nombre: String, insignias: [String]) in
            let visible = NombreModelo.visible(recurso.nombre)
            var insignias = NombreModelo.insigniasDePrecision(visible.insignias)
            if insignias.isEmpty, let declarada = recurso.cuantizacion, !declarada.isEmpty { insignias = [declarada] }
            return (recurso.id, oficial(recurso, visible: visible.nombre, plantillas: plantillas) ?? visible.nombre, insignias)
        }
        var nombres = NombreModelo.nombresDeFilas(filas)
        let repetidos = Dictionary(grouping: recursos) { nombres[$0.id] ?? "" }.values.filter { $0.count > 1 }
        for recurso in repetidos.joined() {
            guard let nombre = nombres[recurso.id], let bytes = recurso.bytes else { continue }
            nombres[recurso.id] = "\(nombre) · \(FormatoNumeros.bytes(bytes))"
        }
        return nombres
    }

    /// El nombre oficial solo si es ese modelo, por su archivo o por cómo se lee: otra versión de la familia no lo hereda.
    private static func oficial(_ recurso: RecursoGenerar, visible: String,
                                plantillas: [PlantillaRecursoGenerar]) -> String? {
        let suyo = PresentacionEstudio.normalizar(visible)
        return plantillas.lazy.filter { recurso.plantillas.contains($0.referencia) }
            .compactMap(\.modeloOficial)
            .first { $0.archivo.map { NombreModelo.esArchivo(recurso.id, $0) } == true || PresentacionEstudio.normalizar($0.nombre) == suyo }?.nombre
    }

    /// «Sulphur-3 · s3_raw_lora» se lee «Sulphur-3»: la parte que es un archivo queda en «Avanzado».
    static func lora(_ nombre: String) -> String {
        let partes = nombre.components(separatedBy: " · ").filter { !$0.contains("_") && !$0.contains(".safetensors") }
        return partes.isEmpty ? NombreModelo.visible(nombre).nombre : partes.joined(separator: " · ")
    }

    /// Para qué sirve cada pieza de un modelo de vídeo. Una que no se conoce no enseña su clave interna.
    static func pieza(_ rol: String) -> String {
        switch rol {
        case "codificador": TextosZona02d.t("estudio.video.rol-codificador")
        case "vae": "VAE"
        case "vae_video": TextosZona02d.t("estudio.video.rol-vae-video")
        case "vae_audio": TextosZona02d.t("estudio.video.rol-vae-audio")
        case "modelo_bajo": TextosZona02d.t("estudio.video.rol-modelo-ruido-bajo")
        case "codificador_audio": TextosZona02d.t("estudio.video.rol-codificador-audio")
        default: TextosZona02c.t("b29.componente-sin-nombre")
        }
    }

    /// El nombre que la persona puso a su archivo, sin extensión, como lo enseña Finder con las extensiones ocultas.
    static func archivoPropio(_ nombre: String) -> String {
        let limpio = (nombre as NSString).lastPathComponent
        let sinExtension = (limpio as NSString).deletingPathExtension
        return sinExtension.isEmpty ? limpio : sinExtension
    }
}

extension AlmacenEstudio {
    /// Opciones de un menú de modelos, con el nombre que se lee y no el del archivo.
    func opciones(_ recursos: [RecursoGenerar]) -> [(valor: String, titulo: String)] {
        let nombres = NombresEstudio.nombres(recursos, plantillas: self.recursos?.plantillas ?? [])
        return recursos.map { ($0.id, nombres[$0.id] ?? NombreModelo.visible($0.nombre).nombre) }
    }

    func nombreVisible(_ recurso: RecursoGenerar) -> String {
        NombresEstudio.nombres([recurso], plantillas: recursos?.plantillas ?? [])[recurso.id]
            ?? NombreModelo.visible(recurso.nombre).nombre
    }

    /// Nombre de un modelo por su id, aunque ya no esté instalado.
    func nombreVisible(id: String) -> String {
        guard let recurso = recursos?.recursos.first(where: { $0.id == id }) else { return NombreModelo.visible(id).nombre }
        return nombreVisible(recurso)
    }
}

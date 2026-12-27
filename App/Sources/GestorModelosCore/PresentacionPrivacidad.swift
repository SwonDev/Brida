//
//  PresentacionPrivacidad.swift — qué contacta y qué se guarda
//
//  Textos y operaciones de archivos sobre carpetas concretas. Nunca se borra
//  nada fuera de la carpeta que se pasa explícitamente.
//

import Foundation

public struct ContactoPrivacidad: Sendable, Equatable, Identifiable {
    public let id: String
    public let nombre: String
    public let proposito: String

    public init(id: String, nombre: String, proposito: String) {
        self.id = id
        self.nombre = nombre
        self.proposito = proposito
    }
}

public enum PresentacionPrivacidad {
    /// La red propia de la app: las imágenes de la lista cerrada de servidores y lo que enlaza una publicación de X
    /// guardada.
    public static var hosts: [ContactoPrivacidad] {
        [
            ContactoPrivacidad(id: "image.civitai.com", nombre: "image.civitai.com",
                               proposito: TextosZona02e.t("core.presentacion-privacidad.miniaturas-muestras-civitai")),
            ContactoPrivacidad(id: "imagecache.civitai.com", nombre: "imagecache.civitai.com",
                               proposito: TextosZona02e.t("core.presentacion-privacidad.miniaturas-servidas-por-cdn")),
            ContactoPrivacidad(id: "blobs-b2.civitai.com", nombre: "blobs-b2.civitai.com",
                               proposito: TextosZona02e.t("core.presentacion-privacidad.destino-redireccion-cdn")),
            ContactoPrivacidad(id: PoliticaImagenes.hostX, nombre: PoliticaImagenes.hostX,
                               proposito: TextosZona02e.t("core.presentacion-privacidad.imagenes-publicaciones-x")),
            ContactoPrivacidad(id: "enlaces-x", nombre: "huggingface.co, api.github.com, civitai.com, export.arxiv.org",
                               proposito: TextosZona02e.t("core.presentacion-privacidad.enlaces-publicaciones-x")),
        ]
    }

    /// Todo lo demás lo consulta `modelos-control`, no la app directamente.
    public static var backend: [ContactoPrivacidad] {
        [
            ContactoPrivacidad(id: "modelos-control", nombre: TextosZona02e.t("core.presentacion-privacidad.servicio-local-brida"),
                               proposito: TextosZona02e.t("core.presentacion-privacidad.estado-inventario-acciones-descargas-locales")),
            ContactoPrivacidad(id: "hf", nombre: "Hugging Face",
                               proposito: TextosZona02e.t("core.presentacion-privacidad.busqueda-modelos-fichas-publicas")),
            ContactoPrivacidad(id: "civitai", nombre: "Civitai",
                               proposito: TextosZona02e.t("core.presentacion-privacidad.galeria-fichas-muestras-planes-descarga")),
            ContactoPrivacidad(id: "x", nombre: "X",
                               proposito: TextosZona02e.t("core.presentacion-privacidad.novedades-motores-comprobacion-versiones")),
            ContactoPrivacidad(id: "exa", nombre: "DuckDuckGo, Exa, Parallel, Wikipedia, GitHub, Hacker News, Stack Overflow, arXiv",
                               proposito: TextosBrida.texto(
                                   "privacidad.exa",
                                   respaldo: "El texto de tu pregunta, solo con la búsqueda en Internet del chat encendida: a DuckDuckGo o, si no contesta, a los siguientes, y a las fuentes del tema del que trate. Si cuentan poco, se abren las primeras páginas encontradas")),
        ]
    }
}

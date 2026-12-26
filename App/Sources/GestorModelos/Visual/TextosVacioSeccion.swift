//
//  TextosVacioSeccion.swift — texto, icono y acción reales del vacío de cada sección
//
//  Única fuente de los vacíos con guía. Las vistas y la matriz de estados
//  (`VistaEstado`) leen de aquí, así que la matriz enseña lo que la persona
//  vería de verdad, incluida la acción, y no un texto genérico de la sección.
//

import Foundation

/// Destino ejecutable para los vacíos de secciones que usan la vista común.
enum DestinoAccionVacio: Equatable, Sendable {
    case seccion(String)
    case relectura(String)
}

/// La acción del vacío lleva a donde se puede crear el dato o vuelve a leer
/// el origen. Semántica queda sin botón porque el campo de consulta ya es la
/// acción primaria de esa pantalla.
struct AccionVacioSeccion: Equatable, Sendable {
    let rotulo: String
    let destino: DestinoAccionVacio

    static func paraCelda(_ celda: CeldaMatriz) -> AccionVacioSeccion? {
        switch celda.tipo {
        case .seccion:
            // El campo de consulta no forma parte del placeholder forzado.
            if celda.seccionId == "semantica" {
                return .init(rotulo: TextosZona02d.t("vacio.abrir-inventario"), destino: .seccion("inventario"))
            }
            return paraSeccion(celda.seccionId)
        case .pestanaEstudio:
            return .init(rotulo: TextosZona02d.t("estudio.musica.ver-motores"), destino: .seccion("motores"))
        case .pestanaGaleria:
            return .init(rotulo: TextosZona02d.t("matriz.abrir-estudio"), destino: .seccion("estudio"))
        }
    }

    static func paraSeccion(_ id: String) -> AccionVacioSeccion? {
        switch id {
        case "inicio": .init(rotulo: TextosZona02d.t("vacio.abrir-inventario"), destino: .seccion("inventario"))
        case "inventario", "recomendados", "descargas":
            .init(rotulo: TextosZona02d.t("vacio.explorar-modelos"), destino: .seccion("hf"))
        case "estudio": .init(rotulo: TextosZona02d.t("vacio.elegir-un-modelo"), destino: .seccion("inventario"))
        case "galeria": .init(rotulo: TextosZona02d.t("matriz.abrir-estudio"), destino: .seccion("estudio"))
        case "hf": .init(rotulo: TextosZona02d.t("vacio.buscar-en-civitai"), destino: .seccion("civitai"))
        case "civitai": .init(rotulo: TextosZona02d.t("vacio.buscar-en-hugging-face"), destino: .seccion("hf"))
        case "asistente": .init(rotulo: TextosZona02d.t("vacio.configurar-motores"), destino: .seccion("motores"))
        case "ajustes": .init(rotulo: TextosZona02d.t("vacio.abrir-inicio"), destino: .seccion("inicio"))
        case "motores", "harnesses", "actividad", "almacenamiento", "cuentas", "x":
            .init(rotulo: TextosZona02d.t("ux.volver-a-leer"), destino: .relectura(id))
        case "perfiles": .init(rotulo: TextosZona02d.t("vacio.abrir-inventario"), destino: .seccion("inventario"))
        case "uso": .init(rotulo: TextosZona02d.t("vacio.abrir-asistente"), destino: .seccion("asistente"))
        case "favoritos": .init(rotulo: TextosZona02d.t("vacio.explorar-modelos"), destino: .seccion("hf"))
        case "proyectos": .init(rotulo: TextosZona02d.t("vacio.abrir-asistente"), destino: .seccion("asistente"))
        case "semantica": nil
        default: nil
        }
    }
}

enum TextosVacioSeccion {
    struct Texto: Equatable, Sendable {
        let titulo: String
        let causa: String
        /// Icono propio del vacío; no repite el de su sección.
        let icono: IconoBrida
        /// Rótulo propio; nil = usa la acción definida para la sección.
        let accion: String?
        /// true si la vista real no ofrece ninguna acción en el vacío.
        var sinAccion: Bool = false
    }

    static var favoritos: Texto {
        Texto(
            titulo: TextosZona02d.t("vacio.todavia-no-hay-favoritos"),
            causa: TextosZona02d.t("vacio.marca-modelos-como-favoritos-para-guardarlos"),
            icono: .favorito,
            accion: TextosZona02d.t("vacio.explorar-modelos"))
    }

    static var cuentas: Texto {
        Texto(
            titulo: TextosZona02d.t("vacio.sin-cuentas-vinculadas"),
            causa: TextosZona02d.t("vacio.vincula-una-cuenta-o-pulsa-actualizar"),
            icono: .vacioCuentas,
            accion: nil)
    }

    static var harnesses: Texto {
        Texto(
            titulo: TextosZona02d.t("vacio.sin-instancias-registradas"),
            causa: TextosZona02d.t("vacio.instala-una-herramienta-compatible-y-pulsa"),
            icono: .vacioHarnesses,
            accion: nil)
    }

    static var catalogoRecomendado: Texto {
        Texto(
            titulo: TextosZona02d.t("vacio.catalogo-vacio"),
            causa: TextosZona02d.t("vacio.busca-modelos-en-hugging-face"),
            icono: .vacioCatalogo,
            accion: nil)
    }

    static var semantica: Texto {
        Texto(
            titulo: TextosZona02d.t("vacio.busqueda-por-significado"),
            causa: TextosZona02d.t("vacio.escribe-una-consulta-y-pulsa-intro"),
            icono: .vacioSemantica,
            accion: nil,
            sinAccion: true)
    }

    /// Texto del vacío de una sección, o `nil` si la sección usa su texto genérico.
    static func paraSeccion(_ id: String) -> Texto? {
        switch id {
        case "favoritos": favoritos
        case "cuentas": cuentas
        case "harnesses": harnesses
        case "hf": catalogoRecomendado
        case "semantica": semantica
        default: nil
        }
    }

    /// Iconos propios de los vacíos con guía, en orden; la prueba exige que no se repitan.
    static var iconosVacios: [IconoBrida] {
        [favoritos.icono, cuentas.icono, harnesses.icono, catalogoRecomendado.icono, semantica.icono]
    }
}

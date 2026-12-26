//
//  TextosZona02c.swift — textos visibles de la zona 02c en su catálogo propio
//
//  La tabla «IdiomasZona02c» vive en Resources/IdiomasZona02c.xcstrings para
//  que las cinco zonas de idiomas no choquen. Las claves siguen la convención
//  del catálogo de textos y los argumentos usan marcadores %@.
//

import Foundation
import GestorModelosCore

enum TextosZona02c {
    nonisolated static let tabla = "IdiomasZona02c"

    /// Texto del catálogo de la zona en el idioma activo, con sus argumentos.
    nonisolated static func t(_ clave: String, _ argumentos: String..., locale: Locale = IdiomaApp.localeActiva) -> String {
        let cadena = cadenaCatalogo(clave, locale: locale)
        guard !argumentos.isEmpty else { return cadena }
        return String(format: FormaPlural.elegir(cadena, argumentos), locale: locale, arguments: argumentos.map { $0 as NSString })
    }

    private nonisolated static func cadenaCatalogo(_ clave: String, locale: Locale) -> String {
        TextosDeCatalogo.texto(clave, valor: clave, tabla: tabla, en: .module, locale: locale)
    }

    /// Nombre visible del grupo de secciones del raíl. El rawValue de GrupoSeccion
    /// es un identificador estable y no se pinta.
    nonisolated static func etiquetaGrupo(_ grupo: GrupoSeccion) -> String {
        switch grupo {
        case .inicio: return t("shell.grupo.inicio")
        case .crear: return t("shell.grupo.crear")
        case .modelos: return t("shell.grupo.modelos")
        case .sistema: return t("shell.grupo.sistema")
        case .cuenta: return t("shell.grupo.cuenta")
        case .buscar: return t("shell.grupo.buscar")
        }
    }

    /// Estado de carga de un modelo tal como lo publica el contrato del backend. Un servicio está «En marcha»: así, los
    /// «Cargado» de una lista son los que cuenta su resumen.
    nonisolated static func etiquetaCarga(_ estado: EstadoCargaModelo, servicio: Bool = false) -> String {
        switch estado {
        case .cargando: return t("modelo.estado-cargando")
        case .cargado where servicio: return t("modelo.estado-en-marcha")
        case .cargado: return t("modelo.estado-cargado")
        case .parado: return t("modelo.estado-parado")
        case .error: return t("comun.error")
        }
    }

    /// Estado del modelo en la lectura del inventario (EstadoModelo).
    nonisolated static func etiquetaModelo(_ estado: EstadoModelo) -> String {
        switch estado {
        case .activo: return t("modelo.estado-activo")
        case .trabajando: return t("modelo.estado-trabajando")
        case .ocioso: return t("modelo.estado-ocioso")
        }
    }

    /// Estrategia de restauración de un respaldo (antes ModoRestauracionBrida.titulo,
    /// que es un literal fijo de Core).
    nonisolated static func etiquetaModoRestauracion(_ modo: ModoRestauracionBrida) -> String {
        switch modo {
        case .fusionar: return t("respaldo.modo-fusionar")
        case .sustituir: return t("respaldo.modo-sustituir")
        }
    }

    /// Forma del esqueleto de una carga de la zona: se decide por la vista (y su clave),
    /// nunca por el texto traducido que se muestra mientras llega el dato. Las cargas
    /// con forma de sección conservan la geometría que daban en español.
    /// `FormaEsqueleto` es un tipo del módulo de la app (aislado al actor principal):
    /// esta función se llama solo desde vistas y pruebas, ambas en el actor principal.
    static func formaCarga(_ clave: String) -> FormaEsqueleto {
        switch clave {
        case "semantica.cargando-resultados", "avisos.cargando":
            return .listaFilas
        case "retencion.cargando", "estudio.cargando-modelos-imagen":
            return .formulario
        default:
            return .lineas
        }
    }
}

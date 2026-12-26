//
//  InventarioClavesBrida.swift — qué es cada clave de UserDefaults
//
//  Cada clave que la app guarda en UserDefaults se clasifica aquí: se borra en
//  «Restablecer todo» (con su grupo) o se conserva porque es un dato o estado.
//  La prueba de inventario recorre las fuentes y falla si aparece una clave sin
//  clasificar.
//
//  Los proyectos no usan UserDefaults: ellos y sus plantillas viven en
//  proyectos.json y en el contenedor de la app. No hay clave que clasificar.
//

import Foundation
import GestorModelosCore

enum ClasificacionClaveBrida: String, Sendable, Equatable {
    /// Se borra al restablecer; el grupo de `RestablecimientoBrida` la nombra.
    case restablecer
    /// Se conserva: es un dato de la persona o estado de la app.
    case preservar
}

enum TipoClaveBrida: String, Sendable, Equatable {
    case literal
    case prefijo
}

struct ClaveInventariadaBrida: Sendable, Equatable {
    let clave: String
    let tipo: TipoClaveBrida
    let clasificacion: ClasificacionClaveBrida
    /// Unidad que la introdujo, o «app» si es anterior al reparto por unidades.
    let unidad: String
    /// Qué se pierde o por qué se conserva.
    let motivo: String
}

enum InventarioClavesBrida {
    static var claves: [ClaveInventariadaBrida] {
        [
            // MARK: Apariencia
            .restablece("tema", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.001")),
            .restablece("iconoDock", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.002")),
            .restablece("tamanoTexto", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.003")),
            .restablece("fondoModo", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.004")),
            .restablece("fondoEstilo", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.005")),
            .restablece(PreferenciasAspecto.claveCristal, motivo: TextosEstilos.t("clave.cristal")),
            .restablece(PreferenciasAspecto.claveIconos, motivo: TextosEstilos.t("clave.piezas")),
            .restablece(PreferenciasAspecto.claveLetra, motivo: TextosEstilos.t("clave.piezas")),
            .restablece(PreferenciasAspecto.claveTitulo, motivo: TextosEstilos.t("clave.piezas")),
            .restablece(PreferenciasAspecto.claveDensidad, motivo: TextosEstilos.t("clave.piezas")),
            .restablece(PreferenciasAspecto.claveMovimiento, motivo: TextosEstilos.t("clave.piezas")),
            .restablece(PreferenciasAspecto.claveAcento, motivo: TextosEstilos.t("clave.piezas")),
            .restablece(PreferenciasAspecto.claveCristalSiempre, motivo: TextosEstilos.t("clave.cristal")),
            .restablece(PreferenciasAspecto.claveGuardados, motivo: TextosEstilos.t("clave.guardados")),
            .restablece(PreferenciasApp.claveIconoConEstilo, motivo: TextosEstilos.t("clave.icono")),
            .restablece(PreferenciasApp.claveIconoColeccion, motivo: TextosEstilos.t("clave.icono-coleccion")),
            .preserva(PreferenciasApp.claveIconoFinder, motivo: TextosEstilos.t("clave.icono-finder")),
            .restablece("miraNavegacion", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.006")),
            .restablece("movimiento", motivo: TextosZona02b.texto("zona02b.inventarioclavesbrida.movimiento")),
    
            // MARK: Avisos y sonidos
            .restablece("avisosLocales", unidad: "avisos", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.007")),
            .restablece("avisos.permisoConcedido", unidad: "avisos", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.008")),
            .restablece("avisos.tiposDesactivados", unidad: "avisos", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.009")),
            .restablece("sonidosInterfaz", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.010")),
            .restablece("brida.motores.vistos.v1", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.011")),
            .restablece("brida.motores.vistos.inicializado.v1", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.012")),
    
            // MARK: Programas
            .restablece("terminal", motivo: TextosZona02c.t("terminal.clave-terminal")),
            .restablece("chat.conHerramientas", motivo: TextosZona02a.t("ajustes.chat.clave")),
            .restablece("programaPrincipalPedido", motivo: TextosZona02c.t("terminal.clave-pedido")),

            // MARK: Contenido y generación
            .restablece("civitai.contenidoAdultos", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.013")),
            .restablece("contenido.difuminar", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.014")),
            .restablece("guardarSiempreGeneraciones", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.015")),
    
            // MARK: Vistas y filtros
            .restablece("columnasVisibles", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.016")),
            .restablece("civitai.modoVista", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.017")),
            .restablece("comparador.modelos.v1", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.018")),
            .restablece("gestorModelos.visor3D.fondo", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.019")),
            .restablece("galeria.artefactos.barraPlegada", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.020")),
            .restablece("galeria.filtros.plegados", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.021")),
            .restablece("inventario.barraFiltrosPlegada", unidad: "filtros", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.022")),
            .restablece("inventario.facetas", unidad: "filtros", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.023")),
            .restablece("recomendados.barraFiltrosPlegada", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.024")),
            .restablece("busqueda.semantica.barraPlegada", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.025")),
            .restablece(AlmacenRevision.claveModo, motivo: TextosRevision.t("modo.ajuste")),
            .restablece(AlmacenRevision.claveSeguidos, motivo: TextosRevision.t("seguidos.ajuste")),
            .restablece("vista.", tipo: .prefijo, motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.026")),
            .restablece("b4.", tipo: .prefijo, motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.027")),
            .restablece("g5.", tipo: .prefijo, motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.028")),
            .restablece("ajustes.copia.", tipo: .prefijo, unidad: "copia", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.029")),
            .restablece("harnesses.", tipo: .prefijo, motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.030")),
    
            // MARK: Atajos, Spotlight y copia (unidades nuevas)
            .restablece("atajosPersonalizados", unidad: "atajos", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.031")),
            .restablece("indexarChatsSpotlight", unidad: "spotlight", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.032")),
            .restablece("copia.programada.ajustes", unidad: "copia", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.033")),
            .restablece("ajustes.copia.barraFiltrosPlegada", unidad: "copia", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.034")),
    
            // MARK: Sesión y primera ejecución
            .restablece("seccionSeleccionada", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.035")),
            .restablece("brida.restauracion.v1", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.036")),
            .restablece("primeraEjecucion.comprobacionesMostradas", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.037")),
    
            // MARK: Datos y estado que se conservan
            .preserva("galeria.favoritos.v1", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.038")),
            .preserva("brida.avisos.entregados.v1", unidad: "avisos", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.039")),
            .preserva("brida.centro.avisos.v1", unidad: "avisos", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.040")),
            .preserva("spotlight.identificadores.v1", unidad: "spotlight", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.041")),
            .preserva("copia.programada.ultima", unidad: "copia", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.042")),
            .preserva("copia.programada.resultado", unidad: "copia", motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.043")),
            .preserva(PreferenciasCivitai.claveFabricaRevisada, motivo: TextosZona02b.texto("zona02b.inventarioclavesbridaswift.044")),
        ]
    }

    /// Entrada exacta si la hay; si no, el prefijo que cubre la clave.
    static func entrada(para clave: String) -> ClaveInventariadaBrida? {
        if let literal = claves.first(where: { $0.tipo == .literal && $0.clave == clave }) {
            return literal
        }
        return claves.first { $0.tipo == .prefijo && clave.hasPrefix($0.clave) }
    }

    /// Unidades cuyas fuentes vigila la prueba de inventario.
    static let unidadesVigiladas = ["atajos", "avisos", "spotlight", "copia", "proyectos", "filtros"]

    /// Archivos de esas unidades, relativos a `App/Sources`. Los que aún no
    /// existen se omiten en la pasada; cuando existan, se recorren y cualquier
    /// clave nueva sin clasificar hace fallar la prueba.
    static let archivosVigilados: [String] = [
        "GestorModelos/AlmacenAtajos.swift",
        "GestorModelos/VistaEditorAtajos.swift",
        "GestorModelosCore/PreferenciasAvisosBrida.swift",
        "GestorModelos/VistaAjustes+Notificaciones.swift",
        "GestorModelos/NotificacionesBridaCentro.swift",
        "GestorModelosCore/RegistroCentroAvisos.swift",
        "GestorModelosCore/RegistroAvisosBrida.swift",
        "GestorModelos/Spotlight/IndexadorSpotlightBrida.swift",
        "GestorModelos/AjustesSpotlightVista.swift",
        "GestorModelos/CopiaProgramada.swift",
        "GestorModelos/ImportarExportarVista.swift",
        "GestorModelos/RepositorioRespaldoBrida.swift",
        "GestorModelosCore/CopiaSelectivaBrida.swift",
        "GestorModelos/AsistenteMigracionVista.swift",
        // Proyectos (sin claves de UserDefaults; se vigila que siga así)
        "GestorModelos/Proyectos/AlmacenProyectos.swift",
        "GestorModelos/Proyectos/ModeloProyecto.swift",
        "GestorModelos/Proyectos/VistaProyectos.swift",
        "GestorModelos/ChatVLM/AlmacenChatVLM.swift",
        "GestorModelos/Inventario/FiltrosInventario.swift",
        "GestorModelos/Inventario/LoteInventario.swift",
        "GestorModelos/Inventario/MotorLoteInventario.swift",
        "GestorModelos/Inventario/VistaLoteInventario.swift",
        "GestorModelos/VistaInventario.swift",
        "GestorModelos/AlmacenGestion.swift",
        "GestorModelos/GestionModeloVistas.swift",
        "GestorModelos/TarjetaModelo.swift",
        "GestorModelos/AccionesModeloVista.swift",
    ]

    /// Un prefijo de clave de las unidades vigiladas. Sirve para distinguir un
    /// literal de UserDefaults de otros literales (tipos de archivo, nombres).
    static func pareceClaveVigilada(_ literal: String) -> Bool {
        let prefijos = ["atajos", "avisos", "copia.programada", "inventario.",
                        "spotlight.", "indexarChatsSpotlight", "brida.avisos", "brida.centro.avisos"]
        return prefijos.contains { literal.hasPrefix($0) }
    }
}

private extension ClaveInventariadaBrida {
    static func restablece(_ clave: String, tipo: TipoClaveBrida = .literal,
                           unidad: String = "app", motivo: String) -> ClaveInventariadaBrida {
        ClaveInventariadaBrida(clave: clave, tipo: tipo, clasificacion: .restablecer,
                               unidad: unidad, motivo: motivo)
    }

    static func preserva(_ clave: String, tipo: TipoClaveBrida = .literal,
                         unidad: String = "app", motivo: String) -> ClaveInventariadaBrida {
        ClaveInventariadaBrida(clave: clave, tipo: tipo, clasificacion: .preservar,
                               unidad: unidad, motivo: motivo)
    }
}

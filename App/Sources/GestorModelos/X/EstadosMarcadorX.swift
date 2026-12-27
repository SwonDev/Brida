//
//  EstadosMarcadorX.swift — lectura en pantalla de los estados del marcador de un guardado
//
//  Los dos estados del marcador (investigación e integración) viven en el contrato existente
//  (`MarcadorBridaX` y `EntidadX`); aquí solo se fija su lectura: palabra, tono semántico y
//  cuál domina en la lista. Las transiciones las ejecutan las unidades que investigan e
//  integran; esta presentación no cambia ningún estado ni toca el disco. La ausencia se lee
//  siempre como «desconocido», nunca inventada.
//

import Foundation
import GestorModelosCore

enum PresentacionMarcadorX {
    /// Un elemento aún sin marcador no tiene investigación ni integración que mostrar.
    static var sinMarcador: String { TextosZona02d.t("x.estado.sin-marcar") }

    static func etiquetaOrigen(_ origen: OrigenCapturaX) -> String {
        switch origen {
        case .botonBrida: TextosBrida.texto("x.origen.navegador", respaldo: "Navegador de X")
        case .hojaCompartir: TextosBrida.texto("x.origen.hoja", respaldo: "Menú Compartir")
        case .marcadorX: TextosZona02e.t("x.origen.marcadores")
        case .enlaceCopiado: TextosZona02e.t("x.origen.enlace")
        }
    }

    static func etiquetaInvestigacion(_ estado: EstadoInvestigacion) -> String {
        switch estado {
        case .pendiente: TextosZona02d.t("x.estado.pendiente-de-investigar")
        case .enCurso: TextosZona02d.t("x.estado.investigando")
        case .completa: TextosZona02d.t("x.estado.investigada")
        case .parcial: TextosZona02d.t("x.estado.investigacion-parcial")
        case .error: TextosZona02d.t("x.estado.no-se-pudo-investigar")
        case .descartada: TextosZona02d.t("x.estado.descartada")
        }
    }

    static func tonoInvestigacion(_ estado: EstadoInvestigacion) -> InsigniaBrida.Tono {
        switch estado {
        case .pendiente, .descartada: .desconocido
        case .enCurso: .trabajando
        case .parcial: .aviso
        case .completa: .activo
        case .error: .error
        }
    }

    static func etiquetaIntegracion(_ estado: EstadoIntegracion) -> String {
        switch estado {
        case .noPropuesta: TextosZona02d.t("x.estado.sin-propuesta")
        case .propuesta: TextosZona02d.t("x.estado.propuesta")
        case .requiereFirma: TextosZona02d.t("x.estado.espera-tu-firma")
        case .aprobada: TextosZona02d.t("x.estado.aprobada")
        case .descargando: TextosZona02d.t("x.estado.descargando")
        case .instalando: TextosZona02d.t("x.estado.instalando")
        case .humo: TextosZona02d.t("x.estado.comprobando")
        case .lista: TextosZona02d.t("x.estado.integrada")
        case .rollback: TextosZona02d.t("x.estado.integracion-deshecha")
        case .fallida: TextosZona02d.t("x.estado.integracion-fallida")
        case .incompatible: TextosZona02d.t("x.estado.incompatible")
        case .rechazada: TextosZona02d.t("x.estado.rechazada")
        }
    }

    static func tonoIntegracion(_ estado: EstadoIntegracion) -> InsigniaBrida.Tono {
        switch estado {
        case .noPropuesta, .rechazada: .desconocido
        case .propuesta, .requiereFirma: .aviso
        case .aprobada, .descargando, .instalando, .humo: .trabajando
        case .lista: .activo
        case .rollback, .fallida, .incompatible: .error
        }
    }

    /// La insignia de la lista: la integración domina porque es el ciclo de vida que
    /// importa ver de un vistazo; sin propuesta, se lee la investigación. Un elemento
    /// sin marcador se lee «Sin marcar». La ficha muestra los dos estados con su nombre.
    static func insignia(_ elemento: ElementoX) -> (texto: String, tono: InsigniaBrida.Tono) {
        guard let marcador = elemento.marcador else { return (sinMarcador, .desconocido) }
        guard marcador.integracion != .noPropuesta else {
            return (etiquetaInvestigacion(marcador.investigacion), tonoInvestigacion(marcador.investigacion))
        }
        return (etiquetaIntegracion(marcador.integracion), tonoIntegracion(marcador.integracion))
    }

    /// En la lista, lo ya leído no lleva insignia: su resumen lo dice. Solo se señala lo que falta o falló.
    static func insigniaEnLista(_ elemento: ElementoX, analizando: UUID?) -> (texto: String, tono: InsigniaBrida.Tono)? {
        if analizando == elemento.id { return (etiquetaInvestigacion(.enCurso), tonoInvestigacion(.enCurso)) }
        guard let marcador = elemento.marcador else { return (etiquetaInvestigacion(.pendiente), tonoInvestigacion(.pendiente)) }
        if marcador.integracion == .noPropuesta, marcador.investigacion == .completa || marcador.investigacion == .parcial { return nil }
        return insignia(elemento)
    }

    // Lecturas de la ficha de entidades (contrato existente de `EntidadX`).

    static func etiquetaTipo(_ tipo: TipoEntidadX) -> String {
        switch tipo {
        case .lora: "LoRA"
        case .modelo: TextosZona02d.t("comun.modelo")
        case .motor: TextosZona02d.t("comun.motor")
        case .herramienta: TextosZona02d.t("x.estado.herramienta")
        case .tecnica: TextosZona02d.t("x.estado.tecnica")
        }
    }

    static func etiquetaSoporte(_ soporte: SoporteBackendX) -> String {
        switch soporte {
        case .si: TextosZona02d.t("comun.si")
        case .no: TextosZona02d.t("comun.no")
        case .desconocido: TextosZona02d.t("x.estado.desconocido")
        }
    }

    static func etiquetaVigencia(_ vigencia: EstadoVigenciaX) -> String {
        switch vigencia {
        case .actual: TextosZona02d.t("x.estado.actual")
        case .desfasado: TextosZona02d.t("x.estado.desfasado")
        case .incierto: TextosZona02d.t("x.estado.incierto")
        }
    }

    /// Valor legible de un dato investigado opcional: lo que falta se lee «Desconocido».
    static func valorODesconocido(_ valor: String?) -> String {
        guard let valor, !valor.isEmpty else { return TextosZona02d.t("x.estado.desconocido") }
        return valor
    }

    /// «NOASSERTION» es lo que el catálogo declara cuando no nombra licencia: no equivale
    /// a permiso, así que la ficha lo acompaña de ese aviso en vez de ocultarlo.
    static var avisoLicenciaSinDeclarar: String { TextosZona02d.t("x.estado.licencia-sin-declarar-no-equivale-a") }
    static func notaLicencia(_ licencia: String?) -> String? {
        guard licencia?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "NOASSERTION" else {
            return nil
        }
        return avisoLicenciaSinDeclarar
    }
}

//
//  FiltroAsistenteActividad.swift — estado y periodo del Registro en el Asistente
//
//  La barra de chips del Registro (PanelRegistroBrida) escribe el estado y el
//  intervalo en `ClavesRegistro`. El bloque del Asistente vive fuera de esa
//  vista, así que aplica los mismos dos valores con esta función pura: los
//  demás filtros del registro (clase, elemento, operación y búsqueda) no tienen
//  significado en la auditoría y la vista lo dice de forma explícita.
//

import Foundation
import GestorModelosCore
import SwiftUI

/// Un grupo de la auditoría: las líneas seguidas con la misma frase se leen como un solo asunto
/// y dicen en qué tramo y cuántas veces pasaron.
nonisolated struct GrupoAsistenteActividad: Identifiable, Equatable {
    let id: String
    /// De la más reciente a la más antigua.
    fileprivate(set) var registros: [RegistroAuditoriaAsistente]
    let frase: String
    let desenlace: DesenlaceAsistente

    var veces: Int { registros.count }
    var estado: String { registros[0].estado.lowercased() }

    /// La hora si pasó una vez; el tramo y las veces si se repitió. Se pide solo para las filas que se enseñan.
    var cuando: String {
        let ultima = FormatoNumeros.fecha(texto: registros[0].ts)
        guard veces > 1 else { return ultima }
        let tramo = RegistroEdicion.tramo(registros.compactMap { RegistroEdicion.parsearFecha($0.ts) }) ?? ultima
        return "\(tramo) · \(TextosZona02c.t("registro.veces", FormatoNumeros.entero(veces)))"
    }
}

/// Lo que decide qué filas salen: mientras no cambie, no hay nada que volver a calcular.
nonisolated struct PedidoAsistenteActividad: Equatable, Sendable {
    let registros: [RegistroAuditoriaAsistente]
    let severidad: SeveridadEvento?
    let intervalo: IntervaloFechasRegistro
    let idioma: String

    var hayFiltros: Bool { severidad != nil || intervalo != .todo }
}

nonisolated enum FiltroAsistenteActividad {
    /// Las filas que se ven de entrada. El resto espera al botón «Más», como en el Registro.
    static let maximoVisible = 5

    /// La severidad de los chips del Registro. Un fallo o una equivocación son errores; lo que está por
    /// decidir o no se dejó hacer pide atención, sin ser un fallo. Lo que no se sabe cómo acabó nunca se
    /// da por bueno.
    static func clasificacion(_ registro: RegistroAuditoriaAsistente) -> SeveridadEvento {
        switch PresentacionAsistente.desenlace(registro) {
        case .equivocado, .fallo: .error
        case .pedido, .vetado, .rechazado, .caducado, .sinFinal: .aviso
        case .hecho, .permitido: .info
        }
    }

    /// Pedir permiso, recibirlo y hacerlo son tres líneas del mismo asunto: se enseña cómo acabó. Van de la más reciente a la
    /// más antigua. Si se hizo o la persona se negó, eso es el final, aunque el Asistente repita después una petición ya cerrada.
    static func comoAcabaron(_ registros: [RegistroAuditoriaAsistente]) -> [RegistroAuditoriaAsistente] {
        func asunto(_ registro: RegistroAuditoriaAsistente) -> String? { registro.confirmacionId.flatMap { $0.isEmpty ? nil : $0 } }
        let cerrados = Set(registros.filter { cierra($0) }.compactMap(asunto))
        var vistos = Set<String>()
        return registros.filter { registro in
            guard let id = asunto(registro) else { return true }
            if cerrados.contains(id), !cierra(registro) { return false }
            return vistos.insert(id).inserted
        }
    }

    private static func cierra(_ registro: RegistroAuditoriaAsistente) -> Bool {
        [.hecho, .rechazado].contains(PresentacionAsistente.desenlace(registro))
    }

    /// Buscar la herramienta adecuada es un paso interno del Asistente, no algo que le pase a la persona.
    static func esPasoInterno(_ registro: RegistroAuditoriaAsistente) -> Bool {
        CatalogoHerramientasBrida.esInterna(ResumenPasosAsistente.nombreBase(registro.herramienta ?? ""))
    }

    /// Las filas de Actividad: cómo acabó cada asunto, con los filtros puestos y lo repetido junto.
    static func agrupar(_ pedido: PedidoAsistenteActividad, ahora: Date) -> [GrupoAsistenteActividad] {
        grupos(visibles(comoAcabaron(pedido.registros), severidad: pedido.severidad, intervalo: pedido.intervalo, ahora: ahora))
    }

    /// Junta las líneas seguidas que dicen exactamente lo mismo. Los pasos internos no salen ni separan.
    static func grupos(_ registros: [RegistroAuditoriaAsistente]) -> [GrupoAsistenteActividad] {
        var agrupados: [GrupoAsistenteActividad] = []
        var repeticiones: [String: Int] = [:]
        // Un registro largo repite pocas frases: cada una se compone una vez.
        var frases: [ClaveFrase: String] = [:]
        for registro in registros where !esPasoInterno(registro) {
            let clave = ClaveFrase(registro)
            let frase = frases[clave] ?? PresentacionAsistente.fraseAuditoria(registro)
            frases[clave] = frase
            if agrupados.last?.frase == frase {
                agrupados[agrupados.count - 1].registros.append(registro)
                continue
            }
            let base = "\(registro.ts)|\(registro.herramienta ?? "")|"
                + "\(registro.estado)|\(registro.confirmacionId ?? "")"
            let vez = (repeticiones[base] ?? 0) + 1
            repeticiones[base] = vez
            agrupados.append(GrupoAsistenteActividad(
                id: vez == 1 ? base : "\(base)#\(vez)", registros: [registro], frase: frase,
                desenlace: PresentacionAsistente.desenlace(registro)))
        }
        return agrupados
    }

    /// Lo que decide la frase de una línea.
    private struct ClaveFrase: Hashable {
        let herramienta, causa, confirmadoPor: String?
        let estado: String
        let resumen: ResumenAuditoriaAsistente?

        init(_ registro: RegistroAuditoriaAsistente) {
            herramienta = registro.herramienta
            causa = registro.causa
            confirmadoPor = registro.confirmadoPor
            estado = registro.estado
            resumen = registro.resumen
        }
    }

    /// Las que se ven según el botón «Más»: de entrada cinco, como en el Registro.
    static func mostradas(_ grupos: [GrupoAsistenteActividad], todas: Bool) -> [GrupoAsistenteActividad] {
        todas ? grupos : Array(grupos.prefix(maximoVisible))
    }

    static func visibles(
        _ registros: [RegistroAuditoriaAsistente],
        severidad: SeveridadEvento?,
        intervalo: IntervaloFechasRegistro,
        ahora: Date
    ) -> [RegistroAuditoriaAsistente] {
        let desde = intervalo.horas.map { ahora.addingTimeInterval(-Double($0 * 3600)) }
        return registros.filter { registro in
            if let severidad, clasificacion(registro) != severidad { return false }
            if let desde {
                // Mismo criterio que el Registro: con un periodo activo, una
                // fecha que no se puede leer no puede demostrar que está dentro.
                guard let fecha = RegistroEdicion.parsearFecha(registro.ts),
                      fecha >= desde else { return false }
            }
            return true
        }
    }
}

/// Aviso honesto cuando el Registro tiene filtros que la auditoría no puede
/// aplicar. Se aísla en su propia vista para que escribir en la búsqueda no
/// invalide toda la sección de Actividad.
struct NotaFiltrosAjenosAsistente: View {
    @AppStorage(ClavesRegistro.clase) private var clase = ""
    @AppStorage(ClavesRegistro.elemento) private var elemento = ""
    @AppStorage(ClavesRegistro.operacion) private var operacion = ""
    @AppStorage(ClavesRegistro.busqueda) private var busqueda = ""

    private var hayFiltrosAjenos: Bool {
        !clase.isEmpty || !elemento.isEmpty || !operacion.isEmpty || !busqueda.isEmpty
    }

    var body: some View {
        if hayFiltrosAjenos {
            Text(TextosZona02b.texto("zona02b.filtroasistenteactividadswift.001"))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

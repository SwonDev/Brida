//
//  FiltroModalidadBrida.swift — filtro y recuento por modalidad
//
//  Control plano reutilizable en la zona fija de cada sección. Las opciones
//  salen de la taxonomía común y llevan su recuento; el texto de recuento
//  siempre cuadra con la lista filtrada que la vista presenta debajo.
//  Las claves desconocidas no se funden en «Otro»: siguen visibles donde el
//  backend las declaró y «Todas» las incluye.
//

import GestorModelosCore
import SwiftUI

/// Selector de modalidad con recuento por categoría, incluida la 3D.
struct FiltroModalidadBrida: View {
    /// Recuentos por modalidad de lo ya cargado; `nil` cuando el filtro lo
    /// aplica el backend y solo se conoce el total devuelto.
    let recuentos: [ModalidadBrida: Int]?
    let total: Int
    @Binding var seleccion: ModalidadBrida?
    var etiqueta: String = TextosZona02d.t("modalidad.modalidad")

    private var opciones: [(valor: ModalidadBrida?, titulo: String)] {
        guard let recuentos else {
            return [(nil as ModalidadBrida?, TextosZona02d.t("x.filtro.todas"))]
                + ModalidadBrida.allCases.map { ($0 as ModalidadBrida?, $0.titulo) }
        }
        // El total ya lo dice el recuento de al lado; repetirlo dentro de
        // «Todas» era el mismo dato dos veces («Todas (30)» · «30 motores»).
        return [(nil as ModalidadBrida?, TextosZona02d.t("x.filtro.todas"))]
            + ModalidadBrida.allCases.map { ($0 as ModalidadBrida?, TextosZona02d.t("modalidad.texto", "\($0.titulo)", "\(recuentos[$0] ?? 0)")) }
    }

    var body: some View {
        MenuBrida(etiqueta, opciones: opciones, seleccion: $seleccion)
    }
}

/// Recuento visible de la lista filtrada. Se escribe siempre con el mismo
/// sustantivo de la sección para que el número se pueda cotejar de un vistazo.
struct RecuentoFilasBrida: View {
    let filtradas: Int
    let total: Int
    let singular: String
    let plural: String

    var body: some View {
        Text(filtradas == total
             ? FormatoNumeros.plural(total, singular, plural)
             : TextosZona02d.t("modalidad.de", "\(FormatoNumeros.entero(filtradas))", "\(FormatoNumeros.entero(total))", "\(filtradas == 1 ? singular : plural)"))
            .font(Estilo.procedencia)
            .foregroundStyle(Estilo.textoSecundario)
            .lineLimit(1)
            .fixedSize()
            .accessibilityLabel(TextosZona02d.t("modalidad.de", "\(filtradas)", "\(total)", "\(plural)"))
    }
}

/// Claves de modalidad que el backend declara explícitamente para cada fila.
/// Nunca se deduce una modalidad del nombre, la ruta ni la extensión.
enum ModalidadesDeclaradas {
    /// Aplana el opcional de un opcional para poder pasarlo a una insignia.
    static func primera(_ claves: [String?]) -> String? { claves.first ?? nil }

    static func claves(servicios: [ModeloServicio], ids: [String]) -> [String?] {
        let buscados = Set(ids.filter { !$0.isEmpty })
        return servicios.filter { buscados.contains($0.id) || ($0.repo.map { buscados.contains($0) } ?? false) }
            .flatMap { claves($0) }
    }

    static func claves(servicio: ModeloServicio?) -> [String?] {
        guard let servicio else { return [] }
        return claves(servicio)
    }

    /// Las declaradas por el backend; `modalidad` es solo la principal y se
    /// mantiene como respaldo para contratos anteriores.
    private static func claves(_ servicio: ModeloServicio) -> [String?] {
        let declaradas = servicio.modalidades.filter { !$0.isEmpty }
        if !declaradas.isEmpty { return declaradas }
        guard let modalidad = servicio.modalidad, !modalidad.isEmpty else { return [] }
        return [modalidad]
    }

    static func claves(candidato: CandidatoRecomendacion) -> [String?] {
        (candidato.senales ?? []).compactMap(\.modalidad)
    }

    static func claves(entrada: EntradaMapa, servicios: [ModeloServicio]) -> [String?] {
        entrada.claveModalidad.map { [$0] } ?? claves(servicios: servicios, ids: entrada.modelos)
    }

    static func claves(descarga: Descarga, servicios: [ModeloServicio]) -> [String?] {
        claves(servicios: servicios, ids: [descarga.ident ?? "", descarga.entrada ?? ""])
    }

    static func claves(plan: PlanEnCola, servicios: [ModeloServicio]) -> [String?] {
        claves(servicios: servicios, ids: [plan.plan.entrada.valor ?? ""])
    }

    static func claves(filaUso: FilaUso, servicios: [ModeloServicio]) -> [String?] {
        claves(servicios: servicios, ids: [filaUso.modelo])
    }

    /// Motor declarado por el backend para una fila, sin inventarlo.
    static func motor(servicios: [ModeloServicio], ids: [String]) -> String? {
        let buscados = Set(ids.filter { !$0.isEmpty })
        return servicios.first { buscados.contains($0.id) || ($0.repo.map { buscados.contains($0) } ?? false) }?.motor
    }
}

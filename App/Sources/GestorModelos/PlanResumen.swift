//
//  PlanResumen.swift — hoja del plan de Recomendados
//
//  El contenido vive en `HojaPlan`, compartido con la ficha del Explorador
//  HF. Esta vista solo adapta el estado de Recomendados.
//

import GestorModelosCore
import SwiftUI

struct PlanResumen: View {
    /// Rótulo del motor que el backend eligió. Se conserva en este tipo porque
    /// es la API que ya consumían las pruebas y la vista de Recomendados.
    static func motor(_ motor: MotorPlan) -> String {
        guard let id = motor.id, !id.isEmpty else { return TextosZona02b.texto("zona02b.planb2resumenswift.001") }
        let version = motor.version.map { " · \($0)" } ?? ""
        let instalado = motor.instalado.map { $0 ? TextosZona02b.texto("zona02b.planb2resumenswift.002") : TextosZona02b.texto("zona02b.planb2resumenswift.003") } ?? ""
        return id + version + instalado
    }

    static var rotuloMotorElegido: String { TextosZona02b.texto("zona02b.planb2resumenswift.004") }

    let almacen: AlmacenRecomendados
    /// Modalidad declarada por las señales del candidato; nunca se deduce.
    var modalidadClave: String? = nil
    /// Catálogo de motores con sus modalidades declaradas.
    var catalogo: [MotorCatalogo] = []
    /// Cierra la hoja antes de preparar la instalación del motor que falta.
    var prepararInstalacion: ((String) -> Void)? = nil
    @Environment(AlmacenApp.self) private var app
    @Environment(\.cerrarBrida) private var dismiss

    var body: some View {
        HojaPlan(
            fase: fase,
            plan: almacen.plan,
            titulo: almacen.planTitulo ?? almacen.planCandidato?.repo ?? TextosZona02b.texto("zona02b.planb2resumenswift.005"),
            nombreVisible: almacen.planCandidato.map { NombreModelo.etiqueta($0.repo).titulo },
            modalidadClave: modalidadClave,
            catalogo: catalogo,
            memoria: app.capacidad.valor?.memoria,
            prepararInstalacion: prepararInstalacion,
            alReintentar: { Task { await almacen.reintentarPlan() } },
            alCerrar: cerrar
        )
    }

    private var fase: FaseHojaPlan {
        switch almacen.planEstado {
        case .inactivo, .cargando: return .cargando
        case .listo: return .listo
        case let .error(mensaje): return .error(mensaje, codigo: nil)
        }
    }

    private func cerrar() {
        almacen.cerrarPlan()
        dismiss()
    }
}

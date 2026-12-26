//
//  VistaVacia.swift
//  GestorModelos
//
//  Estado vacío dignificado por sección: icono pixel, título, descripción en
//  español y una acción, nunca «Próximamente». Alineado arriba a la izquierda
//  como el resto de estados. Los textos no afirman estados del sistema que no
//  se han leído.
//

import GestorModelosCore
import SwiftUI

struct VistaVacia: View {
    let seccion: Seccion
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?
    @Environment(AlmacenApp.self) private var almacen: AlmacenApp?
    @Environment(AlmacenDescargas.self) private var descargas: AlmacenDescargas?

    /// Motivo del aviso, si la sección está deshabilitada como tarea diferida.
    private var motivoP1: String? {
        guard case .p1(let motivo) = seccion.disponibilidad else { return nil }
        return motivo
    }

    private var accion: AccionVacioSeccion? { AccionVacioSeccion.paraSeccion(seccion.id) }

    private var puedeEjecutarAccion: Bool {
        guard accion != nil, secciones != nil else { return false }
        if case .relectura? = accion?.destino {
            return almacen != nil && descargas != nil
        }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            IconoPixel(IconoBrida.seccion(seccion.id), tamano: .grande)
                .foregroundStyle(Estilo.acento)
                .frame(width: 52, height: 52)
                .background(Estilo.superficieSecundaria, in: Estilo.forma(.panel))
                .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                .accessibilityHidden(true)

            Text(seccion.vacioTitulo)
                .font(Estilo.encabezado)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel(seccion.etiquetaDetalle)

            // Una ayuda, con ancho de lectura y tooltip; el título ya es específico.
            AyudaUnaLineaBrida(seccion.vacioDescripcion)

            if let motivoP1 {
                Text(motivoP1)
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.franjaP1)
                    .accessibilityHidden(true)
            }

            if puedeEjecutarAccion, let accion {
                Button(accion.rotulo) { ejecutar(accion) }
                    .buttonStyle(.bridaSecundario)
                    .padding(.top, Estilo.espacioMicro)
            }
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioSeccion)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func ejecutar(_ accion: AccionVacioSeccion) {
        switch accion.destino {
        case .seccion(let id):
            guard let destino = Seccion.todasPorId[id] else { return }
            secciones?.seleccionar(destino)
        case .relectura(let id):
            guard let destino = Seccion.todasPorId[id], let almacen, let descargas else { return }
            Task { await SeccionesVistas.actualizar(destino, almacen: almacen, descargas: descargas) }
        }
    }
}

#Preview {
    VistaVacia(seccion: Seccion.todas[13])
}

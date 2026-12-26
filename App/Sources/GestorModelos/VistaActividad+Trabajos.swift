//
//  VistaActividad+Trabajos.swift — consulta puntual y cancelación de trabajos
//

import GestorModelosCore
import SwiftUI

private struct IdTrabajo: Identifiable, Sendable {
    let valor: String
    var id: String { valor }
}

struct BloqueTrabajos: View {
    @Environment(AlmacenApp.self) private var almacen
    @State private var identificador = ""
    @State private var cancelar: IdTrabajo?
    @State private var consultado = false

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("trabajo.titulo")) {
            HStack(spacing: Estilo.espacioControl) {
                CampoTextoBrida(TextosZona02c.t("trabajo.identificador"), texto: $identificador)
                Button(TextosZona02c.t("trabajo.consultar")) {
                    consultado = true
                    Task { await almacen.consultarTrabajo(jobId: identificador) }
                }
                .disabled(identificador.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            contenido
        }
        .hojaBrida(item: $cancelar) { seleccion in
            ConfirmacionCancelacionTrabajo(jobId: seleccion.valor)
        }
    }

    @ViewBuilder
    private var contenido: some View {
        switch almacen.trabajo.fase {
        case .cargando:
            if consultado { EstadoCargando(seccion: TextosZona02c.t("trabajo.cargando"), forma: TextosZona02c.formaCarga("trabajo.cargando")) }
        case let .error(mensaje):
            // El botón «Consultar» de la zona superior ya reintenta: aquí causa y diagnóstico.
            EstadoSinDatos(titulo: TextosZona02c.t("trabajo.error-leer"), causa: mensaje, esError: true,
                           detalle: almacen.trabajo.detalle)
        case .vacio, .listo, .obsoleto:
            if let trabajo = almacen.trabajo.valor {
                ReglaBrida()
                FilaTrabajo(trabajo: trabajo) {
                    cancelar = IdTrabajo(valor: trabajo.jobId ?? identificador)
                }
            }
        }
    }
}

private struct FilaTrabajo: View {
    let trabajo: RespuestaTrabajo
    let cancelar: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioGrupo) {
                Text(TextosZona02c.t("trabajo.en-curso"))
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                    .lineLimit(1).truncationMode(.middle)
                if let tono { InsigniaBrida(etiquetaEstado, tono: tono) }
                else { Text(etiquetaEstado).font(Estilo.mono(12)).foregroundStyle(Estilo.textoSecundario) }
            }
            FilaClaveValor(TextosZona02c.t("trabajo.tarea"), trabajo.tipo?.rawValue.replacingOccurrences(of: "_", with: " ") ?? "—", anchoClave: 96)
            FilaClaveValor(TextosZona02c.t("trabajo.progreso"), progreso ?? "—", anchoClave: 96)
            FilaClaveValor(TextosZona02c.t("trabajo.proveedores"), trabajo.red?.proveedores.joined(separator: ", ") ?? "—", anchoClave: 96)
            FilaClaveValor(TextosZona02c.t("trabajo.coste"), trabajo.red?.costeConocido ?? "—", anchoClave: 96)
            if trabajo.cancelable == true {
                Button(TextosZona02c.t("trabajo.cancelar-puntos"), action: cancelar)
            }
        }
    }

    private var progreso: String? {
        guard let avance = trabajo.progreso else { return nil }
        let unidad = avance.unidad.map { " " + PalabrasServicio.unidad($0) } ?? ""
        let hechos = avance.hechos.map(String.init) ?? TextosZona02c.t("comun.sin-dato")
        let total = avance.total.map(String.init) ?? TextosZona02c.t("comun.sin-dato")
        return TextosZona02c.t("trabajo.progreso-cifra", hechos, total, unidad)
    }

    private var etiquetaEstado: String {
        switch trabajo.estado {
        case .aceptado: return TextosZona02c.t("trabajo.estado-aceptado")
        case .ejecutando: return TextosZona02c.t("trabajo.estado-en-curso")
        case .completado: return TextosZona02c.t("trabajo.estado-completado")
        case .fallido, .error: return TextosZona02c.t("trabajo.estado-fallido")
        case .cancelando: return TextosZona02c.t("trabajo.estado-cancelando")
        case .cancelado: return TextosZona02c.t("trabajo.estado-cancelado")
        }
    }

    private var tono: InsigniaBrida.Tono? {
        switch trabajo.estado {
        case .completado: return .activo
        case .fallido, .error: return .error
        case .cancelando, .ejecutando: return .trabajando
        default: return nil
        }
    }
}

private struct ConfirmacionCancelacionTrabajo: View {
    @Environment(\.cerrarBrida) private var dismiss
    @Environment(AlmacenApp.self) private var almacen
    let jobId: String

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            Text(TextosZona02c.t("trabajo.en-curso")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoEnfasis)
            Text(TextosZona02c.t("trabajo.solo-este"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(TextosZona02c.t("trabajo.conservar")) { dismiss() }
                Spacer(minLength: 8)
                Button(TextosZona02c.t("trabajo.cancelar-boton")) {
                    Task {
                        await almacen.cancelarTrabajo(jobId: jobId)
                        dismiss()
                    }
                }
                .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
            }
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 380, idealWidth: 460)
    }
}

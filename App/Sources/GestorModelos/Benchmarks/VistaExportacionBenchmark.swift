//
//  VistaExportacionBenchmark.swift — comparabilidad y guardado local
//
//  La etiqueta no crea una puntuación: dice qué condiciones coinciden y cuáles
//  impiden comparar. Exportar es puntual, sin red y con destino elegido.
//

import GestorModelosCore
import SwiftUI

/// Desenlace visible de una exportación. El tono sale del caso y el texto se
/// traduce al pintar: nunca se comparan mensajes traducidos.
enum ResultadoVisibleExportacion: Equatable {
    case cancelada
    case guardado(archivo: String)
    case errorEscritura
    case errorPreparar

    var esError: Bool {
        switch self {
        case .errorEscritura, .errorPreparar: return true
        case .cancelada, .guardado: return false
        }
    }

    var texto: String {
        switch self {
        case .cancelada: return TextosZona02a.t("benchmark.exportacion.cancelada")
        case .guardado(let archivo): return TextosZona02a.t("benchmark.exportacion.guardado", archivo)
        case .errorEscritura: return TextosZona02a.t("benchmark.exportacion.error.escritura")
        case .errorPreparar: return TextosZona02a.t("benchmark.exportacion.error.preparar")
        }
    }
}

struct ExportacionBenchmarkVista: View {
    let ejecuciones: [EjecucionBenchmark]
    let comparacion: ResultadoComparacion
    @State private var resultado: ResultadoVisibleExportacion?

    var body: some View {
        PanelBrida(titulo: TextosZona02a.t("benchmark.exportacion.titulo"), detalle: TextosZona02a.t("benchmark.exportacion.detalle")) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                HStack(spacing: Estilo.espacioControl) {
                    InsigniaBrida(comparacion.etiqueta,
                                  tono: comparacion.comparable ? .activo : .aviso)
                    if let metrica = comparacion.metrica {
                        Text(TextosZona02a.t("zona02a.benchmarksvistaexportacionbenchm.001", String(describing: (metrica.titulo)), String(describing: (metrica.unidad))))
                            .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                    }
                }
                if !comparacion.razones.isEmpty {
                    ForEach(comparacion.razones, id: \.self) { razon in
                        Text(TextosZona02a.t("zona02a.benchmarksvistaexportacionbenchm.002", String(describing: (razon))))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                // Una fila por variable con un valor por ejecución. Las que
                // cambian llevan su marca; las que coinciden no repiten texto.
                ForEach(comparacion.campos) { campo in
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                        Text(campo.nombre).font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
                            .frame(width: Estilo.escalado(150), alignment: .leading)
                        Text(campo.resumen)
                            .font(Estilo.ayuda)
                            .foregroundStyle(campo.coincide ? Estilo.textoCuerpo : Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                        if campo.faltaAlguno {
                            InsigniaBrida(TextosZona02a.t("comun.sin-dato"), tono: .desconocido)
                        } else if campo.cambia {
                            InsigniaBrida(TextosZona02a.t("benchmark.exportacion.cambia"), tono: .aviso)
                        }
                    }
                }
                ReglaBrida()
                HStack(spacing: Estilo.espacioControl) {
                    Button(TextosZona02a.t("comun.exportar-archivo")) { exportar(.json) }
                        .buttonStyle(.bridaSecundario)
                    Button(TextosZona02a.t("benchmark.exportacion.exportar-csv")) { exportar(.csv) }
                        .buttonStyle(.bridaSecundario)
                    Spacer(minLength: 0)
                }
                .disabled(ejecuciones.isEmpty)
                Text(ejecuciones.isEmpty
                     ? TextosZona02a.t("benchmark.exportacion.sin-seleccion")
                     : TextosZona02a.t("benchmark.exportacion.seleccion", String(ejecuciones.count)))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                if let resultado {
                    Text(resultado.texto)
                        .font(Estilo.ayuda)
                        .foregroundStyle(resultado.esError ? Estilo.estadoError : Estilo.estadoActivo)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .destinoDesplazamiento("exportar-benchmark")
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("benchmark.exportacion.accesible"))
    }

    private func exportar(_ formato: FormatoExportacionBenchmark) {
        do {
            let texto = formato == .json
                ? try ExportacionBenchmark.json(ejecuciones, fecha: ExportacionBenchmark.fechaISO())
                : ExportacionBenchmark.csv(ejecuciones)
            guard let guardado = ExportacionBenchmark.guardar(texto, formato: formato) else {
                resultado = .cancelada
                return
            }
            switch guardado {
            case .success(let url): resultado = .guardado(archivo: url.lastPathComponent)
            case .failure: resultado = .errorEscritura
            }
        } catch {
            resultado = .errorPreparar
        }
    }
}

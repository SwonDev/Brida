//
//  VistaMotores+Progreso.swift — progreso observable del job de instalación
//
//  El backend informa fases y pasos reales. Los pasos solo se consultan cuando
//  la persona pulsa «Consultar estado» o mientras el trabajo sigue activo y la
//  pantalla está abierta; nunca hay un sondeo en reposo.
//

import GestorModelosCore
import SwiftUI

struct ProgresoInstalacionVista: View {
    let job: RespuestaInstalacionDetalle

    private var fases: [String] { job.progreso?.fases ?? [] }
    private var pasos: [String] { Array((job.progreso?.pasos ?? []).suffix(3)) }

    var body: some View {
        PanelBrida(titulo: TextosZona02d.t("motores.progreso-instalacion")) {
            HStack(spacing: Estilo.espacioControl) {
                InsigniaBrida(PalabrasServicio.texto(job.estado), tono: tono)
                if let paso = job.paso, !paso.isEmpty {
                    Text(paso).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                        .lineLimit(2)
                }
            }
            if !fases.isEmpty {
                Text(fases.joined(separator: " → "))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(pasos, id: \.self) { paso in
                Text(TextosZona02d.t("motores.paso", "\(paso)")).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let prueba = job.prueba, let estadoPrueba = prueba.estado, !estadoPrueba.isEmpty {
                FilaClaveValor(TextosZona02d.t("motores.prueba-real"), estadoPrueba, anchoClave: 132)
                if let detalle = prueba.detalle, !detalle.isEmpty {
                    Text(detalle).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if job.rollback.disponible {
                FilaClaveValor(TextosZona02d.t("motores.vuelta-atras"), job.rollback.estado.map { PalabrasServicio.texto($0) } ?? TextosZona02d.t("voz.subtipos.disponible"), anchoClave: 132)
            }
            if let id = job.jobId {
                FilaClaveValor(TextosZona02d.t("motores.instalacion"), id, anchoClave: 132)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var tono: InsigniaBrida.Tono {
        switch job.estado {
        case "completado": return .activo
        case "fallido", "error", "cancelado": return .error
        default: return .trabajando
        }
    }
}

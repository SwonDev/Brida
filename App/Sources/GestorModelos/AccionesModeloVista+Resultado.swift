//
//  AccionesModeloVista+Resultado.swift — estados en curso, éxito y error
//
//  Cada estado lleva texto y símbolo: ningún color comunica por sí solo.
//  Lo pinta igual el inspector, la ficha y la tarjeta cuando la acción arranca
//  desde el Inventario.
//

import GestorModelosCore
import SwiftUI

struct ResultadoAccionModeloVista: View {
    let resultado: ResultadoAccionModelo
    var consultaJob: String?
    var compacto = false
    var consultar: (String) async -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                IconoPixel(Self.simbolo(resultado.estado))
                Text(Self.titulo(resultado.estado)).font(Estilo.mono(13))
                Text(resultado.detalle).font(Estilo.ayuda).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Self.color(resultado.estado))
            .accessibilityElement(children: .combine)
            if !compacto, !resultado.efectos.isEmpty {
                Text(resultado.efectos.joined(separator: " · "))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !compacto, let propagacion = resultado.propagacion {
                Text(TextosZona02a.t("acciones.sincronizacion", "\(propagacion)")).font(Estilo.procedencia)
                    .foregroundStyle(Estilo.textoSecundario)
            }
            if resultado.estado == .enCurso, let job = resultado.jobId {
                HStack(spacing: 8) {
                    Text(TextosZona02a.t("acciones.trabajo-en-curso")).font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoSecundario)
                        .tooltipBrida(TextosZona02a.t("acciones.servicio-comprueba-efecto"))
                    Button(TextosZona02a.t("acciones.consultar-trabajo")) { Task { await consultar(job) } }
                        .buttonStyle(EstiloBotonBrida(tipo: .secundario, alto: 24))
                }
            }
            if let consultaJob {
                Text(consultaJob).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
        }
        .padding(compacto ? 0 : Estilo.separacion)
        .accessibilityLabel(TextosZona02a.t("acciones.resultado-accesible", Self.titulo(resultado.estado), resultado.detalle))
        .onAppear { anunciar(resultado) }
        .onChange(of: resultado) { _, nuevo in anunciar(nuevo) }
    }

    /// Texto del aviso de VoiceOver para un desenlace. «En curso» tiene su
    /// propio progreso visible y no se anuncia: solo los estados terminales.
    static func anuncio(_ resultado: ResultadoAccionModelo) -> String? {
        switch resultado.estado {
        case .aplicado, .sinEfecto, .fallo:
            return TextosZona02a.t("acciones.anuncio", titulo(resultado.estado), resultado.detalle)
        case .enCurso:
            return nil
        }
    }

    private func anunciar(_ resultado: ResultadoAccionModelo) {
        guard let texto = Self.anuncio(resultado) else { return }
        AccessibilityNotification.Announcement(texto).post()
    }

    static func simbolo(_ estado: EstadoResultadoAccion) -> IconoBrida {
        switch estado {
        case .aplicado: return .aplicado
        case .enCurso: return .enCurso
        case .sinEfecto, .fallo: return .error
        }
    }

    static func color(_ estado: EstadoResultadoAccion) -> Color {
        switch estado {
        case .aplicado: return Estilo.estadoActivo
        case .enCurso: return Estilo.estadoTrabajando
        case .sinEfecto, .fallo: return Estilo.estadoError
        }
    }

    static func titulo(_ estado: EstadoResultadoAccion) -> String {
        switch estado {
        case .aplicado: return TextosZona02a.t("acciones.estado.aplicado")
        case .enCurso: return TextosZona02a.t("acciones.estado.en-curso")
        case .sinEfecto: return TextosZona02a.t("acciones.estado.sin-efecto")
        case .fallo: return TextosZona02a.t("acciones.estado.fallo")
        }
    }
}

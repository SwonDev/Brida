//
//  VistaMantenerActivo.swift — cuánto rato, hasta qué app y con qué pantalla
//

import GestorModelosCore
import SwiftUI

/// En la fila: empezar con lo último que se eligió o parar.
struct MandoMantenerActivo: View {
    let utilidad: UtilidadMantenerActivo

    var body: some View {
        Group {
            if utilidad.turno == nil {
                Button(TextosMantenerActivo.t("despierto.mando", Self.titulo(utilidad.ajustes.minutos))) {
                    utilidad.empezar(minutos: utilidad.ajustes.minutos)
                }
            } else {
                Button(TextosMantenerActivo.t("despierto.parar")) { utilidad.acabar() }
            }
        }
        .buttonStyle(EstiloBotonBarra(mini: true))
        .aroFocoBarra()
        .fixedSize()
    }

    static func titulo(_ minutos: Int?) -> String {
        minutos.map { FormatoNumeros.duracion(Double($0) * 60) } ?? TextosMantenerActivo.t("despierto.sin-limite")
    }
}

struct VistaMantenerActivo: View {
    let utilidad: UtilidadMantenerActivo

    /// La duración elegida, solo si el turno es por tiempo.
    private var elegida: Int?? {
        guard let turno = utilidad.turno, turno.app == nil else { return .none }
        return .some(utilidad.ajustes.minutos)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                PuntoEstadoBarra(tono: utilidad.turno == nil ? .desconocido : .activo)
                Text(utilidad.estado).font(DisenoBarra.lectura(15)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                Spacer(minLength: 8)
                if utilidad.turno != nil {
                    Button(TextosMantenerActivo.t("despierto.parar")) { utilidad.acabar() }
                        .buttonStyle(EstiloBotonBarra(mini: true))
                        .aroFocoBarra()
                        .fixedSize()
                }
            }
            SelectorBarra(etiqueta: TextosMantenerActivo.t("despierto.duracion"),
                          opciones: AjustesMantenerActivo.duraciones.map { (Optional.some($0), MandoMantenerActivo.titulo($0)) },
                          elegido: elegida) { nueva in
                if let nueva { utilidad.empezar(minutos: nueva) }
            }
            menuDeApps
            CasillaBarra(titulo: TextosMantenerActivo.t("despierto.pantalla"), activa: utilidad.ajustes.pantalla) {
                utilidad.conPantalla(!utilidad.ajustes.pantalla)
            }
            VStack(alignment: .leading, spacing: 4) {
                if utilidad.tieneBateria {
                    ayuda(TextosMantenerActivo.t("despierto.ayuda.bateria", AjustesMantenerActivo.bateriaMinima))
                    ayuda(TextosMantenerActivo.t("despierto.ayuda.tapa"))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var menuDeApps: some View {
        Menu {
            ForEach(utilidad.apps) { app in
                Button(app.nombre) { utilidad.empezar(hastaCerrar: app) }
            }
        } label: {
            HStack(spacing: 6) {
                Text(utilidad.turno?.nombreApp.map { TextosMantenerActivo.t("despierto.app.elegida", $0) }
                     ?? TextosMantenerActivo.t("despierto.app"))
                ImagenIconoBarra(icono: .bajar, lado: 11)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(EstiloBotonBarra(mini: true))
        .aroFocoBarra()
        .fixedSize()
    }

    private func ayuda(_ texto: String) -> some View {
        Text(texto).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
    }
}

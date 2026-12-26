//
//  VistaPuertos.swift — la lista de puertos y qué se puede hacer con cada uno
//

import GestorModelosCore
import SwiftUI

struct VistaPuertos: View {
    let utilidad: UtilidadPuertos
    @Environment(AlmacenUtilidades.self) private var almacen: AlmacenUtilidades?

    var body: some View {
        ScrollConIndicadorBarra(altoMaximo: nil, alCambiarAlto: { almacen?.alCambiar() }) {
            cabecera
            contenido
            if let nota = utilidad.nota {
                mensaje(nota, color: DisenoBarra.textoSecundario)
            }
            if let fallo = utilidad.fallo {
                mensaje(fallo, color: DisenoBarra.error)
            }
            NotasBarra(textos: [TextosPuertos.t("puertos.pie")])
        }
    }

    private var cabecera: some View {
        HStack(spacing: 8) {
            PuntoEstadoBarra(tono: utilidad.tono)
            Text(utilidad.estado)
                .font(DisenoBarra.lectura(14))
                .foregroundStyle(DisenoBarra.texto)
                .enteroBarra()
            Spacer(minLength: 8)
            Button(TextosPuertos.t("puertos.actualizar")) { utilidad.refrescar() }
                .buttonStyle(EstiloBotonBarra(mini: true))
                .aroFocoBarra()
                .disabled(utilidad.ocupada)
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var contenido: some View {
        if let escuchas = utilidad.escuchas {
            if escuchas.isEmpty {
                TextoVacioBarra(texto: TextosPuertos.t("puertos.vacio.ayuda")).overlay(alignment: .top) { ReglaBarra() }
            } else {
                VStack(spacing: 0) {
                    ForEach(escuchas) { escucha in
                        FilaPuerto(utilidad: utilidad, escucha: escucha, clase: utilidad.clase(escucha))
                    }
                }
            }
        } else {
            CargandoBarra(texto: TextosPuertos.t("puertos.estado.buscando"))
        }
    }

    private func mensaje(_ texto: String, color: Color) -> some View {
        Text(texto)
            .font(DisenoBarra.lectura(11))
            .foregroundStyle(color)
            .enteroBarra()
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { ReglaBarra() }
    }
}

private struct FilaPuerto: View {
    let utilidad: UtilidadPuertos
    let escucha: EscuchaPuerto
    let clase: ClaseEscucha

    private var detalle: String {
        let direccion = escucha.direccionLegible
        return escucha.esTodas ? TextosPuertos.t("puertos.direccion.todas")
            : direccion.hasPrefix("127.") || direccion == "::1" ? TextosPuertos.t("puertos.direccion.local") : direccion
    }

    /// Lo de Brida y lo del sistema ya lo dice su insignia; lo demás hay que explicarlo a la vista.
    private var explicaALaVista: Bool { clase == .sinIdentificar || clase == .sinComprobar }

    private var ayuda: String? {
        switch clase {
        case .privado: nil
        case .deBrida: TextosPuertos.t("puertos.clase.brida.ayuda")
        case .delSistema: TextosPuertos.t("puertos.clase.sistema.ayuda")
        case .sinIdentificar: TextosPuertos.t("puertos.clase.sin-identificar.ayuda")
        case .sinComprobar: TextosPuertos.t("puertos.clase.sin-comprobar.ayuda")
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(":\(String(escucha.puerto))")
                        .font(DisenoBarra.mono(13))
                        .foregroundStyle(DisenoBarra.texto)
                        .monospacedDigit()
                        .fixedSize()
                    Text(escucha.nombre)
                        .font(DisenoBarra.lectura(13))
                        .foregroundStyle(DisenoBarra.texto)
                        .enteroBarra()
                }
                HStack(spacing: 6) {
                    if clase == .deBrida {
                        InsigniaBarra(texto: TextosPuertos.t("puertos.clase.brida"))
                    } else if clase == .delSistema {
                        InsigniaBarra(texto: TextosPuertos.t("puertos.clase.sistema"))
                    }
                    Text(detalle)
                        .font(DisenoBarra.lectura(11))
                        .foregroundStyle(DisenoBarra.textoSecundario)
                        .monospacedDigit()
                        .enteroBarra()
                }
                if explicaALaVista, let ayuda {
                    Text(ayuda)
                        .font(DisenoBarra.lectura(11))
                        .foregroundStyle(DisenoBarra.textoSecundario)
                        .enteroBarra()
                }
            }
            Spacer(minLength: 4)
            HStack(spacing: 6) {
                Button(TextosPuertos.t("puertos.abrir")) { utilidad.abrir(escucha) }
                    .buttonStyle(EstiloBotonBarra(mini: true))
                    .aroFocoBarra()
                if clase == .privado {
                    Button(TextosPuertos.t("puertos.cerrar")) { utilidad.pedirCerrar(escucha) }
                        .buttonStyle(EstiloBotonBarra(tipo: .peligro, mini: true))
                        .aroFocoBarra()
                        .disabled(utilidad.ocupada)
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { ReglaBarra() }
        .help([ayuda, TextosPuertos.t("puertos.pid", escucha.pid)].compactMap(\.self).joined(separator: "\n"))
        .accessibilityElement(children: .contain)
    }
}

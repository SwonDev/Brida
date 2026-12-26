//
//  FilaPermisoBrida.swift — un permiso de macOS: para qué sirve, cómo está y cómo concederlo
//

import AppKit
import GestorModelosCore
import SwiftUI

struct FilaPermisoBrida: View {
    let permiso: PermisoBrida
    let estado: EstadoPermisoBrida?
    let ocupado: Bool
    /// Ya se pidió y macOS aún no lo confirma: el aviso del sistema solo sale una vez, así que se ofrece abrir el ajuste.
    var pendiente = false
    /// macOS 27.3 cambió dónde y cómo se da el de controlar otras apps.
    var macOS = ProcessInfo.processInfo.operatingSystemVersion
    let pedir: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(permiso.titulo).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                Text(permiso.paraQue(macOS)).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                if pendiente, estado == .noSolicitado, let pasos = permiso.pasos(macOS) {
                    Text(pasos).font(Estilo.ayuda).foregroundStyle(Estilo.texto)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Estilo.espacioControl)
            if let estado {
                InsigniaBrida(estado.etiqueta, tono: estado.tono)
                accion(estado)
            } else {
                Text(TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.072"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
        }
        .padding(.vertical, Estilo.espacioControl)
        .overlay(alignment: .bottom) { ReglaBrida() }
    }

    @ViewBuilder
    private func accion(_ estado: EstadoPermisoBrida) -> some View {
        switch estado {
        case .noSolicitado where pendiente:
            if let ajuste = permiso.ajusteDelSistema {
                Button(TextosZona02c.t("permiso.abrir-ajuste")) { NSWorkspace.shared.open(ajuste) }
                    .buttonStyle(.bridaSecundario)
            }
        case .noSolicitado:
            Button(TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.070"), action: pedir)
                .buttonStyle(.bridaSecundario)
                .disabled(ocupado)
        case .denegado:
            Text(TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.071"))
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoSecundario)
                .frame(maxWidth: 260, alignment: .trailing)
                .fixedSize(horizontal: false, vertical: true)
        case .concedido, .desconocido:
            EmptyView()
        }
    }
}

extension PermisoBrida {
    /// El apartado de Privacidad y seguridad donde se concede.
    var ajusteDelSistema: URL? {
        let ancla: String? = switch self {
        case .microfono: "Privacy_Microphone"
        case .accesibilidad: "Privacy_Accessibility"
        case .grabacion: "Privacy_ScreenCapture"
        case .avisos: nil
        }
        return ancla.flatMap { PermisosMacOS.ajustes($0) }
    }
}

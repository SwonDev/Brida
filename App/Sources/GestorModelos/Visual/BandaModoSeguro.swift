//
//  BandaModoSeguro.swift — banda global del modo seguro
//
//  Cuando el modo seguro está activo (argumento `--modo-seguro` o la preferencia
//  de Ajustes), una banda explica qué está desactivado y por qué. Nada de esto
//  lanza ni carga nada; la banda no oculta las demás bandas globales.
//

import AppKit
import GestorModelosCore
import SwiftUI

struct BandaModoSeguro: View {
    @Environment(PreferenciasApp.self) private var preferencias
    @Environment(EstadoSecciones.self) private var secciones
    private let argumento: Bool = ModoSeguro.activoEn(argumentos: CommandLine.arguments)
    private var activo: Bool { ModoSeguro.activo(argumentoActivo: argumento, preferencia: preferencias.modoSeguro) }

    var body: some View {
        if activo {
            HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
                IconoPixel(.bloqueado)
                    .foregroundStyle(Estilo.estadoTrabajando)
                    .padding(.top, 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(TextosZona02d.t("modo-seguro.modo-seguro"))
                        .font(Estilo.mono(13)).foregroundStyle(Estilo.estadoTrabajando)
                    Text(ModoSeguro.deshabilitados().joined(separator: " · "))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(TextosZona02d.t("modo-seguro.ajustes")) {
                    if let ajustes = Seccion.todasPorId["ajustes"] { secciones.seleccionar(ajustes) }
                }
                .buttonStyle(.bridaSecundario)
                .tooltipBrida(TextosZona02d.t("modo-seguro.ajustes-modo-seguro-y-registro-de"))
            }
            .bandaDeVentana()
            .accessibilityElement(children: .contain)
            .accessibilityLabel(TextosZona02d.t("modo-seguro.modo-seguro-activo-brida-no-carga"))
        }
    }
}

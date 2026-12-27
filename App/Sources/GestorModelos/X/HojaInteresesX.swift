//
//  HojaInteresesX.swift — qué temas busca Brida para la persona: los que salen de lo guardado, los suyos y los que no quiere
//

import GestorModelosCore
import SwiftUI

struct HojaInteresesX: View {
    let descubridor: DescubridorX
    let alCerrar: () -> Void
    @State private var texto = ""

    private var escrito: String { texto.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            Text(TextosZona02e.t("x.intereses.explicacion"))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Estilo.espacioControl) {
                CampoTextoBrida(TextosZona02e.t("x.intereses.campo"), texto: $texto).onSubmit(anadir)
                Button(TextosZona02e.t("x.etiquetas.anadir"), action: anadir).buttonStyle(.bridaPrimario).disabled(escrito.count < 2)
            }
            if let causa = descubridor.causa {
                Text(causa).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError).fixedSize(horizontal: false, vertical: true)
            }
            if let novedades = descubridor.novedades {
                DesplazableBrida {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(novedades.intereses) { interes in
                            fila(interes.nombre, detalle: TextosZona02e.t(interes.fijado ? "x.intereses.fijado" : "x.intereses.calculado")) {
                                Button(TextosZona02e.t(interes.fijado ? "x.intereses.no-fijar" : "x.intereses.fijar")) {
                                    Task { _ = interes.fijado ? await descubridor.soltarInteres(interes.nombre) : await descubridor.fijar(interes.nombre) }
                                }
                                Button(TextosZona02e.t("x.intereses.no-buscar")) { Task { _ = await descubridor.silenciar(interes.nombre) } }
                            }
                        }
                        ForEach(novedades.silenciados, id: \.self) { nombre in
                            fila(nombre, detalle: TextosZona02e.t("x.intereses.silenciado"), apagada: true) {
                                Button(TextosZona02e.t("x.intereses.volver")) { Task { _ = await descubridor.soltarInteres(nombre) } }
                            }
                        }
                    }
                }
                .frame(maxHeight: 360)
                InterruptorBrida(TextosZona02e.t("x.descubrir.solo"), activo: Binding(get: { novedades.activo }, set: { valor in
                    Task { await descubridor.activar(valor) }
                }))
                if !novedades.activo {
                    Text(TextosZona02e.t("x.descubrir.apagado-causa")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button(TextosZona02e.t("x.seleccion.hecho"), action: alCerrar).buttonStyle(.bridaSecundario)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fila(_ nombre: String, detalle: String, apagada: Bool = false, @ViewBuilder botones: () -> some View) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: Estilo.espacioControl) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: nombre).font(Estilo.cuerpo).foregroundStyle(apagada ? Estilo.textoSecundario : Estilo.texto).lineLimit(1)
                    Text(verbatim: detalle).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
                Spacer(minLength: Estilo.espacioControl)
                botones().buttonStyle(.bridaSecundario)
            }
            .padding(.vertical, Estilo.espacioControl)
            ReglaBrida()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(nombre)
    }

    private func anadir() {
        guard escrito.count >= 2 else { return }
        let nombre = escrito
        Task { if await descubridor.fijar(nombre) { texto = "" } }
    }
}

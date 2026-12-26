//
//  PiezaFaltanteVista.swift — una herramienta que falta: para qué sirve y cómo instalarla
//

import GestorModelosCore
import SwiftUI

/// Panel de Motores con todo lo que falta en este Mac; sin nada que instalar no ocupa sitio.
struct PanelPiezasFaltantes: View {
    @State private var piezas = AlmacenPiezasBase.compartido

    var body: some View {
        // El grupo no está vacío para que `task` se lance aunque todavía no haya nada que enseñar.
        VStack(spacing: 0) {
            if !piezas.faltantes.isEmpty {
                PanelBrida(titulo: TextosZona02d.t("piezas.titulo")) {
                    VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                        ForEach(piezas.faltantes, id: \.self) { PiezaFaltanteVista(pieza: $0) }
                    }
                }
                .padding(.bottom, Estilo.espacioTarjeta)
            }
        }
        .task {
            await piezas.comprobar()
#if !BRIDA_SIN_CAPTURAS
            if let modo = ArgumentosCaptura.valor("piezas"), modo != "faltan", modo != "listas" {
                await piezas.instalar(modo == "instalador" ? PiezaBase.herramientasApple : PiezaBase.ffmpeg)
            }
#endif
        }
    }
}

struct PiezaFaltanteVista: View {
    let pieza: String
    /// `false` si quien la enseña ya ha explicado por qué hace falta.
    var explica = true
    @State private var piezas = AlmacenPiezasBase.compartido

    private var fase: AlmacenPiezasBase.Fase { piezas.fases[pieza] ?? .falta }
    private var esApple: Bool { pieza == PiezaBase.herramientasApple }

    var body: some View {
        HStack(alignment: .center, spacing: Estilo.espacioTarjeta) {
            if let mensaje {
                Text(mensaje.texto)
                    .font(Estilo.descripcion)
                    .foregroundStyle(mensaje.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 560, alignment: .leading)
            }
            if explica { Spacer(minLength: 0) }
            accion
        }
        .frame(minHeight: Estilo.altoControl)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pieza-\(pieza)")
    }

    private var mensaje: (texto: String, color: Color)? {
        switch fase {
        case .falta, .lista:
            explica ? (TextosZona02d.t(esApple ? "piezas.apple" : "piezas.ffmpeg"), Estilo.textoCuerpo) : nil
        case .instalando: (TextosZona02d.t(esApple ? "piezas.abriendo" : "piezas.instalando"), Estilo.textoCuerpo)
        case .instaladorAbierto: (TextosZona02d.t("piezas.apple-abierto"), Estilo.textoCuerpo)
        case let .error(motivo): (motivo, Estilo.estadoError)
        }
    }

    @ViewBuilder
    private var accion: some View {
        switch fase {
        case .instalando:
            BarraCapacidad(fraccion: 1, tinte: Estilo.acento, altura: 3).frame(width: 120)
        case .instaladorAbierto:
            boton(TextosZona02d.t("piezas.comprobar")) { await piezas.comprobar() }
        case .falta:
            boton(tituloInstalar) { await piezas.instalar(pieza) }
        case .error:
            boton(TextosZona02d.t("piezas.reintentar")) { await piezas.instalar(pieza) }
        case .lista:
            EmptyView()
        }
    }

    private var tituloInstalar: String {
        if esApple { return TextosZona02d.t("piezas.instalar-apple") }
        guard let bytes = piezas.bytes[pieza] else { return TextosZona02d.t("piezas.instalar-ffmpeg") }
        return TextosZona02d.t("piezas.instalar-ffmpeg-tamano", FormatoNumeros.bytes(bytes))
    }

    private func boton(_ titulo: String, accion: @escaping @MainActor () async -> Void) -> some View {
        Button(titulo) { Task { await accion() } }
            .buttonStyle(.bridaSecundario)
            .fixedSize()
    }
}

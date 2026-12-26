//
//  AvisoHerramientasVista.swift — por qué el Asistente responde ahora sin las herramientas de Brida, y su botón
//
//  Una línea bajo el cuadro de escribir. Lo que falta por instalar se instala desde aquí, con el mismo almacén que
//  Programas y la puesta en marcha: si ya se está descargando en otro sitio, aquí se ve el avance.
//

import GestorModelosCore
import SwiftUI

struct AvisoHerramientasVista: View {
    let motivo: MotivoSinHerramientas
    var piezas: AlmacenPiezasBase = .compartido
    /// Vuelve a preparar la sesión.
    let reintentar: () -> Void
    @Environment(PreferenciasApp.self) private var preferencias: PreferenciasApp?

    private var terminal: TerminalElegido { preferencias?.terminal ?? .tern }
    private var paso: PasoPrincipal { PasoPrincipal(piezas, terminal: terminal) }

    var body: some View {
        HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
            Text(verbatim: texto).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            accion
        }
        .frame(minHeight: Estilo.altoControl)
        .sinDibujoDetras()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.sin-herramientas")
        .task(id: motivo) { if motivo == .faltaPrograma { await piezas.comprobar() } }
        .onChange(of: piezas.fases[PiezaBase.omp]) { _, fase in
            if fase == .lista, motivo == .faltaPrograma { reintentar() }
        }
    }

    private var texto: String {
        guard motivo == .faltaPrograma else { return motivo.texto }
        return switch paso {
        case let .instalando(pieza, bajados, total): PasoPrincipal.avance(pieza, bajados, total)
        case let .error(causa): TextosZona02a.t("chat.herramientas.instalando-error", causa)
        case .falta, .listo: motivo.texto
        }
    }

    @ViewBuilder
    private var accion: some View {
        switch motivo {
        case .preparando, .modelo, .catalogo: EmptyView()
        case .faltaServidor, .sinModelos, .noArranca:
            boton(TextosZona02a.t("chat.herramientas.probar"), reintentar)
        case .faltaPrograma:
            switch paso {
            case let .falta(tamano, _):
                boton(tamano.map { TextosZona02c.t("terminal.instalar-tamano", FormatoNumeros.bytes($0)) }
                    ?? TextosZona02c.t("harness.instalar"), instalar)
                    .deshabilitadaPorCondicion(.buscarEnLinea)
            case .instalando: BarraPieza(fraccion: paso.fraccion)
            case .error: boton(TextosZona02d.t("piezas.reintentar"), instalar).deshabilitadaPorCondicion(.buscarEnLinea)
            // Está, pero no se puede lanzar: se vuelve a mirar.
            case .listo: boton(TextosZona02a.t("chat.herramientas.probar"), reintentar)
            }
        }
    }

    private func instalar() { Task { await piezas.instalarPrincipal(terminal) } }

    private func boton(_ titulo: String, _ accion: @escaping () -> Void) -> some View {
        Button(titulo, action: accion).buttonStyle(.bridaSecundario).fixedSize()
    }
}

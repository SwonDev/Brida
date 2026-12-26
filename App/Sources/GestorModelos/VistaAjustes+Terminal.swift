//
//  VistaAjustes+Terminal.swift — Ajustes: en qué terminal se abren los programas
//

import GestorModelosCore
import SwiftUI

struct TerminalAjustesVista: View {
    @Bindable var preferencias: PreferenciasApp
    @State private var piezas: AlmacenPiezasBase

    init(preferencias: PreferenciasApp, piezas: AlmacenPiezasBase? = nil) {
        self.preferencias = preferencias
        _piezas = State(initialValue: piezas ?? .compartido)
    }

    private var fase: AlmacenPiezasBase.Fase? { piezas.fases[PiezaBase.tern] }

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("terminal.titulo"), detalle: TextosZona02c.t("terminal.detalle")) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                SelectorBrida(opciones: TerminalElegido.disponibles.map { ($0, Self.nombre($0)) },
                              seleccion: $preferencias.terminal, etiquetaAccesible: TextosZona02c.t("terminal.titulo"))
                    .anclaAjuste("terminal.selector")
                if preferencias.terminal == .tern, let estado {
                    HStack(alignment: .center, spacing: Estilo.espacioTarjeta) {
                        Text(estado.texto).font(Estilo.ayuda).foregroundStyle(estado.color)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("terminal-estado")
                        Spacer(minLength: 0)
                        accion
                    }
                    .frame(minHeight: Estilo.altoControl)
                } else if preferencias.terminal == .brida {
                    Text(TextosZona02c.t("terminal.en-brida")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .anclaAjuste("terminal.panel")
        .task {
            await piezas.comprobar()
#if !BRIDA_SIN_CAPTURAS
            if let modo = ArgumentosCaptura.valor("piezas"), ["instalando", "error"].contains(modo) { await piezas.instalar(PiezaBase.tern) }
#endif
        }
    }

    /// Se recomienda uno: el de Brida, si esta copia lo lleva.
    private static func nombre(_ terminal: TerminalElegido) -> String {
        switch terminal {
        case .brida: TextosZona02c.t("terminal.opcion-brida")
        case .tern: TextosZona02c.t(TerminalElegido.disponibles.contains(.brida) ? "terminal.opcion-tern-otra" : "terminal.opcion-tern")
        case .macos: TextosZona02c.t("terminal.opcion-macos")
        }
    }

    /// Sin respuesta todavía no se dice nada.
    private var estado: (texto: String, color: Color)? {
        switch fase {
        case nil, .instaladorAbierto: nil
        case .lista: (TextosZona02c.t("terminal.tern-listo"), Estilo.estadoActivo)
        case .falta: (TextosZona02c.t(piezas.retiradas.contains(PiezaBase.tern) ? "terminal.tern-retirado" : "terminal.tern-falta"),
                      Estilo.textoSecundario)
        case .instalando: (PasoPrincipal.avance(PiezaBase.tern, piezas.bajados[PiezaBase.tern], piezas.bytes[PiezaBase.tern]),
                           Estilo.textoCuerpo)
        case let .error(motivo): (motivo, Estilo.estadoError)
        }
    }

    @ViewBuilder
    private var accion: some View {
        switch fase {
        case .falta, .error:
            Button(tituloInstalar) { Task { await piezas.instalar(PiezaBase.tern) } }
                .buttonStyle(.bridaSecundario)
                .fixedSize()
                .deshabilitadaPorCondicion(.buscarEnLinea)
        case .instalando:
            BarraPieza(fraccion: PasoPrincipal.instalando(
                pieza: PiezaBase.tern, bajados: piezas.bajados[PiezaBase.tern], total: piezas.bytes[PiezaBase.tern]).fraccion)
        case nil, .lista, .instaladorAbierto: EmptyView()
        }
    }

    private var tituloInstalar: String {
        if case .error = fase { return TextosZona02d.t("piezas.reintentar") }
        guard let tamano = piezas.bytes[PiezaBase.tern] else { return TextosZona02c.t("harness.instalar") }
        return TextosZona02c.t("terminal.instalar-tamano", FormatoNumeros.bytes(tamano))
    }
}

extension FichaIndiceAjustes {
    static var terminal: FichaIndiceAjustes {
        FichaIndiceAjustes(id: "terminal", titulo: TextosZona02c.t("terminal.titulo"), entradas: [
            EntradaIndiceAjustes(id: "terminal.selector", control: TextosZona02c.t("terminal.control"),
                                 terminos: ["terminal", "Tern", "OMP", "consola", "programas", "console", "apps", "终端", "程序"],
                                 ancla: "terminal.panel"),
        ])
    }
}

//
//  ProgramaPrincipalVista.swift — OMP y su terminal: en qué punto están y el botón que toca
//
//  Lo mismo en Programas, en la puesta en marcha y en Ajustes: qué falta, cuánto ocupa, cómo va y qué ha fallado.
//

import GestorModelosCore
import SwiftUI

/// En qué punto está OMP para poder abrirlo.
enum PasoPrincipal: Equatable {
    /// Lo que hay que descargar, nil hasta saberlo, y si con OMP va también Tern.
    case falta(Int64?, conTern: Bool)
    case instalando(pieza: String, bajados: Int64?, total: Int64?)
    case error(String)
    /// `aviso`: OMP está, pero su terminal no se ha podido instalar.
    case listo(aviso: String?)

    /// `conTerminal`: no está listo hasta tener también su terminal. Para abrirlo basta con OMP, porque queda el de macOS.
    @MainActor
    init(_ piezas: AlmacenPiezasBase, terminal: TerminalElegido, instalado: Bool = false, conTerminal: Bool = false) {
        let faltan = piezas.faltanParaPrincipal(terminal)
        let fallos = faltan.compactMap { if case let .error(motivo) = piezas.fases[$0] { motivo } else { nil } }
        let enCurso = [PiezaBase.tern, PiezaBase.omp].first { piezas.fases[$0] == .instalando }
        if let enCurso {
            self = .instalando(pieza: enCurso, bajados: piezas.bajados[enCurso], total: piezas.bytes[enCurso])
        } else if conTerminal ? faltan.isEmpty : instalado || !faltan.contains(PiezaBase.omp) {
            self = .listo(aviso: fallos.first)
        } else if let motivo = fallos.last {
            self = .error(motivo)
        } else {
            let tamanos = faltan.compactMap { piezas.bytes[$0] }
            self = .falta(tamanos.count == faltan.count ? tamanos.reduce(0, +) : nil, conTern: faltan.contains(PiezaBase.tern))
        }
    }

    static func nombre(_ pieza: String) -> String { pieza == PiezaBase.tern ? "Tern" : "OMP" }

    /// «Descargando Tern: 58 MB de 141 MB».
    static func avance(_ pieza: String, _ bajados: Int64?, _ total: Int64?) -> String {
        guard let bajados, let total else { return TextosZona02c.t("terminal.comprobando", nombre(pieza)) }
        return TextosZona02c.t("terminal.descargando", nombre(pieza), FormatoNumeros.bytes(min(bajados, total)), FormatoNumeros.bytes(total))
    }

    /// Lo que lleva hecho, para la barra; nil si no se sabe.
    var fraccion: Double? {
        guard case let .instalando(_, bajados?, total?) = self, total > 0 else { return nil }
        return Double(bajados) / Double(total)
    }
}

/// La barra de una descarga. Sin saber cuánto lleva, va llena, como en las demás herramientas.
struct BarraPieza: View {
    let fraccion: Double?

    var body: some View {
        BarraCapacidad(fraccion: fraccion ?? 1, tinte: Estilo.acento, altura: 3)
            .frame(width: Estilo.escalado(120))
            .accessibilityHidden(true)   // el texto de al lado ya dice por dónde va
    }
}

/// Cómo se llama lo que se instala para programar. Va en «Detalles»: quien solo quiere conversar no conoce esos nombres.
struct NombresDelPrincipal: View {
    let terminal: TerminalElegido
    let piezas: AlmacenPiezasBase

    var body: some View {
        if case let .falta(_, conTern) = PasoPrincipal(piezas, terminal: terminal, conTerminal: true) {
            Text(TextosZona02c.t(conTern ? "terminal.puesta-en-marcha-detalle" : "terminal.puesta-en-marcha-solo-omp"))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// OMP y Tern al final de la puesta en marcha, en una línea: se instalan con el mismo sí que lo demás, o con su botón si no
/// hay nada más que descargar.
struct FilaPrincipalPuestaEnMarcha: View {
    let terminal: TerminalElegido
    /// Hay un botón que acepta el plan y también instala esto.
    let vaConElPlan: Bool
    @State private var piezas: AlmacenPiezasBase

    init(terminal: TerminalElegido, vaConElPlan: Bool, piezas: AlmacenPiezasBase? = nil) {
        self.terminal = terminal
        self.vaConElPlan = vaConElPlan
        _piezas = State(initialValue: piezas ?? .compartido)
    }

    var body: some View {
        let paso = PasoPrincipal(piezas, terminal: terminal, conTerminal: true)
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
            Text(texto(paso)).font(Estilo.descripcion).foregroundStyle(tono(paso))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Estilo.espacioControl)
            final(paso)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("puesta-en-marcha.principal")
        .task {
            await piezas.comprobar()
#if !BRIDA_SIN_CAPTURAS
            if let modo = ArgumentosCaptura.valor("piezas"), ["instalando", "error"].contains(modo) { await piezas.instalarPrincipal(terminal) }
#endif
        }
    }

    private func texto(_ paso: PasoPrincipal) -> String {
        switch paso {
        case .falta where vaConElPlan: TextosZona02c.t("terminal.puesta-en-marcha-incluye")
        case .falta: TextosZona02c.t("terminal.puesta-en-marcha-para-que")
        case .instalando: TextosZona02c.t("terminal.puesta-en-marcha-instalando")
        case let .error(motivo): motivo
        case .listo: TextosZona02c.t("terminal.puesta-en-marcha-listo")
        }
    }

    private func tono(_ paso: PasoPrincipal) -> Color {
        switch paso {
        case .error: Estilo.estadoError
        default: Estilo.textoCuerpo
        }
    }

    @ViewBuilder
    private func final(_ paso: PasoPrincipal) -> some View {
        switch paso {
        case let .falta(tamano, _):
            if vaConElPlan {
                if let tamano {
                    Text(FormatoNumeros.bytes(tamano)).font(Estilo.mono(12)).monospacedDigit().foregroundStyle(Estilo.texto)
                }
            } else {
                boton(tamano.map { TextosZona02c.t("terminal.instalar-tamano", FormatoNumeros.bytes($0)) } ?? TextosZona02c.t("harness.instalar"))
            }
        case .instalando: BarraPieza(fraccion: paso.fraccion)
        case .error: boton(TextosZona02d.t("piezas.reintentar"))
        case .listo: EmptyView()
        }
    }

    private func boton(_ titulo: String) -> some View {
        Button(titulo) { Task { await piezas.instalarPrincipal(terminal) } }
            .buttonStyle(.bridaSecundario)
            .fixedSize()
            .deshabilitadaPorCondicion(.buscarEnLinea)
    }
}

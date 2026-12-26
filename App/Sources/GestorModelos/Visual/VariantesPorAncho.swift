//
//  VariantesPorAncho.swift — la primera disposición que cabe, construyendo solo la que se ve
//
//  `ViewThatFits` construye todas sus variantes para quedarse con una: en una barra de filtros eran siete, y era lo que más
//  costaba de abrir una sección por primera vez. Aquí hay una puesta y se apunta cuánto mide de ancho cada una que se ha
//  visto. Con esas medidas, al cambiar el sitio basta una resta para saber cuál toca. Si aún no se sabe lo que mide la
//  siguiente, se prueba en el fotograma siguiente. Fuera de una sección, donde nada se reparte entre fotogramas, elige
//  `ViewThatFits` de una vez.
//

import GestorModelosCore
import SwiftUI
import os

struct VariantesPorAncho<Variante: View>: View {
    /// Qué cabecera es y todo lo que cambia lo que ocupa, menos el idioma, la letra y el tamaño del texto.
    private let clave: String
    private let total: Int
    /// Las variantes son las mismas piezas colocadas de otra manera: al pasar de una a otra se mueven en vez de rehacerse.
    private let mismasPiezas: Bool
    private let variante: (Int) -> Variante
    @State private var puesta: Int
    @State private var medida = MedidaVariante()
    @Environment(\.nivelMontaje) private var nivel

    /// `variante` recibe la posición: 0 es la preferida y la última se usa aunque no quepa.
    init(_ clave: String, total: Int, mismasPiezas: Bool = false, @ViewBuilder variante: @escaping (Int) -> Variante) {
        let ficha = Estilo.ficha
        let clave = "\(clave)|\(IdiomaApp.localeActiva.identifier)|\(Estilo.escalaLetra)|\(ficha.letra)|\(ficha.densidad)"
        self.clave = clave
        self.total = total
        self.mismasPiezas = mismasPiezas
        self.variante = variante
        _puesta = State(initialValue: MedidaVariante.recordadas[clave]?.alVolver(total: total) ?? 0)
    }

    var body: some View {
        if nivel == nil {
            ViewThatFits(in: .horizontal) { ForEach(0..<total, id: \.self) { variante($0) } }
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            porMedidas
        }
    }

    private var porMedidas: some View {
        MideAnchoIdeal(ideal: medida.ideal) {
            variante(puesta).id(mismasPiezas ? 0 : puesta)
        }
        // Lo que ocupa cambia si crece su contenido; el sitio, si cambia la ventana o se pliega la barra.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in comprobar() }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho in
            medida.ancho = ancho
            comprobar()
        }
        .onChange(of: clave) { _, nueva in
            puesta = MedidaVariante.recordadas[nueva]?.alVolver(total: total) ?? 0
            comprobar()
        }
        .onChange(of: puesta) { comprobar() }
    }

    /// Se mira con el fotograma ya puesto: al montarse, un panel dividido del sistema pasa por anchos que no son el definitivo.
    private func comprobar() {
        guard !medida.comprobando else { return }
        medida.comprobando = true
        Task {
            await TurnosMontaje.compartido.esperar(nivel: .max)
            medida.comprobando = false
            guard let ancho = medida.ancho, ancho > 0, let ideal = medida.ideal.withLock({ $0 }) else { return }
            var anchos = MedidaVariante.recordadas[clave] ?? .init()
            anchos.mide[puesta] = ideal
            (anchos.ancho, anchos.sitio) = (ancho, MedidaVariante.sitio)
            if MedidaVariante.recordadas.count >= MedidaVariante.limite { MedidaVariante.recordadas.removeAll() }
            MedidaVariante.recordadas[clave] = anchos
            let toca = anchos.toca(en: ancho, total: total)
            if toca != puesta { puesta = toca }
        }
    }
}

/// Coloca a su contenido como si no estuviera y apunta el ancho que tendría con todo el sitio del mundo: el mismo que mira
/// `ViewThatFits` para decidir.
private nonisolated struct MideAnchoIdeal: Layout {
    let ideal: MedidaVariante.Ideal

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let vista = subviews.first else { return .zero }
        let natural = vista.sizeThatFits(.unspecified).width
        ideal.withLock { $0 = natural }
        // Nunca más que su sitio: la que no cabe ensancharía la sección entera y, medida así, parecería que sí cabe.
        let mide = vista.sizeThatFits(proposal)
        return CGSize(width: min(mide.width, proposal.width ?? mide.width), height: mide.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}

@MainActor
final class MedidaVariante {
    typealias Ideal = OSAllocatedUnfairLock<CGFloat?>

    struct Anchos {
        /// Lo que mide cada variante de las que se han visto.
        var mide: [Int: CGFloat] = [:]
        /// El sitio que había la última vez, y el de la sección entera.
        var ancho: CGFloat = 0
        var sitio: CGFloat = 0

        /// La primera que cabe. Una que no se ha medido puede caber: hay que probarla.
        func toca(en ancho: CGFloat, total: Int) -> Int {
            (0..<total).first { mide[$0].map { $0 <= ancho + 0.5 } ?? true } ?? total - 1
        }

        /// Al montarse aún no se sabe el sitio: se calcula con lo que ha cambiado la sección desde entonces.
        @MainActor func alVolver(total: Int) -> Int { toca(en: ancho + MedidaVariante.sitio - sitio, total: total) }
    }

    static let limite = 200
    /// Ancho de la zona de secciones.
    static var sitio: CGFloat = 0
    static var recordadas: [String: Anchos] = [:]
    var ancho: CGFloat?
    let ideal = Ideal(initialState: nil)
    var comprobando = false
}

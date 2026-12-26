//
//  AltoRecordado.swift — lo que llega tarde encuentra su sitio hecho
//
//  Un panel que tarda en leer ocupa desde el primer momento lo que ocupó la última vez: al llegar los datos, lo de
//  debajo no se mueve mientras alguien lo está leyendo o a punto de pulsarlo.
//

import SwiftUI

private struct AltoRecordado: ViewModifier {
    /// Lo que se ve ya es lo definitivo: su altura es la que hay que recordar.
    let asentado: Bool
    /// La persona ha cambiado lo que hay: ya no se guarda sitio para lo de antes.
    let suelto: Bool
    @AppStorage private var ultimo: Double
    /// La de esta visita no cambia aunque lo leído ocupe menos.
    @State private var reserva: Double?

    init(_ clave: String, inicial: Double, asentado: Bool, suelto: Bool) {
        self.asentado = asentado
        self.suelto = suelto
        _ultimo = AppStorage(wrappedValue: inicial, "alto." + clave)
    }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: Double.self) { asentado ? $0.size.height : 0 } action: { alto in
                // La medida puede llegar antes de aparecer: la reserva es siempre la de la visita anterior.
                if reserva == nil { reserva = ultimo }
                if alto > 0, alto != ultimo { ultimo = alto }
            }
            .frame(minHeight: suelto ? 0 : reserva ?? ultimo, alignment: .top)
    }
}

extension View {
    func altoRecordado(_ clave: String, inicial: Double, asentado: Bool, suelto: Bool = false) -> some View {
        modifier(AltoRecordado(clave, inicial: inicial, asentado: asentado, suelto: suelto))
    }
}

//
//  MarcoSeccion.swift — cabecera y contenido de una sección, con el mismo ciclo de vida
//
//  Lo que la sección publica con `.cabeceraBrida` se guarda aquí, dentro de su propia
//  identidad. Al cambiar de sección conviven un momento la que sale y la que entra: con un
//  estado común a las dos, la que escribía la última ponía su subtítulo en la otra.
//

import GestorModelosCore
import SwiftUI

struct MarcoSeccion<Aviso: View, Contenido: View>: View {
    let titulo: String
    @ViewBuilder let aviso: () -> Aviso
    @ViewBuilder let contenido: () -> Contenido
    @State private var cabecera = DatosCabecera()
    @State private var falloDicho = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CabeceraSeccion(titulo: titulo, datos: cabecera).modifier(Recogible(recogida: cabecera.recogida))
            aviso()
            // El título cambia en el mismo fotograma en que se pulsa; lo de dentro empieza en el siguiente.
            EnSuTurno(contenido: contenido)
                .environment(\.falloDeLecturaDicho, falloDicho)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        // Tab recorre la sección entera antes de pasar a otra zona de la ventana.
        .focusSection()
        .onPreferenceChange(ClaveCabecera.self) { cabecera = $0 }
        .onPreferenceChange(ClaveFalloDeLectura.self) { falloDicho = $0 }
    }
}

extension AnyTransition {
    /// La sección que sale se va en seco y la que entra aparece fundiéndose, desde el lado de su fila en la
    /// barra lateral: nunca se leen dos a la vez.
    static func cambioDeSeccion(haciaAbajo: Bool, reducir: Bool) -> AnyTransition {
        .asymmetric(insertion: .entraDesde(haciaAbajo ? .bottom : .top, reducir: reducir),
                    removal: AnyTransition(SaleEnSeco()))
    }
}

extension Seccion {
    /// `true` si su fila está por debajo de la otra en la barra lateral.
    static func estaDebajo(_ una: Seccion, de otra: Seccion) -> Bool {
        let filas = gruposEnOrden.flatMap(\.secciones)
        guard let a = filas.firstIndex(of: una), let b = filas.firstIndex(of: otra) else { return true }
        return a >= b
    }
}

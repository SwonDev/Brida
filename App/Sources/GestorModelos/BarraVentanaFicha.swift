//
//  BarraVentanaFicha.swift — la línea de arriba de una ficha en su ventana
//
//  Comparte línea con los botones de macOS, que ya cierran la ventana: aquí solo va lo que ellos no dan (volver atrás,
//  actualizar, enviar). ⌘W sigue cerrando. El título de la ventana es el nombre de lo que se mira.
//

import GestorModelosCore
import SwiftUI

extension EnvironmentValues {
    /// La ficha ocupa una ventana suya: ni botón de volver a la lista ni «abrir en ventana».
    @Entry var fichaEnVentana = false
}

struct BarraVentanaFicha<Acciones: View>: View {
    @ViewBuilder let acciones: Acciones

    /// Donde acaban los tres botones de macOS.
    private static var trasBotones: CGFloat { 84 }

    var body: some View {
        HStack(spacing: Estilo.espacioControl) { acciones }
            .padding(.leading, Self.trasBotones)
            .padding(.trailing, Estilo.espacioGrupo)
            .frame(maxWidth: .infinity, minHeight: Estilo.altoBarraSuperior, alignment: .trailing)
    }
}

extension View {
    /// Ventana de una ficha: el contenido a sangre bajo la barra, el nombre como título y ⌘W para cerrar.
    func ventanaDeFicha<Acciones: View>(titulo: String, cerrar: @escaping () -> Void,
                                        @ViewBuilder acciones: () -> Acciones) -> some View {
        let barra = BarraVentanaFicha(acciones: acciones)
        return VStack(spacing: 0) {
            barra
            frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .environment(\.fichaEnVentana, true)
        .ignoresSafeArea(.container, edges: .top)
        .background { AjusteSemaforos(altoBarra: Estilo.altoBarraSuperior) }
        // El papel del estilo y no el de las tarjetas: con el mismo color, en los estilos sin borde no se verían.
        .background { Estilo.fondo.ignoresSafeArea() }
        .background {
            Button("", action: cerrar).keyboardShortcut("w", modifiers: .command).opacity(0).accessibilityHidden(true).focusable(false)
        }
        .navigationTitle(titulo)
    }
}

//
//  AbridorVentanasFicha.swift — puente entre el gestor y `openWindow`
//
//  El gestor decide qué fichas se abren; esta vista, que sí tiene el entorno
//  de SwiftUI, pide las ventanas. Ni el enrutado ni las pruebas necesitan
//  escenas para registrarse.
//

import GestorModelosCore
import SwiftUI

struct AbridorVentanasFicha: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(GestorVentanasFicha.self) private var gestor

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .onAppear {
                gestor.restaurar()
                // Semilla exclusiva de capturas: dos fichas abiertas a la vez.
                for texto in ArgumentosCaptura.fichasVentana() {
                    gestor.abrir(IdFichaModelo(origen: .inventario, id: texto))
                }
                for id in gestor.abiertas { openWindow(id: VentanaFichaScene.id, value: id) }
                #if DEBUG
                // Fichas 360 reales para la matriz de capturas. Solo en
                // compilaciones de desarrollo: no viaja en la app final.
                for texto in ArgumentosCaptura.fichasUniversales() {
                    if let ficha = IdFichaUniversal(captura: texto) {
                        openWindow(id: VentanaFichaUniversalScene.id, value: ficha)
                    }
                }
                #endif
                AperturaVentanaTrabajo.restaurar(con: openWindow)
            }
            .onChange(of: gestor.solicitud) { _, nueva in
                guard let nueva else { return }
                openWindow(id: VentanaFichaScene.id, value: nueva)
                // Consumida: pedir otra vez la misma ficha trae su ventana al frente.
                gestor.solicitud = nil
            }
    }
}

enum VentanaFichaScene {
    static let id = "ficha-modelo"
}

extension View {
    /// Anota la ficha mientras se ve dentro de la ventana principal, para que el menú actúe sobre ella.
    func fichaALaVista(_ id: IdFichaModelo?) -> some View { modifier(FichaALaVista(id: id)) }
}

private struct FichaALaVista: ViewModifier {
    let id: IdFichaModelo?
    @Environment(GestorVentanasFicha.self) private var gestor: GestorVentanasFicha?

    func body(content: Content) -> some View {
        content
            .onChange(of: id, initial: true) { anterior, actual in
                if let anterior { gestor?.dejaDeVerse(anterior) }
                if let actual { gestor?.empiezaAVerse(actual) }
            }
            .onDisappear { if let id { gestor?.dejaDeVerse(id) } }
    }
}

struct BotonAbrirEnVentana: View {
    let id: IdFichaModelo
    @Environment(GestorVentanasFicha.self) private var gestor
    @Environment(\.openWindow) private var openWindow
    @Environment(PreferenciasApp.self) private var preferencias
    @Environment(\.fichaEnVentana) private var enVentana

    var body: some View {
        // Ya está en la suya.
        if !enVentana { boton }
    }

    private var boton: some View {
        Button {
            gestor.abrir(id)
            openWindow(id: VentanaFichaScene.id, value: id)
        } label: {
            HStack(spacing: 4) {
                IconoPixel(.abrirFuera)
                Text(TextosZona02a.t("comun.abrir-en-ventana"))
            }
        }
        .buttonStyle(.bridaSecundario)
        .keyboardShortcut(preferencias.atajos.clave(de: "archivo.ventana-ficha"))
        .accessibilityLabel(TextosZona02a.t("comun.abrir-ficha-ventana-separada"))
    }
}

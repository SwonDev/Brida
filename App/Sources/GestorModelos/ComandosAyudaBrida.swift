//
//  ComandosAyudaBrida.swift — menú Ayuda de Brida
//
//  El menú declara el manual integrado y los atajos. El buscador del menú
//  Ayuda de macOS lo aporta el Help Book que empaquetar.sh genera desde
//  MANUAL.md; aquí no se dibuja ninguna interfaz.
//

import GestorModelosCore
import SwiftUI

struct ComandosAyudaBrida: Commands {
    @Environment(\.openWindow) private var openWindow
    @Binding var atajosAbiertos: Bool
    let atajos: AlmacenAtajos
    let repetirEntorno: () -> Void

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button(TextosZona02a.t("ayuda.comando.ayuda")) {
                openWindow(id: ManualBrida.identificadorVentana)
            }
            .keyboardShortcut(atajos.clave(de: "ayuda.manual"))

            Button(TextosZona02a.t("ayuda.comando.atajos")) {
                atajosAbiertos = true
            }

            Divider()

            Button(TextosZona02a.t("ayuda.comando.revisar")) {
                repetirEntorno()
            }
            .accessibilityHint(TextosZona02a.t("ayuda.comando.revisar.pista", NombreAlmacenamiento.actual.enFrase))
        }
    }
}

//
//  BarraBuscarTerminal.swift — buscar en un terminal: va sobre su esquina, sin cambiarlo de tamaño
//

import GestorModelosCore
import MotorTerminal
import SwiftUI

/// Retorno va a lo anterior, que es hacia donde se suele buscar en un terminal; con mayúsculas, a lo siguiente. Escape la cierra, si el teclado no está en el terminal.
struct BarraBuscarTerminal: View {
    let buscar: @MainActor (_ texto: String, _ paso: Int) -> VistaTerminal.Hallados
    let cerrar: () -> Void
    /// Con cada petición nueva, el teclado vuelve al cuadro.
    var vecesPedida = 0
    /// El teclado está en el terminal: allí Escape es del programa.
    var tecladoEnTerminal = false
    @State private var texto = ""
    @State private var hallados = VistaTerminal.Hallados.ninguno
    @State private var foco = true

    var body: some View {
        HStack(spacing: Estilo.espacioControl) {
            CampoBusquedaBrida(texto: $texto, indicacion: TextosZona02c.t("motor-terminal.buscar.indicacion"),
                               alEnviar: { ir(NSEvent.modifierFlags.contains(.shift) ? 1 : -1) }, focoExterno: $foco)
                .frame(width: 240)
            Text(cuenta)
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
                .frame(minWidth: 64, alignment: .leading)
                .accessibilityLabel(cuenta)
            boton("motor-terminal.buscar.anterior", .ordenAscendente, paso: -1)
            boton("motor-terminal.buscar.siguiente", .ordenDescendente, paso: 1)
            Button(TextosZona02c.t("comun.cerrar"), action: salir)
                .buttonStyle(.bridaSecundario)
                .keyboardShortcut(tecladoEnTerminal ? nil : .cancelAction)
        }
        .fixedSize()
        .padding(Estilo.espacioControl)
        .cajaFlotanteBrida(borde: Estilo.lineaFuerte)
        // Con cada tecla se recorre todo el historial: espera a que se deje de escribir.
        .task(id: texto) {
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            hallados = buscar(texto, 0)
        }
        .onChange(of: vecesPedida) { foco = true }
        .onDisappear { _ = buscar("", 0) }
    }

    private var cuenta: String {
        if texto.isEmpty { return "" }
        guard hallados.total > 0 else { return TextosZona02c.t("motor-terminal.buscar.nada") }
        return TextosZona02c.t("motor-terminal.buscar.cuenta", FormatoNumeros.entero(hallados.actual), FormatoNumeros.entero(hallados.total))
    }

    private func boton(_ nombre: String, _ icono: IconoBrida, paso: Int) -> some View {
        Button { ir(paso) } label: { IconoPixel(icono) }
            .buttonStyle(.bridaSecundario)
            .disabled(hallados.total == 0)
            .tooltipBrida(TextosZona02c.t(nombre))
            .accessibilityLabel(TextosZona02c.t(nombre))
    }

    private func ir(_ paso: Int) { hallados = buscar(texto, paso) }

    private func salir() {
        _ = buscar("", 0)
        cerrar()
    }
}

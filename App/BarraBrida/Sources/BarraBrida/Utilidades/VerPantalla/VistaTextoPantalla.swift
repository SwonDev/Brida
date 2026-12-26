//
//  VistaTextoPantalla.swift — el mando de la fila y la pantalla para leer una zona
//

import GestorModelosCore
import SwiftUI

struct MandoTextoPantalla: View {
    let utilidad: UtilidadTextoPantalla

    var body: some View {
        Button(TextosTextoPantalla.t("pantalla.mando")) { utilidad.empezarSeleccion() }
            .buttonStyle(EstiloBotonBarra(mini: true))
            .aroFocoBarra()
            .fixedSize()
            .disabled(utilidad.situacion != .lista)
            .help(TextosTextoPantalla.t("pantalla.mando.ayuda"))
    }
}

struct VistaTextoPantalla: View {
    let utilidad: UtilidadTextoPantalla
    @Environment(AlmacenUtilidades.self) private var almacen: AlmacenUtilidades?

    private var permisoConcedido: Bool {
        if let almacen { return almacen.faltaPermiso(utilidad) == nil }
        return utilidad.permisoConcedido
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Sin el permiso, lo que hay que hacer ya lo dice el aviso de arriba.
            if permisoConcedido {
                HStack(alignment: .center, spacing: 8) {
                    PuntoEstadoBarra(tono: utilidad.tono)
                    Text(utilidad.estado)
                        .font(DisenoBarra.lectura(13))
                        .foregroundStyle(utilidad.fallo ? DisenoBarra.error : DisenoBarra.texto)
                        .enteroBarra()
                    Spacer(minLength: 8)
                }
            }
            Button(TextosTextoPantalla.t(utilidad.situacion == .leyendo ? "pantalla.leyendo" : "pantalla.elegir")) {
                utilidad.empezarSeleccion()
            }
            .buttonStyle(EstiloBotonBarra(tipo: .primario, mini: true))
            .aroFocoBarra()
            .disabled(!permisoConcedido || utilidad.situacion != .lista)
            .help(permisoConcedido ? TextosTextoPantalla.t("pantalla.elegir.ayuda") : TextosTextoPantalla.t("pantalla.estado.falta-permiso"))
            VStack(alignment: .leading, spacing: 4) {
                ayuda(TextosTextoPantalla.t("pantalla.ayuda.zonas"))
                ayuda(TextosTextoPantalla.t("pantalla.ayuda.privacidad"))
                ayuda(TextosTextoPantalla.t("pantalla.ayuda.idiomas"))
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: utilidad.situacion) { almacen?.alCambiar() }
        .onChange(of: utilidad.nota) { almacen?.alCambiar() }
        .onChange(of: utilidad.ultimo) { almacen?.alCambiar() }
        .onChange(of: utilidad.fallo) { almacen?.alCambiar() }
    }

    private func ayuda(_ texto: String) -> some View {
        Text(texto).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
    }
}

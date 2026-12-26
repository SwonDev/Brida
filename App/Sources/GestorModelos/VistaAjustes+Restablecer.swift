//
//  VistaAjustes+Restablecer.swift — «Restablecer todo» con confirmación
//
//  Antes de tocar nada se dice qué se pierde, ajuste por ajuste, y qué se
//  conserva. Al confirmar se borran solo las preferencias registradas y la app
//  se relanza. Los modelos, los datos, las cuentas y el Llavero quedan fuera
//  del registro y no se tocan.
//

import SwiftUI

struct AjustesRestablecimientoVista: View {
    @State private var confirmar = false
    @State private var restablecido = false
    @State private var mensaje = ""

    var body: some View {
        PanelBrida(
            titulo: TextosZona02c.t("restablecer.titulo"),
            detalle: TextosZona02c.t("restablecer.detalle", RestablecimientoBrida.conservadoCorto)
        ) {
            Button(TextosZona02c.t("restablecer.todo")) { confirmar = true }
                .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
                .disabled(restablecido)
                .accessibilityLabel(TextosZona02c.t("restablecer.todo-accesible"))
                .anclaAjuste("restablecer.control")
            if !mensaje.isEmpty {
                Text(mensaje)
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .dialogoBrida(
            TextosZona02c.t("restablecer.todo"),
            isPresented: $confirmar,
            mensaje: RestablecimientoBrida.mensajeDeConfirmacion,
            confirmar: AccionDialogoBrida(titulo: TextosZona02c.t("restablecer.confirmar-reiniciar"), destructiva: true) {
                ejecutar()
            }
        ) {
            DetalleRestablecimientoBrida()
        }
        .task {
            guard ArgumentosCaptura.confirmacionRestablecer() else { return }
            try? await Task.sleep(for: .milliseconds(600))
            confirmar = true
        }
    }

    private func ejecutar() {
        _ = RestablecimientoBrida.aplicar()
        // El cierre de la instancia actual no debe reescribir la sesión borrada.
        RestauracionBrida.compartida.suspenderGuardado()
        restablecido = true
        if ReinicioBrida.reiniciar() {
            mensaje = TextosZona02c.t("restablecer.hecho-reinicio")
        } else {
            mensaje = TextosZona02c.t("restablecer.hecho-manual")
        }
    }
}

/// Lista exacta de lo que se pierde, un grupo por bloque y cada ajuste con su
/// nombre. El pie recuerda lo que no se toca. Cabe en el diálogo y se desplaza
/// cuando el texto crece con el tamaño de letra.
struct DetalleRestablecimientoBrida: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            ScrollView {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    ForEach(RestablecimientoBrida.grupos) { grupo in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Estilo.rotuloEtiqueta(grupo.titulo))
                                .font(Estilo.etiqueta)
                                .tracking(Estilo.seguimientoEtiqueta)
                                .foregroundStyle(Estilo.textoSecundario)
                                .accessibilityAddTraits(.isHeader)
                            Text(grupo.ajustes.joined(separator: " · "))
                                .font(Estilo.ayuda)
                                .foregroundStyle(Estilo.textoCuerpo)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 460)
            .barrasEnMargenBrida()
            ReglaBrida()
            Text(RestablecimientoBrida.conservadoDetalle)
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 520, alignment: .leading)
    }
}

extension FichaIndiceAjustes {
    static var restablecer: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "restablecer", titulo: TextosZona02c.t("restablecer.titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "restablecer.control", control: TextosZona02c.t("restablecer.todo"),
                    terminos: ["restablecer", "restablecimiento", "reset", "fábrica", "fabrica",
                               "valores", "preferencias", "borrar"]),
            ])
    }
}

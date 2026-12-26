//
//  HojaDescribirImagen.swift — hoja «Describir imagen»
//
//  Texto editable con dos acciones: «Usar como prompt» (primaria) y «Copiar».
//  Estados: carga con cancelación, vacío con reintento, error con su acción
//  (Instalar cuando falta el motor) y éxito. Esc cancela (lo trae la hoja);
//  cerrar la hoja cancela la carga en curso. Retorno escribe salto de línea:
//  el campo es multilínea, así que no lleva confirmación por defecto.
//

import AppKit
import GestorModelosCore
import SwiftUI

struct HojaDescribirImagen: View {
    @Bindable var almacen: AlmacenDescribirImagen
    /// Qué hace la persona con el texto: el Estudio lo pone en su prompt; la
    /// Galería restaura la receta con este prompt.
    let alUsar: (String) -> Void
    /// Cierra solo la hoja; nunca la ventana ni el proceso. Lo inyecta `hojaBrida`.
    @Environment(\.cerrarBrida) private var cerrar

    private var textoVacio: Bool {
        almacen.texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            switch almacen.fase {
            case .inactivo: EmptyView()
            case .cargando: carga
            case .listo: resultado
            case .vacio: vacio
            case .fallo: fallo
            }
        }
        .padding(Estilo.espacioTarjeta)
        .frame(width: 480)
        .background(Estilo.superficie)
        .onDisappear { almacen.cancelar() }
    }

    // MARK: Estados

    private var carga: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.enCurso).foregroundStyle(Estilo.acento)
                    .accessibilityHidden(true)
                Text(TextosZona02b.texto("zona02b.hojadescribirimagenswift.001"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                Spacer(minLength: 0)
            }
            Text(TextosZona02b.texto("zona02b.hojadescribirimagenswift.002"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                Button(TextosZona02b.texto("zona02b.hojadescribirimagenswift.003")) {
                    almacen.cancelar()
                    cerrar()
                }
                .buttonStyle(.bridaSecundario)
                .keyboardShortcut(.cancelAction)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var resultado: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            EtiquetaBrida(TextosZona02b.texto("zona02b.hojadescribirimagenswift.004"))
            CampoPromptBrida(indicacion: TextosZona02b.texto("zona02b.hojadescribirimagenswift.005"), texto: $almacen.texto,
                             lineas: 3...8)
            Text(TextosZona02b.texto("zona02b.hojadescribirimagenswift.015"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            filaBotones {
                BotonCopiarCivitai(texto: almacen.texto,
                                   etiqueta: TextosZona02b.texto("zona02b.hojadescribirimagenswift.004").lowercased(),
                                   titulo: TextosZona02b.texto("zona02b.hojadescribirimagenswift.006"))
                    .buttonStyle(.bridaSecundario)
                Button(TextosZona02b.texto("zona02b.hojadescribirimagenswift.008")) {
                    alUsar(almacen.texto)
                    cerrar()
                }
                .buttonStyle(.bridaPrimario)
                .disabled(textoVacio)
                .accessibilityLabel(TextosZona02b.texto("zona02b.hojadescribirimagenswift.009"))
            }
        }
    }

    private var vacio: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(alignment: .top, spacing: Estilo.espacioControl) {
                IconoPixel(.vacio).foregroundStyle(Estilo.textoSecundario)
                    .accessibilityHidden(true)
                Text(almacen.errorMensaje ?? TextosZona02b.texto("zona02b.hojadescribirimagenswift.010"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            filaBotones {
                Button(TextosZona02b.texto("zona02b.hojadescribirimagenswift.003")) { cerrar() }
                    .buttonStyle(.bridaSecundario)
                    .keyboardShortcut(.cancelAction)
                Button(TextosZona02b.texto("zona02b.hojadescribirimagenswift.011")) { reintentar() }
                    .buttonStyle(.bridaPrimario)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var fallo: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(alignment: .top, spacing: Estilo.espacioControl) {
                IconoPixel(.error).foregroundStyle(Estilo.estadoError)
                    .accessibilityHidden(true)
                Text(almacen.errorMensaje ?? TextosZona02b.texto("zona02b.hojadescribirimagenswift.012"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if almacen.instalando {
                Text(TextosZona02b.texto("zona02b.hojadescribirimagenswift.016",
                                         [almacen.motorPorInstalar ?? TextosZona02b.texto("zona02b.hojadescribirimagenswift.017")]))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let error = almacen.instalacion.errorTexto {
                Text(error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            filaBotones {
                Button(TextosZona02b.texto("zona02b.hojadescribirimagenswift.003")) {
                    almacen.cancelar()
                    cerrar()
                }
                .buttonStyle(.bridaSecundario)
                .keyboardShortcut(.cancelAction)
                .disabled(almacen.instalando)
                if let motor = almacen.motorPorInstalar, almacen.instalacion.fase != .terminal {
                    Button(TextosZona02b.texto("zona02b.hojadescribirimagenswift.013", [String(describing: (motor))])) { almacen.instalar() }
                        .buttonStyle(.bridaPrimario)
                        .disabled(almacen.instalando)
                        .accessibilityLabel(TextosZona02b.texto("zona02b.hojadescribirimagenswift.014", [String(describing: (motor))]))
                } else {
                    Button(TextosZona02b.texto("zona02b.hojadescribirimagenswift.011")) { reintentar() }
                        .buttonStyle(.bridaPrimario)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: Acciones

    private func filaBotones(@ViewBuilder contenido: () -> some View) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            Spacer(minLength: 0)
            contenido()
        }
    }

    private func reintentar() {
        guard let ruta = almacen.ruta else { return }
        almacen.describir(ruta)
    }
}
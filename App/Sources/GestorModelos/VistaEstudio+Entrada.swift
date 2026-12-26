//
//  VistaEstudio+Entrada.swift — imagen de entrada y máscara de inpaint
//
//  Controles propios: galería local, archivo soltado con confirmación antes
//  de copiarlo a la raíz de datos, y pincel/goma sobre la vista previa. Sin
//  `sheet`, `FileImporter` ni `Slider` del sistema.
//

import AppKit
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

struct EntradaImagenVista: View {
    @Bindable var almacen: AlmacenEstudio
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?
    @State private var mostrandoGaleria = false
    @State private var sobrevolando = false
    @State private var almacenDescribir = AlmacenDescribirImagen()
    @State private var mostrandoDescripcion = false

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }

    private var requiereMascara: Bool {
        almacen.plantilla?.entradasRequeridas.contains("mascara") ?? false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02c.t("estudio.imagen-entrada"))
                if let entrada = almacen.entradaImagen {
                    HStack(alignment: .top, spacing: Estilo.espacioControl) {
                        ImagenGeneracion(ruta: entrada.ruta, lado: 320, llena: true, descripcion: TextosZona02c.t("estudio.imagen-entrada"))
                            .frame(width: 84, height: 84).clipShape(Estilo.forma(.panel))
                            .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                            .tooltipBrida(entrada.nombre)
                        Text(TextosZona02c.t("estudio.entrada-origen", FormatoNumeros.bytes(entrada.bytes), entrada.desdeGaleria ? TextosZona02c.t("estudio.de-galeria") : TextosZona02c.t("estudio.copiada", almacenamiento.a)))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    FlujoBrida(espacio: Estilo.espacioControl) {
                        Button(TextosZona02c.t("cuentas.cambiar")) { mostrandoGaleria = true }
                            .buttonStyle(.bridaSecundario)
                            .tooltipBrida(TextosZona02c.t("estudio.elegir-otra"))
                        Button {
                            almacenDescribir.describir(entrada.ruta)
                            mostrandoDescripcion = true
                        } label: {
                            HStack(spacing: Estilo.espacioControl) {
                                IconoPixel(.describirImagen)
                                Text(TextosZona02c.t("estudio.describir-imagen"))
                            }
                        }
                        .buttonStyle(.bridaSecundario)
                        .tooltipBrida(TextosZona02c.t("estudio.describir-tooltip"))
                        .accessibilityLabel(TextosZona02c.t("estudio.describir-accesible"))
                        Button(TextosZona02c.t("comun.quitar")) { almacen.entradaImagen = nil }
                            .buttonStyle(.bridaSecundario)
                    }
                } else {
                    VStack(spacing: Estilo.espacioControl) {
                        HStack(spacing: Estilo.espacioControl) {
                            Button { mostrandoGaleria = true } label: {
                                HStack(spacing: Estilo.espacioControl) {
                                    IconoPixel(.galeriaGeneraciones)
                                    Text(TextosZona02c.t("estudio.desde-galeria"))
                                }
                            }
                            .buttonStyle(.bridaSecundario)
                            .tooltipBrida(TextosZona02c.t("estudio.desde-galeria-tooltip", almacenamiento.en))
                            Text(TextosZona02c.t("estudio.suelta-imagen"))
                                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                                .tooltipBrida(TextosZona02c.t("estudio.suelta-tooltip", FormatoNumeros.bytes(Int(almacen.entradaBytesMax))))
                                .accessibilityLabel(TextosZona02c.t("estudio.suelta-accesible", FormatoNumeros.bytes(Int(almacen.entradaBytesMax))))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(Estilo.espacioControl)
                    .background(sobrevolando ? Estilo.rellenoHover : Estilo.relleno, in: Estilo.forma(.control))
                    .overlay {
                        Estilo.forma(.control).strokeBorder(sobrevolando ? Estilo.acento : Estilo.linea,
                                                 lineWidth: sobrevolando ? 2 : 1)
                    }
                    .onDrop(of: [.fileURL], isTargeted: $sobrevolando) { proveedores in
                        guard let primero = proveedores.first else { return false }
                        _ = primero.loadObject(ofClass: URL.self) { url, _ in
                            if let url { Task { @MainActor in almacen.pedirArchivo(url) } }
                        }
                        return true
                    }
                }
                if let error = almacen.errorEntrada {
                    HStack(alignment: .top, spacing: Estilo.espacioControl) {
                        IconoPixel(.error).foregroundStyle(Estilo.estadoError)
                        Text(ErrorLegible.legible(error)).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            if requiereMascara, almacen.entradaImagen != nil {
                ReglaBrida()
                MascaraVista(almacen: almacen)
            }
        }
        .padding(Estilo.espacioControl)
        .background(Estilo.relleno, in: Estilo.forma(.panel))
        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
        .hojaBrida(isPresented: $mostrandoGaleria, titulo: TextosZona02c.t("estudio.imagenes-generadas")) {
            GaleriaEntradas(almacen: almacen, cerrar: { mostrandoGaleria = false })
        }
        .hojaBrida(isPresented: Binding(
            get: { almacen.archivoPorConfirmar != nil },
            set: { if !$0 { almacen.cancelarArchivo() } }
        ), titulo: TextosZona02c.t("estudio.confirmar-entrada")) {
            ConfirmacionEntrada(almacen: almacen)
        }
        .hojaBrida(isPresented: $mostrandoDescripcion, titulo: TextosZona02c.t("estudio.describir-imagen")) {
            HojaDescribirImagen(almacen: almacenDescribir, alUsar: { texto in
                almacen.prompt = texto
            })
        }
        // Solo en capturas: abre la hoja de confirmación con un archivo real,
        // sin depender de un arrastre manual. No afecta al uso normal.
        .task {
            if ArgumentosCaptura.esCaptura,
               let ruta = ArgumentosCaptura.valor("entrada-fixture"), !ruta.isEmpty,
               almacen.archivoPorConfirmar == nil {
                almacen.pedirArchivo(URL(fileURLWithPath: ruta))
            }
        }
    }
}

private struct GaleriaEntradas: View {
    @Bindable var almacen: AlmacenEstudio
    let cerrar: () -> Void
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02c.t("estudio.elegir-generada", almacenamiento.en)).font(Estilo.encabezado)
            if almacen.galeria.isEmpty {
                Text(TextosZona02c.t("estudio.sin-generadas")).font(Estilo.cuerpo)
                    .foregroundStyle(Estilo.textoSecundario)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: Estilo.espacioControl) {
                        ForEach(almacen.galeria) { entrada in
                            Button {
                                almacen.usarImagenDeGaleria(entrada)
                                cerrar()
                            } label: {
                                HStack(spacing: Estilo.espacioControl) {
                                    ImagenGeneracion(ruta: entrada.imagen.path, lado: 160,
                                                     descripcion: TextosZona02c.t("estudio.miniatura"))
                                        .frame(width: 48, height: 48).clipped()
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: entrada.fechaTexto)
                                            .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                                        Text(entrada.resolucion ?? "")
                                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .margenCaja(Estilo.espacioControl)
                                .cajaBrida()
                            }
                            .buttonStyle(EstiloBotonPlanoBrida())
                        }
                    }
                }
                .barrasEnMargenBrida()
                .frame(maxHeight: 320)
            }
            Button(TextosZona02c.t("comun.cancelar"), action: cerrar).buttonStyle(.bridaSecundario)
        }
        .padding(Estilo.espacioGrupo)
        .frame(minWidth: 420, idealWidth: 480)
    }
}

private struct ConfirmacionEntrada: View {
    @Bindable var almacen: AlmacenEstudio
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02c.t("estudio.copiar-imagen", almacenamiento.a)).font(Estilo.encabezado)
            if let url = almacen.archivoPorConfirmar {
                Text(verbatim: NombresEstudio.archivoPropio(url.path))
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                    .tooltipBrida(TextosZona02c.t("estudio.origen-ruta", url.path))
            }
            Text(TextosZona02c.t("estudio.copia-local-aviso"))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(TextosZona02c.t("comun.cancelar")) { almacen.cancelarArchivo() }.buttonStyle(.bridaSecundario)
                Spacer(minLength: 0)
                Button(TextosZona02c.t("estudio.copiar-usar")) { almacen.confirmarArchivo() }.buttonStyle(.bridaPrimario)
            }
        }
        .padding(Estilo.espacioGrupo)
        .frame(minWidth: 400, idealWidth: 460)
    }
}

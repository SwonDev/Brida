//
//  VistaPiezas3D.swift — «Construir con piezas»: los mandos y la franja de escribir
//
//  A la vista, con qué modelo y qué imágenes. Cuánto puede insistir va en «Avanzado». La franja es la del resto del Estudio:
//  con el lienzo vacío pide el objeto; con uno terminado, el cambio.
//

import AppKit
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

/// La composición del modo: el lienzo, los mandos y, debajo, lo guardado en 3D.
struct EstudioPiezas: View {
    @Bindable var almacen: AlmacenEstudio3D
    let textos: AlmacenTextoEstudio

    var body: some View {
        LienzoConMandos { ResultadoPiezas(almacen: almacen, textos: textos) } mandos: { MandosPiezas(almacen: almacen, textos: textos) }
            .task { await textos.cargar() }
    }
}

struct MandosPiezas: View {
    @Bindable var almacen: AlmacenEstudio3D
    let textos: AlmacenTextoEstudio
    @State private var importando = false
    @State private var mostrandoGaleria = false

    private var modelo: ModeloTextoLocal? { almacen.modeloPiezas(textos.modelos) }

    var body: some View {
        PanelBrida {
            PilaBloquesReglaBrida(bloques: [
                .init(id: "motor", visible: almacen.carga == .listo && !almacen.motorPiezasInstalado, contenido: AnyView(bloqueMotor)),
                .init(id: "modelo", visible: true, contenido: AnyView(bloqueModelo)),
                .init(id: "imagenes", visible: !trabajando || almacen.trabajoPiezas?.construccion != nil, contenido: AnyView(bloqueImagenes)),
                .init(id: "pasos", visible: !almacen.piezas.pasos.isEmpty, contenido: AnyView(bloquePasos)),
                .init(id: "avanzado", visible: true, contenido: AnyView(AvanzadoEstudio(resumen: resumenAvanzado) { bloqueInsistencia })),
            ])
        }
        .fileImporter(isPresented: $importando, allowedContentTypes: FotoDeReferencia.tipos, allowsMultipleSelection: true) { resultado in
            if case let .success(urls) = resultado { urls.forEach { almacen.anadirImagenPiezas($0) } }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !almacen.cambiaPiezas else { return false }
            urls.forEach { almacen.anadirImagenPiezas($0) }
            return !urls.isEmpty
        }
        .hojaBrida(isPresented: $mostrandoGaleria, titulo: TextosZona02c.t("3d.hoja.imagenes-generadas")) {
            ImagenesParaPiezas(almacen: almacen)
        }
    }

    private var bloqueMotor: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02c.t("piezas.motor"))
            nota(TextosZona02c.t("piezas.motor-ayuda"))
            BotonInstalarMotor(motor: "sculta") { Task { await almacen.cargar(forzar: true) } }
        }
    }

    private var bloqueModelo: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02c.t("3d.modelo"))
            if textos.modelos.isEmpty {
                nota(TextosZona02c.t("piezas.falta-modelo"))
                BotonInstalarLoQueFalta(capacidades: [.vlm])
            } else {
                MenuBrida(TextosZona02c.t("3d.modelo"), opciones: opcionesModelo, seleccion: $almacen.piezas.modeloId,
                          mostrarEtiqueta: false, ajustaAlAncho: true)
                    .disabled(trabajando)
                if let modelo {
                    nota(TextosZona02c.t(modelo.vision ? "piezas.modelo-ve" : "piezas.modelo-a-ciegas"))
                }
            }
        }
    }

    private var opcionesModelo: [(String?, String)] {
        [(nil, TextosZona02c.t("piezas.modelo-auto", AlmacenEstudio3D.modeloPreferido(textos.modelos)?.nombreVisible ?? ""))]
            + textos.modelos.map { ($0.ident, $0.nombreVisible) }
    }

    private var trabajando: Bool { almacen.trabajoPiezas?.terminado == false }

    private var bloqueImagenes: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02c.t("piezas.imagenes"))
            if almacen.cambiaPiezas || trabajando {
                if let c = almacen.trabajoPiezas?.construccion { imagenesUsadas(c) }
            } else {
                if !almacen.piezas.imagenes.isEmpty {
                    FlujoBrida(espacio: Estilo.espacioControl) {
                        ForEach(almacen.piezas.imagenes) { imagen in
                            MiniaturaReferencia(ruta: imagen.ruta) { almacen.quitarImagenPiezas(imagen.id) }
                        }
                    }
                }
                if almacen.piezas.imagenes.count < FormularioPiezas.maximoImagenes {
                    FlujoBrida(espacio: Estilo.espacioControl) {
                        Button(TextosZona02c.t("piezas.anadir-imagen")) { importando = true }
                            .accessibilityIdentifier("estudio.piezas.anadir-imagen")
                        Button(TextosZona02c.t("3d.desde-galeria")) {
                            almacen.leerGaleriaImagenes()
                            mostrandoGaleria = true
                        }
                    }
                    .buttonStyle(.bridaSecundario)
                }
                nota(TextosZona02c.t("piezas.imagenes-ayuda"))
            }
            if let error = almacen.piezas.error {
                Text(ErrorLegible.legible(error)).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Con qué se hizo el objeto que se ve, según su receta: vale también para uno abierto desde la Galería.
    @ViewBuilder
    private func imagenesUsadas(_ c: ConstruccionPiezas) -> some View {
        if !c.imagenes.isEmpty {
            FlujoBrida(espacio: Estilo.espacioControl) { ForEach(c.imagenes, id: \.self) { MiniaturaReferencia(ruta: $0, quitar: nil) } }
        }
        if c.conImagenes == 0 {
            nota(TextosZona02c.t("piezas.sin-imagenes"))
        } else if c.imagenes.count < c.conImagenes {
            nota(TextosZona02c.t("piezas.imagenes-perdidas"))
        }
    }

    /// Lo pedido sobre este objeto. Volver a un paso enseña lo que salió de él, y el siguiente cambio parte de ahí.
    private var bloquePasos: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02c.t("piezas.pasos"))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(almacen.piezas.pasos) { paso in
                    let elegido = paso.id == almacen.trabajo?.jobId
                    Button { almacen.verPaso(paso) } label: {
                        Text(paso.texto.isEmpty ? TextosZona02c.t("piezas.paso-imagen") : paso.texto)
                            .font(Estilo.ayuda).foregroundStyle(elegido ? Estilo.textoElegido() : Estilo.textoCuerpo)
                            .lineLimit(2).multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, Estilo.espacioControl).padding(.trailing, Estilo.espacioTarjeta).padding(.vertical, 6)
                            .fondoElegido(elegido, enFila: true)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(EstiloBotonPlanoBrida())
                    .disabled(trabajando)
                    .accessibilityAddTraits(elegido ? .isSelected : [])
                }
            }
        }
    }

    private var resumenAvanzado: String? {
        let f = almacen.piezas
        return f.vueltas == FormularioPiezas.vueltasPorDefecto && f.minutos == FormularioPiezas.minutosPorDefecto ? nil
            : TextosZona02c.t("piezas.insistencia-resumen", "\(f.vueltas)", "\(f.minutos)")
    }

    private var bloqueInsistencia: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            FilaMandoEstudio(titulo: TextosZona02c.t("piezas.vueltas"), ayuda: TextosZona02c.t("piezas.vueltas-ayuda"), anchoTitulo: 96) {
                CampoNumeroBrida(titulo: TextosZona02c.t("piezas.vueltas"), valor: Double(almacen.piezas.vueltas), paso: 1, rango: 0...12) {
                    almacen.piezas.vueltas = Int($0)
                }
            }
            FilaMandoEstudio(titulo: TextosZona02c.t("piezas.minutos"), ayuda: TextosZona02c.t("piezas.minutos-ayuda"), anchoTitulo: 96) {
                CampoNumeroBrida(titulo: TextosZona02c.t("piezas.minutos"), valor: Double(almacen.piezas.minutos), paso: 1, rango: 1...60) {
                    almacen.piezas.minutos = Int($0)
                }
            }
        }
    }

    private func nota(_ texto: String) -> some View {
        Text(texto).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).fixedSize(horizontal: false, vertical: true)
    }
}

private struct MiniaturaReferencia: View {
    let ruta: String
    let quitar: (() -> Void)?

    var body: some View {
        ImagenGeneracion(ruta: ruta, lado: 160, llena: true, descripcion: TextosZona02c.t("piezas.imagen-referencia"))
            .frame(width: 56, height: 56).marcoBrida(pieza: .control)
            .overlay(alignment: .topTrailing) {
                if let quitar {
                    Button(action: quitar) {
                        IconoPixel(.cerrar).foregroundStyle(Estilo.texto).frame(width: 24, height: 24)
                            .background(Estilo.superficieOpaca, in: Estilo.forma(.control)).contentShape(Rectangle())
                    }
                    .buttonStyle(EstiloBotonPlanoBrida())
                    .accessibilityLabel(TextosZona02c.t("piezas.quitar-imagen"))
                    .tooltipBrida(TextosZona02c.t("piezas.quitar-imagen"))
                }
            }
    }
}

/// Las imágenes creadas con Brida, para usarlas de referencia.
private struct ImagenesParaPiezas: View {
    let almacen: AlmacenEstudio3D
    @Environment(\.cerrarBrida) private var cerrar

    var body: some View {
        Group {
            if almacen.galeriaImagenes.isEmpty {
                Text(TextosZona02c.t("3d.sin-imagenes")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoSecundario)
            } else {
                ScrollView(.vertical) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: Estilo.espacioControl)], spacing: Estilo.espacioControl) {
                        ForEach(almacen.galeriaImagenes) { entrada in
                            Button {
                                almacen.anadirImagenPiezas(entrada.imagen, desdeGaleria: true)
                                cerrar()
                            } label: {
                                ImagenGeneracion(ruta: entrada.imagen.path, lado: 256, llena: true, descripcion: TextosZona02c.t("3d.miniatura"))
                                    .aspectRatio(1, contentMode: .fit).marcoBrida(pieza: .control)
                            }
                            .buttonStyle(EstiloBotonPlanoBrida())
                            .accessibilityLabel(TextosZona02c.t("3d.imagen-galeria-de", entrada.fechaTexto))
                        }
                    }
                }
                .barrasBrida()
                .frame(maxHeight: 380)
            }
        }
        .padding(Estilo.espacioGrupo)
        .frame(minWidth: 420, idealWidth: 560, alignment: .topLeading)
    }
}

// MARK: - La franja

struct BarraAccionPiezas: View {
    @Bindable var almacen: AlmacenEstudio3D
    let textos: AlmacenTextoEstudio

    private var motivo: String? { almacen.motivoBloqueoPiezas(textos.modelos) }
    private var cambia: Bool { almacen.cambiaPiezas }

    var body: some View {
        FranjaCrearEstudio(pregunta: TextosZona02c.t(cambia ? "piezas.pregunta-cambio" : "piezas.pregunta"), prompt: $almacen.piezas.texto, indicacion: TextosZona02c.t(cambia ? "piezas.indicacion-cambio" : "piezas.indicacion"),
                           maximo: 4000, actividad: almacen.trabajoPiezas?.terminado == false,
                           modelo: AnyView(modelo), etiquetaAccesible: TextosZona02c.t("piezas.franja")) {
            // Con la letra grande y los dos botones, lo que sobra es el atajo escrito.
            ViewThatFits(in: .horizontal) {
                botones(conAtajo: true)
                botones(conAtajo: false)
            }
        } detalle: {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                if let motivo, !almacen.enviando {
                    Text(motivo).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).fixedSize(horizontal: false, vertical: true)
                } else if motivo == nil {
                    EstimacionesEstudio([.hecho(TextosZona02c.t("piezas.hasta-minutos", "\(almacen.piezas.minutos)")),
                                         .hecho(almacen.modeloPiezas(textos.modelos)?.nombreVisible ?? "")])
                }
            }
        }
    }

    private func botones(conAtajo: Bool) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            if cambia {
                Button(TextosZona02c.t("piezas.empezar-otro")) { almacen.empezarOtroPiezas() }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityIdentifier("estudio.piezas.otro")
            }
            Button { Task { await almacen.construirPiezas(modelos: textos.modelos) } } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.lanzarGeneracion)
                    Text(TextosZona02c.t(cambia ? "piezas.cambiar" : "piezas.construir")).lineLimit(1)
                    Spacer(minLength: 0)
                    if conAtajo { AtajoBotonBrida(TextosZona02c.t("3d.atajo-generar")) }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bridaPrimario)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(motivo != nil)
            .accessibilityHint(motivo ?? "")
            .accessibilityIdentifier("b4.estudio.generar.piezas")
        }
    }

    private var modelo: some View {
        Text(almacen.modeloPiezas(textos.modelos)?.nombreVisible ?? "").font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).lineLimit(1)
    }
}

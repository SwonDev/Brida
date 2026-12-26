//
//  RanurasFLF2V.swift — primer y último fotograma en el Estudio de vídeo
//
//  Vacío, lleno y validación en la misma vista: cada ranura acepta arrastre,
//  archivo o Galería; se pueden intercambiar; el error de dimensiones es el
//  mismo que devuelve el contrato `flf2v` del backend. La procedencia de un
//  fotograma continuado se muestra en su ranura y se mueve con él.
//

import Foundation
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

struct RanurasFotogramasVideo: View {
    @Bindable var almacen: AlmacenEstudio
    @State private var rolEligiendoArchivo: RolFotogramaVideo?
    @State private var rolGaleria: RolFotogramaVideo?

    private var dosRanuras: Bool {
        // Sin plantilla (falta el modelo) no se esconde un último fotograma ya puesto.
        almacen.plantillaVideo.map { $0.entradasRequeridas.contains(RolFotogramaVideo.final.rawValue) }
            ?? (almacen.entradaVideoFinal != nil)
    }

    private var tiposImagen: [UTType] {
        [UTType.png, UTType.jpeg, UTType(filenameExtension: "webp")].compactMap { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
                RanuraFotogramaVideo(almacen: almacen, rol: .inicial,
                                     alElegirArchivo: { rolEligiendoArchivo = .inicial },
                                     alElegirGaleria: { rolGaleria = .inicial })
                if dosRanuras {
                    RanuraFotogramaVideo(almacen: almacen, rol: .final,
                                         alElegirArchivo: { rolEligiendoArchivo = .final },
                                         alElegirGaleria: { rolGaleria = .final })
                }
            }
            if dosRanuras {
                Button(TextosZona02d.t("estudio.video.intercambiar-fotogramas")) { almacen.intercambiarFotogramasVideo() }
                    .buttonStyle(.bridaSecundario)
                    .disabled(almacen.entradaVideo == nil && almacen.entradaVideoFinal == nil)
            }
            if let motivo = almacen.motivoDimensionesVideo {
                aviso(motivo)
            }
            if let error = almacen.errorEntrada {
                aviso(ErrorLegible.legible(error))
            }
        }
        .fileImporter(isPresented: Binding(
            get: { rolEligiendoArchivo != nil },
            set: { if !$0 { rolEligiendoArchivo = nil } }
        ), allowedContentTypes: tiposImagen) { resultado in
            let rol = rolEligiendoArchivo ?? .inicial
            rolEligiendoArchivo = nil
            if case .success(let url) = resultado {
                almacen.pedirArchivoVideo(url, rol: rol)
            }
        }
        .hojaBrida(item: $rolGaleria, titulo: (rolGaleria ?? .inicial).textoElegir) { rol in
            GaleriaEntradasVideo(almacen: almacen, rol: rol)
        }
        #if !BRIDA_SIN_CAPTURAS
        .task {
            // La captura de la hoja la abre sin clic, en la ranura del último fotograma.
            if AlmacenEstudio.capturaFLF2VActiva(),
               ArgumentosCaptura.valor("estudio") == "video-flf2v-galeria" { rolGaleria = .final }
        }
        #endif
        .hojaBrida(isPresented: Binding(
            get: { almacen.archivoPorConfirmar != nil },
            set: { if !$0 { almacen.cancelarArchivo() } }
        ), titulo: almacen.rolArchivoPorConfirmar.textoConfirmar) {
            ConfirmacionFotograma(almacen: almacen)
        }
    }

    private func aviso(_ texto: String) -> some View {
        HStack(alignment: .top, spacing: Estilo.espacioControl) {
            IconoPixel(.informacion).foregroundStyle(Estilo.estadoError)
            Text(texto).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct RanuraFotogramaVideo: View {
    @Bindable var almacen: AlmacenEstudio
    let rol: RolFotogramaVideo
    let alElegirArchivo: () -> Void
    let alElegirGaleria: () -> Void
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?
    @State private var sobrevolando = false

    private var entrada: EntradaImagenEstudio? { almacen.fotogramaVideo(rol) }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(rol.titulo)
            Text(rol.ayuda).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            relleno
            if let entrada {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(verbatim: entrada.nombre).font(Estilo.mono(12))
                        .lineLimit(1).truncationMode(.middle)
                        .tooltipBrida(entrada.nombre)
                    Text(FormatoNumeros.bytes(entrada.bytes))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    if let origen = entrada.origen {
                        Text(origen.texto)
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                avisoProporcion(entrada)
            }
            // Saltan de línea en la columna estrecha: ninguna etiqueta se recorta.
            FlujoBrida(espacio: Estilo.espacioControl) {
                if let origen = entrada?.origen {
                    boton("estudio.video.ver-video-de-origen") { secciones?.abrirVideoDeOrigen(origen) }
                }
                boton("estudio.video.desde-la-galeria", accion: alElegirGaleria)
                boton("estudio.video.anadir-archivo", accion: alElegirArchivo)
                if entrada != nil {
                    boton("comun.quitar") { almacen.quitarFotogramaVideo(rol) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(rol.titulo)
    }

    private func boton(_ clave: String, accion: @escaping () -> Void) -> some View {
        let titulo = TextosZona02d.t(clave)
        return Button(titulo, action: accion)
            .buttonStyle(.bridaSecundario)
            .accessibilityLabel(rol.etiquetaAccesible(titulo))
    }

    @ViewBuilder
    private var relleno: some View {
        if let entrada {
            ImagenGeneracion(ruta: entrada.ruta, lado: 320, descripcion: rol.titulo)
                .frame(maxWidth: .infinity).frame(height: 120).clipShape(Estilo.forma(.panel))
                .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
        } else {
            VStack(spacing: Estilo.espacioControl) {
                IconoPixel(.imagenNoDisponible).foregroundStyle(Estilo.textoSecundario)
                Text(TextosZona02d.t("estudio.video.arrastra-un-png-jpeg-o-webp"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Estilo.espacioControl)
            .frame(maxWidth: .infinity).frame(height: 120)
            .background(sobrevolando ? Estilo.rellenoHover : Estilo.relleno, in: Estilo.forma(.control))
            .overlay {
                Estilo.forma(.control).strokeBorder(sobrevolando ? Estilo.acento : Estilo.linea,
                                         style: StrokeStyle(lineWidth: sobrevolando ? 2 : 1, dash: [4]))
            }
            .onDrop(of: [.fileURL], isTargeted: $sobrevolando) { proveedores in
                guard let primero = proveedores.first else { return false }
                _ = primero.loadObject(ofClass: URL.self) { url, _ in
                    if let url { Task { @MainActor in almacen.pedirArchivoVideo(url, rol: rol) } }
                }
                return true
            }
        }
    }

    @ViewBuilder
    private func avisoProporcion(_ entrada: EntradaImagenEstudio) -> some View {
        if almacen.plantillaVideo != nil,
           let tamano = EditorRapidoImagen.tamanoArchivo(entrada.ruta), tamano.height > 0 {
            let relacion = tamano.width / tamano.height
            let actual = Double(almacen.parametrosVideo.ancho) / Double(max(1, almacen.parametrosVideo.alto))
            if abs(relacion - actual) > 0.02 {
                let ajustada = PlanEstudio.resolucion(proporcion: relacion, ancho: nil, alto: nil)
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(TextosZona02d.t("estudio.video.lienzo-1-imagen-1",
                                         FormatoNumeros.decimal(actual, fraccion: 2...2),
                                         FormatoNumeros.decimal(relacion, fraccion: 2...2)))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                        .tooltipBrida(TextosZona02d.t("estudio.video.la-imagen-se-estirara-para-llenar"))
                    Button(TextosZona02d.t("estudio.video.ajustar-a", "\(ajustada.ancho)", "\(ajustada.alto)")) {
                        almacen.parametrosVideo.ancho = ajustada.ancho
                        almacen.parametrosVideo.alto = ajustada.alto
                    }
                    .buttonStyle(.bridaSecundario)
                    .tooltipBrida(TextosZona02d.t("estudio.video.ajusta-a-multiplos-de-32-dentro"))
                }
            }
        }
    }
}

extension EstadoSecciones {
    /// Abre en la Galería el vídeo del que salió un fotograma.
    func abrirVideoDeOrigen(_ origen: OrigenContinuacionVideo) {
        solicitarControl(seccion: "galeria",
                         consulta: ReferenciaControlGaleria.consulta(jobId: origen.jobId),
                         pestana: PestanaGaleria.video.rawValue)
        if let galeria = Seccion.todasPorId["galeria"] { seleccionar(galeria) }
    }
}

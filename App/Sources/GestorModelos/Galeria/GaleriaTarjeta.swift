//
//  GaleriaTarjeta.swift — tarjeta de la rejilla de la Galería
//
//  Imágenes/vídeo/3D con miniatura (imagen × ancho), voz y música con
//  duración, Papelera con el motivo y la acción de restaurar. La miniatura
//  se reduce con ImageIO fuera del hilo principal y solo cuando la tarjeta
//  llega a pantalla (caché por ruta y tamaño).
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI

/// Las miniaturas de las primeras filas se decodifican antes de enseñar la rejilla. Cada tarjeta pedía la suya al
/// montarse, y la segunda fila, que se monta un fotograma después, entraba vacía.
@MainActor
enum PrecargaGaleria {
    /// Tres filas de cuatro: lo que se ve en una ventana grande.
    static let primeras = 12
    /// Con un disco lento la rejilla no espera más: cada tarjeta acaba pidiendo la suya.
    static let espera: Duration = .milliseconds(180)

    static func preparar(_ elementos: [ElementoGaleria], espera: Duration = espera,
                         decodificar: @escaping @Sendable (URL, Int) -> CGImage? = GaleriaGeneraciones.miniatura) async {
        let pendientes = elementos.prefix(primeras).compactMap { elemento -> URL? in
            guard let ruta = GaleriaTarjeta.rutaMiniatura(elemento) else { return nil }
            let url = URL(fileURLWithPath: ruta)
            return CacheMiniaturasGeneracion.imagen(MiniaturaRutaGaleria.clave(url)) == nil ? url : nil
        }
        guard !pendientes.isEmpty else { return }
        let decodificacion = Task {
            await withTaskGroup(of: (URL, CGImage?).self) { grupo in
                for url in pendientes {
                    grupo.addTask(priority: .userInitiated) { @concurrent in (url, decodificar(url, MiniaturaRutaGaleria.ladoTarjeta)) }
                }
                for await (url, imagen) in grupo {
                    guard let imagen else { continue }
                    CacheMiniaturasGeneracion.guardar(NSImage(cgImage: imagen, size: NSSize(width: imagen.width, height: imagen.height)),
                                                      coste: imagen.bytesPerRow * imagen.height, MiniaturaRutaGaleria.clave(url))
                }
            }
        }
        // El que antes acabe suelta la rejilla. Un grupo de tareas no vale: espera a todas, también a la que se ha cancelado.
        let (primero, meta) = AsyncStream.makeStream(of: Void.self)
        Task { await decodificacion.value; meta.finish() }
        _ = Task {
            defer { meta.finish() }
            try await Task.sleep(for: espera)
        }
        for await _ in primero {}
    }
}

/// Miniatura de un archivo cualquiera (las salidas de Papelera viven fuera
/// de `AI/generaciones`). Para rutas dentro del ámbito se usa la tarjeta con
/// imagen; la Papelera usa siempre esta.
struct MiniaturaRutaGaleria: View {
    let url: URL
    var lado = Self.ladoTarjeta
    var descripcion = TextosZona02b.texto("zona02b.galeriagaleriatarjetaswift.001")
    /// Con su clave: en una fila reciclada la ruta cambia, y la imagen de la anterior no puede verse ni un fotograma.
    @State private var cargada: (clave: String, imagen: NSImage)?
    @State private var fallida: String?

    nonisolated static let ladoTarjeta = 400
    static func clave(_ url: URL, lado: Int = ladoTarjeta) -> String { "\(url.path)#\(lado)" }
    private var clave: String { Self.clave(url, lado: lado) }

    var body: some View {
        let clave = clave
        let actual = (cargada?.clave == clave ? cargada?.imagen : nil) ?? CacheMiniaturasGeneracion.imagen(clave)
        ZStack {
            Estilo.relleno
            if let actual {
                Image(nsImage: actual)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .accessibilityLabel(descripcion)
            } else if fallida == clave {
                VStack(spacing: 4) {
                    IconoPixel(.imagenNoDisponible, tamano: .grande)
                        .foregroundStyle(Estilo.iconoTerciario)
                    Text(TextosZona02b.texto("zona02b.galeriagaleriatarjetaswift.002")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
            }
        }
        .task(id: actual == nil ? clave : "") {
            await cargar()
        }
    }

    private func cargar() async {
        let clave = clave
        guard cargada?.clave != clave else { return }
        let inicio = Date()
        if let guardada = CacheMiniaturasGeneracion.imagen(clave) {
            cargada = (clave, guardada)
            MedicionArranque.registrar(
                "miniatura-memoria", seccion: "galeria", origen: "memoria",
                duracionMs: MedicionArranque.milisegundos(desde: inicio))
            return
        }
        let lado = self.lado
        let inicioDecodificacion = Date()
        let cg = await Task.detached(priority: .userInitiated) {
            GaleriaGeneraciones.miniatura(url, lado: lado)
        }.value
        MedicionArranque.registrar(
            "miniatura-decode", seccion: "galeria", origen: "disco",
            duracionMs: MedicionArranque.milisegundos(desde: inicioDecodificacion))
        guard !Task.isCancelled else { return }
        if let cg {
            let nueva = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            CacheMiniaturasGeneracion.guardar(nueva, coste: cg.bytesPerRow * cg.height, clave)
            cargada = (clave, nueva)
            fallida = nil
            MedicionArranque.registrar(
                "miniatura-presentada", seccion: "galeria", origen: "vista",
                duracionMs: MedicionArranque.milisegundos(desde: inicio))
        } else {
            fallida = clave
        }
    }
}

/// Miniatura de la rejilla de Galería. Nunca resuelve enlaces simbólicos
/// (`resolvingSymlinksInPath`) en `body`; consulta la caché en memoria y, si
/// falta, resuelve y decodifica con ImageIO fuera del hilo principal.
struct MiniaturaGaleria: View {
    let ruta: String
    var lado = 400
    var descripcion = TextosZona02b.texto("zona02b.galeriagaleriatarjetaswift.001")

    var body: some View {
        MiniaturaRutaGaleria(url: URL(fileURLWithPath: ruta), lado: lado, descripcion: descripcion)
    }
}

/// Tarjeta de una generación en la rejilla.
struct GaleriaTarjeta: View {
    let elemento: ElementoGaleria
    /// Viene de la última sesión: faltan la imagen y lo que no se guarda.
    var provisional = false
    let seleccionada: Bool
    let elegida: Bool
    let favorita: Bool
    let onElegir: () -> Void
    let onVerPrevia: () -> Void
    let onAlternarSeleccion: () -> Void
    let onAlternarFavorito: () -> Void
    /// Nombre visible del catálogo para este modelo, si lo hay.
    var nombreCatalogo: String? = nil
    /// Foco de la rejilla, compartido con VistaGaleria.
    @FocusState.Binding var foco: String?
    var visualFoco: FocoVisualFilas
    /// La rejilla comunica el id activo sin hacer que todas las tarjetas observen
    /// el `FocusState`; también permite capturas deterministas tras activar ventana.
    var activa: Bool
    /// Escape vuelve de la ficha sin cerrar la app.
    var volver: () -> Void = {}
    /// Flechas: mueve el foco por la rejilla adaptable.
    var moverFoco: (DireccionNavegacionFilas) -> Bool = { _ in false }
    /// Fila con el aro de foco de la rejilla (lo posee `VistaGaleria`).

    /// Lo que se pidió, leído de la receta cuando la tarjeta aparece.
    @State private var leida: (jobId: String, pedido: String?)?
    private var pedido: String? { leida.flatMap { $0.jobId == elemento.jobId ? $0.pedido : nil } }

    /// Lo que se pidió; si no hubo texto, el modelo. El mismo en la tarjeta, su ayuda y su descripción hablada.
    private var titulo: String {
        pedido ?? TitularGeneracion.sabido(elemento.jobId) ?? nombreModelo
    }

    /// Mientras se lee lo que se pidió no se enseña el modelo como título para cambiarlo enseguida.
    private var leyendoTitulo: Bool {
        leida?.jobId != elemento.jobId && TitularGeneracion.sabido(elemento.jobId) == nil && TitularGeneracion.tieneTexto(elemento)
    }

    private var nombreModelo: String {
        // «Sin modelo» solo se dice cuando se sabe.
        if provisional, elemento.modelo?.id == nil { return TextosGaleria.subtituloTipo(elemento.tipo) }
        return TextosGaleria.tituloTarjeta(modeloId: elemento.modelo?.id, tipo: elemento.tipo,
                                               nombreCatalogo: nombreCatalogo)
    }

    var body: some View {
        contenidoTarjeta
            // El identificador incluye la generación para que UI tests puedan
            // distinguir dos tarjetas aunque compartan el mismo texto accesible.
            .accessibilityIdentifier("galeria-tarjeta-\(elemento.jobId)")
    }

    private var contenidoTarjeta: some View {
        // Los dos salen varias veces, y dar formato a una fecha no es gratis cuando pasan decenas de tarjetas por segundo.
        let titulo = titulo, metadatos = lineaMetadata
        return Button(action: onElegir) {
        VStack(alignment: .leading, spacing: 0) {
            EnDosTiempos { contenido }
                .frame(maxWidth: .infinity)
                .aspectRatio(4 / 3, contentMode: .fit)
            ReglaBrida()
            VStack(alignment: .leading, spacing: 2) {
                // Una línea en todas: miden igual sin guardar un renglón vacío entre el nombre y la fecha.
                Text(titulo)
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoEnfasis)
                    .lineLimit(1).truncationMode(.tail)
                    .opacity(leyendoTitulo ? 0 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tooltipBrida(titulo)
                Text(metadatos)
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(1)
            }
            .padding(Estilo.espacioControl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        }
        .buttonStyle(.plain)
        .task(id: elemento.jobId) {
            // Lo que ya se sabe está puesto: cada apunte vuelve a dibujar la tarjeta.
            guard leyendoTitulo else { return }
            let pedido = await TitularGeneracion.leer(elemento)
            if !Task.isCancelled { leida = (elemento.jobId, pedido) }
        }
        .background(elegida ? Estilo.relleno : Estilo.superficie)
        .clipShape(Estilo.forma(.panel))
        .overlay {
            Estilo.forma(.panel).strokeBorder(elegida ? Estilo.texto : Estilo.linea, lineWidth: elegida ? 2 : 1)
                .padding(elegida ? 3 : 0)
        }
        .contentShape(Rectangle())
        .marcoArrastreBrida(elemento.jobId) { id, marco in
            RegistroArrastreGaleria.compartido.registrarMarco(id, marco)
        } olvidar: { id in
            RegistroArrastreGaleria.compartido.olvidarMarco(id)
        }
        // La tarjeta es enfocable y la barra espaciadora abre la vista previa, como Quick
        // Look. Retorno abre la ficha. Las flechas recorren la rejilla y el aro es de 2
        // pt en el acento (DESIGN.md), en el borde de la tarjeta; la selección usa el
        // color del texto, 3 pt más adentro.
        .filaNavegableBrida(foco: $foco, id: elemento.jobId,
                            abrir: onElegir, volver: volver, mover: moverFoco,
                            espacio: onVerPrevia)
        .accessibilityLabel("\(titulo), \(TextosGaleria.subtituloTipo(elemento.tipo)), \(metadatos)")
        .accessibilityValue(seleccionada ? TextosZona02b.texto("zona02b.galeriagaleriatarjetaswift.004") : TextosZona02b.texto("zona02b.galeriagaleriatarjetaswift.005"))
        .accessibilityHint(TextosZona02b.texto("zona02b.galeriagaleriatarjetaswift.006"))
        .accessibilityAddTraits(elegida ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onElegir() }
        .accessibilityAction(named: TextosZona02b.texto("zona02b.galeriagaleriatarjetaswift.007")) { onVerPrevia() }
        .overlay(alignment: .topLeading) { EnDosTiempos {
            Button(action: onAlternarSeleccion) {
                IconoPixel(seleccionada ? .casillaMarcada : .casillaVacia)
                    .foregroundStyle(seleccionada ? Estilo.acento : Estilo.textoEnfasis)
                    .controlSobreImagen()
            }
            .buttonStyle(EstiloBotonPlanoBrida())
            .padding(Estilo.espacioControl)
            .accessibilityLabel(TextosGaleria.etiquetaSeleccion(
                titulo: titulo,
                detalle: metadatos,
                referencia: String(elemento.jobId.suffix(6)), seleccionada: seleccionada))
            .accessibilityIdentifier("seleccionar-galeria-\(elemento.jobId)")
        } }
        .overlay(alignment: .topTrailing) { EnDosTiempos {
            Button(action: onAlternarFavorito) {
                IconoPixel(favorita ? .favoritoActivo : .favorito)
                    .foregroundStyle(favorita ? Estilo.acento : Estilo.textoEnfasis)
                    .controlSobreImagen()
            }
            .buttonStyle(EstiloBotonPlanoBrida())
            .padding(Estilo.espacioControl)
            .accessibilityLabel(TextosGaleria.etiquetaFavorito(
                titulo: titulo,
                detalle: metadatos,
                referencia: String(elemento.jobId.suffix(6)), favorita: favorita))
            .accessibilityAddTraits(favorita ? [.isSelected] : [])
        } }
        // El aro se dibuja al final para que los controles superpuestos no corten su esquina.
        .overlay {
            if activa || visualFoco.id == elemento.jobId {
                ContornoFocoFilaBrida()
            }
        }
    }

    /// Contenido grande: miniatura si hay una; en audio, la forma de onda;
    /// en el resto, hueco con el icono del tipo.
    @ViewBuilder
    private var contenido: some View {
        if let ruta = elemento.miniatura?.ruta, !ruta.isEmpty {
            MiniaturaGaleria(ruta: ruta, lado: 400, descripcion: elemento.modelo?.id ?? elemento.tipo)
        } else if esAudio, let ruta = rutaAudio {
            TarjetaOnda(url: URL(fileURLWithPath: ruta)).id(ruta)
        } else if esAudio {
            VStack(spacing: 4) {
                IconoPixel(iconoAudio, tamano: .grande).foregroundStyle(Estilo.iconoTerciario)
                if let d = duracion {
                    Text(d).font(Estilo.mono(13)).foregroundStyle(Estilo.textoEnfasis)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let ruta = primeraMiniaturaRuta {
            MiniaturaGaleria(ruta: ruta, lado: 400, descripcion: elemento.modelo?.id ?? elemento.tipo)
        } else if provisional {
            // Lo de la última sesión no guarda dónde está la imagen: hasta que llega la lectura, un hueco de carga.
            Estilo.texto.opacity(0.07)
        } else {
            VStack(spacing: 4) {
                IconoPixel(iconoTipo, tamano: .grande).foregroundStyle(Estilo.iconoTerciario)
                Text(TextosZona02b.texto("zona02b.galeriagaleriatarjetaswift.002")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Ruta del primer audio de la salida. En audio no hay miniatura: la
    /// salida de audio (máx. 1) es la fuente de la forma de onda.
    private var rutaAudio: String? {
        guard esAudio else { return nil }
        return elemento.salidas.first(where: { $0.existe != false })?.ruta
    }

    private var esAudio: Bool { elemento.tipo == "audio_voz" || elemento.tipo == "musica" }

    private var iconoAudio: IconoBrida {
        elemento.tipo == "musica" ? .generarMusica : .generarVoz
    }

    private var iconoTipo: IconoBrida {
        switch elemento.tipo {
        case "imagen": return .generarImagen
        case "video": return .generarVideo
        case "audio_voz": return .generarVoz
        case "musica": return .generarMusica
        case "3d": return .generar3D
        default: return .vacio
        }
    }

    private var primeraMiniaturaRuta: String? {
        if let ruta = elemento.miniatura?.ruta, !ruta.isEmpty { return ruta }
        if let ruta = elemento.salidas.first?.ruta, !ruta.isEmpty { return ruta }
        return nil
    }

    /// La imagen que enseña la tarjeta de un elemento; el audio dibuja su onda y no tiene.
    static func rutaMiniatura(_ elemento: ElementoGaleria) -> String? {
        if let ruta = elemento.miniatura?.ruta, !ruta.isEmpty { return ruta }
        guard elemento.tipo != "audio_voz", elemento.tipo != "musica" else { return nil }
        return elemento.salidas.first?.ruta.flatMap { $0.isEmpty ? nil : $0 }
    }

    private var duracion: String? {
        let s = elemento.duracionS ?? elemento.metricas?.duracionS ?? elemento.metricas?.duracionAudioS
        guard let s, s > 0 else { return nil }
        return AlmacenGaleria.textoDuracion(s)
    }

    private var lineaMetadata: String {
        var partes: [String] = []
        if elemento.modelo?.id != nil, titulo != nombreModelo {
            partes.append(nombreModelo)
        } else if elemento.modelo?.id == nil {
            partes.append(TextosGaleria.subtituloTipo(elemento.tipo))
        }
        if let fecha = elemento.terminada ?? elemento.creada ?? elemento.fecha {
            partes.append(FormatoNumeros.fecha(texto: fecha))
        }
        if let res = resolucion { partes.append(res) }
        if let dur = duracion, esAudio || elemento.tipo == "video" { partes.append(dur) }
        return partes.joined(separator: " · ")
    }

    private var resolucion: String? {
        if let r = elemento.metricas?.resolucion, !r.isEmpty {
            return r.replacingOccurrences(of: "x", with: "×")
        }
        if let receta = elemento.receta,
           let a = receta.parametros.ancho, let h = receta.parametros.alto, a > 0, h > 0 {
            return "\(a)×\(h)"
        }
        return nil
    }
}

/// Tarjeta de la Papelera: texto con el motivo y un icono.
struct GaleriaTarjetaPapelera: View {
    let elemento: ElementoGaleria
    let elegida: Bool
    let onElegir: () -> Void
    var nombreCatalogo: String? = nil
    /// Foco compartido con la rejilla.
    @FocusState.Binding var foco: String?
    var volver: () -> Void = {}
    var moverFoco: (DireccionNavegacionFilas) -> Bool = { _ in false }
    /// Fila con el aro de foco de la rejilla (lo posee `VistaGaleria`).


    @State private var pedido: String?

    private var titulo: String { pedido ?? TitularGeneracion.sabido(elemento.jobId) ?? nombreModelo }

    private var nombreModelo: String {
        TextosGaleria.titulo(modeloId: elemento.modelo?.id, tipo: elemento.tipo, nombreCatalogo: nombreCatalogo)
    }

    var body: some View {
        Button(action: onElegir) {
        VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    IconoPixel(iconoTipo, tamano: .normal).foregroundStyle(Estilo.iconoTerciario)
                    Text(TextosGaleria.conPuntosDeCorte(titulo))
                        .font(Estilo.cuerpo).foregroundStyle(Estilo.textoEnfasis)
                        .lineLimit(2).truncationMode(.tail)
                        .tooltipBrida(titulo)
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 2) {
                    if let fecha = elemento.papelera?.borrada ?? elemento.fecha {
                        Text(TextosZona02b.texto("zona02b.galeriagaleriatarjetaswift.008", [String(describing: (FormatoNumeros.fecha(texto: fecha)))]))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    }
                    if let motivo = elemento.papelera?.motivo, !motivo.isEmpty {
                        Text(motivo)
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            .lineLimit(2)
                    }
                    if elemento.papelera?.restaurable == false {
                        Text(TextosZona02b.texto("zona02b.galeriagaleriatarjetaswift.009"))
                            .font(Estilo.mono(11)).foregroundStyle(Estilo.estadoDesconocido)
                    }
                }
            }
            .padding(Estilo.espacioControl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .task(id: elemento.jobId) { pedido = await TitularGeneracion.leer(elemento) }
        .filaNavegableBrida(foco: $foco, id: elemento.jobId,
                            abrir: onElegir, volver: volver, mover: moverFoco,
                            enfocable: false)
        .background(elegida ? Estilo.relleno : Estilo.superficie, in: Estilo.forma(.control))
        .overlay {
            Estilo.forma(.control).strokeBorder(elegida ? Estilo.texto : Estilo.linea, lineWidth: elegida ? 2 : 1)
                .padding(elegida ? 3 : 0)
        }
        .anilloFocoFilaBrida(id: elemento.jobId, foco: $foco)
        .accessibilityLabel(TextosZona02b.texto("zona02b.galeriagaleriatarjetaswift.010", [String(describing: (titulo)), String(describing: (TextosGaleria.subtituloTipo(elemento.tipo)))]))
        .accessibilityAddTraits(elegida ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onElegir() }
    }

    private var iconoTipo: IconoBrida {
        switch elemento.tipo {
        case "imagen": return .generarImagen
        case "video": return .generarVideo
        case "audio_voz": return .generarVoz
        case "musica": return .generarMusica
        case "3d": return .generar3D
        default: return .vacio
        }
    }
}

/// Forma de onda de una tarjeta de audio en la rejilla: lee el WAV una vez y
/// dibuja barras con el acento; si el archivo no se lee, la tarjeta se queda
/// con el hueco del icono. Nunca rellena con ceros.
struct TarjetaOnda: View {
    let url: URL

    @State private var onda: FormaOndaAudio?
    @State private var fallo = false

    var body: some View {
        ZStack {
            Estilo.relleno
            if let onda {
                GraphOnda(valores: onda.valores)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .foregroundStyle(Estilo.acento)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriagaleriatarjetaswift.011"))
            } else if fallo {
                VStack(spacing: 4) {
                    IconoPixel(.imagenNoDisponible, tamano: .grande).foregroundStyle(Estilo.iconoTerciario)
                    Text(TextosZona02b.texto("zona02b.galeriagaleriatarjetaswift.012")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
            }
        }
        .task { await cargar() }
    }

    private func cargar() async {
        let lectura = await Task.detached(priority: .userInitiated) {
            FormaOndaAudio.leer(url, cubos: 64)
        }.value
        guard !Task.isCancelled else { return }
        onda = lectura
        fallo = lectura == nil
    }
}

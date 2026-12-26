//
//  RejillaSimilares.swift — panel de «Buscar similares»
//
//  Fila de búsqueda por texto («Describe lo que buscas») y, debajo, la
//  rejilla de resultados con su similitud y su nombre. La misma rejilla
//  sirve a la galería del Estudio (job_id → generación) y a la de Civitai
//  (clave → tarjeta). La búsqueda no escribe nada: el backend publica `ok`,
//  `aplazado` (sin servicio o memoria) o `error`, y el panel muestra el
//  estado con su motivo. El menú contextual ejecuta la misma búsqueda con
//  una clave o un job_id.

import GestorModelosCore
import SwiftUI

/// Panel de búsqueda por texto + rejilla de resultados.
struct PanelSimilares: View {
    @Bindable var store: BusquedaSimilares
    @Binding var texto: String
    var titulo = TextosZona02b.texto("zona02b.rejillasimilaresswift.001")
    var mostrarBusquedaPorTexto = true
    /// Falso cuando el anfitrión ya titula el bloque (p. ej. un desplegable).
    var mostrarCabecera = true
    let tarjetaDe: (FilaSimilares) -> AnyView
    /// Tap en una tarjeta: el host elige qué hacer (abrir generación, abrir ficha).
    var seleccionar: ((FilaSimilares) -> Void)? = nil

    @FocusState private var enfocado: Bool

    /// Consulta válida para enviar por texto o, si el menú contextual la
    /// disparó sin texto, el estado actual del store se muestra igualmente.
    private var textoLimpio: String { texto.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var textoValido: Bool {
        ConsultaSimilares.texto(textoLimpio).esValida
    }

    private var esAplazado: Bool {
        if case .aplazado = store.fase { return true }
        return false
    }

    /// El botón habilita enviar cuando hay consulta válida y no hay búsqueda
    /// en curso; no se reactiva mientras `aplazado` (el motivo va debajo).
    private var esActiva: Bool {
        textoValido && !store.estaOcupado && !esAplazado
    }

    private var motivoDeshabilitado: String? {
        if esAplazado { return motivoEstado }
        if !textoValido { return TextosZona02b.texto("zona02b.rejillasimilaresswift.002") }
        if store.estaOcupado { return TextosZona02b.texto("zona02b.rejillasimilaresswift.003") }
        return nil
    }

    private var motivoEstado: String {
        switch store.fase {
        case .aplazado(let motivo): return motivo
        case .error(let mensaje): return mensaje
        default: return ""
        }
    }

    /// Metadatos que el estado ya conserva: modo, procedencia, modelo y
    /// dimensiones, sin rutas ni hashes. Solo lo que tiene dato se muestra.
    private var metadatos: MetadatosSimilares {
        MetadatosSimilares(
            modo: store.modoConsulta?.etiqueta,
            procedencia: store.procedenciaConsulta?.etiqueta,
            modelo: store.modelo,
            dimensiones: store.dimensiones
        )
    }

    /// Los estados aplazado/error/buscando/indexando ya explican su causa en
    /// la línea de estado; repetirla aquí sería ruido.
    private var estadoExplicado: Bool {
        switch store.fase {
        case .aplazado, .error, .buscando, .indexando: return true
        default: return false
        }
    }

    /// El motivo del botón deshabilitado deja de vivir solo en el tooltip.
    private var motivoVisible: String? {
        MotivoBotonSimilares.visible(
            estadoExplicado: estadoExplicado,
            textoValido: textoValido,
            ocupado: store.estaOcupado
        )
    }

    /// Texto de estado bajo la fila (o nil para estado normal).
    private var lineaEstado: (texto: String, requiereAtencion: String?, spinner: Bool)? {
        switch store.fase {
        case .inactivo:
            return (TextosZona02b.texto("zona02b.rejillasimilaresswift.004"), nil, false)
        case .buscando:
            return (TextosZona02b.texto("zona02b.rejillasimilaresswift.005"), nil, true)
        case .indexando(let pendientes):
            return (TextosZona02b.texto("zona02b.rejillasimilaresswift.006", [String(describing: (pendientes))]), nil, true)
        case .listo: return nil
        case .aplazado(let motivo):
            return (TextosZona02b.texto("zona02b.rejillasimilaresswift.007", [String(describing: (motivo))]), "aviso", false)
        case .error(let mensaje):
            return (TextosZona02b.texto("zona02b.rejillasimilaresswift.008", [String(describing: (mensaje))]), "error", false)
        }
    }

    private var etiquetaFuente: String {
        switch store.fase {
        case .listo:
            if store.pendientes > 0 {
                return TextosZona02b.texto("zona02b.rejillasimilaresswift.009", [String(describing: (store.pendientes))])
            }
            if store.indexadas > 0 {
                return TextosZona02b.texto(store.indexadas == 1 ? "zona02b.similares.indexada" : "zona02b.similares.indexadas", [FormatoNumeros.entero(store.indexadas)])
            }
            return ""
        case .indexando:
            return TextosZona02b.texto("zona02b.rejillasimilaresswift.010")
        default: return ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            if mostrarCabecera { cabecera }
            if mostrarBusquedaPorTexto { filaBusqueda }
            if let linea = metadatos.linea { líneaMetadatos(linea) }
            if let motivo = motivoVisible { líneaMotivo(motivo) }
            if let estado = lineaEstado { líneaEstadoVista(estado) }
            if store.resultados.isEmpty {
                if case .listo = store.fase {
                    EstadoVacioSimilares(texto: TextosZona02b.texto("zona02b.rejillasimilaresswift.011"))
                }
            } else {
                rejilla
            }
        }
    }

    // MARK: - Cabecera

    private var cabecera: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(.buscar).foregroundStyle(Estilo.textoSecundario)
                .accessibilityHidden(true)
            Text(titulo).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if case .listo = store.fase, !store.resultados.isEmpty {
                Text(TextosZona02b.cantidad(store.resultados.count, uno: "zona02b.rejillasimilaresswift.018", varios: "zona02b.rejillasimilaresswift.019"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
            if !etiquetaFuente.isEmpty {
                Text(etiquetaFuente)
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
        }
    }

    // MARK: - Fila de búsqueda

    private var filaBusqueda: some View {
        // store viene garantizado por body cuando esta vista se renderiza.
        HStack(spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.buscar).foregroundStyle(Estilo.iconoTerciario).accessibilityHidden(true)
                TextField(TextosZona02b.texto("zona02b.rejillasimilaresswift.012"), text: $texto)
                    .textFieldStyle(.plain)
                    .font(Estilo.mono(13))
                    .foregroundStyle(Estilo.texto)
                    .tint(Estilo.acento)
                    .focused($enfocado)
                    .menuEdicionBrida { enfocado = true }
                    .onSubmit { enviar() }
                if !texto.isEmpty {
                    Button {
                        texto = ""
                    } label: {
                        IconoPixel(.borrarTexto)
                            .foregroundStyle(Estilo.textoSecundario)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(EstiloBotonPlanoBrida())
                    .tooltipBrida(TextosZona02b.texto("zona02b.rejillasimilaresswift.013"))
                    .accessibilityLabel(TextosZona02b.texto("zona02b.rejillasimilaresswift.013"))
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: Estilo.conLetra(32))
            .background(Estilo.relleno, in: Estilo.forma(.control))
            .overlay { Estilo.forma(.control).strokeBorder(enfocado ? Estilo.acento : Estilo.linea, lineWidth: enfocado ? 2 : 1) }

            Button(TextosZona02b.texto("zona02b.rejillasimilaresswift.014")) { enviar() }
                .buttonStyle(EstiloBotonBrida(tipo: .primario, alto: 32))
                .keyboardShortcut(.defaultAction)
                .disabled(!esActiva)
                .tooltipBrida(motivoDeshabilitado)
                .accessibilityLabel(TextosZona02b.texto("zona02b.rejillasimilaresswift.014"))
        }
        .frame(maxWidth: Estilo.anchoCampoMax + 140, alignment: .leading)
    }

    private func enviar() {
        guard textoValido else { return }
        store.buscar(consulta: .texto(textoLimpio))
    }

    // MARK: - Metadatos y motivo

    /// Modo, procedencia, modelo y dimensiones en una línea, con el nombre
    /// delante de cada dato. No hay acento ni insignia: es información, no estado.
    private func líneaMetadatos(_ texto: String) -> some View {
        Text(texto)
            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(TextosZona02b.texto("zona02b.rejillasimilaresswift.015", [String(describing: (texto))]))
    }

    /// El porqué del botón deshabilitado se lee sin pasar el puntero.
    private func líneaMotivo(_ motivo: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(.informacion).foregroundStyle(Estilo.textoSecundario).accessibilityHidden(true)
            Text(motivo)
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Línea de estado

    private func líneaEstadoVista(_ estado: (texto: String, requiereAtencion: String?, spinner: Bool)) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            if estado.spinner {
                IconoPixel(.enCurso).foregroundStyle(Estilo.acento).accessibilityHidden(true)
            } else {
                let tono = estado.requiereAtencion
                IconoPixel(tono == "error" ? .error : (tono == "aviso" ? .aviso : .informacion))
                    .foregroundStyle(tono == "error" ? Estilo.estadoError : (tono == "aviso" ? Estilo.estadoTrabajando : Estilo.textoSecundario))
                    .accessibilityHidden(true)
            }
            Text(estado.texto)
                .font(Estilo.procedencia)
                .foregroundStyle(estado.requiereAtencion == "error" ? Estilo.estadoError : (estado.requiereAtencion == "aviso" ? Estilo.estadoTrabajando : Estilo.textoSecundario))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Rejilla

    private var rejilla: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 176, maximum: 260), spacing: Estilo.espacioTarjeta)],
            alignment: .leading, spacing: Estilo.espacioTarjeta
        ) {
            ForEach(store.resultados.indices, id: \.self) { indice in
                tarjetaConTap(store.resultados[indice])
            }
        }
    }

    @ViewBuilder
    private func tarjetaConTap(_ fila: FilaSimilares) -> some View {
        if let seleccionar {
            Button {
                seleccionar(fila)
            } label: {
                tarjetaDe(fila)
            }
            .buttonStyle(EstiloBotonPlanoBrida())
        } else {
            tarjetaDe(fila)
        }
    }

}

/// Estado vacío de resultados (solo «listo» con lista vacía).
private struct EstadoVacioSimilares: View {
    let texto: String
    var body: some View {
        HStack(alignment: .center, spacing: Estilo.espacioControl) {
            IconoPixel(.vacio).foregroundStyle(Estilo.textoSecundario).accessibilityHidden(true)
            Text(texto)
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Estilo.espacioGrupo)
    }
}

/// Tarjeta genérica de resultado: imagen cuadrada arriba, regla, nombre y
/// similitud debajo. El host elige la imagen y el nombre vía los parámetros.
struct TarjetaSimilares<Imagen: View>: View {
    let nombre: String
    let similitud: String
    let descripcion: String
    let imagen: Imagen

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { imagen }
                .clipped()
            ReglaBrida()
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: nombre)
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                    .lineLimit(1).truncationMode(.tail)
                HStack(spacing: Estilo.espacioControl) {
                    Text(similitud)
                        .font(Estilo.mono(11)).foregroundStyle(Estilo.acento)
                    Text("similitud")
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    Spacer(minLength: 0)
                }
            }
            .padding(Estilo.espacioControl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .cajaBrida()
        .contentShape(Rectangle())
        .accessibilityLabel(descripcion)
    }
}

/// Imagen local cacheada (cualquier ruta local): se carga vía ImageIO fuera
/// del hilo principal y se reutiliza por ruta y tamaño.
struct ImagenLocalCache: View {
    let ruta: String
    var lado = 512
    var descripcion = TextosZona02b.texto("zona02b.rejillasimilaresswift.016")

    @State private var imagen: NSImage?
    @State private var fallo = false

    private var clave: String { "\(ruta)#\(lado)" }

    var body: some View {
        ZStack {
            Estilo.relleno
            if let imagen {
                Image(nsImage: imagen)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .accessibilityLabel(descripcion)
            } else if fallo {
                VStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.imagenNoDisponible, tamano: .grande).foregroundStyle(Estilo.iconoTerciario)
                    Text(TextosZona02b.texto("zona02b.rejillasimilaresswift.017")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
            }
        }
        .task(id: clave) { await cargar() }
    }

    private func cargar() async {
        if let guardada = CacheMiniaturasGeneracion.imagen(clave) {
            imagen = guardada
            return
        }
        let url = URL(fileURLWithPath: ruta)
        let lado = self.lado
        let cg = await Task.detached(priority: .userInitiated) {
            GaleriaGeneraciones.miniatura(url, lado: lado)
        }.value
        guard !Task.isCancelled else { return }
        if let cg {
            let nueva = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            CacheMiniaturasGeneracion.guardar(nueva, coste: cg.bytesPerRow * cg.height, clave)
            imagen = nueva
            fallo = false
        } else {
            fallo = true
        }
    }
}

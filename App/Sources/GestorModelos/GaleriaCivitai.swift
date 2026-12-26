//
//  GaleriaCivitai.swift — resultados de Civitai en rejilla o lista densa
//
//  La rejilla es perezosa (`LazyVGrid`) y no `RejillaFilasIguales`: con
//  cientos de tarjetas, solo las que están en pantalla existen y piden su
//  miniatura; al salir se cancela su carga. Las filas siguen siendo iguales
//  porque la tarjeta tiene alto fijo (portada 4:3 y texto con líneas
//  reservadas) y el número de columnas sale de `RejillaFilasIguales.columnas`.
//  La paginación reutiliza `AlmacenExplorador.cargarMas` (cursor opaco).
//

import GestorModelosCore
import AppKit
import SwiftUI

/// Lista densa o rejilla; la preferencia se guarda entre sesiones.
enum ModoVistaCivitai: String, CaseIterable, Sendable {
    case rejilla, lista

    static let clave = "civitai.modoVista"

    /// Valor de respaldo para `@AppStorage`; no consulta ningún almacén.
    static var valorInicial: ModoVistaCivitai {
        ArgumentosCaptura.valor("vista").flatMap(ModoVistaCivitai.init(rawValue:)) ?? .rejilla
    }

    /// `--vista=rejilla|lista` solo en capturas.
    static func inicial(defaults: UserDefaults = .standard) -> ModoVistaCivitai {
        if let pedido = ArgumentosCaptura.valor("vista").flatMap(ModoVistaCivitai.init(rawValue:)) { return pedido }
        return defaults.string(forKey: clave).flatMap(ModoVistaCivitai.init(rawValue:)) ?? valorInicial
    }
}

/// Binding del selector de la galería: conserva el valor observable de
/// `@AppStorage`, y persiste siempre mediante el almacén inyectado en el estado.
@MainActor
func enlaceModoVistaCivitai(_ almacenado: Binding<String>, estado: EstadoSecciones) -> Binding<ModoVistaBrida> {
    Binding(
        get: { ModoVistaBrida(rawValue: almacenado.wrappedValue) ?? .rejilla },
        set: { vista in
            guard let modo = ModoVistaCivitai(rawValue: vista.rawValue) else { return }
            estado.persistirModoVistaCivitai(modo)
        }
    )
}

/// Punto de enganche de VistaExplorador para Civitai.
struct ResultadosCivitai: View {
    @Environment(GestorVentanasFicha.self) private var gestorFichas
    let estado: EstadoListado
    let cargandoMas: Bool
    /// Pestaña «Similares» de la zona fija: la galería cede su sitio al panel de búsqueda.
    var similares = false
    var seleccionado: String?
    @FocusState.Binding var focoResultado: String?
    let abrir: (ItemCatalogo) -> Void
    /// Atajos de teclado (⌘Retorno, Espacio, ⌘⇧P): abren en seco, sin movimiento.
    let abrirInmediato: (ItemCatalogo) -> Void
    let cargarMas: () -> Void
    /// ⌘F: enfoca el campo de búsqueda de la galería.
    var enfocarFiltro: () -> Void = {}
    /// Esc: cierra la ficha y devuelve el foco a la galería.
    var cerrarFicha: () -> Void = {}
    @AppStorage(ModoVistaCivitai.clave) private var modo = ModoVistaCivitai.valorInicial.rawValue

    var body: some View {
        if modo == ModoVistaCivitai.lista.rawValue {
            ListaCatalogo(proveedor: .civitai, estado: estado, cargandoMas: cargandoMas,
                          seleccionado: seleccionado, focoResultado: $focoResultado,
                          abrir: abrir, cargarMas: cargarMas)
        } else {
            GaleriaCivitai(estado: estado, cargandoMas: cargandoMas, mostrarSimilares: similares,
                           seleccionado: seleccionado,
                           focoResultado: $focoResultado,
                           abrir: abrir, abrirInmediato: abrirInmediato, cargarMas: cargarMas,
                           abrirEnVentana: { item in
                               gestorFichas.abrir(IdFichaModelo(origen: .civitai, id: IdFichaModelo.clave(item.id),
                                                                referencia: item.id, titulo: item.nombre))
                           }, enfocarFiltro: enfocarFiltro, cerrarFicha: cerrarFicha)
        }
    }
}

struct GaleriaCivitai: View {
    let estado: EstadoListado
    let cargandoMas: Bool
    /// Con la pestaña «Similares» elegida, el panel de búsqueda ocupa el lugar de la rejilla.
    var mostrarSimilares = false
    var seleccionado: String?
    @FocusState.Binding var focoResultado: String?
    let abrir: (ItemCatalogo) -> Void
    /// Apertura por atajo de teclado: sin animación.
    var abrirInmediato: (ItemCatalogo) -> Void = { _ in }
    /// `AlmacenExplorador.cargarMas` (cursor opaco); aquí solo se decide cuándo.
    let cargarMas: () -> Void
    let abrirEnVentana: (ItemCatalogo) -> Void
    /// ⌘F: enfoca el campo de búsqueda de la galería.
    var enfocarFiltro: () -> Void = {}
    /// Esc: cierra la ficha.
    var cerrarFicha: () -> Void = {}

    @Environment(AlmacenApp.self) private var app
    @Environment(\.desplazadorFocoFilas) private var desplazador
    @State private var idParaRestaurar: String?

    /// Búsqueda de imágenes parecidas sobre el catálogo.
    @State private var similares: BusquedaSimilares?
    @State private var textoSimilares = ""

    @State private var ancho = AnchoDeLista.alMontar("civitai")
    /// Primer índice del último lote recibido y cuándo llegó: solo ese lote se escalona.
    @State private var lote = LoteGaleria()
    /// Cursor ya pedido: varias tarjetas que aparecen a la vez no repiten la página.
    @State private var cursorPedido: String?
    /// Copia viva para el recorrido de capturas (la tarea conserva una copia antigua de la vista).
    @State private var vivo = EstadoVivo()
    /// Tarea de precarga retenida para cancelarla al salir de la galería.
    @State private var tareaPrecarga: Task<Void, Never>?

    private struct EstadoVivo { var ids: [String] = []; var cursor: String?; var cargando = false }
    struct RevisionItems: Equatable {
        let capturado: String?
        let primero: String?
        let cantidad: Int
    }

    private var revisionItems: RevisionItems {
        RevisionItems(capturado: estado.capturado, primero: estado.items.first?.id, cantidad: estado.items.count)
    }

    /// Último lote recibido. Se pone al día al dibujar, antes de crear las tarjetas: después de aparecer ya
    /// no hay nada que escalonar.
    @MainActor
    final class LoteGaleria {
        private(set) var inicio = 0
        /// Orden de lo que se ve, para saber el puesto de cada tarjeta sin buscarla en toda la lista.
        private(set) var ids: [String] = []
        private(set) var llegada = Date.distantPast
        private var vista: RevisionItems?

        func recibir(_ nueva: RevisionItems, ids: @autoclosure () -> [String], ultimaAnimada: String?, ahora: Date = Date()) {
            guard nueva != vista else { return }
            let anterior = vista
            vista = nueva
            self.ids = ids()
            guard nueva.cantidad > 0 else { return }
            if let anterior, anterior.cantidad > 0, anterior.primero == nueva.primero {
                // Más páginas de lo mismo: se escalona lo añadido.
                guard nueva.cantidad > anterior.cantidad else { return }
                inicio = anterior.cantidad
            } else {
                guard GaleriaCivitai.esNueva(capturado: nueva.capturado, ultima: ultimaAnimada) else { return }
                inicio = 0
            }
            llegada = ahora
        }
    }

    private func loteAlDia() -> LoteGaleria {
        lote.recibir(revisionItems, ids: estado.items.map(\.id), ultimaAnimada: Self.ultimaAnimada)
        return lote
    }

    static let anchoMinimoTarjeta: CGFloat = 260
    /// Aparición escalonada: como mucho 8 tarjetas, 30 ms entre cada una.
    static let pasoEscalonado = 0.03
    static let maxEscalonadas = 8
    /// De una a cuatro columnas automáticas.
    static let maximoColumnas = 4
    /// Un lote cuenta como «recién llegado» durante este tiempo.
    static let ventanaLlegada: TimeInterval = 1.5

    /// Columnas para un ancho de contenido: de 1 a 4.
    static func columnas(ancho: CGFloat) -> Int {
        RejillaFilasIguales.columnas(ancho: ancho, minimo: anchoMinimoTarjeta,
                                     espacio: Estilo.espacioTarjeta, maximo: maximoColumnas)
    }

    /// Retraso de entrada: solo las 8 primeras del lote y solo si acaba de llegar.
    static func retraso(indice: Int, inicioLote: Int, llegada: Date, ahora: Date = Date()) -> Double? {
        let posicion = indice - inicioLote
        guard posicion >= 0, posicion < maxEscalonadas,
              ahora.timeIntervalSince(llegada) < ventanaLlegada else { return nil }
        return Double(posicion) * pasoEscalonado
    }

    /// Última respuesta ya animada. Una respuesta nueva del backend (`capturado`
    /// distinto) se escalona al aparecer; volver de la lista o de otra sección, no.
    static var ultimaAnimada: String?

    static func esNueva(capturado: String?, ultima: String?) -> Bool {
        guard let capturado else { return false }
        return capturado != ultima
    }

    /// Desplazamiento infinito: se pide la página siguiente al acercarse al
    /// final del contenido, medido en puntos y no en índice de tarjeta. Así
    /// funciona igual con dos o cuatro columnas y no hace falta que la última
    /// tarjeta llegue a existir para pedir más.
    static func debePedir(distanciaAlFinal: CGFloat, cursor: String?,
                          cargando: Bool, yaPedido: String?) -> Bool {
        guard let cursor, !cargando, cursor != yaPedido else { return false }
        // El último índice visible se queda a 600 pt o menos del final.
        return distanciaAlFinal <= PrecargaMiniaturas.ventanaPuntos
    }

    /// Desplazamiento infinito por índice: se conserva para la captura de memoria
    /// (`--recorrer`) y como respaldo cuando aún no hay geometría medida.
    static func debePedir(indice: Int, total: Int, columnas: Int, cursor: String?,
                          cargando: Bool, yaPedido: String?) -> Bool {
        guard let cursor, !cargando, cursor != yaPedido else { return false }
        return indice >= total - max(2, columnas) * 2
    }

    var body: some View {
        cuerpo
        .task { await recorrerCaptura() }
        .task {
            if similares == nil {
                similares = BusquedaSimilares(cliente: app.cliente, opciones: OpcionesSimilares(ambitos: ["catalogo"]))
            }
            if let store = similares {
#if !BRIDA_SIN_CAPTURAS
                SemillaCapturaSimilares.aplicar(store)
#endif
                if case .texto(let texto) = store.consulta { textoSimilares = texto }
            }
        }
    }

    private func tarjeta(_ item: ItemCatalogo, indice: Int, lote: LoteGaleria) -> some View {
        let interpretes = AtajosGaleria { intencion in
            switch intencion {
            case .abrirFicha, .verMuestra, .planificar:
                idParaRestaurar = item.id
                abrirInmediato(item)
            case .copiar:
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.id, forType: .string)
            case .filtrar:
                enfocarFiltro()
            case .cancelar:
                cerrarFicha()
            case .mover: break
            }
        }
        return FilaIgualable(clave: AnyHashable([item.id, seleccionado == item.id ? "si" : "no",
                                           PresentacionEncaje.etiqueta(item.encaje)])) {
            TarjetaCivitai(
                item: item, elegida: seleccionado == item.id,
                retrasoEntrada: Self.retraso(indice: indice, inicioLote: lote.inicio, llegada: lote.llegada),
                hoverInicial: Self.hoverCaptura == indice,
                videoInicial: Self.videoCaptura == indice,
                focoResultado: $focoResultado,
                abrir: {
                    idParaRestaurar = item.id
                    abrir(item)
                },
                interpretes: interpretes
            )
        }
        .equatable()
        // Geometría compartida con la ficha: fuera de `.equatable()`
        // para que el entorno (ficha abierta) siempre se propague.
        .origenDeFicha(item.id)
        .alCambiarDeDato(item.id, poner: { _ in precargar(indice) }, quitar: { _ in })
        .menuContextualBrida(menuContextual(item: item))
    }

    private var cuerpo: some View {
        let lote = loteAlDia()
        return VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            if let nota = estado.notaBusqueda {
                Text(nota).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if estado.avisoParcial {
                Text(TextosZona02b.texto("zona02b.galeriacivitaiswift.004"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if mostrarSimilares {
                panelSimilaresPestana
            } else {
            FilasRecicladas(estado.items, id: \.id, columnas: Self.columnas(ancho: ancho), espacio: Estilo.espacioTarjeta,
                            espacioColumnas: Estilo.espacioTarjeta,
                            altoEstimado: Self.altoTarjetaEstimado(ancho: ancho, columnas: Self.columnas(ancho: ancho))) { item, indice in
                tarjeta(item, indice: indice, lote: lote)
            }
            .zonaDeMenusBrida()
            .accessibilityElement(children: .contain)
            .accessibilityLabel(TextosZona02b.texto("zona02b.galeriacivitaiswift.005"))
            .rotorDeLista(TextosZona02b.texto("zona02b.galeriacivitaiswift.006")) { EntradaRotorModalidad.desde(estado.items) }
            }
            pie
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            ancho = $0
            AnchoDeLista.anotar($0, de: "civitai")
        }
        // Desplazamiento infinito medido en puntos. A 600 pt del final se pide
        // la página siguiente una sola vez por cursor; con el cursor ya pedido
        // no se repite. El respaldo por índice sigue en `precargar`.
        .onScrollGeometryChange(for: CGFloat.self) { geometria in
            max(0, geometria.contentSize.height - geometria.containerSize.height
                - geometria.contentOffset.y)
        } action: { _, distancia in
            let cursor = estado.cursor
            guard Self.debePedir(distanciaAlFinal: distancia, cursor: cursor,
                                 cargando: cargandoMas, yaPedido: cursorPedido) else { return }
            cursorPedido = cursor
            cargarMas()
        }
        .onChange(of: revisionItems, initial: true) { _, _ in
            vivo.ids = estado.items.map(\.id)
            Self.ultimaAnimada = estado.capturado
        }
        .onChange(of: estado.cursor) { _, _ in cursorPedido = nil }
        .onChange(of: estado.cursor, initial: true) { _, cursor in vivo.cursor = cursor }
        .onChange(of: cargandoMas, initial: true) { _, cargando in vivo.cargando = cargando }
        .onChange(of: seleccionado) { anterior, nuevo in
            guard anterior != nil, nuevo == nil, let id = idParaRestaurar else { return }
            Task { @MainActor in
                await Task.yield()
                focoResultado = id
                idParaRestaurar = nil
            }
        }
        // Cada imagen cancela su vuelo al salir; la precarga también se cancela
        // para no dejar hasta seis vuelos vivos al cambiar de sección.
        .onDisappear { tareaPrecarga?.cancel(); tareaPrecarga = nil }
    }

    private func precargar(_ indice: Int) {
        // Precarga acotada con la caché existente: la ventana cubre 600 pt por
        // delante de la fila visible y nunca más de `maximo` tarjetas, con LRU
        // de 64 MiB.
        let columnas = Self.columnas(ancho: ancho)
        let alto = Self.altoTarjetaEstimado(ancho: ancho, columnas: columnas)
        let limite = PrecargaMiniaturas.tarjetasEnVentana(altoTarjeta: alto, columnas: columnas)
        let miniature = PrecargaMiniaturas.seleccionar(
            estado.items, desde: indice, limite: limite,
            miniatura: { PoliticaImagenes.miniatura($0.imagenPrevia) })
        if !miniature.isEmpty {
            // Cancelar la anterior antes de lanzar otra y retener el vuelo; al
            // salir de pantalla se corta para no gastar en reposo.
            tareaPrecarga?.cancel()
            tareaPrecarga = Task { await PrecargaMiniaturas.calentar(miniature) }
        }
        guard Self.debePedir(indice: indice, total: estado.items.count, columnas: columnas,
                             cursor: estado.cursor, cargando: cargandoMas, yaPedido: cursorPedido) else { return }
        cursorPedido = estado.cursor
        cargarMas()
    }

    /// Alto de una tarjeta con la geometría conocida: portada 4:3 más el pie
    /// reservado (nombre en dos líneas, tipo, comunidad y tamaño). Solo se usa
    /// para dimensionar la ventana de precarga, nunca para pintar.
    static func altoTarjetaEstimado(ancho: CGFloat, columnas: Int) -> CGFloat {
        let columna = RejillaFilasIguales.anchoColumna(
            ancho: ancho, columnas: max(1, columnas), espacio: Estilo.espacioTarjeta)
        return columna * 3 / 4 + 96
    }

    /// Búsqueda secundaria por descripción, plegada: no ocupa el sitio de los
    /// resultados ni separa el aviso de descartes de su recuento. Nace abierta
    /// solo si ya hay una consulta (o una captura la siembra).
    /// Pestaña «Similares»: búsqueda por descripción sin bloque fijo encima de las previews.
    @ViewBuilder
    private var panelSimilaresPestana: some View {
        if let store = similares {
            PanelSimilares(
                store: store,
                texto: $textoSimilares,
                mostrarCabecera: false,
                tarjetaDe: tarjetaDeResultados,
                seleccionar: seleccionarResultado)
        } else {
            HStack(alignment: .center, spacing: Estilo.espacioControl) {
                IconoPixel(.error).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
                Text(TextosZona02b.texto("zona02b.galeriacivitaiswift.007"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            }
            .padding(.vertical, Estilo.espacioGrupo)
        }
    }

    static func similaresAbiertos(_ store: BusquedaSimilares) -> Bool {
#if BRIDA_SIN_CAPTURAS
        store.consulta != nil
#else
        SemillaCapturaSimilares.modo != nil || store.consulta != nil
#endif
    }

    @ViewBuilder
    private var pie: some View {
        if cargandoMas {
            EstadoCargando(seccion: TextosZona02b.texto("zona02b.galeriacivitaiswift.008"), forma: .lineas)
        } else if PaginacionCivitai.agotado(visibles: estado.items.count, cursor: estado.cursor,
                                            paginasPedidas: estado.paginasVacias) {
            // El filtro aplicado (texto local o modalidad en la consulta)
            // consumió el margen de páginas y no hay un solo modelo que pase.
            // Se explica sin culpar al proveedor.
            EstadoSinDatos(
                titulo: TextosZona02b.texto("zona02b.galeriacivitaiswift.009"),
                causa: PaginacionCivitai.mensajeAgotado(paginas: estado.paginasVacias,
                                                        consulta: estado.consulta),
                esError: false)
        } else if estado.cursor == nil, !estado.items.isEmpty {
            Text(TextosZona02b.texto("zona02b.galeriacivitaiswift.010"))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
        } else if estado.cursor != nil {
            Button {
                cursorPedido = estado.cursor
                cargarMas()
            } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.masResultados)
                    Text(TextosZona02b.texto("zona02b.galeriacivitaiswift.011"))
                }
            }
            .accessibilityLabel(TextosZona02b.texto("zona02b.galeriacivitaiswift.012"))
        }
    }

    /// Clave de catálogo → tarjeta traducida; `nil` si no hay tarjeta visible.
    private func buscarItem(clave: String) -> ItemCatalogo? {
        estado.items.first { item in
            guard let url = PoliticaImagenes.url(item.imagenPrevia) else { return false }
            return CacheDiscoImagenes.nombre(url) == clave
        }
    }

    /// Tarjeta de un resultado: imagen de la caché local, nombre de la pieza
    /// (o "Clave de catálogo" si la clave no corresponde a una tarjeta visible).
    private var tarjetaDeResultados: (FilaSimilares) -> AnyView {
        { fila in
            let item = fila.clave.flatMap(buscarItem)
            let nombre = item?.nombre ?? TextosZona02b.texto("zona02b.galeriacivitaiswift.013")
            let similitud = FormatoNumeros.decimal(fila.similitud, fraccion: 2...2)
            return AnyView(
                TarjetaSimilares(nombre: nombre, similitud: similitud,
                                 descripcion: TextosZona02b.texto("zona02b.galeriacivitaiswift.014", [String(describing: (similitud))]),
                                 imagen: AnyView(
                                     ImagenLocalCache(ruta: fila.ruta, lado: 512, descripcion: nombre)))
            )
        }
    }

    /// Tap en un resultado: la ficha de la pieza traducida se abre.
    private var seleccionarResultado: (FilaSimilares) -> Void {
        { fila in
            guard let clave = fila.clave, let item = buscarItem(clave: clave) else { return }
            abrir(item)
        }
    }

    /// Menú contextual por tarjeta: «Buscar similares» solo cuando la imagen
    /// previa permite derivar la clave de catálogo.
    private func menuContextual(item: ItemCatalogo) -> [AccionMenuBrida] {
        var acciones: [AccionMenuBrida] = []
        if let url = PoliticaImagenes.url(item.imagenPrevia) {
            let clave = CacheDiscoImagenes.nombre(url)
            acciones.append(AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.galeriacivitaiswift.015")) {
                similares?.buscar(consulta: .clave(clave))
            })
        }
        acciones.append(AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.galeriacivitaiswift.016")) { abrirEnVentana(item) })
        return acciones
    }

    // MARK: - Solo capturas

    /// `--hover=<índice>` deja una tarjeta en estado de hover sin mover el puntero.
    static var hoverCaptura: Int? {
        guard ArgumentosCaptura.esCaptura else { return nil }
        return ArgumentosCaptura.valor("hover").flatMap(Int.init)
    }

    /// `--video=<índice>` reproduce el vídeo de esa tarjeta sin mover el puntero.
    static var videoCaptura: Int? {
        guard ArgumentosCaptura.esCaptura else { return nil }
        return ArgumentosCaptura.valor("video").flatMap(Int.init)
    }

    /// `--recorrer=<n>` desplaza la rejilla hasta el final, como la rueda, hasta
    /// tener n páginas cargadas, y vuelve arriba: sirve para medir memoria sin
    /// mover el puntero ni enviar eventos al sistema.
    private func recorrerCaptura() async {
        guard ArgumentosCaptura.esCaptura,
              let paginas = ArgumentosCaptura.valor("recorrer").flatMap(Int.init), paginas > 1 else { return }
        var indice = 0
        for _ in 0..<1200 {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let ids = vivo.ids
            guard !ids.isEmpty else { continue }
            let objetivo = ids.count >= paginas * 29 || vivo.cursor == nil
            if indice >= ids.count - 1 {
                if objetivo, !vivo.cargando { break }
                continue
            }
            // Con las páginas pedidas ya cargadas se recorre hasta el final sin pedir más.
            indice = min(indice + Self.columnas(ancho: ancho), ids.count - 1)
            if objetivo, indice >= ids.count - 1 { break }
            desplazador?.desplazar(ids[indice], a: .bottom)
        }
        try? await Task.sleep(for: .seconds(2))
        if let primero = vivo.ids.first { desplazador?.desplazar(primero, a: .top) }
        FileHandle.standardError.write(Data("recorrido: \(vivo.ids.count) modelos\n".utf8))
    }
}

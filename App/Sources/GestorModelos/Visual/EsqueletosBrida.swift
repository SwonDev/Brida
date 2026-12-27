//
//  EsqueletosBrida.swift — esqueletos con la geometría final
//
//  Mientras llega el contenido se dibujan huecos con las medidas de lo que va a ocupar su sitio: las mismas cajas, las
//  mismas columnas (la especificación de la tabla real) y la misma función de rejilla. Nada cambia de sitio al llegar
//  los datos: por eso el texto de la carga flota encima y no ocupa una línea. Nunca hay un girador genérico.
//
//  Movimiento: una pulsación suave de opacidad solo mientras carga (`activo`), con la duración de los tokens de
//  `MovimientoBrida`. Con Reducir movimiento queda estático. No pasa por `MovimientoBrida.animar`: un bucle nunca
//  «termina» y dejaría el contador de movimiento por encima de cero; aquí la vida de la animación es la de la vista.
//

import Foundation
import GestorModelosCore
import SwiftUI

/// Forma del contenido que el esqueleto sustituye.
enum FormaEsqueleto: Equatable, Sendable {
    /// Párrafo genérico: hojas, fichas y cargas secundarias.
    case lineas
    /// Lista de Inventario: el resumen de lo que está en marcha y la tabla.
    case inventario
    /// Rejilla de tarjetas del Inventario.
    case inventarioRejilla
    /// Lista de Recomendados: el destacado y la tabla.
    case recomendados
    /// Rejilla de tarjetas de Recomendados (forma por omisión de la sección).
    case recomendadosRejilla
    /// Rejilla de miniaturas de la Galería.
    case galeriaRejilla
    /// Rejilla de tarjetas de Civitai: muestra 4:3, qué es y acción.
    case civitai
    /// Hugging Face: el recomendado y la lista de resultados.
    case catalogo
    /// Rejilla de tarjetas con imagen de Favoritos y catálogos.
    case rejillaTarjetas
    /// Lista con icono, dos líneas y metadatos a la derecha (Actividad, Motores, Programas…).
    case listaFilas
    /// Tabla de guardados de X: cabecera y filas con Autor, Texto, Hilo, Guardado y Acción.
    case listaX
    /// Inicio: el modelo listo, «Tu Mac» y los demás modelos.
    case inicio
    /// Uso: las tres cifras del rango, cuándo y qué modelos.
    case uso
    /// Almacenamiento: lo que queda libre y su barra.
    case almacenamiento
    /// Descargas: «En curso» y la tabla de lo terminado, con sus rótulos.
    case descargas
    /// Campos etiquetados en dos paneles (Estudio, Ajustes, Asistente).
    case formulario
    /// Tabla con cabecera y filas dentro de un panel (Motores, Cuentas). Las
    /// columnas llegan con el ancho medido (`EsqueletoBrida.columnas`); sin
    /// ellas esta forma cae en la lista genérica.
    case tablaColumnas
    /// La misma tabla, suelta en la sección (Perfiles).
    case tablaSuelta

    /// Geometría final de cada sección principal: la misma silueta que su
    /// contenido listo (rejilla, lista, paneles o formulario). Es la fuente
    /// única que usan la matriz y las cargas reales.
    static func deSeccion(
        _ id: String,
        modoInventario: ModoVistaBrida = .lista,
        modoRecomendados: ModoVistaBrida = .rejilla
    ) -> FormaEsqueleto {
        switch id {
        case "inicio": .inicio
        case "uso": .uso
        case "almacenamiento": .almacenamiento
        case "inventario": modoInventario == .lista ? .inventario : .inventarioRejilla
        case "recomendados": modoRecomendados == .lista ? .recomendados : .recomendadosRejilla
        case "galeria": .galeriaRejilla
        case "civitai": .civitai
        case "hf": .catalogo
        case "favoritos": .rejillaTarjetas
        case "estudio", "asistente", "ajustes", "proyectos", "trabajar": .formulario
        case "cuentas": .tablaColumnas
        case "descargas": .descargas
        case "perfiles": .tablaSuelta
        case "motores", "harnesses", "actividad", "semantica": .listaFilas
        case "x": .listaX
        default: .lineas
        }
    }

    /// Geometría de una celda concreta de la matriz: la de su sección con la lista o la rejilla que toque.
    static func deCeldaS76(_ celda: CeldaMatriz,
                           modoInventario: ModoVistaBrida = .lista,
                           modoRecomendados: ModoVistaBrida = .rejilla) -> FormaEsqueleto {
        deSeccion(celda.seccionId,
                  modoInventario: modoInventario,
                  modoRecomendados: modoRecomendados)
    }
}

/// Columnas de un esqueleto de tabla.
enum ColumnasEsqueleto {
    /// Columnas del esqueleto derivadas de la especificación real de la tabla:
    /// conservan clave, título, ancho y alineación. La clave pasa a texto para que
    /// el esqueleto no dependa del tipo de la vista; nada más se reescribe.
    static func desde<Origen>(_ columnas: [ColumnaTabla<Origen>]) -> [ColumnaTabla<String>] {
        columnas.map {
            ColumnaTabla<String>("\($0.clave)", $0.titulo, ancho: $0.ancho, alineacion: $0.alineacion)
        }
    }
}

// MARK: - Pulsación

enum PulsoEsqueleto {
    /// Opacidad en los dos extremos de la pulsación.
    static let opacidadAlta = 1.0
    static let opacidadBaja = 0.6
    /// Duración de cada sentido: cuatro veces el token «entrada», lenta y suave.
    static var semiciclo: Double { MovimientoBrida.Token.entrada.duracion * 4 }

    /// Solo late mientras carga y si el usuario no pidió menos movimiento.
    static func late(activo: Bool, reducirMovimiento: Bool) -> Bool { activo && !reducirMovimiento }
}

private struct PulsoEsqueletoModificador: ViewModifier {
    let activo: Bool
    @Environment(\.reducirMovimientoBrida) private var reducir
    @State private var bajo = false

    func body(content: Content) -> some View {
        if PulsoEsqueleto.late(activo: activo, reducirMovimiento: reducir) {
            // La animación vale solo para la opacidad. Con `phaseAnimator`, o con un `repeatForever` sobre la vista, entraba
            // también la colocación: el primer reparto llega tarde, y los bloques volaban de una tarjeta a otra.
            content
                .animation(MovimientoBrida.pulso(semiciclo: PulsoEsqueleto.semiciclo)) {
                    $0.opacity(bajo ? PulsoEsqueleto.opacidadBaja : PulsoEsqueleto.opacidadAlta)
                }
                .onAppear { bajo = true }
        } else {
            content
        }
    }
}

extension View {
    /// Pulsación suave de opacidad mientras `activo`; estático si no.
    func pulsoEsqueleto(activo: Bool = true) -> some View {
        modifier(PulsoEsqueletoModificador(activo: activo))
    }
}

// MARK: - Piezas

/// Pulsación de los huecos: `EsqueletoBrida` la activa mientras carga.
private struct PulsoHuecosEsqueletoKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var pulsoHuecosEsqueleto: Bool {
        get { self[PulsoHuecosEsqueletoKey.self] }
        set { self[PulsoHuecosEsqueletoKey.self] = newValue }
    }
}

/// Hueco de texto o de imagen: una mancha con la esquina del estilo y sin contorno. El borde es de los controles, y un
/// hueco con él parece una casilla que se puede pulsar. Va con la tinta del texto diluida: se ve igual sobre una
/// superficie opaca que a través del cristal. Que se está cargando lo dice el texto.
private struct HuecoEsqueleto: View {
    var ancho: CGFloat?
    var alto: CGFloat = 12
    var pieza: PiezaForma?
    @Environment(\.pulsoHuecosEsqueleto) private var pulsa
    @Environment(\.colorScheme) private var esquema

    /// Peso de la tinta: en oscuro, una mancha clara necesita algo más para notarse lo mismo.
    static func tinta(oscuro: Bool) -> Double { oscuro ? 0.15 : 0.12 }

    var body: some View {
        // Un renglón se redondea como una barra; un botón, como un botón; una imagen, como lo que va a ocupar su sitio.
        Estilo.forma(pieza ?? (alto < 20 ? .medidor : .control))
            .fill(Estilo.texto.opacity(Self.tinta(oscuro: esquema == .dark)))
            .pulsoEsqueleto(activo: pulsa)
            .frame(width: ancho, height: alto)
            // Un hueco ocupa el sitio de un texto: en una fila de tabla se alinea como él.
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + Estilo.mediaMayuscula }
    }
}

// MARK: - Esqueleto

private extension View {
    /// El esqueleto ocupa el hueco que le dan y lo que no cabe se recorta. Sin esto impone la altura de sus filas y, en una
    /// ventana baja, empuja hacia fuera la barra superior.
    func sinDesbordar(anchoMaximo: CGFloat = .infinity) -> some View {
        ScrollView {
            frame(maxWidth: anchoMaximo, alignment: .topLeading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollDisabled(true)
        .barrasBrida()
    }

    /// Caja del estilo con el margen de un panel.
    func cajaEsqueleto(minAlto: CGFloat? = nil) -> some View {
        margenCaja(Estilo.espacioTarjeta)
            .frame(maxWidth: .infinity, minHeight: minAlto, alignment: .topLeading)
            .cajaBrida()
    }
}

/// Esqueleto de una carga. El texto de estado va siempre escrito además de las
/// barras: el estado no depende de ver un color.
struct EsqueletoBrida: View {
    let forma: FormaEsqueleto
    let seccion: String
    var activo = true
    /// Especificación de columnas de la tabla real para el ancho medido: es la misma lista que pinta la tabla, no una
    /// paralela.
    var columnas: ((CGFloat) -> [ColumnaTabla<String>])? = nil
    @State private var ancho: CGFloat = 900

    var body: some View {
        Group {
            if forma == .lineas {
                lineas
            } else {
                silueta.overlay(alignment: .top) { leyendaFlotante }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
        .environment(\.pulsoHuecosEsqueleto, activo)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TextosZona02d.t("esqueleto.cargando", "\(seccion)"))
    }

    @ViewBuilder
    private var silueta: some View {
        switch forma {
        case .lineas: EmptyView()
        case .inventario: resumenYTabla
        case .inventarioRejilla: rejillaInventario
        case .recomendados: destacadoYTabla
        case .recomendadosRejilla: rejillaRecomendados
        case .galeriaRejilla: rejillaGaleria
        case .civitai: rejillaCivitai
        case .catalogo: catalogo
        case .rejillaTarjetas: rejillaTarjetas
        case .listaFilas: listaFilas.sinDesbordar()
        case .listaX: listaX
        case .inicio: inicio
        case .uso: uso
        case .almacenamiento: almacenamiento
        case .descargas: descargas
        case .formulario: formulario
        case .tablaColumnas: tablaColumnas
        case .tablaSuelta: tabla(filas: 8).sinDesbordar()
        }
    }

    /// El estado de carga va escrito además de las barras: no depende de ver un color.
    private var textoLeyenda: String { TextosZona02d.t("esqueleto.leyendo", "\(seccion)") }

    private var leyenda: some View {
        Text(textoLeyenda)
            .font(Estilo.mono(12)).foregroundStyle(Estilo.textoSecundario)
            .lineLimit(1).fixedSize()
    }

    /// Encima de la silueta, sin ocupar una línea: al irse no sube nada.
    private var leyendaFlotante: some View {
        Text(textoLeyenda)
            .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, Estilo.espacioTarjeta)
            .frame(height: Estilo.altoCampoBusqueda)
            .background(Estilo.superficieOpaca, in: Estilo.forma(.control))
            .overlay { Estilo.forma(.control).strokeBorder(Estilo.lineaFuerte, lineWidth: 1) }
            // Por debajo de la cabecera de una tabla, que ya se puede leer. La caja del disco es baja: en su centro.
            .padding(.top, forma == .almacenamiento ? 44 : 208)
    }

    // MARK: Genérico

    private var lineas: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            leyenda
            HuecoEsqueleto(alto: 12)
            HuecoEsqueleto(alto: 12).padding(.trailing, 96)
            HuecoEsqueleto(alto: 12).padding(.trailing, 240)
        }
        .frame(maxWidth: 560, alignment: .leading)
        .padding(.vertical, Estilo.espacioSeccion)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// Dos renglones de texto, el segundo más flojo, con un largo distinto en cada fila.
    private func renglones(_ indice: Int, primero: CGFloat = 13, segundo: CGFloat = 10) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HuecoEsqueleto(ancho: 150 + CGFloat((indice * 37) % 90), alto: primero)
            HuecoEsqueleto(ancho: 96 + CGFloat((indice * 53) % 110), alto: segundo)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Filas con las reglas y el aire de `ListaBrida`, en el plano de lectura que ella lleva.
    private func lista<Fila: View>(_ cantidad: Int, @ViewBuilder fila: @escaping (Int) -> Fila) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<cantidad, id: \.self) { indice in
                fila(indice)
                    .padding(.vertical, Estilo.espacioControl + 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if indice < cantidad - 1 { ReglaBrida() }
            }
        }
        .planoDeLectura()
    }

    // MARK: Tablas

    /// La tabla real sin sus datos: misma especificación de columnas, así que los anchos, la alineación y el aire no
    /// pueden separarse de los que tendrá cargada.
    @ViewBuilder
    private func tabla(filas: Int, icono: CGFloat = 0) -> some View {
        if let columnas {
            let especificacion = columnas(ancho)
            VStack(alignment: .leading, spacing: 0) {
                FilaTablaBrida(tabla: "esqueleto", columnas: especificacion, esCabecera: true) { columna in
                    // El rótulo de una columna ya se sabe: se escribe.
                    EtiquetaBrida(columna.titulo)
                }
                ForEach(0..<filas, id: \.self) { indice in
                    ReglaBrida()
                    FilaTablaBrida(tabla: "esqueleto", columnas: especificacion) { columna in
                        celda(columna, primera: columna.clave == especificacion.first?.clave, indice: indice, icono: icono)
                    }
                }
            }
            .planoDeLectura()
        } else {
            listaFilas
        }
    }

    /// Hueco de una celda: en la primera, el icono y dos renglones; en las demás, una cifra o un estado que cabe en
    /// el ancho mínimo de su columna.
    @ViewBuilder
    private func celda(_ columna: ColumnaTabla<String>, primera: Bool, indice: Int, icono: CGFloat) -> some View {
        if primera {
            HStack(spacing: Estilo.espacioGrupo) {
                if icono > 0 { HuecoEsqueleto(ancho: icono, alto: icono) }
                renglones(indice)
            }
            .alignmentGuide(.firstTextBaseline) { $0[.top] + 13 / 2 + Estilo.mediaMayuscula }
        } else {
            let sitio = Self.anchoMinimoColumna(columna)
            HuecoEsqueleto(ancho: min(sitio, 44 + CGFloat((indice * 23) % 28)), alto: 11)
        }
    }

    /// Ancho que la columna ocupa como mínimo: el fijo, o el mínimo de la flexible.
    private static func anchoMinimoColumna(_ columna: ColumnaTabla<String>) -> CGFloat {
        switch columna.ancho {
        case let .fijo(valor): valor
        case let .flexible(minimo, _): minimo
        }
    }

    /// La tabla dentro de su panel. El título del panel lleva el estado escrito: durante la carga no hay recuento.
    @ViewBuilder
    private var tablaColumnas: some View {
        if columnas != nil {
            PanelBrida(titulo: textoLeyenda) { tabla(filas: 10, icono: 18) }
        } else {
            listaFilas.sinDesbordar()
        }
    }

    // MARK: Inventario y Recomendados

    /// «2 cargados», su barra y las etiquetas de cada uno.
    private var resumen: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack {
                HuecoEsqueleto(ancho: 112, alto: 16)
                Spacer(minLength: 0)
                HuecoEsqueleto(ancho: 96, alto: 16)
            }
            HuecoEsqueleto(alto: 4)
            HStack(spacing: Estilo.espacioControl) {
                HuecoEsqueleto(ancho: 190, alto: 20, pieza: .insignia)
                HuecoEsqueleto(ancho: 140, alto: 20, pieza: .insignia)
            }
            HuecoEsqueleto(ancho: 320, alto: 11)
        }
        .cajaEsqueleto()
    }

    private var resumenYTabla: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            resumen
            tabla(filas: 7, icono: 28)
        }
        .sinDesbordar()
    }

    /// El recomendado para este Mac: quién es, por qué y su botón.
    private var destacado: some View {
        HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
            HuecoEsqueleto(ancho: 32, alto: 32)
            VStack(alignment: .leading, spacing: 9) {
                HuecoEsqueleto(ancho: 150, alto: 17)
                HuecoEsqueleto(ancho: 250, alto: 13)
                HuecoEsqueleto(alto: 11).frame(maxWidth: 480)
                HuecoEsqueleto(alto: 11).frame(maxWidth: 400)
                HuecoEsqueleto(ancho: 160, alto: 10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: Estilo.espacioControl) {
                HuecoEsqueleto(ancho: 56, alto: 12)
                HuecoEsqueleto(ancho: 88, alto: Estilo.altoControl)
            }
        }
        .cajaEsqueleto(minAlto: 172)
    }

    private var destacadoYTabla: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
            destacado
            tabla(filas: 6)
        }
        .sinDesbordar()
    }

    private func columnasGrid(_ cantidad: Int) -> [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: Estilo.espacioTarjeta, alignment: .topLeading),
              count: max(1, cantidad))
    }

    private func rejilla<Tarjeta: View>(minimo: CGFloat, cantidad: Int, @ViewBuilder tarjeta: @escaping (Int) -> Tarjeta) -> some View {
        let columnas = RejillaFilasIguales.columnas(ancho: max(ancho, minimo), minimo: minimo,
                                                    espacio: Estilo.espacioTarjeta, maximo: 4)
        return LazyVGrid(columns: columnasGrid(columnas), alignment: .leading, spacing: Estilo.espacioTarjeta) {
            ForEach(0..<cantidad, id: \.self) { tarjeta($0) }
        }
    }

    /// Rejilla de tarjetas del Inventario: identidad, medidores y acciones.
    private var rejillaInventario: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            resumen
            rejilla(minimo: 300, cantidad: 8) { tarjetaModelo($0, alto: 264) }
        }
        .sinDesbordar()
    }

    /// Rejilla de candidatos de Recomendados.
    private var rejillaRecomendados: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
            destacado
            rejilla(minimo: 300, cantidad: 6) { tarjetaModelo($0, alto: 204) }
        }
        .sinDesbordar()
    }

    private func tarjetaModelo(_ indice: Int, alto: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(spacing: Estilo.espacioGrupo) {
                HuecoEsqueleto(ancho: 28, alto: 28)
                HuecoEsqueleto(ancho: 130 + CGFloat((indice * 29) % 60), alto: 14)
            }
            HuecoEsqueleto(ancho: 180, alto: 11)
            HuecoEsqueleto(ancho: 140, alto: 11)
            Spacer(minLength: 0)
            ReglaBrida()
            HStack {
                HuecoEsqueleto(ancho: 64, alto: 12)
                Spacer(minLength: 0)
                HuecoEsqueleto(ancho: 52, alto: 11)
            }
            HStack {
                Spacer(minLength: 0)
                HuecoEsqueleto(ancho: 84, alto: Estilo.altoControl)
            }
        }
        .cajaEsqueleto(minAlto: alto)
    }

    // MARK: Galería, Civitai y Hugging Face

    /// La misma rejilla que la Galería: columnas de 210 a 300, imagen 4:3 y dos renglones.
    private var rejillaGaleria: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 210, maximum: 300), spacing: Estilo.espacioTarjeta)],
                  alignment: .leading, spacing: Estilo.espacioTarjeta) {
            ForEach(0..<12, id: \.self) { indice in
                tarjetaConMuestra {
                    HuecoEsqueleto(ancho: 88 + CGFloat((indice * 17) % 40), alto: 11)
                    HuecoEsqueleto(ancho: 132, alto: 10)
                }
            }
        }
        .sinDesbordar()
    }

    private var rejillaCivitai: some View {
        LazyVGrid(columns: columnasGrid(GaleriaCivitai.columnas(ancho: ancho)), alignment: .leading,
                  spacing: Estilo.espacioTarjeta) {
            ForEach(0..<8, id: \.self) { indice in
                tarjetaConMuestra {
                    HuecoEsqueleto(ancho: 120 + CGFloat((indice * 31) % 80), alto: 13)
                    HuecoEsqueleto(ancho: 170, alto: 11).padding(.top, Estilo.espacioControl)
                    HStack {
                        HuecoEsqueleto(ancho: 72, alto: 11)
                        Spacer(minLength: 0)
                        HuecoEsqueleto(ancho: 80, alto: 11)
                    }
                    .padding(.top, Estilo.espacioGrupo)
                    HStack {
                        HuecoEsqueleto(ancho: 64, alto: 11)
                        Spacer(minLength: 0)
                        HuecoEsqueleto(ancho: 84, alto: Estilo.altoControl)
                    }
                }
            }
        }
        .sinDesbordar()
    }

    private func tarjetaConMuestra<Datos: View>(@ViewBuilder datos: () -> Datos) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(Estilo.texto.opacity(0.07))
                .aspectRatio(4 / 3, contentMode: .fit)
                .overlay(alignment: .bottom) { ReglaBrida() }
            VStack(alignment: .leading, spacing: Estilo.espacioControl) { datos() }
                .padding(Estilo.espacioControl)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .clipShape(Estilo.forma(.panel))
        .cajaBrida(foto: true)
    }

    private var catalogo: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
            destacado
            lista(8) { indice in
                HStack(spacing: Estilo.espacioGrupo) {
                    HuecoEsqueleto(ancho: 32, alto: 32)
                    renglones(indice)
                    HuecoEsqueleto(ancho: Estilo.altoControl, alto: Estilo.altoControl)
                    HuecoEsqueleto(ancho: 56, alto: 11).frame(width: EncajeVista.anchoColumna, alignment: .trailing)
                    HuecoEsqueleto(ancho: 88, alto: Estilo.altoControl)
                }
            }
        }
        .sinDesbordar()
    }

    /// Rejilla de tarjetas con imagen de Favoritos y catálogos.
    private var rejillaTarjetas: some View {
        rejilla(minimo: 300, cantidad: 6) { indice in
            tarjetaConMuestra {
                HuecoEsqueleto(ancho: 130 + CGFloat((indice * 29) % 60), alto: 13)
                HuecoEsqueleto(ancho: 84, alto: 10)
                HuecoEsqueleto(ancho: 72, alto: Estilo.altoControl)
            }
        }
        .sinDesbordar()
    }

    // MARK: Listas

    /// Lista con icono, dos líneas y metadatos a la derecha.
    private var listaFilas: some View {
        lista(10) { indice in
            HStack(spacing: Estilo.espacioGrupo) {
                HuecoEsqueleto(ancho: 24, alto: 24)
                renglones(indice)
                HuecoEsqueleto(ancho: 64, alto: 11)
                HuecoEsqueleto(ancho: 76, alto: Estilo.altoControl)
            }
        }
    }

    // X (VistaXGuardados): un tema y sus filas, con las medidas de la lista real.
    private var listaX: some View {
        VStack(alignment: .leading, spacing: 0) {
            HuecoEsqueleto(ancho: 96, alto: 16)
                .padding(.bottom, Estilo.espacioControl)
            lista(6) { indice in
                HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
                    HuecoEsqueleto(ancho: MedidasListaX.miniatura.width, alto: MedidasListaX.miniatura.height)
                    renglones(indice)
                    HuecoEsqueleto(ancho: 64, alto: Estilo.altoControl).frame(width: MedidasListaX.lateral, alignment: .trailing)
                }
            }
        }
        .padding(.top, Estilo.espacioSeccion)
        .sinDesbordar(anchoMaximo: MedidasListaX.ancho)
    }

    // MARK: Paneles

    /// Inicio: el modelo listo con sus botones, «Tu Mac» en tres columnas y los demás modelos.
    private var inicio: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                HStack(spacing: Estilo.espacioTarjeta) {
                    HuecoEsqueleto(ancho: 56, alto: 56)
                    VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                        HuecoEsqueleto(alto: 24).frame(maxWidth: 400)
                        HuecoEsqueleto(alto: 12).frame(maxWidth: 300)
                    }
                }
                .frame(minHeight: 72)
                HStack(spacing: Estilo.espacioControl) {
                    ForEach([80, 128, 88] as [CGFloat], id: \.self) { HuecoEsqueleto(ancho: $0, alto: Estilo.altoControl) }
                }
            }
            .cajaEsqueleto(minAlto: 154)
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                HuecoEsqueleto(ancho: 48, alto: 14)
                RejillaFilasIguales(minimo: 200, espacio: Estilo.espacioSeccion, maximoColumnas: 3) {
                    ForEach(0..<3, id: \.self) { indice in
                        VStack(alignment: .leading, spacing: 10) {
                            HuecoEsqueleto(ancho: 44, alto: 10)
                            HuecoEsqueleto(ancho: 96, alto: 19)
                            if indice < 2 { HuecoEsqueleto(alto: 4) }
                            HuecoEsqueleto(ancho: 88, alto: 10)
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
            }
            .cajaEsqueleto(minAlto: 143)
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                HStack {
                    HuecoEsqueleto(ancho: 92, alto: 14)
                    Spacer(minLength: 0)
                    HuecoEsqueleto(ancho: 76, alto: Estilo.altoControl)
                }
                VStack(spacing: 0) {
                    ForEach(0..<5, id: \.self) { indice in
                        if indice > 0 { ReglaBrida() }
                        HStack(spacing: Estilo.espacioGrupo) {
                            HuecoEsqueleto(ancho: 28, alto: 28)
                            renglones(indice)
                            HuecoEsqueleto(ancho: 64, alto: 12)
                        }
                        .frame(height: 49)
                    }
                }
            }
            .cajaEsqueleto()
        }
        .sinDesbordar()
    }

    /// Uso: las tres cifras del rango; al lado, cuándo y qué modelos.
    private var uso: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                HuecoEsqueleto(ancho: 190, alto: 14)
                RejillaFilasIguales(minimo: 170, espacio: Estilo.espacioTarjeta, maximoColumnas: 3) {
                    ForEach(0..<3, id: \.self) { indice in
                        VStack(alignment: .leading, spacing: 13) {
                            HuecoEsqueleto(ancho: 56 + CGFloat(indice * 20), alto: 10)
                            HuecoEsqueleto(ancho: 110, alto: 24)
                            HuecoEsqueleto(alto: 10).frame(maxWidth: 240)
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
                HuecoEsqueleto(ancho: 92, alto: 13)
            }
            .cajaEsqueleto(minAlto: 172)
            RejillaFilasIguales(minimo: 420, espacio: Estilo.espacioTarjeta, maximoColumnas: 2) {
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    HuecoEsqueleto(ancho: 56, alto: 14)
                    VStack(spacing: 2) {
                        ForEach(0..<7, id: \.self) { _ in
                            HStack(spacing: Estilo.espacioControl) {
                                HuecoEsqueleto(ancho: 38, alto: 10)
                                HuecoEsqueleto(alto: 24)
                            }
                        }
                    }
                    HuecoEsqueleto(ancho: 150, alto: 10)
                }
                .cajaEsqueleto(minAlto: 289)
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    HuecoEsqueleto(ancho: 88, alto: 14)
                    ForEach(0..<3, id: \.self) { indice in
                        HStack(spacing: Estilo.espacioGrupo) {
                            HuecoEsqueleto(ancho: 24, alto: 24)
                            VStack(alignment: .leading, spacing: 7) {
                                HStack {
                                    HuecoEsqueleto(ancho: 110 + CGFloat((indice * 43) % 80), alto: 12)
                                    Spacer(minLength: 0)
                                    HuecoEsqueleto(ancho: 48, alto: 12)
                                }
                                HuecoEsqueleto(alto: 4)
                                HuecoEsqueleto(ancho: 52, alto: 10)
                            }
                        }
                    }
                }
                .cajaEsqueleto(minAlto: 289)
            }
        }
        .sinDesbordar()
    }

    /// Almacenamiento: lo que queda libre y su barra. Lo de debajo tiene cada uno su propia carga.
    private var almacenamiento: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            HuecoEsqueleto(ancho: 152, alto: 14)
            HuecoEsqueleto(ancho: 220, alto: 22)
            HuecoEsqueleto(alto: 7)
        }
        .cajaEsqueleto(minAlto: 118)
        .sinDesbordar()
    }

    /// Descargas: «En curso», casi siempre una frase, y la tabla de lo terminado, cada una con su rótulo.
    private var descargas: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                HuecoEsqueleto(ancho: 52, alto: 10).frame(height: 16)
                HuecoEsqueleto(ancho: 190, alto: 12).frame(height: 24)
            }
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                HuecoEsqueleto(ancho: 64, alto: 10).frame(height: 16)
                tabla(filas: 4)
            }
        }
        .sinDesbordar()
    }

    /// Campos etiquetados en dos paneles (Estudio, Ajustes, Asistente).
    private var formulario: some View {
        HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
            panelCampos(cantidad: 5)
            panelCampos(cantidad: 4).frame(maxWidth: 340)
        }
        .sinDesbordar()
    }

    private func panelCampos(cantidad: Int) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            ForEach(0..<cantidad, id: \.self) { indice in
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    HuecoEsqueleto(ancho: 64 + CGFloat((indice * 13) % 48), alto: 10)
                    HuecoEsqueleto(alto: Estilo.altoControl)
                }
            }
            HuecoEsqueleto(ancho: 96, alto: Estilo.altoControl)
        }
        .cajaEsqueleto(minAlto: 340)
    }
}

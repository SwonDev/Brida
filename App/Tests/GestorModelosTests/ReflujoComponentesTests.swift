//
//  ReflujoComponentesTests.swift — lo que se cortaba o se descolocaba con datos, letra grande o poco ancho
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Reflujo de los componentes comunes", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct ReflujoComponentesTests {
    /// Sin las fuentes de Brida se mediría con la del sistema, que es más estrecha.
    init() { _ = FuentesBrida.registrar() }

    /// Recoge marcos por nombre, en el espacio de la vista medida.
    @MainActor private final class Marcos { var de: [String: CGRect] = [:] }

    private static func anotar<V: View>(_ vista: V, _ nombre: String, en marcos: Marcos) -> some View {
        vista.onGeometryChange(for: CGRect.self) { $0.frame(in: .named("medida")) } action: { marcos.de[nombre] = $0 }
    }

    /// El tamaño de letra es de toda la app: se cambia y se devuelve sin ceder el turno a otra prueba.
    private static func conLetra(_ tamano: Estilo.TamanoTexto, _ cuerpo: () throws -> Void) rethrows {
        let anterior = Estilo.tamanoActual
        Estilo.tamanoActual = tamano
        defer { Estilo.tamanoActual = anterior }
        try cuerpo()
    }

    /// Dibuja la vista en una ventana, espera a que sus medidas, que llegan tras el primer reparto, se apliquen y da su alto.
    @discardableResult
    private static func montar<V: View>(_ vista: V, ancho: CGFloat) async throws -> CGFloat {
        let marco = NSRect(x: -20_000, y: -20_000, width: ancho, height: 700)
        let ventana = NSWindow(contentRect: marco, styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: vista.frame(width: ancho, alignment: .leading).coordinateSpace(name: "medida"))
        ventana.contentView = host
        ventana.orderBack(nil)
        defer { ventana.contentView = nil; ventana.close() }
        for _ in 0..<8 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(40))
        }
        return host.fittingSize.height
    }

    private static func en<T>(_ idioma: SeleccionIdiomaApp, _ cuerpo: () throws -> T) rethrows -> T {
        let registro = RegistroIdiomaActivo()
        registro.poner(idioma)
        return try RegistroIdiomaActivo.$compartido.withValue(registro, operation: cuerpo)
    }

    // MARK: Paneles

    @Test("La acción de un panel va en la línea del título, no en una fila propia")
    func accionEnLaCabecera() throws {
        let marcos = Marcos()
        let panel = PanelBrida(titulo: "21 de 30 instalados", accion: {
            Self.anotar(Button("Descubrir") {}.buttonStyle(.bridaSecundario), "accion", en: marcos)
        }) {
            Self.anotar(Color.clear.frame(height: 10), "contenido", en: marcos)
        }
        _ = try MedidorBrida.medir(panel.coordinateSpace(name: "medida"), ancho: 600)
        let accion = try #require(marcos.de["accion"]), contenido = try #require(marcos.de["contenido"])
        #expect(accion.minY < Estilo.espacioTarjeta + 4, "la acción empieza en \(accion.minY)")
        #expect(abs(accion.maxX - (600 - Estilo.espacioTarjeta)) < 1, "pegada a la derecha del panel")
        #expect(contenido.minY - accion.maxY <= Estilo.espacioGrupo + 1)
    }

    @Test("Una insignia y un botón de alturas distintas quedan centrados en la misma fila")
    func flujoCentrado() throws {
        let marcos = Marcos()
        _ = try MedidorBrida.medir(FlujoBrida {
            Self.anotar(Color.clear.frame(width: 60, height: 20), "insignia", en: marcos)
            Self.anotar(Color.clear.frame(width: 28, height: 28), "boton", en: marcos)
        }.coordinateSpace(name: "medida"), ancho: 300)
        #expect(marcos.de["insignia"]?.midY == marcos.de["boton"]?.midY)
    }

    // MARK: Ajustes

    @Test("Los controles de un grupo de ajustes empiezan en la misma columna aunque un rótulo sea más largo")
    func ajustesAlineados() async throws {
        let marcos = Marcos()
        let grupo = VStack(alignment: .leading) {
            ForEach(["Mode", "Style", "Pointer marker"], id: \.self) { rotulo in
                FilaAjusteBrida(rotulo) { Self.anotar(Color.clear.frame(width: 120, height: 28), rotulo, en: marcos) }
            }
        }
        try await Self.montar(grupo.etiquetasAjusteAlineadas(), ancho: 500)
        #expect(marcos.de.count == 3)
        #expect(Set(marcos.de.values.map { $0.minX.rounded() }).count == 1, "\(marcos.de)")
    }

    // MARK: Tablas con letra grande

    @Test("Las columnas crecen con la letra solo hasta donde la tabla cabe en su margen")
    func columnasConLetra() {
        func total(_ columnas: [AnchoColumnaTabla], _ ancho: CGFloat, _ escala: CGFloat) -> CGFloat {
            let crecidas = GeometriaTablaBrida.conLetra(columnas, escala: escala, anchoTotal: ancho, espacio: Estilo.espacioGrupo)
            return GeometriaTablaBrida.anchos(crecidas, anchoTotal: ancho, espacio: Estilo.espacioGrupo).reduce(0, +)
                + Estilo.espacioGrupo * CGFloat(columnas.count - 1)
        }
        for tamano in Estilo.TamanoTexto.allCases {
            Self.conLetra(tamano) {
                for ancho: CGFloat in [786, 900, 960, 1_080, 1_144, 1_400] {
                    let util = ancho / Estilo.escalaLetra, panel = ancho - 2 * Estilo.espacioTarjeta
                    let tablas: [(String, [AnchoColumnaTabla], CGFloat)] = [
                        ("cola", ColumnasColaDescargas.para(anchoDisponible: util).map(\.ancho), ancho),
                        ("terminadas", ColumnasColaDescargas.paraTerminadas(anchoDisponible: util).map(\.ancho), ancho),
                        ("perfiles", ColumnasPerfil.para(ancho: ancho).map(\.ancho), ancho),
                        ("cuentas", VistaCuentas.columnasCuentas.map(\.ancho), panel),
                        ("motores", ListaMotores.columnasMotores(ancho: ancho).map(\.ancho), panel),
                        ("programas", FilaInstanciaHarness.columnas(compacta: FilaInstanciaHarness.compacta(ancho: ancho)).map(\.ancho), panel),
                    ]
                    for (tabla, columnas, sitio) in tablas {
                        let ocupa = total(columnas, sitio, Estilo.escalaLetra)
                        #expect(ocupa <= sitio + 0.5, "\(tabla) ocupa \(ocupa) de \(sitio) pt con letra \(tamano)")
                    }
                }
            }
        }
        // Con sitio de sobra crecen lo mismo que la letra; sin él, se quedan como estaban.
        let columnas: [AnchoColumnaTabla] = [.flexible(minimo: 100), .fijo(200)]
        #expect(GeometriaTablaBrida.conLetra(columnas, escala: 1.5, anchoTotal: 800, espacio: 12).last == .fijo(300))
        #expect(GeometriaTablaBrida.conLetra(columnas, escala: 1.5, anchoTotal: 300, espacio: 12).last == .fijo(200))
    }

    @Test("La fila de una tabla reparte sus columnas con la letra elegida")
    func filaConLetra() {
        let columnas = [ColumnaTabla("a", "A", ancho: .fijo(110)), ColumnaTabla("b", "B", ancho: .fijo(220))]
        func ancho() -> CGFloat {
            NSHostingView(rootView: FilaTablaBrida(tabla: "prueba", columnas: columnas) { Text($0.titulo) }).fittingSize.width
        }
        #expect(ancho() == 110 + 220 + Estilo.espacioGrupo)
        Self.conLetra(.grande) { #expect(ancho() == 130 + 260 + Estilo.espacioGrupo) }
    }

    @Test("De quién son los ajustes de un perfil cabe en su columna en los tres idiomas")
    func columnaDeQuien() throws {
        let columna = try #require(ColumnasPerfil.para(ancho: 1_400).first { $0.clave == .origen })
        guard case let .fijo(ancho) = columna.ancho else { Issue.record("la columna ya no es fija"); return }
        for idioma in [SeleccionIdiomaApp.espanol, .ingles, .chinoSimplificado] {
            for clave in ["contexto-medido", "del-autor", "de-brida", "tuyo"] {
                let texto = Self.en(idioma) { TextosZona02b.texto("zona02b.perfiles.\(clave)") }
                let medida = try MedidorBrida.medir(Text(texto).font(Estilo.procedencia).fixedSize(), ancho: 400, interior: true).width
                #expect(medida <= ancho, "«\(texto)» mide \(medida) y su columna, \(ancho)")
            }
        }
    }

    @Test("El nombre de cada modalidad cabe en su columna de Motores en los tres idiomas")
    func columnaDeModalidad() throws {
        for idioma in [SeleccionIdiomaApp.espanol, .ingles, .chinoSimplificado] {
            for modalidad in ModalidadBrida.allCases {
                let medida = try Self.en(idioma) {
                    try MedidorBrida.medir(ListaMotores.modalidad(modalidad.rawValue, resto: 2), ancho: 400, interior: true).width
                }
                #expect(medida <= ListaMotores.anchoColumnaModalidad, "\(modalidad) en \(idioma): \(medida) pt")
            }
        }
    }

    @Test("Una descarga en curso conserva su progreso cuando la tabla se queda en tres columnas")
    func descargaEnCursoCompacta() async throws {
        let descarga = try JSONDecoder().decode(Descarga.self, from: Data(
            #"{"id":"1","resumen":"org/Modelo","estado":"descargando","bytes_total":1000,"bytes_hechos":140,"archivos":[]}"#.utf8))
        let columnas = ColumnasColaDescargas.para(anchoDisponible: 660)
        #expect(columnas.count == 3)
        let fila = EscenaArbol(FilaDescargaTabla(
            descarga: descarga, columnas: columnas, compacta: true, seleccionada: false, progreso: .sinDato,
            seleccionar: {}, pausar: {}, cancelar: {}, reintentar: {}), ancho: 660, alto: 160)
        defer { fila.cerrar() }
        #expect(await fila.esperar(3) { fila.textos.contains { $0.hasPrefix("Descargando, 14 %") } }, "\(fila.textos)")
    }

    @Test("La barra de una descarga dice su porcentaje: lo empezado se ve y lo demás no se redondea")
    func progresoEmpezado() {
        func alaVista(_ fraccion: Double) -> Double { BarraProgresoFilaDescarga(fraccion: fraccion, tinte: .black).fraccionALaVista }
        #expect(alaVista(0) == 0 && alaVista(.nan) == 0)
        #expect(alaVista(0.001) > 0)
        #expect(alaVista(0.32) == 0.32 && alaVista(0.99) == 0.99 && alaVista(1) == 1)
    }

    // MARK: Barra de filtros

    @Test("La búsqueda se acorta lo justo: no deja media barra vacía")
    func busquedaAprovechaElAncho() throws {
        struct Barra: View {
            let ancho: CGFloat
            @State private var consulta = ""
            @State private var modo: ModoVistaBrida = .lista
            @State private var plegada = false
            var body: some View {
                BarraFiltrosBrida(consulta: $consulta, seccion: "Civitai", activos: [], vista: $modo, recuento: "4 modelos",
                                  plegada: $plegada, etiquetaBotonBusqueda: "Buscar", iconoBotonBusqueda: .buscar) {
                    Color.clear.frame(width: 180, height: 28)
                } filtros: { EmptyView() }
                .frame(width: ancho)
            }
        }
        func campo(_ ancho: CGFloat) -> CGFloat {
            // Cada ancho se mide como si fuera el primero.
            MedidaVariante.recordadas = [:]
            let host = NSHostingView(rootView: Barra(ancho: ancho))
            host.frame = NSRect(x: 0, y: 0, width: ancho, height: 80)
            host.layoutSubtreeIfNeeded()
            func buscar(_ vista: NSView) -> NSTextField? {
                (vista as? NSTextField) ?? vista.subviews.lazy.compactMap(buscar).first
            }
            return buscar(host)?.frame.width ?? 0
        }
        let campos = [1_000, 745, 690, 620].map { campo($0) }
        #expect(zip(campos, campos.dropFirst()).allSatisfy { $0 > $1 } && campos.last ?? 0 > 0, "\(campos)")
    }

    // MARK: Estudio

    @Test("Bajo el cuadro del Estudio, el motivo ocupa el ancho del lienzo y no una columna de pocas letras")
    func detalleDelEstudio() async throws {
        func alto(_ motivo: String) async throws -> CGFloat {
            try await Self.montar(FranjaCrearEstudio(
                pregunta: "¿Qué quieres ver?", prompt: .constant(""), indicacion: "Describe la imagen",
                herramientas: { _ in AnyView(Color.clear.frame(width: 300, height: 28)) }, etiquetaAccesible: "Crear") {
                    Button("Generar") {}.buttonStyle(.bridaPrimario)
                } detalle: {
                    VStack(alignment: .leading) {
                        Text(motivo).font(Estilo.ayuda).fixedSize(horizontal: false, vertical: true)
                        EstimacionesEstudio([.tiempo("22 s"), .memoria("12,8 GB")])
                    }
                }
                .environment(\.franjaEnElCentro, true), ancho: 440)
        }
        let largo = try await alto("No se pudieron verificar los archivos del modelo. Pulsa «Actualizar» para intentarlo de nuevo.")
        let corto = try await alto("Falta el modelo.")
        #expect(largo > corto && largo - corto < 32, "el motivo largo añade \(largo - corto) pt: más de una línea")
    }

    // MARK: Almacenamiento

    @Test("El rótulo de cada bloque del mapa se lee sobre su tono, en claro y en oscuro")
    func rotulosDelMapa() {
        for oscuro in [false, true] {
            var entorno = EnvironmentValues()
            entorno.colorScheme = oscuro ? .dark : .light
            for indice in 0..<6 {
                let tono = MapaAlmacenamiento.relleno(indice)
                func rgb(_ color: Color) -> ContrasteTokensTests.RGB {
                    let c = color.resolve(in: entorno)
                    return .init(Double(c.red), Double(c.green), Double(c.blue))
                }
                let razon = ContrasteTokensTests.razon(rgb(MapaAlmacenamiento.rotulo(sobre: tono, en: entorno)), rgb(tono))
                #expect(razon >= 4.5, "categoría \(indice), \(oscuro ? "oscuro" : "claro"): \(razon)")
            }
        }
    }

    @Test("Ningún tipo de la limpieza se enseña con su clave interna")
    func limpiezaConPalabras() {
        for tipo in ["huerfano_repo_hf", "huerfano_carpeta", "huerfano_ollama", "blob_sin_repo", "descarga_a_medias",
                     "carpeta_vacia", "cache_runtime", "revision_antigua", "capas_sin_manifiesto"] {
            #expect(EscalaTipoLimpieza.etiqueta(tipo) != tipo)
        }
    }
}

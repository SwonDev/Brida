//
//  ListasDeUnaVezTests.swift — las listas se montan una vez y con sus columnas, y la paleta no prepara lo que no enseña
//

@testable import GestorModelosCore
import SwiftUI
import Testing
import WebKit
@testable import GestorModelos

@Suite("Listas y paleta, sin trabajo repetido", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct ListasDeUnaVezTests {
    // MARK: Ancho

    private func conSitio(_ sitio: CGFloat, _ prueba: () async throws -> Void) async rethrows {
        let antes = MedidaVariante.sitio
        MedidaVariante.sitio = sitio
        AnchoDeLista.olvidar()
        defer { MedidaVariante.sitio = antes; AnchoDeLista.olvidar() }
        try await prueba()
    }

    @Test("Antes de medirse, una lista cuenta con la zona de secciones menos los márgenes; después, con lo que midió")
    func anchoAlMontar() async {
        await conSitio(0) { #expect(AnchoDeLista.alMontar("lista", siNoSeSabe: 900) == 900) }
        await conSitio(1_000) {
            #expect(AnchoDeLista.alMontar("lista") == 1_000 - 2 * Estilo.espacioMargen)
            AnchoDeLista.anotar(700, de: "lista")
            #expect(AnchoDeLista.alMontar("lista") == 700)
            #expect(AnchoDeLista.alMontar("otra") == 1_000 - 2 * Estilo.espacioMargen, "cada lista tiene el suyo")
            MedidaVariante.sitio = 1_250
            #expect(AnchoDeLista.alMontar("lista") == 950, "la barra se ha plegado mientras no se veía")
            MedidaVariante.sitio = 100
            #expect(AnchoDeLista.alMontar("lista") == 0, "nunca un ancho negativo")
        }
    }

    /// Lo que mide de verdad cada lista, con la ventana de fábrica: si la suposición no diera las mismas columnas, la primera
    /// visita volvería a montar las tarjetas dos veces.
    @Test("La primera visita ya acierta con el ancho", arguments: ["galeria", "civitai", "hf", "inventario"])
    func primeraVisitaAcierta(_ id: String) async throws {
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("listas-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporal, withIntermediateDirectories: true)
        defer { RegistroIdiomaActivo.compartido.restablecer(); try? FileManager.default.removeItem(at: temporal) }
        try await conSitio(0) {
            let servicio = try RespuestasDeMuestra(locale: Locale(identifier: "es"))
            let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: temporal, ejecutor: servicio)
            entorno.estado.seleccionar(try #require(Seccion.todasPorId["favoritos"]))
            let explorador = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: servicio))
            let escena = EscenaArbol(entorno.raiz { ShellView(estado: entorno.estado).environment(explorador) }, ancho: 1_280, alto: 860)
            defer { escena.cerrar() }
            try await escena.asentar(10)
            #expect(MedidaVariante.sitio > 0)
            let supuesto = AnchoDeLista.alMontar(id)
            entorno.estado.seleccionar(try #require(Seccion.todasPorId[id]))
            let medido = await escena.esperar(20) { AnchoDeLista.sabe(id) }
            #expect(medido, "«\(id)» no apunta su ancho")
            #expect(abs(AnchoDeLista.alMontar(id) - supuesto) < 1)
        }
    }

    // MARK: Salir entera

    @Test("Al entrar en una sección, la lista no se enseña hasta que está puesto todo lo que cabe en la ventana")
    func saleEntera() async throws {
        let reparto = RepartoHuecos(altoEstimado: 100)
        reparto.estrenar(ids: (0..<500).map { "d\($0)" }, columnas: 4, espacio: 0, aEscondidas: true)
        #expect(!reparto.aLaVista)
        #expect(reparto.huecos.count == 2, "se crean de dos en dos")
        reparto.seVe(desde: 0, hasta: 450)
        var antes = 2
        while !reparto.aLaVista {
            #expect(reparto.huecos.count - antes <= 2)
            antes = reparto.huecos.count
            await Task.yield()
        }
        #expect(Set(0..<20).isSubset(of: Set(reparto.huecos.map(\.indice))), "ha salido con huecos por llenar")
        // Ya a la vista, moverse pone lo que haga falta en el acto.
        reparto.seVe(desde: 2_000, hasta: 2_450)
        #expect(reparto.aLaVista)
        #expect(Set(80..<100).isSubset(of: Set(reparto.huecos.map(\.indice))))
    }

    @Test("No se queda escondida si nadie dice qué se ve, ni se esconde fuera de una sección o si es corta")
    func nuncaEscondida() async throws {
        let sinSitio = RepartoHuecos(altoEstimado: 100)
        sinSitio.estrenar(ids: (0..<50).map { "d\($0)" }, columnas: 1, espacio: 0, aEscondidas: true)
        #expect(!sinSitio.aLaVista)
        try await Task.sleep(for: RepartoHuecos.maximoEscondida)
        #expect(await esperarConPlazo(plazo: .seconds(20)) { sinSitio.aLaVista })
        for (cuantos, aEscondidas) in [(50, false), (2, true), (0, true)] {
            let reparto = RepartoHuecos(altoEstimado: 100)
            reparto.estrenar(ids: (0..<cuantos).map { "d\($0)" }, columnas: 1, espacio: 0, aEscondidas: aEscondidas)
            #expect(reparto.aLaVista)
            #expect(reparto.huecos.count == min(4, cuantos))
        }
    }

    // MARK: Flechas

    @Test("Solo la flecha sola mueve de fila: con ⌘, ⌥, ⌃ o ⇧ es otra orden")
    func flechas() {
        let teclado: EventModifiers = [.numericPad]
        #expect(DireccionNavegacionFilas(.upArrow, modificadores: teclado) == .arriba)
        #expect(DireccionNavegacionFilas(.downArrow, modificadores: teclado) == .abajo)
        #expect(DireccionNavegacionFilas(.leftArrow, modificadores: []) == .izquierda)
        #expect(DireccionNavegacionFilas(.rightArrow, modificadores: []) == .derecha)
        #expect(DireccionNavegacionFilas(.return, modificadores: []) == nil)
        for tecla in [EventModifiers.command, .option, .control, .shift] {
            #expect(DireccionNavegacionFilas(.downArrow, modificadores: teclado.union(tecla)) == nil)
        }
    }

    // MARK: X

    @Test("Abrir X para ver lo guardado no crea un navegador; pedirlo, sí, y uno solo")
    func navegadorAlPedirlo() {
        let sesion = SesionWebX(identificador: UUID(), almacenWebKit: .nonPersistent())
        #expect(!sesion.estaCreado)
        let web = sesion.web
        #expect(sesion.estaCreado && sesion.web === web)
        #expect(web.navigationDelegate === sesion)
    }

    // MARK: Paleta

    private static func entrada(_ titulo: String) -> EntradaPaleta {
        EntradaPaleta(id: titulo, familia: .seccion, titulo: titulo, visual: .icono(.uso, .accion), destino: .seccion("uso"))
    }

    @Test("La paleta deja lista la búsqueda aparte, y la primera letra la encuentra hecha")
    func primeraLetra() async {
        let catalogo = CatalogoVivoPaleta<Int>()
        #expect(catalogo.destinos(1) { [Self.entrada("Uso")] }.map(\.id) == ["Uso"])
        await catalogo.preparar(1) { [Self.entrada("Galería"), Self.entrada("Uso")] }
        let hechas = catalogo.buscables(1) { Issue.record("ya estaba hecha"); return [] }
        #expect(catalogo.conPrisa == 0)
        #expect(CatalogoPaleta.filtrar("galeria", en: hechas).map(\.id) == ["Galería"])
        // Llegan otros modelos con la paleta abierta: lo preparado ya no vale.
        #expect(catalogo.buscables(2) { [Self.entrada("Motores")] }.map(\.entrada.id) == ["Motores"])
        #expect(catalogo.conPrisa == 1)
        await catalogo.preparar(2) { Issue.record("ya estaba hecha"); return [] }
    }

    @Test("Quien escribe antes de que esté lista la encuentra igual, y lo que se estaba preparando no la pisa")
    func escribirAntes() async {
        let catalogo = CatalogoVivoPaleta<Int>()
        var empezada = false
        let preparando = Task { await catalogo.preparar(1) { empezada = true; return [Self.entrada("Vieja")] } }
        while !empezada { await Task.yield() }
        #expect(catalogo.buscables(2) { [Self.entrada("Nueva")] }.map(\.entrada.id) == ["Nueva"])
        await preparando.value
        #expect(catalogo.buscables(2) { Issue.record("la ha pisado"); return [] }.map(\.entrada.id) == ["Nueva"])
    }

    @Test("Preparar aparte da lo mismo que preparar en el acto")
    func mismoTexto() async {
        let catalogo = CatalogoVivoPaleta<Int>(), entradas = CatalogoPaleta.entradas()
        await catalogo.preparar(1) { entradas }
        for consulta in ["", "descargas", "violeta", "nav", "galería"] {
            #expect(CatalogoPaleta.filtrar(consulta, en: catalogo.buscables(1) { [] }) == CatalogoPaleta.filtrar(consulta, en: entradas))
        }
    }
}

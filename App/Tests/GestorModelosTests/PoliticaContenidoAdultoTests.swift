//
//  PoliticaContenidoAdultoTests.swift — contenido adulto sin filtro
//
//  Nueve pruebas puras, sin red ni app lanzada. Cubren las dos exclusiones
//  fijas (`minor`, `poi` + `nsfw`), el difuminado opcional, la ausencia de
//  tercera regla de Brida y los recuentos de la galería.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Política de contenido adulto", .estadoDePruebaPropio)
struct PoliticaContenidoAdultoTests {
    // MARK: Exclusiones

    @Test("Solo `minor` y `poi`+`nsfw` excluyen; el resto se muestra")
    func exclusionesFijas() {
        #expect(PoliticaContenidoAdulto.exclusion(MarcasContenido()) == nil)
        #expect(PoliticaContenidoAdulto.exclusion(MarcasContenido(minor: false, poi: false, nsfw: true)) == nil)
        #expect(PoliticaContenidoAdulto.exclusion(MarcasContenido(minor: false, poi: true, nsfw: false)) == nil)
        #expect(PoliticaContenidoAdulto.exclusion(MarcasContenido(minor: true)) == .menor)
        #expect(PoliticaContenidoAdulto.exclusion(MarcasContenido(poi: true, nsfw: true)) == .personaRealSexual)
        // `minor` manda sobre cualquier otra marca.
        #expect(PoliticaContenidoAdulto.exclusion(
            MarcasContenido(minor: true, poi: true, nsfw: true)) == .menor)
    }

    @Test("Sin marcas no se infiere nada: el elemento se muestra")
    func sinMarcasSeMuestra() {
        #expect(PoliticaContenidoAdulto.visible(nil))
        #expect(PoliticaContenidoAdulto.exclusion(nil) == nil)
    }

    @Test("`Blocked` no es una tercera regla de Brida")
    func blockedNoEsRegla() throws {
        #expect(!PoliticaContenidoAdulto.notaBlocked.localizedCaseInsensitiveContains("brida aplica"))
        #expect(PoliticaContenidoAdulto.notaBlocked.contains("límite"))
        // Un ítem real con `nsfw` y `blocked` (nivel 32) sigue visible salvo exclusiones.
        var crudo = try Fixture.objeto("civitai_adultos_video")
        var items = try #require(crudo["items"] as? [[String: Any]])
        try #require(!items.isEmpty)
        items[0]["marcas"] = ["minor": false, "poi": false, "nsfw": true]
        crudo["items"] = items
        let item = try #require(try JSONDecoder().decode(RespuestaExplorar.self, from: Fixture.datos(crudo)).items.first)
        #expect(item.nsfw == true)
        #expect(item.contenidoVisible)
        #expect(item.motivoExclusionContenido == nil)
    }

    // MARK: Filtro y recuento

    @Test("El filtro conserva el resto del catálogo y descuadra solo lo excluido")
    func filtroYRecuento() throws {
        let crudo = try Fixture.objeto("civitai_buscar")
        var items = try #require(crudo["items"] as? [[String: Any]])
        try #require(items.count >= 3)
        items[0]["marcas"] = ["minor": true, "poi": false, "nsfw": true]
        items[1]["marcas"] = ["minor": false, "poi": true, "nsfw": true]
        items[2]["marcas"] = ["minor": false, "poi": false, "nsfw": true]
        var copia = crudo
        copia["items"] = items
        let respuesta = try JSONDecoder().decode(RespuestaExplorar.self, from: Fixture.datos(copia))
        let visibles = PoliticaContenidoAdulto.visibles(respuesta.items, marcas: \.marcas)
        #expect(visibles.count == respuesta.items.count - 2)
        let recuento = PoliticaContenidoAdulto.recuento(respuesta.items, marcas: \.marcas)
        #expect(recuento.visibles == visibles.count)
        #expect(recuento.excluidos == 2)
        // El adulto sin marcas sexuales de persona real sigue en la lista.
        #expect(visibles.contains { $0.marcas?.nsfw == true && $0.marcas?.poi == false })
    }

    @Test("El estado del listado usa la misma copia para lista y recuento")
    func estadoFiltrado() throws {
        var estado = EstadoListado()
        var crudo = try Fixture.objeto("civitai_buscar")
        var items = try #require(crudo["items"] as? [[String: Any]])
        try #require(!items.isEmpty)
        items[0]["marcas"] = ["minor": true]
        crudo["items"] = items
        estado.items = try JSONDecoder().decode(RespuestaExplorar.self, from: Fixture.datos(crudo)).items
        let filtrado = estado.filtradaPorExclusionesContenido()
        #expect(filtrado.items.count == estado.items.count - 1)
        let todosVisibles = filtrado.items.reduce(true) { $0 && $1.contenidoVisible }
        #expect(todosVisibles)
    }

    // MARK: Difuminado opcional

    @Test("El difuminado empieza desactivado y persiste en su suite")
    func difuminadoPreferencia() throws {
        let defaults = DefaultsDePrueba.nuevo()
        let prefs = PreferenciasContenido(defaults: defaults)
        #expect(!prefs.difuminar)
        prefs.difuminar = true
        #expect(PreferenciasContenido(defaults: defaults).difuminar)
        // Difuminar no enciende el contenido adulto de Civitai.
        #expect(!PreferenciasCivitai(defaults: defaults).contenidoAdultos)
    }

    @Test("Activar difuminado no cambia la lista ni los filtros")
    func difuminadoNoFiltra() throws {
        let crudo = try Fixture.objeto("civitai_buscar")
        var items = try #require(crudo["items"] as? [[String: Any]])
        items[0]["marcas"] = ["minor": false, "poi": false, "nsfw": true]
        var copia = crudo
        copia["items"] = items
        let respuesta = try JSONDecoder().decode(RespuestaExplorar.self, from: Fixture.datos(copia))
        let sinDifuminar = PoliticaContenidoAdulto.visibles(respuesta.items, marcas: \.marcas)
        var estado = EstadoListado()
        estado.items = respuesta.items
        // La presentación no toca el contenido; el filtro es solo el de exclusiones.
        #expect(estado.filtradaPorExclusionesContenido().items.map(\.id) == sinDifuminar.map(\.id))
    }

    // MARK: Solicitudes por fuente

    @Test("Civitai envía contenido_adultos con la preferencia; HF nunca lo lleva")
    func solicitudAdultos() throws {
        var filtros = FiltrosExplorador()
        filtros.contenidoAdultos = true
        let civitai = SolicitudesCatalogo.buscar(proveedor: .civitai, consulta: "x", cursor: nil, filtros: filtros)
        #expect(civitai.filtrosCivitai.contenidoAdultos == true)
        let hf = SolicitudesCatalogo.buscar(proveedor: .hf, consulta: "x", cursor: nil, filtros: filtros)
        #expect(hf.filtrosCivitai.contenidoAdultos == nil)
        #expect(hf.filtrosHf.contenidoAdultos == true)
    }

    @Test("La nota de límite de fuente se muestra tal cual, sin inventar etiquetas")
    func notaFuente() {
        #expect(PoliticaContenidoAdulto.notaLimiteFuente.contains("minor"))
        #expect(PoliticaContenidoAdulto.notaLimiteFuente.contains("poi"))
        #expect(!PoliticaContenidoAdulto.notaLimiteFuente.localizedCaseInsensitiveContains("blocked"))
    }

    @Test("Los playgrounds no bloquean por adulto: la entrada declara adultos y efímera")
    func playgrounds() throws {
        let recursos = try Fixture.decodificar(RespuestaRecursosGenerar.self, "generar_recursos_real")
        let modelo = try #require(PlanEstudio.modelos(recursos, modo: .txt2img).first)
        let plantilla = try #require(PlanEstudio.plantilla(para: modelo, en: recursos, modo: .txt2img))
        let entrada = PlanEstudio.entrada(
            modelo: modelo, plantilla: plantilla, prompt: "desnudo artístico", negativo: "",
            parametros: PlanEstudio.inicial(plantilla, perfil: nil), semilla: nil, loras: [])
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(entrada)) as? [String: Any])
        #expect(json["contenido_adultos"] as? Bool == true)
        #expect(json["efimero"] as? Bool == true)
    }
}

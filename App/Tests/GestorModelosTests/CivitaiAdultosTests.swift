//
//  CivitaiAdultosTests — «Contenido para adultos» y difuminado (sin red)
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Civitai — contenido para adultos", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CivitaiAdultosTests {
    private func cuerpo(_ filtros: FiltrosExplorador) throws -> [String: Any] {
        let solicitud = SolicitudesCatalogo.buscar(proveedor: .civitai, consulta: "", cursor: nil, filtros: filtros)
        let datos = try JSONEncoder().encode(solicitud)
        let json = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
        return try #require(json["filtros_civitai"] as? [String: Any])
    }

    @Test("Al buscar se dice siempre si se quiere contenido adulto; una ficha y HF no lo dicen; nsfw ausente")
    func solicitud() throws {
        #expect(try cuerpo(FiltrosExplorador())["contenido_adultos"] as? Bool == false)
        #expect(try cuerpo(FiltrosExplorador())["nsfw"] == nil)
        var filtros = FiltrosExplorador()
        filtros.contenidoAdultos = true
        #expect(try cuerpo(filtros)["contenido_adultos"] as? Bool == true)
        #expect(try cuerpo(filtros)["nsfw"] == nil)
        let hf = SolicitudesCatalogo.buscar(proveedor: .hf, consulta: "", cursor: nil, filtros: filtros)
        #expect(hf.filtrosCivitai.contenidoAdultos == nil)
        // Con `false`, el servicio no devolvería la ficha de un modelo que ya se ha abierto.
        #expect(SolicitudesCatalogo.fichaVersionCivitai(versionId: "7")?.filtrosCivitai.contenidoAdultos == nil)
    }

    @Test("Adultos viene apagado y persiste solo para Civitai")
    func preferencias() throws {
        let defaults = DefaultsDePrueba.nuevo()
        let prefs = PreferenciasCivitai(defaults: defaults)
        #expect(!prefs.contenidoAdultos)
        prefs.contenidoAdultos = true
        #expect(PreferenciasCivitai(defaults: defaults).contenidoAdultos)
        #expect(prefs.aplicar(FiltrosExplorador(), proveedor: .civitai).contenidoAdultos)
        #expect(!prefs.aplicar(FiltrosExplorador(), proveedor: .hf).contenidoAdultos)
    }

    @Test("Instalación nueva: apagado, y sigue apagado en el segundo arranque")
    func instalacionNueva() {
        let defaults = DefaultsDePrueba.nuevo()
        PreferenciasCivitai.conservarLoQueSeVeia(en: defaults)
        // Lo que se escribe al usarla no la convierte en una instalación anterior.
        defaults.set(true, forKey: EstadoPrimeraEjecucion.claveCompletada)
        defaults.set("civitai", forKey: Navegacion.clavePersistida)
        PreferenciasCivitai.conservarLoQueSeVeia(en: defaults)
        #expect(!PreferenciasCivitai(defaults: defaults).contenidoAdultos)
    }

    @Test("Quien ya usaba Brida conserva lo que veía, y queda guardado")
    func instalacionAnterior() {
        for rastro in [EstadoPrimeraEjecucion.claveCompletada, Navegacion.clavePersistida, EstadoRestauracion.clave] {
            let defaults = DefaultsDePrueba.nuevo()
            defaults.set("1", forKey: rastro)
            PreferenciasCivitai.conservarLoQueSeVeia(en: defaults)
            #expect(defaults.object(forKey: PreferenciasCivitai.claveAdultos) as? Bool == true, "\(rastro)")
            #expect(PreferenciasCivitai(defaults: defaults).contenidoAdultos, "\(rastro)")
        }
    }

    @Test("Lo que la persona eligió no se toca, y restablecer lo deja apagado, como viene")
    func eleccionYRestablecer() {
        let defaults = DefaultsDePrueba.nuevo()
        defaults.set(true, forKey: EstadoPrimeraEjecucion.claveCompletada)
        defaults.set(false, forKey: PreferenciasCivitai.claveAdultos)
        PreferenciasCivitai.conservarLoQueSeVeia(en: defaults)
        #expect(!PreferenciasCivitai(defaults: defaults).contenidoAdultos)

        PreferenciasCivitai(defaults: defaults).contenidoAdultos = true
        RestablecimientoBrida.aplicar(en: defaults)
        defaults.set(true, forKey: EstadoPrimeraEjecucion.claveCompletada)
        PreferenciasCivitai.conservarLoQueSeVeia(en: defaults)
        #expect(!PreferenciasCivitai(defaults: defaults).contenidoAdultos)
    }

    @Test("Con adultos activado se ven las muestras de nivel > 1, incluida la de nivel 32; sin aviso de «+18»")
    func muestras() throws {
        var cuerpo = try Fixture.objeto("civitai_ficha")
        var items = try #require(cuerpo["items"] as? [[String: Any]])
        var galeria = try #require(items[0]["galeria"] as? [[String: Any]])
        galeria[0]["nsfw_level"] = 32
        items[0]["galeria"] = galeria
        cuerpo["items"] = items
        let respuesta = try JSONDecoder().decode(RespuestaExplorar.self, from: Fixture.datos(cuerpo))
        let item = try #require(respuesta.items.first)
        #expect(item.muestras(adultos: false).count == galeria.count - 1)
        #expect(item.muestras(adultos: true).count == galeria.count)
        #expect(!item.esParaAdultos(adultos: false))
        #expect(item.esParaAdultos(adultos: true))
        // Sin nivel declarado no se deduce para-adultos.
        let sinNivel = try JSONDecoder().decode(MuestraGaleria.self,
            from: Data(#"{"miniatura": "https://image.civitai.com/a/width=450/x.jpeg", "nsfw_level": null}"#.utf8))
        #expect(!sinNivel.paraAdultos)
        #expect(!sinNivel.apta)
        #expect(sinNivel.visible(adultos: true))
        // Nivel 32 visible con adultos activado: se muestra con miniatura, sin difuminar.
        let nivel32 = try JSONDecoder().decode(MuestraGaleria.self,
            from: Data(#"{"miniatura": "https://image.civitai.com/a/width=450/x.jpeg", "nsfw_level": 32}"#.utf8))
        #expect(nivel32.visible(adultos: true))
        #expect(nivel32.paraAdultos)
    }

    /// Apunta lo que pide el explorador y contesta con la lista grabada.
    private final class Civitai: EjecutorBackend, @unchecked Sendable {
        private let cerrojo = NSLock()
        private var pedidas: [SolicitudExplorar] = []
        var busquedas: [SolicitudExplorar] { cerrojo.withLock { pedidas } }

        func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
            guard orden == .explorar else { throw DobleAlmacenError.sinRespuesta(orden) }
            let pedida = try JSONDecoder().decode(SolicitudExplorar.self, from: jsonStdin ?? Data())
            guard pedida.operacion == .buscar else { throw DobleAlmacenError.sinRespuesta(orden) }
            cerrojo.withLock { pedidas.append(pedida) }
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: try Fixture.datos(Fixture.objeto("civitai_buscar")))
        }
    }

    @Test("Al volver a Civitai con el ajuste cambiado se repite la misma búsqueda; sin cambiarlo, no se pide nada",
          .timeLimit(.minutes(15)))
    func cambiarElAjusteRehaceLaLista() async throws {
        let preferencias = PreferenciasCivitai.compartidas
        let antes = preferencias.contenidoAdultos
        preferencias.contenidoAdultos = false
        defer { preferencias.contenidoAdultos = antes }
        let civitai = Civitai()
        let explorador = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: civitai))
        await explorador.buscar(proveedor: .civitai, consulta: "retrato", filtros: FiltrosExplorador())

        func abrir(hasta pedidas: Int) async throws {
            let defaults = DefaultsDePrueba.nuevo()
            let escena = EscenaArbol(
                VistaExplorador(proveedor: .civitai).environment(explorador)
                    .environment(EstadoSecciones(defaults: defaults))
                    .environment(GestorVentanasFicha(restauracion: RestauracionBrida(defaults: defaults))))
            defer { escena.cerrar() }
            // Con el Mac cargado la vista tarda en aparecer: se espera a que pida, y un poco más por si pide de sobra.
            _ = await escena.esperar(30) { civitai.busquedas.count >= pedidas }
            try await escena.asentar(20)
        }
        try await abrir(hasta: 1)
        #expect(civitai.busquedas.count == 1)

        preferencias.contenidoAdultos = true
        try await abrir(hasta: 2)
        #expect(civitai.busquedas.map(\.filtrosCivitai.contenidoAdultos) == [false, true])
        #expect(civitai.busquedas.map(\.consulta) == ["retrato", "retrato"])
        #expect(explorador.estado(.civitai).filtros.contenidoAdultos)
    }
}

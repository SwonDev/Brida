import Foundation
import Testing
@testable import BarraBrida

@Suite("Perfil de rendimiento en la barra", .estadoDePruebaPropio)
struct PerfilRendimientoBarraTests {
    private func archivo(_ contenido: String?) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("perfil-barra-\(UUID().uuidString).json")
        if let contenido { try contenido.write(to: url, atomically: true, encoding: .utf8) }
        return url
    }

    @Test func sinArchivoEsEquilibrado() throws {
        #expect(PerfilRendimientoBarra.nombre(try archivo(nil)) == "Equilibrado")
    }

    @Test func leeElPerfilActivo() throws {
        #expect(PerfilRendimientoBarra.nombre(try archivo(#"{"perfil":"economico"}"#)) == "Económico")
        #expect(PerfilRendimientoBarra.nombre(try archivo(#"{"perfil":"maximo"}"#)) == "Máximo")
        #expect(PerfilRendimientoBarra.nombre(try archivo(#"{"perfil":"equilibrado","previo":null}"#)) == "Equilibrado")
    }

    @Test func unArchivoIlegibleLoDiceEnVezDeFingirEquilibrado() throws {
        #expect(PerfilRendimientoBarra.nombre(try archivo("{no es json")) == PerfilRendimientoBarra.sinDatos)
        #expect(PerfilRendimientoBarra.nombre(try archivo(#"{"perfil":"turbo"}"#)) == PerfilRendimientoBarra.sinDatos)
        #expect(PerfilRendimientoBarra.nombre(try archivo("")) == PerfilRendimientoBarra.sinDatos)
    }

    @Test func conGESTOR_PRUEBA_laBarraLeeElEstadoAislado() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("barra-home-\(UUID().uuidString)", isDirectory: true)
        let prueba = FileManager.default.temporaryDirectory
            .appendingPathComponent("barra-prueba-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home); try? FileManager.default.removeItem(at: prueba) }
        // Un HOME con estado público lo lee la barra de ahí (un HOME vacío y ajeno cuelga del aislado).
        let antiguo = home.appendingPathComponent(".local/state/modelos-motores", isDirectory: true)
        try FileManager.default.createDirectory(at: antiguo, withIntermediateDirectories: true)
        try "{}".write(to: antiguo.appendingPathComponent("vigilante.json"), atomically: true, encoding: .utf8)
        // El entorno de la suite puede definir GESTOR_PRUEBA; aquí se verifica
        // explícitamente la ruta del HOME temporal sin esa redirección.
        let real = RutasBarra(home: home, entorno: [:])
        #expect(real.estadoDir.path == home.appendingPathComponent(".local/state/modelos-motores").path)
        let aislada = RutasBarra(home: home, entorno: ["GESTOR_PRUEBA": prueba.path])
        #expect(aislada.estadoDir.path == prueba.appendingPathComponent("estado").path)
        #expect(aislada.estado("perfil-rendimiento.json").path
                == prueba.appendingPathComponent("estado/perfil-rendimiento.json").path)
    }

    @Test func conGESTOR_PRUEBA_todasLasRutasDeLecturaQuedanEnElHomeDePrueba() {
        let prueba = FileManager.default.temporaryDirectory
            .appendingPathComponent("barra-rutas-prueba-\(UUID().uuidString)", isDirectory: true)
        let home = prueba.appendingPathComponent("home", isDirectory: true)
        let rutas = RutasBarra(entorno: ["GESTOR_PRUEBA": prueba.path])

        #expect(rutas.home.standardizedFileURL == home.standardizedFileURL)
        #expect(rutas.catalogo == home.appendingPathComponent(".minimax/modelos-locales.json"))
        #expect(rutas.catalogoImagen == home.appendingPathComponent(".gestor-modelos-app/modelos-imagen.json"))
        #expect(rutas.instancias == home.appendingPathComponent(".config/modelos-locales/instancias.json"))
        #expect(rutas.control == home.appendingPathComponent(".local/lib/bin/modelos-control"))
        #expect(rutas.estadoDir == prueba.appendingPathComponent("estado", isDirectory: true))
    }

    /// Cadena completa: archivo de estado → LectorBarra → ResumenBarra; el perfil activo llega al resumen.
    @Test func elPerfilActivoLlegaAlResumenDeLaBarra() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let resumenVacio = ResumenBarra(try #require(await instantanea(prueba)))
        #expect(resumenVacio.perfilRendimiento == "Equilibrado")

        try #"{"perfil":"economico","cambiado":1764590000,"previo":null}"#
            .write(to: prueba.rutas.estado("perfil-rendimiento.json"), atomically: true, encoding: .utf8)
        let resumen = ResumenBarra(try #require(await instantanea(prueba)))
        #expect(resumen.perfilRendimiento == "Económico")
    }

    private func instantanea(_ prueba: RutasDePrueba) async -> InstantaneaBarra? {
        let estado = await LectorBarra(rutas: prueba.rutas, procesos: ProcesosFake(), red: RedFake()).leer()
        guard case let .viva(instantanea) = estado else { return nil }
        return instantanea
    }
}

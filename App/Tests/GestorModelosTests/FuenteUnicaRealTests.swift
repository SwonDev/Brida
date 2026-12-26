//
//  FuenteUnicaRealTests.swift — salidas REALES del backend (fixtures real_*.json)
//
//  Regresiones de datos incoherentes y de los errores funcionales «formato no
//  válido» (Recomendados) y «No se pudo leer la cola» (Descargas). Las fixtures
//  son copias de `modelos-control estado`, `estado-app`, `medidas`, `descargas`,
//  `recomendaciones.json` y `pruebas.jsonl`.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

private func ejecutorReal(estadoApp: Data? = nil) -> EjecutorDoble {
    EjecutorDoble { orden in
        switch orden {
        case .estadoApp:
            guard let datos = estadoApp ?? (try? Fixture.datos("real_estado_app")) else { return .failure(.contratoInvalido) }
            return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos))
        case .medidas: return respuestaFixture(orden, "real_medidas")
        case .descargas: return respuestaFixture(orden, "real_descargas")
        case .motores: return respuestaFixture(orden, "motores_exito")
        case .harnesses: return respuestaFixture(orden, "harnesses_exito")
        case .actividad: return respuestaFixture(orden, "actividad_exito")
        default: return nil
        }
    }
}

/// Estado real con Inkling cargado: lo que ve el usuario cuando lo está usando.
private func estadoConInklingActivo() throws -> Data {
    var objeto = try Fixture.objeto("real_estado_app")
    var modelos = try #require(objeto["modelos"] as? [[String: Any]])
    let i = try #require(modelos.firstIndex { $0["id"] as? String == "inkling-2-mini" })
    modelos[i]["activo"] = true
    objeto["modelos"] = modelos
    return try Fixture.datos(objeto)
}

private func pruebasReales() throws -> [MedicionPrueba] {
    try Fixture.decodificar([MedicionPrueba].self, "real_pruebas")
}

@Suite("Salidas reales del backend", .serialized, .estadoDePruebaPropio)
@MainActor
struct FuenteUnicaRealTests {
    // MARK: Recomendados

    @Test("recomendaciones.json real se decodifica aunque `parametros` sea null")
    func recomendacionesReales() throws {
        let cache = try Fixture.decodificar(CacheRecomendaciones.self, "real_recomendaciones")
        #expect(!cache.candidatos.isEmpty)
        #expect(cache.candidatos.contains { $0.parametros == nil })
        #expect(cache.candidatos.contains { $0.parametros != nil })
        #expect(cache.fechaParsed != nil)
    }

    @Test("Recomendados con el caché real llega a «listo/obsoleto», no a «formato no válido»")
    func almacenRecomendadosReal() async throws {
        struct LectorReal: LectorRecomendaciones {
            func caché() throws -> CacheRecomendaciones {
                try Fixture.decodificar(CacheRecomendaciones.self, "real_recomendaciones")
            }
        }
        let almacen = AlmacenRecomendados(lector: LectorReal(), ahora: { .distantPast })
        await almacen.cargarCache()
        #expect(almacen.cache.fase == .listo)
        #expect(almacen.cache.valor?.candidatos.isEmpty == false)
    }

    // MARK: Descargas

    @Test("La cola real (entrada y resumen como objetos, fechas numéricas, sin archivos) se lee")
    func colaReal() async throws {
        let almacen = AlmacenDescargas(cliente: BackendCliente(ejecutor: ejecutorReal()))
        await almacen.cargarCola()
        #expect(almacen.faseCola == .listo)
        let descarga = try #require(almacen.cola.first)
        #expect(descarga.estado == "hecho")
        #expect(descarga.entrada == "local:Qwen/Qwen3.5-0.8B")
        #expect(descarga.resumen == "Qwen/Qwen3.5-0.8B (ya en DiscoTrabajo)")
        #expect(descarga.archivos.isEmpty)
        let fecha = FormatoNumeros.fecha(texto: descarga.actualizado)
        #expect(fecha.range(of: #"^\d{2}/\d{2}/\d{2} \d{2}:\d{2}$"#, options: .regularExpression) != nil)
    }

    // MARK: Una sola cifra y un solo estado

    @Test("Inkling: 94,5 tok/s publicados y el mismo estado en Inicio e Inventario")
    func inicioEInventarioCoinciden() async throws {
        for activo in [false, true] {
            let datos = activo ? try estadoConInklingActivo() : nil
            let almacen = AlmacenApp(
                cliente: BackendCliente(ejecutor: ejecutorReal(estadoApp: datos)),
                lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil, pruebasDatos: try pruebasReales()),
                ahora: { MarcaFrescura.parsear("2026-11-24T16:05:00+00:00") ?? Date() })
            await almacen.cargarInicio()
            await almacen.cargarInventario()

            let enInicio = try #require(almacen.inicio.valor?.resumenes.first { $0.id == "inkling-2-mini" })
            let enInventario = try #require(almacen.inventario.valor?.first { $0.id == "inkling-2-mini" })

            // Rendimiento: el benchmark publicado del motor actual (mtplx), no la prueba corta.
            #expect(enInicio.tokS == 94.52)
            #expect(enInventario.tokS == 94.52)
            #expect(enInicio == enInventario.resumen)
            #expect(enInicio.publicado?.motor == "mtplx")
            #expect(enInicio.publicado?.versionMotor == "2.13.3")
            #expect(enInicio.publicado?.pasadas == 3)
            #expect(enInicio.publicado?.fechaTexto.hasPrefix("27/11/26 ") == true)
            #expect(enInicio.rendimientoTexto == "94,5 tok/s")
            // Las pruebas cortas (69,9; 31,5…) quedan como dato secundario «orientativo».
            #expect(enInicio.orientativo.map { $0.tokS != 94.52 && $0.detalle.contains("orientativa") } == true)
            #expect(enInventario.tokFuente.contains("3 pasadas"))
            #expect(enInventario.tokFuente.contains("2.13.3"))

            // Estado: el mismo en las dos pantallas y el mismo que `modelos-control estado`.
            #expect(enInicio.estado == (activo ? .activo : .ocioso))
            #expect(enInventario.estado == enInicio.estado)
            #expect(almacen.inicio.valor?.activo?.id == (activo ? "inkling-2-mini" : nil))
        }
    }

    @Test("Sin benchmark del motor actual: «Sin benchmark» y la fuente dice que la cifra es de uso real")
    func sinBenchmark() async throws {
        let estado = try Fixture.decodificar(RespuestaEstadoApp.self, "real_estado_app")
        let qwen = try #require(estado.modelos.first { $0.id == "qwen3.5-0.8b" })
        // El `tok_s` del estado mezcla pruebas cortas (90,9): no es rendimiento publicado.
        #expect(qwen.tokS == 90.9)
        let medidas = try Fixture.decodificar(RespuestaMedidas.self, "real_medidas")
        let resumen = ResumenModelo.construir(modelo: qwen, medidas: medidas, pruebas: try pruebasReales())
        #expect(resumen.publicado == nil)
        #expect(resumen.tokS == nil)
        #expect(resumen.rendimientoTexto == "Sin benchmark")
        #expect(resumen.fuente.hasPrefix("Uso real: "))
    }

    @Test("`estado` y `estado-app` reales describen el mismo estado por modelo")
    func estadoYEstadoAppCoinciden() throws {
        struct Estado: Decodable { let modelos: [ModeloSnapshot] }
        let crudo = try Fixture.objeto("real_estado")
        let modelosCrudos = try #require(crudo["modelos"] as? [[String: Any]])
        let app = try Fixture.decodificar(RespuestaEstadoApp.self, "real_estado_app")
        #expect(modelosCrudos.count == app.modelos.count)
        for (crudo, modelo) in zip(modelosCrudos, app.modelos) {
            #expect(crudo["id"] as? String == modelo.id)
            #expect(crudo["activo"] as? Bool == modelo.activo)
            #expect(crudo["trabajando"] as? Bool == modelo.trabajando)
        }
    }

    // MARK: Formato único

    @Test("Fechas dd/mm/aa hh:mm, contexto, decimales con coma y plurales")
    func formatoUnico() throws {
        var componentes = DateComponents(year: 2026, month: 11, day: 3, hour: 8, minute: 5)
        componentes.timeZone = .current
        let fecha = try #require(Calendar(identifier: .gregorian).date(from: componentes))
        #expect(FormatoNumeros.fecha(fecha) == "03/11/26 08:05")
        #expect(FormatoNumeros.fecha(texto: "2026-11-27 13:28:39") == "27/11/26 13:28")
        #expect(FormatoNumeros.fecha(texto: nil) == "sin fecha")
        #expect(FormatoNumeros.contexto(262_144) == "256K")
        #expect(FormatoNumeros.contexto(131_072) == "128K")
        #expect(FormatoNumeros.contexto(1_048_576) == "1M")
        #expect(FormatoNumeros.contexto(200_000) == "200K")
        #expect(FormatoNumeros.contexto(500) == "500")
        #expect(FormatoNumeros.decimal(94.52) == "94,5")
        #expect(FormatoNumeros.tokS(69.9) == "69,9 tok/s")
        #expect(FormatoNumeros.plural(1, "archivo", "archivos") == "1 archivo")
        #expect(FormatoNumeros.plural(0, "archivo", "archivos") == "0 archivos")
        #expect(FormatoNumeros.plural(12_000, "archivo", "archivos") == "12.000 archivos")
    }
}

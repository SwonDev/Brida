//
//  RazonRecomendadosAlmacenTests.swift — lista, ocultos y orden
//
//  Comprueba el comportamiento del almacén contra dobles: sin inventario ni
//  red, el cableado de razón/orden/ocultos se ve por la interfaz pública.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Almacén: orden, ocultos e instalación simulada", .serialized, .estadoDePruebaPropio)
@MainActor
struct RazonRecomendadosAlmacenTests {
    private static let gib = 1_073_741_824

    /// Caché real-forma con senales declaradas para las modalidades que se pidan.
    private func cacheConModalidades(_ modalidades: [String: String]) throws -> CacheRecomendaciones {
        var objeto = try Fixture.objeto("recomendaciones_exito")
        let candidatos = try #require(objeto["candidatos"] as? [[String: Any]])
        objeto["candidatos"] = candidatos.map { candidato -> [String: Any] in
            var mutable = candidato
            if let modalidad = modalidades[candidato["repo"] as? String ?? ""] {
                mutable["senales"] = [["fuente": "prueba", "modalidad": modalidad]] as [Any]
            }
            return mutable
        }
        return try JSONDecoder().decode(CacheRecomendaciones.self, from: Fixture.datos(objeto))
    }

    private func almacen(cache: CacheRecomendaciones? = nil, directorio: URL? = nil) throws -> AlmacenRecomendados {
        let valor: CacheRecomendaciones
        if let cache { valor = cache } else { valor = try RecomendadosDoble.cache() }
        return AlmacenRecomendados(
            lector: LectorRecomendadosDoble(valor: valor, fallo: nil),
            lectorSenales: nil,
            ahora: { .distantPast },
            directorioLocal: directorio
        )
    }

    @Test("Al instalar un modelo, la lista lo retira en orden y en silencio")
    func instalarRetira() async throws {
        let almacen = try almacen()
        await almacen.cargarCache()
        #expect(almacen.candidatosOrdenados.count == 3)
        let repo = almacen.candidatosOrdenados[0].repo
        almacen.instalarModelo(repo: repo)
        #expect(almacen.candidatosOrdenados.count == 2)
        #expect(!almacen.candidatosOrdenados.contains { $0.repo == repo })
    }

    @Test("Ordenada por uso, la lista pone arriba la modalidad que más se usa; lo recomendado no cambia")
    func usoModalidadReordena() async throws {
        let cache = try cacheConModalidades(["ccore/CCORE-Web-Coder-4B": "texto"])
        let almacen = try almacen(cache: cache)
        await almacen.cargarCache()
        #expect(almacen.candidatosOrdenados.first?.repo == "Edge0/Edge0-8B-A1B-preview")
        // Uso de una modalidad que el candidato ccore declara.
        let recomendado = almacen.recomendado?.repo
        almacen.registrarUsoModalidad("texto")
        #expect(almacen.candidatosOrdenados.first?.repo == "Edge0/Edge0-8B-A1B-preview", "usar algo no cambia lo que se recomienda")
        #expect(almacen.recomendado?.repo == recomendado)
        almacen.aplicarOrden(.uso)
        #expect(almacen.candidatosOrdenados.first?.repo == "ccore/CCORE-Web-Coder-4B")
        #expect(almacen.candidatosOrdenados.map { $0.repo }.contains("Edge0/Edge0-8B-A1B-preview"))
    }

    @Test("Ocultar con motivo oculta el candidato, lo registra y la lista lo refresca")
    func ocultoOculta() async throws {
        let directorio = DirectorioPruebaRecomendados.nuevo()
        defer { DirectorioPruebaRecomendados.quitar(directorio) }
        let almacen = try almacen(directorio: directorio)
        await almacen.cargarCache()
        let repo = almacen.candidatosOrdenados[0].repo
        almacen.ocultarModelo(repo: repo, motivo: "Ya tengo uno parecido")
        #expect(!almacen.candidatosOrdenados.contains { $0.repo == repo })
        #expect(almacen.ocultos == [repo.lowercased()])
        #expect(almacen.ocultosRegistrados.first?.motivo == "Ya tengo uno parecido")

        // Devolver lo devuelve a la lista en silencio, ordenado como antes.
        almacen.desocultarModelo(repo: repo)
        #expect(almacen.ocultos.isEmpty)
        #expect(almacen.candidatosOrdenados.contains { $0.repo == repo })
    }

    @Test("El orden se aplica a toda la lista, incluido el uso registrado")
    func ordenSeAplica() async throws {
        let cache = try cacheConModalidades(["Edge0/Edge0-8B-A1B-preview": "multimodal"])
        let almacen = try almacen(cache: cache)
        await almacen.cargarCache()

        almacen.aplicarOrden(.velocidad)
        #expect(almacen.candidatosOrdenados.map { $0.repo } == [
            "Edge0/Edge0-8B-A1B-preview",   // 222 tokens/s
            "sevren-ai/Embla1-4bit",        // 194 tokens/s
            "ccore/CCORE-Web-Coder-4B"      // 65 tokens/s
        ])

        almacen.aplicarOrden(.tamano)
        #expect(almacen.candidatosOrdenados.map { $0.repo } == [
            "Edge0/Edge0-8B-A1B-preview",   // 4.58 GB
            "ccore/CCORE-Web-Coder-4B",     // 5.18 GB
            "sevren-ai/Embla1-4bit"         // 5.62 GB
        ])

        almacen.registrarUsoModalidad("multimodal")
        almacen.aplicarOrden(.uso)
        #expect(almacen.candidatosOrdenados.map { $0.repo } == [
            "Edge0/Edge0-8B-A1B-preview",
            "ccore/CCORE-Web-Coder-4B",
            "sevren-ai/Embla1-4bit"
        ])

        // Con uso registrado del candidato directamente, el orden sigue con él arriba.
        almacen.registrarUsoModelo(repo: "sevren-ai/Embla1-4bit")
        almacen.registrarUsoModelo(repo: "sevren-ai/Embla1-4bit")
        almacen.aplicarOrden(.uso)
        #expect(almacen.candidatosOrdenados[0].repo == "sevren-ai/Embla1-4bit")
    }

}

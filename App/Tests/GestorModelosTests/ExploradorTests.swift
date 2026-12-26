//
//  ExploradorTests.swift — exploradores con fixtures y doble del ejecutor
//
//  Ninguna prueba abre red: todas las respuestas salen de Fixtures y el
//  `EjecutorBackend` es un doble que registra órdenes y stdin.
//

import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import GestorModelos

final class Registro: @unchecked Sendable {
    private let candado = NSLock()
    private var ordenes: [OrdenBackend] = []
    private var stdin: [Data] = []

    func registrar(_ orden: OrdenBackend, _ datos: Data?) {
        candado.lock()
        defer { candado.unlock() }
        ordenes.append(orden)
        if let datos { stdin.append(datos) }
    }

    func snapshot() -> (ordenes: [OrdenBackend], stdin: [Data]) {
        candado.lock()
        defer { candado.unlock() }
        return (ordenes, stdin)
    }
}

struct EjecutorRegistro: EjecutorBackend, Sendable {
    let registro: Registro
    let respuesta: @Sendable (OrdenBackend) throws -> RespuestaRunner

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        await MainActor.run { registro.registrar(orden, jsonStdin) }
        return try respuesta(orden)
    }
}

@Suite("Exploradores HF y Civitai", .serialized, .estadoDePruebaPropio)
@MainActor
struct ExploradorTests {
    func cliente(
        fixtures: [(OrdenBackend, String)],
        registro: Registro = Registro()
    ) -> ClienteCatalogo {
        ClienteCatalogo(ejecutor: EjecutorRegistro(registro: registro) { orden in
            guard let nombre = fixtures.first(where: { $0.0 == orden })?.1 else {
                throw DobleAlmacenError.sinRespuesta(orden)
            }
            return try respuestaFixture(orden, nombre).get()
        })
    }

    func objeto(_ nombre: String) throws -> [String: Any] {
        try Fixture.objeto(nombre)
    }

    func json(_ datos: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
    }

    @Test("HF: búsqueda real decodifica ítems, cursor opaco y captura")
    func buscarHF() async throws {
        let almacen = AlmacenExplorador(cliente: cliente(fixtures: [(.explorar, "hf_buscar_exito")]))
        await almacen.buscar(proveedor: .hf, consulta: "qwen", filtros: FiltrosExplorador(tarea: "image-text-to-text"))
        #expect(almacen.hf.fase == .listo)
        #expect(almacen.hf.items.count == 2)
        #expect(almacen.hf.items.allSatisfy { !$0.id.isEmpty })
        #expect(almacen.hf.cursor?.hasPrefix("mc1:") == true)
        #expect(almacen.hf.capturado == "2026-11-24T10:16:41+00:00")
        #expect(almacen.hf.items.allSatisfy { $0.cabeAhora == nil })
    }

    @Test("El objeto del otro proveedor se envía vacío: el backend lo exige")
    func filtrosDelOtroProveedor() async throws {
        let registroHF = Registro()
        await AlmacenExplorador(cliente: cliente(
            fixtures: [(.explorar, "hf_buscar_exito")], registro: registroHF
        )).buscar(proveedor: .hf, consulta: "qwen", filtros: FiltrosExplorador())
        let envioHF = try json(try #require(registroHF.snapshot().stdin.first))
        #expect((envioHF["filtros_civitai"] as? [String: Any])?.isEmpty == true)

        let registroCV = Registro()
        await AlmacenExplorador(cliente: cliente(
            fixtures: [(.explorar, "civitai_buscar_exito")], registro: registroCV
        )).buscar(proveedor: .civitai, consulta: "", filtros: FiltrosExplorador())
        let enviosCV = registroCV.snapshot().stdin
        let envioCV = try json(try #require(enviosCV.last))
        #expect((envioCV["filtros_hf"] as? [String: Any])?.isEmpty == true)
    }

    @Test("Cursor firmado: la página siguiente reenvía los mismos filtros")
    func paginacion() async throws {
        let registro = Registro()
        let almacen = AlmacenExplorador(cliente: cliente(
            fixtures: [(.explorar, "hf_buscar_exito")], registro: registro
        ))
        await almacen.buscar(proveedor: .hf, consulta: "qwen",
                             filtros: FiltrosExplorador(formato: "GGUF", cabeAhora: true))
        let envios = registro.snapshot().stdin
        let primero = try json(try #require(envios.first))
        let esperado = try #require(almacen.hf.cursor)

        await almacen.cargarMas(proveedor: .hf)
        let siguiente = try json(try #require(registro.snapshot().stdin.last))
        #expect(registro.snapshot().stdin.count == 2)
        #expect(siguiente["cursor"] as? String == esperado)
        #expect(siguiente["consulta"] as? String == primero["consulta"] as? String)
        let filtrosUno = try JSONSerialization.data(withJSONObject: primero["filtros_hf"] as Any, options: [.sortedKeys])
        let filtrosDos = try JSONSerialization.data(withJSONObject: siguiente["filtros_hf"] as Any, options: [.sortedKeys])
        #expect(filtrosUno == filtrosDos)
        #expect(almacen.hf.items.count == 2) // sin duplicados por id
    }
}

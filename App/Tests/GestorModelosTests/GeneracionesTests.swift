//  GeneracionesTests.swift — galería de generaciones (contrato real)
//
//  Allowlist, decodificación de listado y preparación de borrado/restauración.
//  Las fixtures son salidas reales de `modelos-control generaciones`: ninguna
//  prueba invoca al ejecutable real ni abre red.

import Foundation
import GestorModelosCore
import Testing

nonisolated final class RegistroGeneraciones: @unchecked Sendable {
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

nonisolated struct EjecutorGeneraciones: EjecutorBackend, Sendable {
    let datos: Data, registro: RegistroGeneraciones?

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        await MainActor.run { registro?.registrar(orden, jsonStdin) }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}

@Suite("Galería de generaciones", .estadoDePruebaPropio)
struct GeneracionesTests {
    private func cliente(_ fixture: String, registro: RegistroGeneraciones? = nil) throws -> BackendCliente {
        try BackendCliente(ejecutor: EjecutorGeneraciones(datos: Fixture.datos(fixture), registro: registro))
    }

    // MARK: Allowlist

    @Test("Los tres verbos generaciones se reconocen y regeneran sus argumentos")
    func verbosPermitidos() {
        let casos: [(argv: [String], esperado: OrdenBackend)] = [
            (["generaciones", "listar", "--json-stdin"], .generacionesListar),
            (["generaciones", "borrar", "--json-stdin"], .generacionesBorrar),
            (["generaciones", "restaurar", "--json-stdin"], .generacionesRestaurar),
        ]
        for (argv, esperado) in casos {
            let orden = OrdenBackend(argv: argv)
            #expect(orden == esperado, "Rechazado: \\(argv)")
            #expect(orden?.argumentos == argv, "Argumentos divergentes: \\(argv)")
            #expect(orden?.usaStdinJSON == true, "Debe ir por stdin JSON: \\(argv)")
            #expect(orden?.limiteStdin == 64 * 1024, "Tope de stdin inesperado: \\(argv)")
        }
    }

    @Test("Verbos generaciones con argumentos suplementarios se rechazan")
    func verbosRechazados() {
        #expect(OrdenBackend(argv: ["generaciones", "listar"]) == nil)
        #expect(OrdenBackend(argv: ["generaciones", "borrar", "--json-stdin", "extra"]) == nil)
        #expect(OrdenBackend(argv: ["generaciones", "restaurar", "--json-stdin", "--dry-run"]) == nil)
    }

    // MARK: Decodificación del listado

    @Test("El listado decodifica la respuesta real: facetas y totales")
    func listadoReal() async throws {
        let c = try cliente("generaciones_listar")
        let r = try await c.generacionesListar(ambito: "galeria")
        #expect(r.versionContrato == 1)
        #expect(r.ambito == "galeria")
        #expect(!r.elementos.isEmpty)
        #expect(r.total == r.elementos.count)
        #expect(r.error == nil)
        #expect(r.red?.usa == false)
        #expect(r.leeLlavero == false)
        #expect(r.papeleraDisponible == true)
        let tiposFacetas = r.facetas?.tipos ?? [:]
        #expect(tiposFacetas["imagen"] == 10)
        #expect(tiposFacetas["video"] == 2)
        #expect(tiposFacetas["audio_voz"] == 6)
        #expect(tiposFacetas["musica"] == 6)
        #expect(tiposFacetas["3d"] == 1)
        #expect(tiposFacetas.values.reduce(0, +) == 25)
        let primer = try #require(r.elementos.first)
        #expect(!primer.jobId.isEmpty)
        #expect(!primer.tipo.isEmpty)
        #expect(primer.salidas.count >= 1)
    }

    @Test("La ficha decodifica textos reales: prompt sin inventar negativo")
    func textosFichaReales() async throws {
        let c = try cliente("generaciones_textos")
        let r = try await c.generacionesListar(ambito: "galeria", jobId: "65609fb5", textos: true)
        #expect(r.elementos.count == 1)
        let elemento = try #require(r.elementos.first)
        #expect(elemento.jobId == "65609fb5")
        let textos = try #require(elemento.textos)
        let prompt = try #require(textos.prompt)
        #expect(!prompt.isEmpty)
        #expect(textos.negativo == nil || (textos.negativo?.isEmpty ?? false))
        #expect(elemento.textosDisponibles?.contains("prompt") == true)
        #expect(elemento.textosDisponibles?.contains("negativo") == false)
    }

    @Test("La ficha decodifica también la letra privada de Música")
    func letraFicha() throws {
        let datos = Data(#"{"prompt":"folk luminoso","negativo":null,"letra":"[verse]\nLa mañana vuelve"}"#.utf8)
        let textos = try JSONDecoder().decode(TextosGeneracion.self, from: datos)
        #expect(textos.prompt == "folk luminoso")
        #expect(textos.letra == "[verse]\nLa mañana vuelve")
    }

    @Test("Las recetas de Voz y Música decodifican sus parámetros reales")
    func recetasVozMusicaReales() async throws {
        let c = try cliente("generaciones_listar")
        let r = try await c.generacionesListar(ambito: "galeria")
        let voz = r.elementos.first { $0.tipo == "audio_voz" }
        let musica = r.elementos.first { $0.tipo == "musica" }
        let pVoz = try #require(voz?.receta?.parametros)
        #expect(pVoz.voz != nil || pVoz.velocidad != nil || pVoz.seed != nil)
        let pMusica = try #require(musica?.receta?.parametros)
        #expect(pMusica.duracion != nil)
        #expect(pMusica.pasos != nil)
        #expect(pMusica.seed != nil)
    }

    @Test("La papelera decodifica vacía con error nulo")
    func papeleraVaciaReal() async throws {
        let c = try cliente("generaciones_papelera")
        let r = try await c.generacionesListar(ambito: "papelera")
        #expect(r.ambito == "papelera")
        #expect(r.elementos.isEmpty)
        #expect(r.total == 0)
        #expect(r.error == nil)
        #expect(r.papeleraDisponible == true)
    }

    // MARK: Preparación sin efecto

    @Test("Preparar el borrado no envía confirmación y no muta nada")
    func prepararBorradoSinFirma() async throws {
        let registro = RegistroGeneraciones()
        let c = try cliente("borrar_preparar", registro: registro)
        let r = try await c.generacionesBorrarPreparar(jobIds: ["65609fb5"])
        #expect(r.estado == "preparado")
        #expect(r.elementos.count == 1)
        #expect(r.borrados?.isEmpty == true)
        #expect(r.restaurable == true)
        let huella = try #require(r.confirmacion?.huella)
        #expect(huella.hasPrefix("sha256:"))
        #expect(r.efectos?.count ?? 0 >= 1)
        let snap = registro.snapshot()
        #expect(snap.ordenes == [.generacionesBorrar], "solo debe lanzar la preparación")
        let entrada = try #require(snap.stdin.first)
        let texto = String(decoding: entrada, as: UTF8.self)
        #expect(!texto.contains("confirmacion"), "la preparación no debe enviar confirmación")
        #expect(texto.contains("65609fb5"))
    }

    @Test("Ejecutar el borrado exige la huella; la firma viaja en la entrada")
    func ejecutarBorradoFirmaddo() async throws {
        let registro = RegistroGeneraciones()
        let c = try cliente("borrar_preparar", registro: registro)
        let firma = DatosFirmaBrida(fecha: "2026-11-26T00:00:00+0000", nonce: "n-1", valor: "v-1")
        await #expect(throws: ErrorBackend.self) {
            try await c.generacionesBorrarEjecutar(jobIds: ["65609fb5"], huella: "", firma: firma)
        }
        let r = try await c.generacionesBorrarEjecutar(jobIds: ["65609fb5"], huella: "sha256:abc", firma: firma)
        #expect(r.elementos.count == 1)
        let snap = registro.snapshot()
        // Una orden fallida (sin huella) más la de ejecución.
        #expect(snap.ordenes == [.generacionesBorrar])
        let entrada = try #require(snap.stdin.last)
        let texto = String(decoding: entrada, as: UTF8.self)
        #expect(texto.contains("\"confirmacion\""))
        #expect(texto.contains("sha256:abc"))
    }

    @Test("La restauración preparada conserva el error del contrato")
    func restaurarPreparacionNoDisponible() async throws {
        let registro = RegistroGeneraciones()
        let c = try cliente("restaurar_preparar", registro: registro)
        let r = try await c.generacionesRestaurarPreparar(operacionId: "2bbf772ca45843a5")
        #expect(r.estado == "no_disponible")
        #expect(r.error?.codigo == "nada")
        #expect(r.restaurable == false)
        let snap = registro.snapshot()
        #expect(snap.ordenes == [.generacionesRestaurar])
        let entrada = try #require(snap.stdin.first)
        let texto = String(decoding: entrada, as: UTF8.self)
        #expect(!texto.contains("confirmacion"))
        #expect(texto.contains("2bbf772ca45843a5"))
    }
}

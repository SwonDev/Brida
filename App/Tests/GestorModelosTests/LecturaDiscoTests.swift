//
//  LecturaDiscoTests — leer el disco dura más que una pantalla: salir de la sección no la corta ni cuenta como fallo,
//  y con la lectura caducada se espera a la nueva.
//

import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import GestorModelos

/// Contesta en orden, y como el ejecutor real: si cancelan a quien espera, la orden acaba en `cancelado`.
private final class EjecutorConEspera: EjecutorBackend {
    private let respuestas: Mutex<[Data]>
    private let abierto: Mutex<Bool>

    /// `retenido`: no contesta hasta `soltar()`, para que cancelar llegue siempre a media lectura.
    init(_ respuestas: [Data], retenido: Bool = false) {
        self.respuestas = Mutex(respuestas)
        abierto = Mutex(!retenido)
    }

    func soltar() { abierto.withLock { $0 = true } }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        do {
            while !abierto.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
            try Task.checkCancellation()
        } catch { throw RunnerError.cancelado }
        let datos = respuestas.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}

@Suite("Leer el disco sin cortarse ni quedarse con lo viejo", .serialized, .estadoDePruebaPropio)
@MainActor
struct LecturaDiscoTests {
    private nonisolated static let vieja = "2026-11-24T13:31:00+00:00"
    private nonisolated static let nueva = "2026-11-30T12:54:13+00:00"

    /// La lectura real de la fixture, con otro estado, otra hora y el recálculo que haya en marcha.
    private static func lectura(_ estado: String = "ok", calculado: String? = nueva, trabajo: String? = nil) throws -> Data {
        var objeto = try Fixture.objeto("almacenamiento_real")
        objeto["estado"] = estado
        objeto["calculado"] = calculado ?? NSNull()
        objeto["trabajo"] = trabajo.map { ["job_id": $0] } ?? NSNull()
        if estado == "calculando" {
            for lista in ["carpetas", "huggingface", "modelos", "packs", "ollama", "huerfanos"] { objeto[lista] = [Any]() }
        }
        return try Fixture.datos(objeto)
    }

    private func app(_ respuestas: [Data]) -> AlmacenApp { app(EjecutorConEspera(respuestas)) }

    private func app(_ ejecutor: EjecutorConEspera) -> AlmacenApp {
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor),
                                 ahora: { MarcaFrescura.parsear(Self.nueva) ?? Date() })
        almacen.pausaRecalculoAlmacenamiento = .milliseconds(1)
        return almacen
    }

    @Test("Salir de Almacenamiento a media lectura no la corta ni deja un fallo")
    func salirNoCorta() async throws {
        let ejecutor = EjecutorConEspera([try Self.lectura()], retenido: true)
        let almacen = app(ejecutor)
        let vista = Task { await almacen.cargarAlmacenamiento() }
        while almacen.almacenamiento.fase != .cargando { await Task.yield() }
        vista.cancel()
        ejecutor.soltar()
        await vista.value
        #expect(almacen.almacenamiento.fase == .listo)
        #expect(almacen.almacenamiento.errorInstantanea == nil)
    }

    @Test("Con la lectura caducada se enseña lo de antes y se cambia por la nueva en cuanto el servicio la termina")
    func esperaAlRecalculo() async throws {
        let almacen = app([try Self.lectura("actualizando", calculado: Self.vieja, trabajo: "a1"),
                           try Self.lectura("actualizando", calculado: Self.vieja, trabajo: "a1"),
                           try Self.lectura()])
        await almacen.cargarAlmacenamiento()
        #expect(almacen.almacenamiento.valor?.calculado == Self.vieja)
        #expect(almacen.almacenamiento.refrescando)
        await almacen.seguimientoAlmacenamiento?.value
        #expect(almacen.almacenamiento.valor?.calculado == Self.nueva)
        #expect(almacen.almacenamiento.fase == .listo && !almacen.almacenamiento.refrescando)
    }

    @Test("Sin ninguna lectura todavía, la sección sigue cargando: vacío no es una respuesta")
    func sinCalcularSigueCargando() async throws {
        let almacen = app([try Self.lectura("calculando", calculado: nil, trabajo: "a1"), try Self.lectura()])
        await almacen.cargarAlmacenamiento()
        #expect(almacen.almacenamiento.fase == .cargando && almacen.almacenamiento.valor == nil)
        await almacen.seguimientoAlmacenamiento?.value
        #expect(almacen.almacenamiento.fase == .listo && almacen.almacenamiento.valor?.carpetas.isEmpty == false)
    }

    @Test("Si el recálculo acaba sin lectura y el servicio empieza otro, se dice y no se pregunta sin fin")
    func recalculoFallido() async throws {
        let almacen = app([try Self.lectura("actualizando", calculado: Self.vieja, trabajo: "a1"),
                           try Self.lectura("actualizando", calculado: Self.vieja, trabajo: "b2")])
        await almacen.cargarAlmacenamiento()
        await almacen.seguimientoAlmacenamiento?.value
        #expect(almacen.almacenamiento.errorInstantanea != nil && !almacen.almacenamiento.refrescando)
        #expect(almacen.almacenamiento.valor?.calculado == Self.vieja)
    }

    @Test("Se está midiendo mientras la primera respuesta pueda llegar; si falla, no", arguments: [false, true])
    func midiendoNoSeQueda(conInstantanea: Bool) async throws {
        let rota = Data("{".utf8), ejecutor = EjecutorConEspera([rota, try Self.lectura()], retenido: true)
        let almacen = app(ejecutor)
        if conInstantanea {
            almacen.almacenamiento.valor = try Fixture.decodificar(RespuestaAlmacenamiento.self, "almacenamiento_real")
            almacen.almacenamiento.fase = .obsoleto
            almacen.almacenamiento.desdeInstantanea = true
        }
        #expect(almacen.midiendoAlmacenamiento, "por empezar")
        let lectura = Task { await almacen.cargarAlmacenamiento() }
        #expect(await esperarConPlazo { almacen.generacionAlmacenamiento == 1 })
        #expect(almacen.midiendoAlmacenamiento, "en marcha")
        ejecutor.soltar()
        await lectura.value
        #expect(conInstantanea ? almacen.almacenamiento.errorInstantanea != nil : almacen.almacenamiento.valor == nil, "ha fallado")
        #expect(!almacen.midiendoAlmacenamiento, "ha fallado: ya no se mide nada")
        await almacen.cargarAlmacenamiento()
        #expect(almacen.almacenamiento.fase == .listo && !almacen.midiendoAlmacenamiento)
    }

    @Test("Un plazo agotado dice que fue el plazo")
    func causaDelPlazo() {
        let texto = AlmacenApp.textoAlmacenamiento(RunnerError.tiempoAgotado)
        #expect(texto.contains(ErrorLegible.causa(RunnerError.tiempoAgotado)))
    }

    @Test("Mirar qué se puede liberar no se cancela al cambiar de fase la vista que lo pidió")
    func limpiezaNoSeCancelaSola() async throws {
        let ejecutor = EjecutorConEspera([try Fixture.datos(try Fixture.objeto("limpieza_preparar"))], retenido: true)
        let store = AlmacenLimpieza(cliente: BackendCliente(ejecutor: ejecutor), firmador: FirmadorFalsoBrida())
        // Lo que hace `.task(id: fase == .inicial)`: la fase cambia al empezar y SwiftUI cancela la tarea.
        let vista = Task { await store.cargar() }
        while store.fase == .inicial { await Task.yield() }
        vista.cancel()
        ejecutor.soltar()
        await vista.value
        #expect(store.fase == .listo)
        #expect(store.respuesta?.elementos.isEmpty == false)
    }
}

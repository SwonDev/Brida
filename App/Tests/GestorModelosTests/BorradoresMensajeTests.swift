//
//  BorradoresMensajeTests.swift — borradores de mensaje sin enviar
//
//  Cada prueba usa su propio directorio temporal: nunca toca la recuperación real de
//  la persona. El compositor se prueba por su API pública; no hay procesos ni red.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

private final class ModoSeguroMutable: @unchecked Sendable {
    nonisolated(unsafe) var activo = false
}

@MainActor
@Suite("Borradores de mensaje sin enviar", .serialized, .estadoDePruebaPropio)
struct BorradoresMensajeTests {
    private func directorioTemporal() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("r6-13-borradores-\(UUID().uuidString)", isDirectory: true)
    }

    private func almacen(_ directorio: URL, modoSeguro: Bool = false) -> AlmacenBorradoresMensaje {
        AlmacenBorradoresMensaje(registro: AlmacenRecuperacionEstudio(directorio: directorio),
                                 modoSeguro: { modoSeguro })
    }

    private func archivo(_ directorio: URL, _ compositor: CompositorMensaje) -> URL {
        directorio.appendingPathComponent("borrador-\(compositor.rawValue).json", isDirectory: false)
    }

    @Test("Un borrador escrito sobrevive a la terminación y se ofrece al reabrir, con su registro")
    func sobreviveYSeOfrece() throws {
        let directorio = directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let escritor = almacen(directorio)
        escritor.preparar()
        escritor.guardarAhora(.asistente, texto: "Compara el modelo del faro")

        let reabierto = almacen(directorio)
        reabierto.preparar()

        #expect(reabierto.pendientes.map(\.texto) == ["Compara el modelo del faro"])
        #expect(reabierto.pendientes.first?.compositor == .asistente)
        let registro = AlmacenRecuperacionEstudio(directorio: directorio).registro(limite: 5)
        #expect(registro.first?.tipo == LineaRegistroRecuperacion.recuperado)
        #expect(registro.first?.modalidad == "asistente")
    }

    @Test("«Reanudar» devuelve el texto; «Descartar» borra el archivo y lo registra")
    func reanudarYDescartar() throws {
        let directorio = directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let escritor = almacen(directorio)
        escritor.preparar()
        escritor.guardarAhora(.chat, texto: "Borrador de chat")

        let reanudado = almacen(directorio)
        reanudado.preparar()
        #expect(reanudado.reanudar(.chat) == "Borrador de chat")
        #expect(reanudado.pendientes.isEmpty)
        #expect(FileManager.default.fileExists(atPath: archivo(directorio, .chat).path))

        let descartado = almacen(directorio)
        descartado.preparar()
        descartado.descartar(.chat)
        #expect(!FileManager.default.fileExists(atPath: archivo(directorio, .chat).path))
        let registro = AlmacenRecuperacionEstudio(directorio: directorio).registro(limite: 5)
        #expect(registro.first?.tipo == LineaRegistroRecuperacion.descartado)
        #expect(almacen(directorio).pendientes.isEmpty)
    }

    @Test("Reanudar conserva el texto actual de Asistente y Chat")
    func reanudarCombinaSinPerderTextoActual() throws {
        for compositor in CompositorMensaje.allCases {
            let directorio = directorioTemporal()
            defer { try? FileManager.default.removeItem(at: directorio) }
            let escritor = almacen(directorio)
            escritor.preparar()
            escritor.guardarAhora(compositor, texto: "Borrador recuperado")

            let reabierto = almacen(directorio)
            reabierto.preparar()
            let texto = reabierto.reanudar(compositor, conservando: "Texto ya escrito")
            let copia = try JSONDecoder().decode(
                BorradorMensajeRecuperacion.self,
                from: Data(contentsOf: archivo(directorio, compositor)))

            #expect(texto == "Texto ya escrito\n\nBorrador recuperado")
            #expect(copia.texto == "Texto ya escrito\n\nBorrador recuperado")
            #expect(reabierto.pendientes.isEmpty)
        }
    }

    @Test("En modo seguro no se lee ni se escribe ningún borrador: queda intacto")
    func modoSeguroNoTocaNada() throws {
        let directorio = directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let escritor = almacen(directorio)
        escritor.preparar()
        escritor.guardarAhora(.asistente, texto: "intacto")
        let antes = try Data(contentsOf: archivo(directorio, .asistente))

        let seguro = almacen(directorio, modoSeguro: true)
        seguro.preparar()
        seguro.guardarAhora(.asistente, texto: "nuevo")

        #expect(seguro.pendientes.isEmpty)
        #expect(try Data(contentsOf: archivo(directorio, .asistente)) == antes)
    }

    @Test("Si se activa el modo seguro con un borrador pendiente, Reanudar y Descartar conservan el archivo")
    func modoSeguroProtegeBorradorPendiente() throws {
        let directorio = directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let escritor = almacen(directorio)
        escritor.preparar()
        escritor.guardarAhora(.asistente, texto: "mensaje recuperable")

        let modo = ModoSeguroMutable()
        let recuperado = AlmacenBorradoresMensaje(
            registro: AlmacenRecuperacionEstudio(directorio: directorio),
            modoSeguro: { modo.activo })
        recuperado.preparar()
        let antes = try Data(contentsOf: archivo(directorio, .asistente))
        modo.activo = true

        recuperado.descartar(.asistente)
        let texto = recuperado.reanudar(.asistente)

        #expect(texto == nil)
        #expect(recuperado.pendientes.map(\.texto) == ["mensaje recuperable"])
        #expect(try Data(contentsOf: archivo(directorio, .asistente)) == antes)
        #expect(recuperado.aviso?.contains("modo seguro protege") == true)
        #expect(AlmacenRecuperacionEstudio(directorio: directorio).registro(limite: 5)
            .allSatisfy { $0.tipo != LineaRegistroRecuperacion.descartado })
    }

    @Test("Un borrador que no cumple la forma se retira y no se ofrece")
    func invalidoSeRetira() throws {
        let directorio = directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
        try Data("{\"version\":2,\"compositor\":\"chat\",\"texto\":\"x\",\"guardadoEn\":0}".utf8)
            .write(to: archivo(directorio, .chat))

        let lectura = almacen(directorio)
        lectura.preparar()

        #expect(lectura.pendientes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: archivo(directorio, .chat).path))
    }

    @Test("«Enviado» retira el borrador; un texto vacío también; uno por encima del límite no se guarda")
    func enviadoVacioYLimite() throws {
        let directorio = directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let escritor = almacen(directorio)
        escritor.preparar()

        escritor.guardarAhora(.asistente, texto: "mensaje")
        escritor.enviado(.asistente)
        #expect(!FileManager.default.fileExists(atPath: archivo(directorio, .asistente).path))

        escritor.guardarAhora(.chat, texto: "   ")
        #expect(!FileManager.default.fileExists(atPath: archivo(directorio, .chat).path))

        let largo = String(repeating: "a", count: BorradorMensajeRecuperacion.longitudMaxima + 1)
        escritor.guardarAhora(.chat, texto: largo)
        #expect(!FileManager.default.fileExists(atPath: archivo(directorio, .chat).path))
        #expect(escritor.aviso?.contains("supera el límite de recuperación") == true)
    }

    @Test("Un borrador solo vale con texto y la versión actual")
    func validez() throws {
        #expect(BorradorMensajeRecuperacion(compositor: .chat, texto: "hola").esValido)
        #expect(!BorradorMensajeRecuperacion(compositor: .chat, texto: "  ").esValido)
        let otraVersion = try JSONDecoder().decode(BorradorMensajeRecuperacion.self, from:
            Data("{\"version\":2,\"compositor\":\"chat\",\"texto\":\"x\",\"guardadoEn\":0}".utf8))
        #expect(!otraVersion.esValido)
    }

    @Test("Los nombres de modalidad llevan tildes y no muestran identificadores")
    func nombresConTildes() {
        #expect(ModalidadRecuperacion.nombre("video") == "Vídeo")
        #expect(ModalidadRecuperacion.nombre("musica") == "Música")
        #expect(ModalidadRecuperacion.nombre("asistente") == "Asistente")
        #expect(ModalidadRecuperacion.nombre("chat") == "Chat")
    }
}

@Suite("Modo seguro en el ejecutor y en el Asistente", .estadoDePruebaPropio)
struct ModoSeguroTests {
    @Test("En modo seguro el ejecutor rechaza las órdenes que cargan o lanzan, sin crear proceso")
    func rechazaArranques() async {
        let runner = BackendProcessRunner(modoSeguro: { true })
        let arranques: [OrdenBackend] = [.modeloCargar("qwen"), .modeloReiniciar("qwen"), .generar,
                                         .servidorMotorConfirmar, .trabajoIniciar, .vlmServicioIniciar]
        for orden in arranques {
            await #expect(throws: RunnerError.modoSeguro) { try await runner.ejecutar(orden) }
        }
    }

    @Test("La tabla de modo seguro deja pasar la lectura, la descarga y la liberación")
    func dejaPasarLecturas() {
        #expect(!ModoSeguro.bloqueaOrden(.descargas))
        #expect(!ModoSeguro.bloqueaOrden(.modeloDescargar("qwen")))
        #expect(!ModoSeguro.bloqueaOrden(.modeloLiberar("qwen")))
        #expect(!ModoSeguro.bloqueaOrden(.cuentas))
    }

    @Test("El inventario de modo seguro no afirma que la cola de descargas esté pausada")
    func modoSeguroExplicaLaColaConVerdad() {
        let inventario = ModoSeguro.deshabilitados().joined(separator: " ").lowercased()
        #expect(inventario.contains("las descargas en marcha continúan"))
        #expect(!inventario.contains("cola de descargas en pausa"))
    }

    @Test("El inventario visible enumera todas las reglas de bloqueo")
    func inventarioVisibleEnumeraReglasDeBloqueo() {
        let inventario = ModoSeguro.deshabilitados().joined(separator: " ").lowercased()
        #expect(inventario.contains("asistente"))
        #expect(inventario.contains("repara"))
        #expect(Array(ModoSeguro.deshabilitados().dropLast(2)) == [
            "No se encienden modelos ni se prueban motores.",
            "El Estudio no crea nada nuevo ni se instala nada.",
            "El Asistente no contesta ni repara."
        ])
        let representantesPorRegla: [[OrdenBackend]] = [
            [.modeloCargar("qwen"), .modeloReiniciar("qwen"), .servidorMotorPreparar(accion: "iniciar", instancia: "x")],
            [.generar, .planEjecutar("x"), .vlmServicioIniciar],
            [.asistenteAplicar("x"), .asistir]
        ]
        #expect(representantesPorRegla.allSatisfy { $0.allSatisfy(ModoSeguro.bloqueaOrden) })
    }

    @Test("El compositor del Asistente no envía en modo seguro y lo explica")
    func asistenteBloqueado() {
        let bloqueado = bloqueoEnvioAsistente(
            modoSeguro: true, texto: "enlace", tarea: .muestreoFicha, ocupado: false,
            modelosConversacion: [], modelo: "", herramientasUsadas: 0)
        #expect(bloqueado == .modoSeguro)
        #expect(BloqueoEnvioAsistente.modoSeguro.explicacion != nil)
        let libre = bloqueoEnvioAsistente(
            modoSeguro: false, texto: "enlace", tarea: .muestreoFicha, ocupado: false,
            modelosConversacion: [], modelo: "", herramientasUsadas: 0)
        #expect(libre == nil)
    }
}

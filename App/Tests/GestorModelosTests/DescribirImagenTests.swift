//
//  DescribirImagenTests.swift — «Describir imagen» sin red
//
//  Pruebas de comportamiento con un doble del ejecutor del runner: nunca se
//  invoca al mlx-vlm real ni se toca el almacén de Brida. Cubren el contrato
//  del cliente (sobre de éxito, sobre de error tipado con acción «instalar» y
//  contrato inválido) y las fases del almacén de la hoja (listo, vacío, fallo,
//  cancelación) más la forma cerrada de la orden.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Registro de órdenes del doble; un actor es seguro bajo concurrencia estricta.
actor RegistroOrdenesDescripcion {
    private(set) var ordenes: [OrdenBackend] = []
    func registrar(_ orden: OrdenBackend) { ordenes.append(orden) }
    func instantanea() -> [OrdenBackend] { ordenes }
}

/// Doble del ejecutor: registra la orden y responde con un resultado fijado.
struct EjecutorDescripcionFalso: EjecutorBackend, Sendable {
    let registro: RegistroOrdenesDescripcion
    let responder: @Sendable (OrdenBackend) -> Result<RespuestaRunner, RunnerError>

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        await registro.registrar(orden)
        return try responder(orden).get()
    }
}

/// Doble que nunca responde por sí solo: solo termina cuando se cancela la
/// tarea, como el runner real al recibir SIGTERM/SIGINT.
nonisolated struct EjecutorLentoFalso: EjecutorBackend, Sendable {
    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(10))
        }
        throw RunnerError.cancelado
    }
}

/// Sobres JSON de prueba. `nonisolated` para que el doble (@Sendable) los use
/// fuera del actor principal, igual que los fixtures de los tests vecinos.
nonisolated private enum SobreDescripcion {
    /// Éxito: la descripción válida y el modelo que la produjo.
    static let exito = #"{"version_contrato":1,"estado":"ok","error":null,"texto":"Un zorro rojo con una bufanda azul camina por la nieve.","modelo":{"repo":"mlx-community/SmolVLM-256M-Instruct-4bit","revision":"69cb5195f414ceb6398c5581254673d2c6c8d0d8","papel":"descripcion"},"duracion_s":3.25}"#
    /// Error tipado: falta el motor y la acción es instalarlo.
    static let faltaMotor = #"{"version_contrato":1,"estado":"error","error":{"codigo":"motor","mensaje":"Falta el motor mlx-vlm. Instálalo desde Motores para describir la imagen."},"accion":{"accion":"instalar","motor":"mlx-vlm"}}"#
    /// Salida no válida: el modelo no devolvió texto.
    static let salidaNoValida = #"{"version_contrato":1,"estado":"error","error":{"codigo":"salida-no-valida","mensaje":"El modelo no devolvió una descripción legible."}}"#
    /// Estado «ok» pero texto vacío: también es un resultado vacío.
    static let textoVacio = #"{"version_contrato":1,"estado":"ok","error":null,"texto":"   ","modelo":null,"duracion_s":1.0}"#
}

@Suite("Describir imagen sin red", .serialized, .estadoDePruebaPropio)
@MainActor
struct DescribirImagenTests {

    /// Cliente con doble + su registro de órdenes.
    private func doble(
        _ responder: @escaping @Sendable (OrdenBackend) -> Result<RespuestaRunner, RunnerError>
    ) -> (BackendCliente, RegistroOrdenesDescripcion) {
        let registro = RegistroOrdenesDescripcion()
        return (BackendCliente(ejecutor: EjecutorDescripcionFalso(registro: registro, responder: responder)), registro)
    }

    private func esperar(_ condicion: @MainActor () -> Bool) async {
        for _ in 0..<300 {
            if condicion() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: Cliente

    @Test("El cliente devuelve el sobre de éxito con texto, modelo y duración")
    func exito() async throws {
        let (cliente, _) = doble { _ in
            .success(RespuestaRunner(orden: .descripcionImagen("/gato.png"), codigoSalida: 0,
                                     datos: Data(SobreDescripcion.exito.utf8)))
        }
        let respuesta = try await cliente.describirImagen("/gato.png")
        #expect(respuesta.versionContrato == 1)
        #expect(respuesta.estado == "ok")
        #expect(respuesta.error == nil)
        #expect(respuesta.texto == "Un zorro rojo con una bufanda azul camina por la nieve.")
        #expect(respuesta.modelo?.repo == "mlx-community/SmolVLM-256M-Instruct-4bit")
        #expect(respuesta.modelo?.papel == "descripcion")
        #expect(respuesta.duracionS == 3.25)
        #expect(respuesta.accion == nil)
    }

    @Test("Un fallo tipado sale con código de error pero el sobre se lee igualmente")
    func errorTipadoConAccion() async throws {
        let (cliente, registro) = doble { _ in
            .success(RespuestaRunner(orden: .descripcionImagen("/gato.png"), codigoSalida: 2,
                                     datos: Data(SobreDescripcion.faltaMotor.utf8)))
        }
        let respuesta = try await cliente.describirImagen("/gato.png")
        #expect(respuesta.error?.codigo == "motor")
        #expect(respuesta.error?.mensaje.contains("mlx-vlm") == true)
        #expect(respuesta.accion?.accion == "instalar")
        #expect(respuesta.accion?.motor == "mlx-vlm")
        let ordenes = await registro.instantanea()
        #expect(ordenes == [.descripcionImagen("/gato.png")])
    }

    @Test("Un sobre que no cumple el contrato se rechaza con datosNoValidos")
    func contratoInvalido() async {
        let (cliente, _) = doble { _ in
            .success(RespuestaRunner(orden: .descripcionImagen("/gato.png"), codigoSalida: 0,
                                     datos: Data(#"{"version_contrato":2,"estado":"ok"}"#.utf8)))
        }
        await #expect(throws: ErrorBackend.datosNoValidos("la respuesta de la descripción no cumple el contrato")) {
            try await cliente.describirImagen("/gato.png")
        }
    }

    // MARK: Almacén de la hoja

    @Test("Éxito: la hoja queda lista con el texto y la orden viaja por argv")
    func exitoLista() async {
        let (cliente, registro) = doble { _ in
            .success(RespuestaRunner(orden: .descripcionImagen("/gato.png"), codigoSalida: 0,
                                     datos: Data(SobreDescripcion.exito.utf8)))
        }
        let almacen = AlmacenDescribirImagen(cliente: cliente)
        almacen.describir("/gato.png")
        await esperar { almacen.fase == .listo }
        #expect(almacen.fase == .listo)
        #expect(almacen.texto == "Un zorro rojo con una bufanda azul camina por la nieve.")
        #expect(almacen.ruta == "/gato.png")
        #expect(almacen.errorCodigo == nil)
        // La orden cerrada: la ruta viaja por argv, nunca como cadena de shell.
        let ordenes = await registro.instantanea()
        #expect(ordenes.last?.argumentos == ["describir-imagen", "/gato.png", "--json"])
    }

    @Test("Falta el motor: fallo con su acción de instalar")
    func faltaMotor() async {
        let (cliente, _) = doble { _ in
            .success(RespuestaRunner(orden: .descripcionImagen("/gato.png"), codigoSalida: 2,
                                     datos: Data(SobreDescripcion.faltaMotor.utf8)))
        }
        let almacen = AlmacenDescribirImagen(cliente: cliente)
        almacen.describir("/gato.png")
        await esperar { almacen.fase == .fallo }
        #expect(almacen.fase == .fallo)
        #expect(almacen.errorCodigo == "motor")
        #expect(almacen.motorPorInstalar == "mlx-vlm")
        #expect(almacen.errorMensaje?.contains("mlx-vlm") == true)
    }

    @Test("Salida no válida: la hoja queda en vacío, no en un fallo genérico")
    func salidaNoValidaEsVacio() async {
        let (cliente, _) = doble { _ in
            .success(RespuestaRunner(orden: .descripcionImagen("/gato.png"), codigoSalida: 3,
                                     datos: Data(SobreDescripcion.salidaNoValida.utf8)))
        }
        let almacen = AlmacenDescribirImagen(cliente: cliente)
        almacen.describir("/gato.png")
        await esperar { almacen.fase == .vacio }
        #expect(almacen.fase == .vacio)
        #expect(almacen.errorCodigo == "salida-no-valida")
    }

    @Test("Estado ok con texto vacío también es un resultado vacío")
    func textoVacioEsVacio() async {
        let (cliente, _) = doble { _ in
            .success(RespuestaRunner(orden: .descripcionImagen("/gato.png"), codigoSalida: 0,
                                     datos: Data(SobreDescripcion.textoVacio.utf8)))
        }
        let almacen = AlmacenDescribirImagen(cliente: cliente)
        almacen.describir("/gato.png")
        await esperar { almacen.fase == .vacio }
        #expect(almacen.fase == .vacio)
        #expect(almacen.texto.isEmpty)
    }

    @Test("Un fallo de transporte se muestra como causa legible")
    func transporteFalla() async {
        let (cliente, _) = doble { _ in .failure(RunnerError.procesoNoDisponible) }
        let almacen = AlmacenDescribirImagen(cliente: cliente)
        almacen.describir("/gato.png")
        await esperar { almacen.fase == .fallo }
        #expect(almacen.fase == .fallo)
        #expect(almacen.errorMensaje == ErrorLegible.causa(RunnerError.procesoNoDisponible))
        #expect(almacen.motorPorInstalar == nil)
    }

    @Test("Cancelar una carga en curso vuelve al estado inactivo")
    func cancelarVuelveInactivo() async {
        let almacen = AlmacenDescribirImagen(cliente: BackendCliente(ejecutor: EjecutorLentoFalso()))
        almacen.describir("/gato.png")
        // `describir` fija «cargando» de forma síncrona; la tarea aún no corre en el actor.
        #expect(almacen.fase == .cargando)
        almacen.cancelar()
        #expect(almacen.fase == .inactivo)
        #expect(almacen.texto.isEmpty)
        #expect(almacen.errorMensaje == nil)
    }
}
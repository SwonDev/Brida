//
//  BackendCliente+ServiciosVoz.swift — arranque y parada de servicios locales
//
//  Ningún método arranca nada al abrir la pestaña: solo se llaman desde una
//  acción explícita de la persona. Las órdenes ya están en la allowlist del
//  runner y no exponen argv libre.
//

import Foundation

extension BackendCliente {
    public func vozServicioEstado() async throws -> EstadoServicioVoz {
        try await estadoServicio(.vozServicioEstado)
    }

    public func vozServicioIniciar() async throws -> EstadoServicioVoz {
        try await estadoServicio(.vozServicioIniciar)
    }

    /// Servicio solo con la voz elegida, para las respuestas de manos libres.
    public func vozServicioIniciarTTS() async throws -> EstadoServicioVoz {
        try await estadoServicio(.vozServicioIniciarTTS)
    }

    public func vozServicioParar() async throws -> EstadoServicioVoz {
        try await estadoServicio(.vozServicioParar)
    }

    /// Modelos instalados para hablar y escuchar, el elegido y sus medidas.
    public func vozOpciones() async throws -> OpcionesVoz {
        try await leerServicio(.vozServicioOpciones)
    }

    /// Guarda la elección de la persona o vuelve a la automática (`modelo` nulo).
    public func vozElegir(_ entrada: EntradaElegirVoz) async throws -> OpcionesVoz {
        try await leerServicio(.vozServicioElegir, stdin: try JSONEncoder().encode(entrada))
    }

    /// Lanza el banco en español, inglés y chino. Devuelve su trabajo.
    public func vozMedir() async throws -> RespuestaMedirVoz {
        try await leerServicio(.vozServicioMedir, stdin: Data(#"{"version_contrato":1}"#.utf8))
    }

    public func vozBancoEstado(jobId: String) async throws -> EstadoBancoVoz {
        try await leerServicio(.trabajoEstado(jobId), errorEnDatos: true)
    }

    public func vozBancoCancelar(jobId: String) async throws -> EstadoBancoVoz {
        try await leerServicio(.trabajoCancelar(jobId), errorEnDatos: true)
    }

    public func haruServicioEstado() async throws -> EstadoServicioVoz {
        try await estadoServicio(.haruServicioEstado)
    }

    public func haruServicioParar() async throws -> EstadoServicioVoz {
        try await estadoServicio(.haruServicioParar)
    }

    public func haruServicioIniciar(_ entrada: EntradaHaruServicio) async throws -> EstadoServicioVoz {
        let datos = try JSONEncoder().encode(entrada)
        let respuesta = try await ejecutor.ejecutar(.haruServicioIniciar, jsonStdin: datos)
        return try decodificarServicio(respuesta)
    }

    /// El mismo servicio, con la voz de SherryOmni y el dictado: contesta el Asistente.
    public func vozAsistenteIniciar(_ entrada: EntradaVozAsistente) async throws -> EstadoServicioVoz {
        try decodificarServicio(await ejecutor.ejecutar(.haruServicioIniciar, jsonStdin: try JSONEncoder().encode(entrada)))
    }

    /// Conversación con SherryOmni entera. Con `preparando` en la respuesta, hay que repetir la petición.
    public func conversacionSherryIniciar(_ entrada: EntradaConversacionSherry) async throws -> EstadoServicioVoz {
        try decodificarServicio(await ejecutor.ejecutar(.haruServicioIniciar, jsonStdin: try JSONEncoder().encode(entrada)))
    }

    /// `errorEnDatos`: el error de un trabajo terminado es parte de su estado, no un fallo de la orden.
    private func leerServicio<T: Decodable>(_ orden: OrdenBackend, stdin: Data? = nil,
                                            errorEnDatos: Bool = false) async throws -> T {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: stdin)
        let valor = Result { try JSONDecoder().decode(T.self, from: respuesta.datos) }
        if errorEnDatos, case let .success(estado) = valor { return estado }
        try comprobarServicio(respuesta)
        do {
            return try valor.get()
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    private func estadoServicio(_ orden: OrdenBackend) async throws -> EstadoServicioVoz {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: nil)
        return try decodificarServicio(respuesta)
    }

    private func comprobarServicio(_ respuesta: RespuestaRunner) throws {
        let sobre = respuesta.contrato
            ?? (try? JSONDecoder().decode(SobreContratoComun.self, from: respuesta.datos))
        if let sobre, case let .fallo(codigo, mensaje) = sobre.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        try respuesta.comprobarSalida()
    }

    private func decodificarServicio(_ respuesta: RespuestaRunner) throws -> EstadoServicioVoz {
        try comprobarServicio(respuesta)
        do {
            let estado = try JSONDecoder().decode(EstadoServicioVoz.self, from: respuesta.datos)
            if let codigo = estado.errorCodigo {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: estado.errorMensaje ?? TextosZona02e.t("core.backend-cliente-servicios-voz.error-servicio"))
            }
            return estado
        } catch let error as ErrorBackend {
            throw error
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}

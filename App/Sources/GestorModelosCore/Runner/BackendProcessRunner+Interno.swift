//
//  BackendProcessRunner+Interno.swift — preparación sin disco y plazo inyectado
//

import Foundation

extension BackendProcessRunner {
    func preparar(_ orden: OrdenBackend, jsonStdin: Data?,
                  alProgreso: (@Sendable (ProgresoBackend) -> Void)? = nil) throws -> Preparado {
        // La conversión se enruta a `mcode-servidor`; el resto al binario de control.
        let binario = orden.esConversion ? configuracion.binarioConversion : configuracion.binario
        // La conversión vive en mcode-servidor; solo modelos-control recibe la puerta Rust.
        let puertaBrida = orden.esConversion ? nil : configuracion.puertaBrida
        // Ruta absoluta y ejecutable real: un binario ausente se nombra como tal
        // en lugar de llegar a `Process.run()` como un error genérico.
        var esCarpeta: ObjCBool = false
        let ruta = binario.path
        guard ruta.hasPrefix("/"),
              FileManager.default.fileExists(atPath: ruta, isDirectory: &esCarpeta), !esCarpeta.boolValue,
              FileManager.default.isExecutableFile(atPath: ruta)
        else { throw RunnerError.procesoNoDisponible }
        let datos = try validarStdin(orden, jsonStdin)
        // Ni stdin ni stdout/stderr se materializan en disco: todo viaja por Pipe.
        let control = try ProcesoControl(
            binario: binario,
            argumentos: orden.argumentos,
            entorno: EntornoProceso.construir(desde: configuracion.entornoBase,
                                              reenviaPrueba: configuracion.reenviaAislamientoPrueba,
                                              puertaBrida: puertaBrida,
                                              binario: binario,
                                              idiomaOrden: IdiomaApp.codigoActivoEnProceso),
            entrada: datos,
            limiteSalida: configuracion.limiteBytesSalida,
            gracia: orden.graciaTerminacion ?? configuracion.graciaTerminacion,
            alProgreso: alProgreso
        )
        return Preparado(orden: orden, control: control)
    }

    func validarStdin(_ orden: OrdenBackend, _ datos: Data?) throws -> Data? {
        guard let datos else {
            if orden.usaStdinJSON { throw RunnerError.stdinNoEsJSON }
            return nil
        }
        guard orden.usaStdinJSON else { throw RunnerError.stdinNoPermitido }
        guard !datos.isEmpty, datos.count <= orden.limiteStdin else { throw RunnerError.stdinExcesivo }
        guard let objeto = (try? JSONSerialization.jsonObject(with: datos)) as? [String: Any] else {
            throw RunnerError.stdinNoEsJSON
        }
        if !orden.stdinSinVersionContrato {
            guard let version = objeto["version_contrato"] as? Int, version == 1 else {
                throw RunnerError.stdinNoEsJSON
            }
        }
        return datos
    }

    func ejecutar(preparado: Preparado) async throws -> RespuestaRunner {
        guard try preparado.control.iniciar() else { throw RunnerError.cancelado }
        do {
            try await correrConLimite(preparado.control,
                                      plazo: preparado.orden.tiempoMaximo ?? configuracion.limiteTiempo)
        } catch let error as RunnerError {
            throw error
        } catch {
            throw RunnerError.cancelado
        }
        if Task.isCancelled { throw RunnerError.cancelado }

        let recolectado = await preparado.control.salida()
        guard !recolectado.excedido else { throw RunnerError.salidaExcesiva }
        let datos = recolectado.datos
        let errorEstandar = recolectado.errores
        let codigo = preparado.control.codigoSalida
        var sobre: SobreContratoComun?
        if preparado.orden.usaContratoComun {
            do { sobre = try JSONDecoder().decode(SobreContratoComun.self, from: datos) }
            catch { throw RunnerError.contratoInvalido }
        }
        if let sobre, let jobId = sobre.jobId {
            // Las consultas genéricas (trabajo estado) NO reclasifican la familia conocida.
            if let familia = preparado.orden.familiaTrabajo ?? trabajos[jobId]?.familia {
                var registro = trabajos[jobId] ?? SeguimientoTrabajo(
                    jobId: jobId, familia: familia, estado: sobre.estado, error: sobre.error
                )
                registro.familia = familia
                registro.estado = sobre.estado
                registro.error = sobre.error
                registro.terminal = esEstadoTerminal(sobre.estado)
                trabajos[jobId] = registro
            }
        }
        let respuesta = RespuestaRunner(orden: preparado.orden, codigoSalida: codigo, datos: datos,
                                        errorEstandar: errorEstandar, contrato: sobre)
        if codigo != 0, sobre == nil {
            if let motivo = respuesta.motivo { throw motivo }
            throw RunnerError.codigoSalida(codigo)
        }
        return respuesta
    }

    /// Cronómetro inyectado: al vencer pide SIGTERM + escalada a SIGKILL.
    /// El exceso agregado lo detecta `LectorSalida` desde los propios pipes.
    func correrConLimite(_ control: ProcesoControl, plazo: Duration) async throws {
        let vencida = Bandera()
        let cronometro = Task { [control, vencida, reloj = configuracion.reloj, plazo] in
            try? await reloj.esperar(plazo)
            guard !Task.isCancelled else { return }
            vencida.marcar()
            control.terminar()
        }
        defer { cronometro.cancel() }
        await control.esperarAsync()
        if vencida.valor { throw RunnerError.tiempoAgotado }
    }
}

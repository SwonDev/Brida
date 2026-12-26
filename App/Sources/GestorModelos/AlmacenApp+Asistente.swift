//
//  AlmacenApp+Asistente.swift — `asistir` y `planificar` y guardia «Antes de
//  cargar»
//
//  El texto pegado se envía tal cual al asistente local acotado. Su salida es
//  una propuesta no confiable: el plan determinista `planificar` vuelve a
//  validar todo y la guardia se consulta con el mismo verbo que una carga real.
//  Aquí no se descarga, se instala ni se ejecuta nada.
//

import Foundation
import GestorModelosCore

extension AlmacenApp {
    /// Invalida resultados que pertenecen a otra consulta. Un plan anterior
    /// no debe seguir siendo confirmable al cambiar de entrada o herramienta.
    func limpiarEstadoAutopiloto() {
        asistente.faseAutopiloto = .inactivo
        asistente.objetivoAutopiloto = nil
        asistente.diagnostico = nil
        asistente.estadoAutopiloto = nil
        asistente.planAutopiloto = nil
        asistente.jobAutopiloto = nil
        asistente.progresoAutopiloto = nil
        asistente.mensajeAutopiloto = nil
        asistente.confirmacionPlan = false
        asistente.herramientasUsadas = 0
    }

    /// Consulta acotada al asistente y, con lo que el backend confirma,
    /// prepara el plan y la previsión de memoria. Cancelable y sin red directa.
    public func consultarAsistente() async {
        let texto = asistente.entrada.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !texto.isEmpty else {
            asistente.fase = .error(TextosZona02a.t("zona02a.almacenappasistenteswift.001"))
            return
        }
        guard texto.count <= 4_096 else {
            asistente.fase = .error(TextosZona02a.t("zona02a.almacenappasistenteswift.002"))
            return
        }
        asistente.fase = .consultando
        asistente.mensaje = nil
        asistente.respuesta = nil
        asistente.plan = nil
        asistente.guardia = nil
        // Un solo resultado: el plan de `planificar` y el diagnóstico/plan de
        // `autopiloto` no conviven.
        limpiarEstadoAutopiloto()
        let adjuntos: [ContenidoAdjuntoAsistente]
        do {
            adjuntos = try await LectorAdjuntosAsistente.leerTodos(asistente.adjuntos)
        } catch {
            asistente.fase = .error(error.mensaje)
            return
        }
        do {
            let modelo = asistente.modeloConversacion.isEmpty ? nil : asistente.modeloConversacion
            let entrada = EntradaAsistencia(tarea: asistente.tarea, entrada: texto, modeloId: modelo,
                                            adjuntos: adjuntos)
            let respuesta = try await cliente.asistir(entrada)
            registrarLectura()
            asistente.respuesta = respuesta
            if casoNoConfiable(respuesta) {
                asistente.fase = .listo
                asistente.mensaje = TextosZona02a.t("zona02a.almacenappasistenteswift.003")
                return
            }
            asistente.fase = .proponiendo
            let plan = try await cliente.planificar(planDesde(texto, propuesta: respuesta))
            registrarLectura()
            asistente.plan = plan
            await preverMemoria(plan: plan)
            asistente.fase = .listo
        } catch {
            asistente.fase = .error(Self.texto(error))
        }
    }

    /// La guardia se consulta bajo demanda, nunca al arrancar ni en reposo.
    public func preverMemoria(plan: RespuestaPlan) async {
        let referencia = Self.referencia(plan: plan)
        guard let modelo = referencia.modelo else { return }
        let contextos = [4096, 32_768, 131_072, referencia.contexto ?? 0]
            .filter { $0 > 0 }
        let entrada = EntradaPreverMemoria(
            modelo: modelo, motor: referencia.motor, contextos: Array(Set(contextos)).sorted()
        )
        do {
            asistente.guardia = try await cliente.preverMemoria(entrada)
            registrarLectura()
        } catch {
            asistente.mensaje = Self.texto(error)
        }
    }

    /// Convierte lo que el asistente entendió en una entrada de `planificar`
    /// cerrada. Si la propuesta no es verificable, se usa el texto original: el
    /// backend decide.
    private func planDesde(_ texto: String, propuesta: RespuestaAsistencia) -> EntradaPlanCatalogo {
        if let repo = propuesta.propuesta.referencia?.hf?.repo, !repo.isEmpty {
            return .hf(repo: repo, revision: propuesta.propuesta.referencia?.hf?.revision, archivo: nil)
        }
        if let modelo = propuesta.propuesta.referencia?.civitai?.modeloId, !modelo.isEmpty {
            return .civitai(modelo: modelo, version: propuesta.propuesta.referencia?.civitai?.versionId, archivo: nil)
        }
        return Self.entrada(desdeTexto: texto)
    }

    /// Solo formas admitidas por `explorar`: `org/nombre`, URL de HF o
    /// `civitai:N`.
    private static func entrada(desdeTexto texto: String) -> EntradaPlanCatalogo {
        let valor = texto
            .replacingOccurrences(of: "https://huggingface.co/", with: "")
            .replacingOccurrences(of: "http://huggingface.co/", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if valor.lowercased().hasPrefix("civitai:") {
            return .civitai(modelo: String(valor.dropFirst("civitai:".count)), version: nil, archivo: nil)
        }
        return .hf(repo: valor, revision: nil, archivo: nil)
    }

    private func casoNoConfiable(_ respuesta: RespuestaAsistencia) -> Bool {
        respuesta.estado != .ok || respuesta.propuesta.referencia == nil
    }

    private static func referencia(plan: RespuestaPlan) -> ReferenciaSonda {
        let motor = plan.motor.id
        let permitidoMotor = motor.map { ReferenciaSonda.modelo(seguroDesde: $0) } ?? nil
        return ReferenciaSonda(
            modelo: ReferenciaSonda.modelo(seguroDesde: plan.entrada.valor),
            motor: permitidoMotor,
            contexto: plan.compatibilidad.contexto
        )
    }
}

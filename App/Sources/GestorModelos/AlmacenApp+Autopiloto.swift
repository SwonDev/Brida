//
//  AlmacenApp+Autopiloto.swift — ciclo herramienta→resultado
//
//  El modelo local solo puede pedir herramientas de una lista cerrada; nunca
//  `ejecutar`. El plan y su huella se guardan en memoria mientras la vista está
//  abierta. Ninguna reparación ni descarga se lanza sin el clic de la persona.
//

import Foundation
import GestorModelosCore

extension AlmacenApp {
    /// Modelos de conversación del inventario de `motores`. Se excluyen los
    /// servicios de embeddings/decisión, que no son interlocutores de chat, y
    /// lo que el Inventario dice que no se puede ejecutar.
    public var modelosConversacion: [String] {
        // Un valor hidratado no puede decidir qué modelo se ofrece: solo se usan
        // datos confirmados por una lectura viva.
        guard !inventario.desdeInstantanea else { return [] }
        return (inventario.valor ?? []).filter(Self.esInterlocutor).map(\.modelo.idBackend).sorted()
    }

    static func esInterlocutor(_ fila: FilaModelo) -> Bool {
        fila.ejecucion?.ejecutable != false
            && esConversacion(id: fila.modelo.idBackend, motor: fila.modelo.motor, modalidades: fila.modalidades)
    }

    /// Un interlocutor de chat es un modelo instalado con motor cuya modalidad
    /// declarada sea de texto (texto, código o multimodal). La modalidad la
    /// declara el backend: una fila que solo declara imagen, vídeo, voz, música,
    /// 3D, embeddings o decisión no puede sostener una conversación, aunque el
    /// menú la ofreciera antes. Sin modalidad declarada no se descarta: el
    /// catálogo de lenguaje puede llegar sin clasificar. Pura para probarla.
    /// `exigeContexto` (Harnesses) pide además ventana de contexto cuando no hay modalidad declarada.
    public static func esConversacion(id: String, motor: String?, modalidades: [String],
                                      exigeContexto: Bool = false, contexto: Int? = nil) -> Bool {
        guard !id.isEmpty, motor != nil,
              !id.localizedCaseInsensitiveContains("embedding"),
              !id.localizedCaseInsensitiveContains("laya") else { return false }
        let declaradas = modalidades.compactMap { ModalidadBrida.desdeClave($0) }
        guard !declaradas.isEmpty else { return !exigeContexto || contexto != nil }
        return declaradas.contains { modalidad in
            [ModalidadBrida.texto, .codigo, .multimodal].contains(modalidad)
        }
    }

    /// Diagnóstico barato y manual: no carga modelos ni arranca motores.
    public func diagnosticarAutopiloto(_ objetivo: ObjetivoAutopiloto) async {
        guard Self.objetivoValido(objetivo) else {
            asistente.faseAutopiloto = .error(TextosZona02a.t("zona02a.almacenappautopilotoswift.001"))
            return
        }
        asistente.faseAutopiloto = .diagnosticando
        asistente.objetivoAutopiloto = objetivo
        asistente.diagnostico = nil
        asistente.mensajeAutopiloto = nil
        do {
            asistente.diagnostico = try await cliente.autopilotoDiagnosticar(objetivo: objetivo)
            registrarLectura()
            asistente.herramientasUsadas += 1
            asistente.faseAutopiloto = .listo
        } catch {
            asistente.faseAutopiloto = .error(Self.texto(error))
        }
    }

    /// Prepara el grafo, la huella y los bytes; no descarga ni instala nada.
    public func prepararPlanAutopiloto(_ objetivo: ObjetivoAutopiloto) async {
        guard Self.objetivoValido(objetivo) else {
            asistente.faseAutopiloto = .error(TextosZona02a.t("zona02a.almacenappautopilotoswift.001"))
            return
        }
        asistente.faseAutopiloto = .preparando
        asistente.objetivoAutopiloto = objetivo
        asistente.planAutopiloto = nil
        asistente.confirmacionPlan = false
        do {
            let plan = try await cliente.autopilotoPlan(
                objetivo: objetivo, operacionId: asistente.diagnostico?.operacionId)
            registrarLectura()
            asistente.planAutopiloto = plan
            asistente.herramientasUsadas += 1
            asistente.mensajeAutopiloto = plan.esAplicable
                ? nil : TextosZona02a.t("zona02a.almacenappautopilotoswift.002")
            asistente.faseAutopiloto = .listo
        } catch {
            asistente.faseAutopiloto = .error(Self.texto(error))
        }
    }

    /// «Reintentar» tras aceptar una licencia. El backend vuelve a comprobar el acceso del token y recompone el
    /// plan; si sigue pendiente, devuelve el plan bloqueado con la URL. No acepta nada por el usuario.
    @discardableResult
    public func reintentarAceptacionAutopiloto(_ objetivo: ObjetivoAutopiloto) async -> PlanAutopiloto? {
        guard Self.objetivoValido(objetivo) else {
            asistente.faseAutopiloto = .error(TextosZona02a.t("zona02a.almacenappautopilotoswift.001"))
            return nil
        }
        asistente.faseAutopiloto = .preparando
        do {
            let plan = try await cliente.autopilotoReintentar(
                objetivo: objetivo, operacionId: asistente.diagnostico?.operacionId)
            registrarLectura()
            asistente.planAutopiloto = plan
            asistente.confirmacionPlan = false
            asistente.herramientasUsadas += 1
            asistente.mensajeAutopiloto = plan.bloqueos.contains(where: ModeloAceptacionLicencia.esAceptacion)
                ? TextosZona02a.t("zona02a.almacenappautopilotoswift.003")
                : nil
            asistente.faseAutopiloto = .listo
            return plan
        } catch {
            asistente.faseAutopiloto = .error(Self.texto(error))
            return nil
        }
    }

    /// Reparación tipada: devuelve un plan; nunca ejecuta ni borra nada.
    public func repararAutopiloto(_ objetivo: ObjetivoAutopiloto, causaId: String) async {
        guard Self.objetivoValido(objetivo), !causaId.isEmpty else {
            asistente.faseAutopiloto = .error(TextosZona02a.t("zona02a.almacenappautopilotoswift.004"))
            return
        }
        // Otro plan taparía el que se está aplicando, que sigue su curso.
        guard !asistente.faseAutopiloto.trabajando else { return }
        asistente.faseAutopiloto = .preparando
        do {
            let plan = try await cliente.autopilotoReparar(
                objetivo: objetivo, causaId: causaId,
                operacionId: asistente.diagnostico?.operacionId)
            registrarLectura()
            asistente.planAutopiloto = plan
            asistente.confirmacionPlan = false
            asistente.herramientasUsadas += 1
            asistente.mensajeAutopiloto = plan.esAplicable
                ? nil : TextosZona02a.t("zona02a.almacenappautopilotoswift.005")
            asistente.faseAutopiloto = .listo
        } catch {
            asistente.faseAutopiloto = .error(Self.texto(error))
        }
    }

    /// Registros acotados y redactados por el backend (≤ 200).
    public func leerLogsAutopiloto(_ objetivo: ObjetivoAutopiloto, jobId: String? = nil) async {
        guard Self.objetivoValido(objetivo) else { return }
        do {
            _ = try await cliente.autopilotoLeerLogs(objetivo: objetivo, jobId: jobId)
            registrarLectura()
            asistente.herramientasUsadas += 1
        } catch {
            asistente.mensajeAutopiloto = Self.texto(error)
        }
    }

    /// Resumen general de `autopiloto`. La herramienta `estado` no necesita un
    /// objetivo ni equivale a leer los registros de un motor o trabajo.
    public func consultarEstadoAutopiloto() async {
        limpiarEstadoAutopiloto()
        asistente.mensajeAutopiloto = nil
        asistente.faseAutopiloto = .diagnosticando
        do {
            asistente.estadoAutopiloto = try await cliente.autopilotoEstado()
            registrarLectura()
            asistente.herramientasUsadas += 1
            asistente.faseAutopiloto = .listo
        } catch {
            let mensaje = Self.texto(error)
            asistente.mensajeAutopiloto = mensaje
            asistente.faseAutopiloto = .error(mensaje)
        }
    }

    /// Consulta acotada al asistente local con un modelo de conversación elegido.
    /// Una solicitud de herramienta inválida, desconocida o con ruta libre no
    /// produce ninguna acción `autopiloto`.
    public func consultarAsistenteAutopiloto() async {
        let texto = asistente.entrada.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !texto.isEmpty, texto.count <= 4_096 else {
            asistente.faseAutopiloto = .error(TextosZona02a.t("zona02a.almacenappautopilotoswift.006"))
            return
        }
        guard modelosConversacion.contains(asistente.modeloConversacion) else {
            asistente.faseAutopiloto = .error(TextosZona02a.t("zona02a.almacenappautopilotoswift.007"))
            return
        }
        guard asistente.herramientasUsadas < 4 else {
            asistente.faseAutopiloto = .error(TextosZona02a.t("zona02a.almacenappautopilotoswift.008"))
            return
        }
        let objetivo = Self.objetivo(desde: texto, conocidos: modelosConversacion)
        // Un solo resultado visible: no se conserva el plan de `planificar` de
        // otra consulta.
        asistente.plan = nil
        asistente.guardia = nil
        limpiarEstadoAutopiloto()
        asistente.faseAutopiloto = .diagnosticando
        asistente.herramientasUsadas = 0
        let adjuntos: [ContenidoAdjuntoAsistente]
        do {
            adjuntos = try await LectorAdjuntosAsistente.leerTodos(asistente.adjuntos)
        } catch {
            asistente.faseAutopiloto = .error(error.mensaje)
            return
        }
        do {
            let solicitud = objetivo.map {
                SolicitudHerramientaAutopiloto(
                    herramienta: asistente.herramienta,
                    argumentos: ArgumentosHerramientaAutopiloto(objetivo: $0)
                )
            }
            let respuesta = try await cliente.asistir(
                EntradaAsistencia(tarea: asistente.tarea, entrada: texto,
                                  modeloId: asistente.modeloConversacion,
                                  solicitudHerramienta: solicitud, adjuntos: adjuntos)
            )
            registrarLectura()
            asistente.respuesta = respuesta
            guard asistente.herramientasUsadas < 4,
                  let pedida = respuesta.solicitudHerramienta,
                  Self.objetivoValido(pedida.argumentos.objetivo) else {
                asistente.faseAutopiloto = .listo
                asistente.mensajeAutopiloto = TextosZona02a.t("zona02a.almacenappautopilotoswift.009")
                return
            }
            switch pedida.herramienta {
            case .estado: await consultarEstadoAutopiloto()
            case .diagnosticar: await diagnosticarAutopiloto(pedida.argumentos.objetivo)
            case .plan: await prepararPlanAutopiloto(pedida.argumentos.objetivo)
            case .leerLogs:
                await leerLogsAutopiloto(pedida.argumentos.objetivo)
            }
        } catch {
            asistente.faseAutopiloto = .error(Self.texto(error))
        }
    }

    /// Único camino a `autopiloto ejecutar`: clic explícito sobre un plan
    /// `listo` y huella del backend. El texto del modelo nunca confirma nada.
    func aplicarPlanAutopiloto(confirmacion humana: ConfirmacionHumana?) async {
        guard !asistente.faseAutopiloto.trabajando else { return }
        guard humana != nil, asistente.confirmacionPlan,
              let plan = asistente.planAutopiloto, plan.esAplicable else {
            asistente.mensajeAutopiloto = TextosZona02a.t("zona02a.almacenappautopilotoswift.010")
            return
        }
        asistente.faseAutopiloto = .aplicando
        do {
            guard let huella = plan.huella else { throw ErrorBackend.confirmacionInvalida }
            let firma = try await firmador.firmar(
                accion: AccionFirmableBrida.autopilotoEjecutar.rawValue,
                huella: huella, confirmacion: humana
            )
            guard asistente.faseAutopiloto == .aplicando,
                  asistente.confirmacionPlan, asistente.planAutopiloto == plan else { return }
            let respuesta = try await cliente.autopilotoEjecutar(plan: plan, firma: firma)
            registrarLectura()
            guard let jobId = respuesta.jobId else {
                throw ErrorBackend.datosNoValidos(TextosZona02a.t("zona02a.almacenappautopilotoswift.011"))
            }
            asistente.jobAutopiloto = jobId
            asistente.confirmacionPlan = false
            asistente.faseAutopiloto = .enCurso
            await consultarProgresoAutopiloto()
        } catch {
            asistente.faseAutopiloto = .error(Self.texto(error))
        }
    }

    public func consultarProgresoAutopiloto() async {
        guard let jobId = asistente.jobAutopiloto,
              !jobId.isEmpty, jobId.count <= 64,
              jobId.unicodeScalars.allSatisfy({
                  CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_")).contains($0)
              }) else { return }
        do {
            let progreso = try await cliente.estadoTrabajo(jobId: jobId)
            asistente.progresoAutopiloto = progreso
            registrarLectura()
            // Un estado terminal debe sacar la fase de `.enCurso`; si no,
            // «Pedir a Brida» sigue deshabilitado para siempre.
            Self.aplicarEstadoTerminal(progreso.estado, en: &asistente)
        } catch {
            asistente.mensajeAutopiloto = Self.texto(error)
        }
    }

    /// Estados en los que el backend ya no va a avanzar. `cancelando` todavía
    /// está en vuelo y no cuenta como terminal.
    nonisolated static func estadoTerminal(_ estado: EstadoTrabajo) -> Bool {
        switch estado {
        case .completado, .fallido, .cancelado, .error: return true
        case .aceptado, .ejecutando, .cancelando: return false
        }
    }

    /// Traslada el estado terminal del trabajo a la fase visible y avisa.
    private static func aplicarEstadoTerminal(_ estado: EstadoTrabajo, en asistente: inout EstadoAsistente) {
        guard estadoTerminal(estado) else { return }
        switch estado {
        case .completado:
            asistente.faseAutopiloto = .listo
            asistente.mensajeAutopiloto = TextosZona02a.t("zona02a.almacenappautopilotoswift.012")
        case .cancelado:
            asistente.faseAutopiloto = .listo
            asistente.mensajeAutopiloto = TextosZona02a.t("zona02a.almacenappautopilotoswift.016")
        case .fallido:
            asistente.faseAutopiloto = .error(TextosZona02a.t("zona02a.almacenappautopilotoswift.013"))
            asistente.mensajeAutopiloto = TextosZona02a.t("zona02a.almacenappautopilotoswift.013")
        case .error:
            asistente.faseAutopiloto = .error(TextosZona02a.t("zona02a.almacenappautopilotoswift.014"))
            asistente.mensajeAutopiloto = TextosZona02a.t("zona02a.almacenappautopilotoswift.014")
        case .aceptado, .ejecutando, .cancelando:
            break
        }
    }

    /// El plan es efímero: al cerrar la vista no queda huella ni confirmación.
    /// Si el trabajo sigue en el backend se cancela antes de borrar su id; así
    /// «Descartar» no oculta un trabajo que sigue consumiendo recursos.
    public func descartarPlanAutopiloto() async {
        if let jobId = asistente.jobAutopiloto,
           !Self.estadoTerminal(asistente.progresoAutopiloto?.estado ?? .ejecutando) {
            asistente.jobAutopiloto = nil   // antes de esperar: un segundo clic no lo cancela otra vez
            do {
                _ = try await cliente.cancelarMantenimiento(jobId: jobId)
                asistente.mensajeAutopiloto = TextosZona02a.t("zona02a.almacenappautopilotoswift.017")
            } catch {
                asistente.mensajeAutopiloto = TextosZona02a.t("zona02a.almacenappautopilotoswift.015", String(describing: (Self.texto(error))))
            }
        }
        asistente.planAutopiloto = nil
        asistente.confirmacionPlan = false
        asistente.jobAutopiloto = nil
        asistente.progresoAutopiloto = nil
        asistente.faseAutopiloto = .inactivo
    }

    /// Solo IDs conocidos o formas `hf:`/`civitai:`; nunca texto libre ni rutas.
    nonisolated static func objetivoValido(_ objetivo: ObjetivoAutopiloto) -> Bool {
        let id = objetivo.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard objetivo.tipoValido, !id.isEmpty, id.count <= 160 else { return false }
        let permitidos = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.:/@"))
        guard id.unicodeScalars.allSatisfy({ permitidos.contains($0) }) else { return false }
        if id.hasPrefix("hf:") {
            let repo = String(id.dropFirst(3))
            return !repo.isEmpty && repo.contains("/") && !repo.contains("..")
        }
        if id.hasPrefix("civitai:") {
            let version = String(id.dropFirst(8))
            return !version.isEmpty && !version.contains("..")
        }
        return !id.contains("..") && !id.contains("//")
    }

    /// Traduce el texto pegado a un objetivo solo si coincide con un id
    /// conocido o con un prefijo de proveedor; nunca inventa un repositorio.
    nonisolated static func objetivo(desde texto: String, conocidos: [String]) -> ObjetivoAutopiloto? {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exacto = conocidos.first(where: { $0 == limpio }) {
            return ObjetivoAutopiloto(tipo: "modelo", id: exacto)
        }
        if limpio.hasPrefix("hf:") || limpio.hasPrefix("civitai:") {
            let objetivo = ObjetivoAutopiloto(tipo: "modelo", id: limpio)
            return objetivoValido(objetivo) ? objetivo : nil
        }
        return nil
    }
}

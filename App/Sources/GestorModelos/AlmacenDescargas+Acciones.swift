//
//  AlmacenDescargas+Acciones.swift — cancelar, reanudar y verificar
//
//  Cancelar solo se ofrece cuando el backend declara `cancelable`. Reanudar
//  vuelve a preparar el plan para que el backend revalide y conserve las partes
//  válidas; la persona confirma otra vez antes de `plan ejecutar`.
//

import Foundation
import GestorModelosCore

extension AlmacenDescargas {
    /// Consulta puntual del job `plan ejecutar`. La vista la llama bajo demanda
    /// o desde el observador acotado; jamás en reposo.
    public func consultarTrabajo() async {
        guard let jobId = ejecucion?.jobId ?? jobSeleccionado else { return }
        do {
            let salida = try await cliente.estadoEjecucion(jobId: jobId)
            ejecucion = salida
            actualizarVelocidades(salida)
            sincronizarEstadoPlan(jobId: jobId, salida: salida)
            if esEstadoTerminal(salida.estado.rawValue) { detenerObservador() }
        } catch {
            errorAccion = Self.texto(error)
        }
    }

    /// Cancelación segura: el backend rechaza etapas no reversibles.
    public func cancelar() async {
        await acciones.unaVez(Self.claveCancelar) {
            guard let jobId = ejecucion?.jobId ?? jobSeleccionado else { return }
            guard ejecucion?.cancelable == true else {
                errorAccion = TextosZona02a.t("zona02a.almacendescargasaccionesswift.001")
                return
            }
            errorAccion = nil
            do {
                let salida = try await cliente.cancelarTrabajo(jobId: jobId)
                ejecucion = salida
                sincronizarEstadoPlan(jobId: jobId, salida: salida)
                if esEstadoTerminal(salida.estado.rawValue) { detenerObservador() }
            } catch {
                errorAccion = Self.texto(error)
            }
        }
    }

    /// Consulta de un trabajo concreto (el de un plan). Solo ese plan recibe el estado: no toca
    /// el trabajo global de la vista ni `errorAccion`. Devuelve el motivo del fallo, o nil.
    public func consultarTrabajo(jobId: String) async -> String? {
        do {
            let salida = try await cliente.estadoEjecucion(jobId: jobId)
            sincronizarEstadoPlan(jobId: jobId, salida: salida)
            return nil
        } catch {
            return Self.texto(error)
        }
    }

    /// Cancelación de un trabajo concreto. Solo ese plan cambia de estado; el trabajo global
    /// de Descargas no se toca aunque haya otro plan en curso. Devuelve el motivo del fallo, o nil.
    public func cancelar(jobId: String) async -> String? {
        do {
            let salida = try await cliente.cancelarTrabajo(jobId: jobId)
            sincronizarEstadoPlan(jobId: jobId, salida: salida)
            return nil
        } catch {
            return Self.texto(error)
        }
    }

    /// Resultado de pedir la cancelación de un plan: lo que el flujo puede decir a la persona.
    public enum ResultadoCancelacion: Equatable, Sendable {
        /// El plan nunca se confirmó: se retiró de la cola. No había nada que parar.
        case retirado
        /// Su confirmación está en vuelo: el trabajo se cancelará en cuanto aparezca.
        case pedida
        /// El backend confirma que el trabajo quedó cancelado.
        case cancelado
        /// El backend acepta la parada, pero el trabajo sigue hasta que lo confirme.
        case enParada
        /// El backend rechaza la cancelación; el motivo queda en `avisosCancelacion`.
        case rechazado(String)
        /// El plan ya terminó o no existe: no hay nada que cancelar.
        case sinEfecto
    }

    /// Decide por el estado real del plan y del trabajo, nunca por la fase de quien lo muestra.
    public func solicitarCancelacion(_ planId: String) async -> ResultadoCancelacion {
        guard let plan = planes.first(where: { $0.id == planId }) else { return .sinEfecto }
        switch plan.estado {
        case .pendiente:
            return cancelarAntesDeEjecutar(planId)
        case let .ejecutando(jobId):
            avisosCancelacion[planId] = nil
            if let error = await cancelar(jobId: jobId) {
                avisosCancelacion[planId] = error
                return .rechazado(error)
            }
            return planes.first(where: { $0.id == planId })?.estado == .cancelado ? .cancelado : .enParada
        case .reintentando, .esperandoAccion:
            // No hay trabajo abierto que parar; el plan se queda en la cola con
            // su salida (aceptar la licencia, reintentar, elegir motor). Mismo
            // criterio que un plan fallido: no se cancela una descarga que no
            // está corriendo.
            return .sinEfecto
        case .completado, .cancelado, .fallido:
            return .sinEfecto
        }
    }

    /// Plan no ejecutado: si su confirmación está en vuelo se marca la intención de cancelar; si no,
    /// se retira de la cola. Así una confirmación en curso nunca deja un trabajo sin dueño.
    public func cancelarAntesDeEjecutar(_ planId: String) -> ResultadoCancelacion {
        if planConfirmandose == planId {
            cancelacionesPedidas.insert(planId)
            return .pedida
        }
        guard let plan = planes.first(where: { $0.id == planId }), plan.estado == .pendiente else {
            return .sinEfecto
        }
        cancelacionesPedidas.remove(planId)
        retirarPlan(planId)
        return .retirado
    }

    /// `true` mientras la cancelación de este plan está pedida y su trabajo aún no ha aparecido.
    public func cancelacionPedida(_ planId: String) -> Bool {
        cancelacionesPedidas.contains(planId)
    }

    /// Quita de la cola un plan preparado que nunca se confirmó. Un plan en ejecución o ya
    /// terminado no se toca, ni tampoco uno cuya confirmación está en vuelo.
    public func retirarPlan(_ planId: String) {
        planes.removeAll { $0.id == planId && $0.estado == .pendiente && planConfirmandose != planId }
    }

    /// Reanudar = nueva preparación `planificar` con la misma entrada. No se
    /// ejecuta nada hasta la confirmación explícita del plan resultante.
    public func reanudar(_ planId: String) async {
        await acciones.unaVez(planId) {
            guard let registro = planes.first(where: { $0.id == planId }) else { return }
            errorAccion = nil
            let entrada = registro.entrada ?? Self.entrada(desde: registro.plan)
            do {
                let nuevo = try await cliente.planificar(entrada)
                registrarPlan(nuevo, entrada: entrada, titulo: registro.titulo)
            } catch {
                errorAccion = Self.texto(error)
            }
        }
    }

    /// Reintento de una descarga fallida o cancelada: misma entrada, nueva
    /// preparación `planificar`. Nunca ejecuta `plan ejecutar`; la persona
    /// confirma el plan después.
    public func reintentar(_ descarga: Descarga) async {
        await acciones.unaVez(descarga.id) {
            guard let entrada = Self.entrada(desdeDescarga: descarga) else {
                errorAccion = TextosZona02a.t("zona02a.almacendescargasaccionesswift.002")
                return
            }
            errorAccion = nil
            do {
                let plan = try await cliente.planificar(entrada)
                registrarPlan(plan, entrada: entrada, titulo: PresentacionDescargas.titulo(descarga))
            } catch {
                errorAccion = Self.texto(error)
            }
        }
    }

    /// Traduce la entrada legible de `descargas` a `planificar` sin inventar
    /// revisiones ni versiones: el backend vuelve a resolverlas.
    public static func entrada(desdeDescarga descarga: Descarga) -> EntradaPlanCatalogo? {
        guard let texto = descarga.entrada else { return nil }
        let partes = texto.split(separator: ":", maxSplits: 1).map(String.init)
        guard partes.count == 2, !partes[1].isEmpty else { return nil }
        switch partes[0].lowercased() {
        case "hf": return .hf(repo: partes[1], revision: nil, archivo: nil)
        case "civitai": return .civitai(modelo: partes[1], version: nil, archivo: nil)
        default: return nil
        }
    }

    /// Verificación de hash del modelo dado de alta. Lanza un trabajo
    /// consultable; el resultado se observa solo mientras está activo.
    public func verificarHash() async {
        await acciones.unaVez(Self.claveVerificar) {
            guard let jobId = ejecucion?.jobId ?? jobSeleccionado else { return }
            let ident = cola.first(where: { $0.id == jobId })?.ident ?? jobId
            errorAccion = nil
            do {
                verificacion = try await cliente.probarModelo(id: ident)
                if puedeObservar { iniciarObservador() }
            } catch {
                errorAccion = Self.texto(error)
            }
        }
    }

    public func consultarVerificacion() async {
        guard let jobId = verificacion?.jobId else { return }
        do {
            verificacion = try await cliente.estadoTrabajo(jobId: jobId)
            if esEstadoTerminal(verificacion?.estado.rawValue ?? "") { detenerObservador() }
        } catch {
            errorAccion = Self.texto(error)
        }
    }

    /// Causa visible de un trabajo fallido, en palabras de la persona. Primero la causa real del paso
    /// según el proveedor del plan (p. ej. la licencia de Hugging Face); el código «descarga» no se muestra:
    /// su mensaje es jerga del backend. Nunca el nombre del estado («fallido»), que no dice qué pasó ni qué hacer.
    static func motivoFallo(_ salida: RespuestaEjecucion, origen: String?) -> String {
        if let causa = ErrorLegible.causaDeDescarga(paso: salida.paso, origen: origen) { return causa }
        if case let .fallo(codigo, mensaje) = salida.error, codigo != "descarga" {
            return ErrorLegible.legible(codigo: codigo, mensaje: mensaje)
        }
        return TextosZona02a.t("zona02a.almacendescargasaccionesswift.003")
    }

    /// Repo HF del plan terminado, o nil (Civitai u otros: sin candidato que
    /// retirar). Solo HF tiene repo; el resto no tiene entrada que lo identifique.
    private static func repoDePlan(_ plan: PlanEnCola) -> String? {
        if let entrada = plan.entrada {
            if case let .hf(repo, _, _) = entrada, !repo.isEmpty { return repo }
            return nil
        }
        if case let .hf(repo, _, _) = Self.entrada(desde: plan.plan), !repo.isEmpty {
            return repo
        }
        return nil
    }

    private func sincronizarEstadoPlan(jobId: String, salida: RespuestaEjecucion) {
        guard let i = planes.firstIndex(where: { $0.estado == .ejecutando(jobId) }) else { return }
        let estado = salida.estado
        switch estado {
        case .completado:
            planes[i].estado = .completado
            terminarReintentos(planes[i].id)
            // El modelo llegó instalado; Recomendados debe retirarlo.
            if let repo = Self.repoDePlan(planes[i]) {
                alCompletarDescarga?(repo)
            }
        case .cancelado:
            planes[i].estado = .cancelado
            terminarReintentos(planes[i].id)
        case .fallido:
            // Un fallo no siempre es terminal: la causa con salida espera la
            // acción de la persona y la transitoria se reintenta sola dentro de
            // plazo.
            aplicarFalloDeTrabajo(planes[i].id, salida: salida)
        default: return
        }
        // Un solo aviso por transición a estado final. Los estados de espera no
        // son finales: la descarga no se ha declarado fallida.
        let aviso: TipoAvisoBrida?
        switch planes[i].estado {
        case .completado: aviso = .descargaTerminada
        case .fallido: aviso = .descargaFallida
        default: aviso = nil
        }
        if let aviso {
            // El id del trabajo es estable y seguro; el ident del modelo puede
            // traer barras o dos puntos y no sirve como identificador de aviso.
            ReproductorSonidos.compartido.reproducir(
                aviso == .descargaTerminada ? .descargaTerminada : .error)
            if AvisosSistemaBrida.disponible {
                NotificacionesBrida.compartidas.retirarDescargaEnCurso(id: jobId)
                Task { await NotificacionesBrida.compartidas.avisar(tipo: aviso, id: jobId) }
            }
        }
    }
}

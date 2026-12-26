//
//  AlmacenDescargas+Recuperacion.swift — descargas sin callejón sin salida
//
//  Una descarga no puede morir en «Fallida» sin salida:
//  · Un fallo transitorio (red, servidor) se reintenta solo dentro de plazo,
//    con estado visible («Reintentando n de m»), antes de declarar la descarga
//    fallida. Agotado el plazo, el fallo queda con su motivo y sus salidas.
//  · Un modelo restringido de Hugging Face (403) espera la acción de la persona:
//    el plan lo dice, se puede abrir la página del modelo y, tras aceptar las
//    condiciones, el reintento reutiliza la huella que la persona confirmó.
//  · Un formato que ningún motor instalado puede servir: el mensaje nombra qué
//    se necesita (motor instalable, motor ya instalado o versión compatible)
//    y ofrece la acción que lo resuelve.
//
//  No se fabrican confirmaciones: el backend consume el plan al ejecutarlo, así que
//  reintentar vuelve a planificar la misma entrada. Si la huella nueva es idéntica a la que
//  la persona confirmó para ese contenido, su confirmación explícita ya dada cubre `plan
//  ejecutar` (`trasReintentoDeContenidoConfirmado`). Si el contenido derivó, el plan queda
//  pendiente de una confirmación humana nueva.
//

import Foundation
import GestorModelosCore

/// Causa real de un fallo de descarga, clasificada desde la respuesta del trabajo,
/// el origen de la entrada y el plan.
enum CausaFalloDescarga: Sendable, Equatable {
    /// 403 de Hugging Face: modelo restringido; la persona debe aceptar sus
    /// condiciones en Hugging Face con la cuenta vinculada.
    case licenciaHF(repo: String)
    /// Ningún motor instalado puede servir el formato del archivo. `formato` es
    /// el que informó el fallo (nil si no consta); `formatoEsperado`, el que
    /// esperaba el plan; el motor y sus datos, los del plan (si lo trajo).
    case sinMotor(formato: String?, formatoEsperado: String?, motorId: String?,
                  motorInstalado: Bool?, motorInstalable: Bool?, repo: String?)
    /// Red, servidor o fallo genérico: vale la pena reintentarlo.
    case transitoria

    /// Clasifica un trabajo fallido. El 403 solo se atribuye a la licencia de
    /// Hugging Face con origen «hf» (misma regla que `ErrorLegible.causaDeDescarga`),
    /// y puede venir en el paso o en el mensaje del error. El formato se lee del
    /// mensaje del fallo; el formato esperado y el motor, del plan.
    static func de(salida: RespuestaEjecucion, origen: String?, plan: RespuestaPlan?) -> CausaFalloDescarga {
        var partes: [String] = []
        if let paso = salida.paso { partes.append(paso) }
        if case let .fallo(_, mensaje) = salida.error { partes.append(mensaje) }
        let texto = partes.joined(separator: " ")

        if origen?.lowercased() == "hf", texto.contains("(403)") {
            return .licenciaHF(repo: repoDe(plan) ?? "")
        }
        if let formato = formatoSinMotor(texto) {
            return .sinMotor(formato: formato,
                             formatoEsperado: plan?.clasificacion?.formato,
                             motorId: plan?.motor.id,
                             motorInstalado: plan?.motor.instalado,
                             motorInstalable: plan?.motor.instalable,
                             repo: repoDe(plan))
        }
        return .transitoria
    }

    /// Repo Hugging Face del plan, si lo tiene (referencia HF o entrada hf).
    static func repoDe(_ plan: RespuestaPlan?) -> String? {
        guard let plan else { return nil }
        if let repo = plan.referencia.hf?.repo, !repo.isEmpty { return repo }
        if plan.entrada.origen == "hf", let valor = plan.entrada.valor, !valor.isEmpty { return valor }
        return nil
    }

    /// El formato que ningún motor instalado sabe servir, si el mensaje dice eso.
    static func formatoSinMotor(_ texto: String) -> String? {
        FrasesServicio.compartidas.valores(
            de: "ningún motor instalado sabe servir el formato «{1}»", en: texto)?.first
    }
}

extension AlmacenDescargas {
    // MARK: - Clasificación del fallo de un plan en ejecución

    /// Reparte el fallo de un plan en ejecución: las causas con salida esperan
    /// la acción de la persona; las transitorias se reintentan dentro de plazo;
    /// solo con los reintentos agotados la descarga queda «Fallida».
    func aplicarFalloDeTrabajo(_ planId: String, salida: RespuestaEjecucion) {
        guard let i = planes.firstIndex(where: { $0.id == planId }) else { return }
        let plan = planes[i].plan
        switch CausaFalloDescarga.de(salida: salida, origen: plan.entrada.origen, plan: plan) {
        case let .licenciaHF(repo):
            planes[i].estado = .esperandoAccion(.licenciaHF(repo: repo))
        case let .sinMotor(formato, formatoEsperado, motorId, motorInstalado, motorInstalable, repo):
            planes[i].estado = .esperandoAccion(.sinMotor(formato: formato, formatoEsperado: formatoEsperado,
                                                          motorId: motorId, motorInstalado: motorInstalado,
                                                          motorInstalable: motorInstalable, repo: repo))
        case .transitoria:
            falloTransitorio(planId: planId, indice: i, salida: salida)
        }
    }

    /// Fallo transitorio: reintento automático dentro de plazo o, agotado,
    /// «Fallida» con su motivo (que conserva sus salidas: Reintentar y el
    /// Asistente de reparación).
    private func falloTransitorio(planId: String, indice i: Int, salida: RespuestaEjecucion) {
        let intento = (intentosReintento[planId] ?? 0) + 1
        let primerFallo = primerFalloReintento[planId] ?? ahora()
        primerFalloReintento[planId] = primerFallo
        let agotado = intento > maxIntentosReintento
            || ahora().timeIntervalSince(primerFallo) > plazoReintentos
        guard !agotado else {
            terminarReintentos(planId)
            planes[i].estado = .fallido(Self.motivoFallo(salida, origen: planes[i].plan.entrada.origen))
            return
        }
        intentosReintento[planId] = intento
        planes[i].estado = .reintentando(intento: intento, de: maxIntentosReintento)
        lanzarReintento(planId)
    }

    /// Lanza la tarea de reintento: espera su plazo y re-planifica la misma
    /// entrada. La tarea es débil: el almacen la guarda, no al revés.
    private func lanzarReintento(_ planId: String) {
        tareasReintento[planId]?.cancel()
        tareasReintento[planId] = Task { [weak self] in
            guard let self else { return }
            if let esperar = self.esperarAntesDeReintentar {
                await esperar()
            } else {
                try? await Task.sleep(for: self.esperaReintento)
            }
            guard !Task.isCancelled else { return }
            await self.reintentarAutomatico(planId)
        }
    }

    /// Reintento automático tras la espera: re-planifica y decide por la huella.
    /// Un fallo al re-planificar declara la descarga fallida con su motivo.
    private func reintentarAutomatico(_ planId: String) async {
        guard let i = planes.firstIndex(where: { $0.id == planId }),
              case .reintentando = planes[i].estado else { return }
        do {
            try await reintentarReplanificando(planId)
        } catch {
            terminarReintentos(planId)
            if let j = planes.firstIndex(where: { $0.id == planId }),
               case .reintentando = planes[j].estado {
                planes[j].estado = .fallido(Self.texto(error))
            }
        }
    }

    /// Reintento tras la acción que la persona estaba esperando (p. ej. aceptar
    /// la licencia en Hugging Face). El clic explícico sobre «reintentar» cubre
    /// `plan ejecutar` cuando el contenido no cambió; si cambió, el plan queda
    /// pendiente de una confirmación nueva y el error de preparación se muestra
    /// sin cerrar la salida.
    public func reintentarEsperandoAccion(_ planId: String) async {
        await acciones.unaVez(planId) { await replanificarEsperandoAccion(planId) }
    }

    private func replanificarEsperandoAccion(_ planId: String) async {
        guard let i = planes.firstIndex(where: { $0.id == planId }),
              case .esperandoAccion = planes[i].estado else { return }
        errorAccion = nil
        do {
            try await reintentarReplanificando(planId)
        } catch {
            errorAccion = Self.texto(error)
        }
    }

    /// ACE Music: la persona acepta explícitamente la licencia local de los pesos
    /// (`licencia-modelo aceptar`) y se re-planifica el mismo plan. Brida nunca la
    /// acepta por su cuenta; aquí solo se envía la confirmación de la persona.
    public func aceptarLicenciaLocal(_ planId: String) async {
        await acciones.unaVez(planId) {
            guard let i = planes.firstIndex(where: { $0.id == planId }),
                  case let .esperandoAccion(.licenciaLocal(repo)) = planes[i].estado else { return }
            errorAccion = nil
            do {
                try await cliente.aceptarLicenciaLocal(repo: repo)
                await replanificarEsperandoAccion(planId)
            } catch {
                errorAccion = Self.texto(error)
            }
        }
    }

    /// Núcleo del reintento: re-planifica la misma entrada y decide por la
    /// huella. Idéntica → la confirmación que la persona ya dio para ese
    /// contenido cubre `plan ejecutar` y se ejecuta. Distinta → el plan queda
    /// pendiente de una confirmación humana nueva. Si el backend re-emite el
    /// plan con otro identificador, el registro y la contabilidad del reintento
    /// se migran.
    private func reintentarReplanificando(_ planId: String) async throws {
        guard let i = planes.firstIndex(where: { $0.id == planId }),
              let huellaConfirmada = planes[i].huellaBackend, !huellaConfirmada.isEmpty else { return }
        let titulo = planes[i].titulo
        let entrada = planes[i].entrada ?? Self.entrada(desde: planes[i].plan)
        let nuevo = try await cliente.planificar(entrada)
        // Durante la espera la persona pudo retirar o cancelar el plan.
        guard planes.contains(where: { $0.id == planId }) else { return }

        if nuevo.huella == huellaConfirmada, let idBackend = nuevo.planId, !idBackend.isEmpty {
            registrarPlan(nuevo, entrada: entrada, titulo: titulo)
            consolidarReintento(de: planId, a: idBackend)
            await confirmarYEjecutar(idBackend, confirmacion: .trasReintentoDeContenidoConfirmado(
                accion: AccionFirmableBrida.planEjecutar.rawValue, huella: huellaConfirmada))
        } else {
            // El contenido ya no es el que la persona confirmó: queda pendiente.
            registrarPlan(nuevo, entrada: entrada, titulo: titulo)
            consolidarReintento(de: planId, a: nuevo.planId ?? planId)
            let idFinal = nuevo.planId ?? planId
            if let k = planes.firstIndex(where: { $0.id == idFinal }) {
                planes[k].estado = .pendiente
            }
        }
    }

    /// Si la re-planificación re-emitió el plan con otro identificador, retira el
    /// registro sustituido y mueve la contabilidad del reintento al nuevo.
    private func consolidarReintento(de viejoId: String, a nuevoId: String) {
        guard viejoId != nuevoId else { return }
        if let i = planes.firstIndex(where: { $0.id == viejoId }) {
            switch planes[i].estado {
            case .reintentando, .esperandoAccion: planes.remove(at: i)
            default: break
            }
        }
        if let intentos = intentosReintento.removeValue(forKey: viejoId) { intentosReintento[nuevoId] = intentos }
        if let fallo = primerFalloReintento.removeValue(forKey: viejoId) { primerFalloReintento[nuevoId] = fallo }
        if let tarea = tareasReintento.removeValue(forKey: viejoId) { tareasReintento[nuevoId] = tarea }
    }

    /// Cierra la contabilidad del reintento de un plan: tarea cancelada y
    /// registros borrados. Se llama al llegar a un estado final.
    func terminarReintentos(_ planId: String) {
        tareasReintento[planId]?.cancel()
        tareasReintento[planId] = nil
        intentosReintento[planId] = nil
        primerFalloReintento[planId] = nil
    }
}

// MARK: - Presentación de los estados de recuperación

extension PresentacionDescargas {
    /// Etiqueta del estado «esperando tu acción»: la persona tiene que hacer
    /// algo para que la descarga continúe; no es un fallo terminal.
    static var etiquetaEsperandoAccion: String { TextosZona02a.t("descargas.esperando-accion") }

    /// Página del modelo en Hugging Face, para abrir la licencia o elegir otra
    /// versión. `nil` sin repo (Civitai u origen sin página conocida).
    static func urlHuggingFace(repo: String?) -> URL? {
        guard let repo, !repo.isEmpty else { return nil }
        return URL(string: "https://huggingface.co/\(repo)")
    }

    /// Mensaje accionable de una causa pendiente: nombra qué falta y qué puede
    /// hacer la persona, sin jerga del backend.
    static func mensajeEsperandoAccion(_ accion: DescargaAccionPendiente) -> String {
        switch accion {
        case .licenciaHF:
            return ErrorLegible.causaLicenciaHF
        case let .licenciaLocal(_):
            // ACE Music: la licencia de los pesos se acepta aquí mismo (Brida nunca la
            // acepta por la persona). El nombre y el enlace salen de la ficha del plan.
            return TextosZona02a.t("descargas.licencia-local")
        case let .sinMotor(formato, formatoEsperado, motorId, motorInstalado, motorInstalable, _):
            let base: String
            if let formato, formato != "desconocido" {
                base = TextosZona02a.t("descargas.sin-motor.formato", formato)
            } else if let formatoEsperado {
                base = TextosZona02a.t("descargas.sin-motor.formato-esperado", formatoEsperado)
            } else {
                base = TextosZona02a.t("descargas.sin-motor.sin-formato")
            }
            if let motorId, motorInstalado == true {
                return TextosZona02a.t("descargas.sin-motor.motor-instalado", base, motorId)
            }
            if let motorId, motorInstalable == true {
                return TextosZona02a.t("descargas.sin-motor.motor-instalable", base, motorId)
            }
            if let motorId {
                return TextosZona02a.t("descargas.sin-motor.motor-no-usable", base, motorId)
            }
            return TextosZona02a.t("descargas.sin-motor.sin-motor", base)
        }
    }

    /// Reinterpretación de una fila de `descargas` fallida cuya causa es
    /// accionable: la app no toca los datos del backend, pero muestra
    /// «Esperando tu acción» en vez de «Fallida» y ofrece la salida que
    /// resuelve la causa. `nil` cuando el fallo no tiene reinterpretación
    /// (transitorio o sin mensaje): sigue con «Fallida», su motivo y el
    /// Asistente.
    static func reinterpretarFallo(_ descarga: Descarga) -> AccionRecuperacion? {
        guard esFallo(descarga.estado) else { return nil }
        let mensaje = descarga.mensaje?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !mensaje.isEmpty else { return nil }
        let repo = repoDeEntrada(descarga)
        let accion: DescargaAccionPendiente
        if descarga.origen == .hf, mensaje.contains("(403)") {
            accion = .licenciaHF(repo: repo ?? "")
        } else if let formato = CausaFalloDescarga.formatoSinMotor(mensaje) {
            accion = .sinMotor(formato: formato, formatoEsperado: nil,
                               motorId: nil, motorInstalado: nil, motorInstalable: nil, repo: repo)
        } else {
            return nil
        }
        return AccionRecuperacion(accion: accion,
                                    mensaje: mensajeEsperandoAccion(accion),
                                    urlHuggingFace: urlHuggingFace(repo: repo))
    }

    /// Repo Hugging Face de una fila de `descargas`, leído de su entrada
    /// (`hf:repo`).
    private static func repoDeEntrada(_ descarga: Descarga) -> String? {
        guard let entrada = AlmacenDescargas.entrada(desdeDescarga: descarga),
              case let .hf(repo, _, _) = entrada, !repo.isEmpty else { return nil }
        return repo
    }
}

/// Salida de reinterpretar una fila de `descargas` fallida: la causa
/// accionable, su mensaje y el enlace a la página del modelo (solo Hugging
/// Face).
struct AccionRecuperacion: Equatable {
    let accion: DescargaAccionPendiente
    let mensaje: String
    let urlHuggingFace: URL?
}
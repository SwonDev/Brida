//
//  AlmacenReparacionAsistente.swift — diagnóstico, plan firmado y vuelta atrás
//
//  La app no decide qué se repara: pide el catálogo al backend, elige la instancia
//  que corresponde al error que la persona está viendo, prepara su plan y solo lo
//  aplica tras un clic explícito, firmando la huella con `asistente.reparacion`.
//  El resultado se muestra con la comprobación del backend y, si existe, Deshacer.
//

import Foundation
import GestorModelosCore
import Observation

@Observable
@MainActor
final class AlmacenReparacionAsistente {
    enum Fase: Equatable, Sendable {
        case inactiva
        case diagnosticando
        case eligiendo
        case preparando
        case plan
        case aplicando
        case aplicado
        case deshaciendo
        case deshecho
        case sinHallazgos
        case error(String)
    }

    private let cliente: BackendCliente
    private let firmador: any FirmadorConfirmacionesBrida

    /// Modo seguro fijado por la app: aplicar o deshacer una reparación ejecuta acciones.
    var modoSeguroActivo = false
    /// Se llama cuando una reparación se aplica o se deshace: lo que enseñan Inicio y Avisos ya no es verdad.
    var alCambiar: (@MainActor () async -> Void)?
    private let registroAvisos: RegistroCentroAvisos

    /// La hoja está abierta; la vista la presenta con `hojaBrida`.
    private(set) var abierta = false
    private(set) var fase: Fase = .inactiva
    private(set) var instancias: [InstanciaDiagnosticoAsistente] = []
    private(set) var seleccionada: InstanciaDiagnosticoAsistente?
    private(set) var plan: RespuestaPlanReparacionAsistente?
    private(set) var resultado: RespuestaAplicarReparacionAsistente?
    /// Información adicional junto al error (p. ej. si se revirtió el efecto parcial).
    private(set) var detalle: String?
    private(set) var confirmando = false
    private(set) var deshaciendo = false

    /// Último resultado completado. Sobrevive al cierre de la hoja y se enseña en la
    /// sección de diagnóstico del Asistente: una operación aplicada o deshecha no se
    /// pierde porque la hoja se cierre.
    private(set) var ultimaReparacion: RespuestaAplicarReparacionAsistente?
    private(set) var tituloUltimaReparacion: String?

    /// Sección de diagnóstico del Asistente: el catálogo completo, sin abrir la hoja.
    private(set) var diagnosticoSistema: RespuestaDiagnosticoAsistente?
    private(set) var comprobandoSistema = false
    private(set) var errorSistema: String?

    /// Sugerencias del error que abrió la hoja. No eligen la acción ni la ruta.
    private var codigoPedido: String?
    private var instanciaPedida: String?
    private var generacion = 0
    /// Token propio de aplicar/deshacer: cerrar la hoja no invalida la operación en
    /// curso. Solo una operación nueva la invalida.
    private var generacionOperacion = 0

    init(cliente: BackendCliente = BackendCliente(),
                firmador: any FirmadorConfirmacionesBrida = FirmaBrida.compartida,
                registroAvisos: RegistroCentroAvisos = RegistroCentroAvisos()) {
        self.registroAvisos = registroAvisos
        self.cliente = cliente
        self.firmador = firmador
    }

    /// Abre la hoja y diagnostica el fallo que la persona acaba de ver.
    func abrir(codigo: String? = nil, instancia: String? = nil) {
        // Una operación en curso manda: abrir otra cosa no la descarta.
        guard !operacionEnCurso else { return }
        generacion += 1
        codigoPedido = codigo ?? Self.codigoDe(instancia)
        instanciaPedida = instancia
        instancias = []
        seleccionada = nil
        plan = nil
        resultado = nil
        detalle = nil
        fase = .diagnosticando
        abierta = true
        let actual = generacion
        Task { await self.diagnosticarParaHoja(generacion: actual) }
    }

    /// Cierre pedido por la persona. Durante «Aplicando» o «Deshaciendo» no se cierra:
    /// la operación sigue y su resultado se ve al terminar (o en el Asistente si algo
    /// cierra la hoja por otra vía).
    func solicitarCierre() {
        guard !operacionEnCurso else { return }
        cerrar()
    }

    /// Cierre efectivo. Si hay una operación en curso, solo oculta la hoja: no invalida
    /// la petición ni borra lo que el backend responda.
    func cerrar() {
        if operacionEnCurso {
            abierta = false
            return
        }
        generacion += 1
        abierta = false
        fase = .inactiva
        instancias = []
        seleccionada = nil
        plan = nil
        resultado = nil
        detalle = nil
        confirmando = false
        deshaciendo = false
        codigoPedido = nil
        instanciaPedida = nil
    }

    /// Hay una aplicación o una vuelta atrás esperando al backend.
    var operacionEnCurso: Bool { fase == .aplicando || fase == .deshaciendo }

    /// «Comprobar todo»: el catálogo de 12 diagnósticos, solo lectura.
    func comprobarSistema() async {
        guard !comprobandoSistema else { return }
        comprobandoSistema = true
        errorSistema = nil
        defer { comprobandoSistema = false }
        do {
            diagnosticoSistema = try await cliente.asistenteDiagnosticar()
        } catch {
            diagnosticoSistema = nil
            errorSistema = Self.texto(error)
        }
    }

    /// Vuelve a diagnosticar sin cerrar la hoja (por ejemplo, tras un fallo de aplicación).
    func volverAComprobar() {
        guard !operacionEnCurso else { return }
        generacion += 1
        let actual = generacion
        plan = nil
        resultado = nil
        detalle = nil
        fase = .diagnosticando
        Task { await self.diagnosticarParaHoja(generacion: actual) }
    }

    /// Elige una instancia de la lista cuando el error no bastaba para identificarla.
    func preparar(_ instancia: InstanciaDiagnosticoAsistente) {
        generacion += 1
        let actual = generacion
        Task { await self.preparar(instancia, generacion: actual) }
    }

    /// Confirma el plan con un clic explícito y la firma de Brida.
    func aplicar() async {
        guard !modoSeguroActivo else { fase = .error(ModoSeguro.motivoReparacion()); return }
        guard fase == .plan, let plan, plan.esAplicable,
              let planId = plan.planId, let huella = plan.huella else { return }
        confirmando = true
        fase = .aplicando
        detalle = nil
        generacionOperacion += 1
        let operacion = generacionOperacion
        defer { confirmando = false }
        do {
            let humana = ConfirmacionHumana.trasClicExplicito(
                accion: AccionFirmableBrida.asistenteReparacion.rawValue, huella: huella)
            let firma = try await firmador.firmar(
                accion: AccionFirmableBrida.asistenteReparacion.rawValue,
                huella: huella, confirmacion: humana)
            let salida = try await cliente.asistenteAplicar(
                planId: planId, huella: huella, firma: firma)
            guard operacion == generacionOperacion else { return }
            resultado = salida
            registrarUltimaReparacion(salida)
            if salida.esExito {
                fase = .aplicado
                if let aviso = salida.aviso, !aviso.isEmpty { detalle = aviso }
                retirarAvisoPropio(salida.diagnostico?.id ?? seleccionada?.id)
                await alCambiar?()
            } else {
                fase = .error(salida.mensajeError ?? TextosZona02a.t("zona02a.almacenreparacionasistenteswift.001"))
                detalle = Self.detalleDeReversion(salida)
            }
        } catch {
            guard operacion == generacionOperacion else { return }
            fase = .error(Self.texto(error))
        }
    }

    /// Registro de la última reparación que aún admite vuelta atrás. Primero el de
    /// la hoja; si se cerró, el que sobrevive en `ultimaReparacion`. Un deshacer
    /// fallido o uno ya deshecho no se ofrecen.
    private var registroDeshacer: RespuestaAplicarReparacionAsistente? {
        for candidato in [resultado, ultimaReparacion] {
            guard let candidato, candidato.esExito, !candidato.esDeshecho,
                  candidato.aplicacionId != nil,
                  let deshacer = candidato.deshacer, deshacer.sePuedeDeshacer,
                  deshacer.huella?.isEmpty == false else { continue }
            return candidato
        }
        return nil
    }

    /// La sección de diagnóstico del Asistente ofrece «Deshacer» mientras quede una
    /// reparación aplicada sin volver atrás, aunque la hoja se haya cerrado.
    var puedeDeshacer: Bool { !operacionEnCurso && registroDeshacer != nil }

    /// Deshace la reparación aplicada, con la huella que registró el backend. Vale
    /// también con la hoja cerrada: la operación y su resultado no dependen de ella.
    func deshacer() async {
        guard !modoSeguroActivo else { fase = .error(ModoSeguro.motivoReparacion()); return }
        guard !operacionEnCurso, let registro = registroDeshacer,
              let aplicacionId = registro.aplicacionId,
              let deshacer = registro.deshacer, deshacer.sePuedeDeshacer,
              let huella = deshacer.huella else { return }
        deshaciendo = true
        fase = .deshaciendo
        detalle = nil
        generacionOperacion += 1
        let operacion = generacionOperacion
        defer { deshaciendo = false }
        do {
            let humana = ConfirmacionHumana.trasClicExplicito(
                accion: AccionFirmableBrida.asistenteReparacion.rawValue, huella: huella)
            let firma = try await firmador.firmar(
                accion: AccionFirmableBrida.asistenteReparacion.rawValue,
                huella: huella, confirmacion: humana)
            let salida = try await cliente.asistenteDeshacer(
                aplicacionId: aplicacionId, huella: huella, firma: firma)
            guard operacion == generacionOperacion else { return }
            resultado = salida
            registrarUltimaReparacion(salida)
            if salida.esDeshecho {
                fase = .deshecho
                await alCambiar?()
            } else {
                fase = .error(salida.mensajeError ?? TextosZona02a.t("zona02a.almacenreparacionasistenteswift.002"))
                detalle = Self.detalleDeReversion(salida)
            }
        } catch {
            guard operacion == generacionOperacion else { return }
            fase = .error(Self.texto(error))
        }
    }

    /// El aviso de una descarga fallida lo guarda la app, no el servicio.
    private func retirarAvisoPropio(_ instancia: String?) {
        let prefijo = "descarga_fallida:"
        guard let instancia, instancia.hasPrefix(prefijo) else { return }
        let id = NotificacionesBridaMapa.identificador(tipo: .descargaFallida, id: String(instancia.dropFirst(prefijo.count)))
        registroAvisos.descartar(id: id)
        if AvisosSistemaBrida.disponible { NotificacionesBrida.compartidas.retirar(identificador: id) }
    }

    /// Guarda el resultado fuera del ciclo de vida de la hoja.
    private func registrarUltimaReparacion(_ salida: RespuestaAplicarReparacionAsistente) {
        ultimaReparacion = salida
        // La vuelta atrás desde el Asistente llega con la hoja ya cerrada: conserva el
        // nombre del fallo que se reparó en lugar de degradarlo a un genérico.
        if let titulo = seleccionada?.titulo ?? plan?.diagnostico?.titulo ?? salida.diagnostico?.titulo {
            tituloUltimaReparacion = titulo
        }
    }

    // MARK: - Flujo interno

    private func diagnosticarParaHoja(generacion actual: Int) async {
        do {
            let respuesta = try await cliente.asistenteDiagnosticar(codigo: codigoPedido)
            guard actual == generacion else { return }
            instancias = respuesta.diagnosticos
            // Una instancia pedida solo se prepara si el backend la devuelve con ese id:
            // nunca se sustituye por «la única que hay», que puede ser otro servicio.
            if instanciaPedida != nil {
                if let pedida = instanciaPedida,
                   let encontrada = instancias.first(where: { $0.id == pedida }) {
                    await preparar(encontrada, generacion: actual)
                } else if instancias.isEmpty {
                    fase = .sinHallazgos
                } else {
                    fase = .eligiendo
                }
                return
            }
            if let unica = instancias.first, instancias.count == 1 {
                await preparar(unica, generacion: actual)
                return
            }
            if instancias.isEmpty {
                fase = .sinHallazgos
            } else {
                fase = .eligiendo
            }
        } catch {
            guard actual == generacion else { return }
            fase = .error(Self.texto(error))
        }
    }

    private func preparar(_ instancia: InstanciaDiagnosticoAsistente, generacion actual: Int) async {
        seleccionada = instancia
        fase = .preparando
        detalle = nil
        do {
            let salida = try await cliente.asistentePlan(id: instancia.id)
            guard actual == generacion else { return }
            guard salida.esAplicable else {
                fase = .error(Self.mensajeDePlan(salida))
                return
            }
            plan = salida
            seleccionada = salida.diagnostico ?? instancia
            fase = .plan
        } catch {
            guard actual == generacion else { return }
            fase = .error(Self.texto(error))
        }
    }

    // MARK: - Textos

    /// Resumen del último resultado, para la sección de diagnóstico del Asistente.
    var resumenReparacionReciente: String? {
        guard let ultima = ultimaReparacion else { return nil }
        let nombre = tituloUltimaReparacion ?? TextosZona02a.t("zona02a.almacenreparacionasistenteswift.009")
        if ultima.esDeshecho { return TextosZona02a.t("zona02a.almacenreparacionasistenteswift.003", String(describing: (nombre))) }
        if ultima.esExito { return TextosZona02a.t("zona02a.almacenreparacionasistenteswift.004", String(describing: (nombre))) }
        return TextosZona02a.t("zona02a.almacenreparacionasistenteswift.005", String(describing: (nombre)))
    }

    /// El backend solo conserva los fallos de descarga de las últimas 24 horas; sin
    /// hallazgos, la hoja lo explica en lugar de contradecir al botón que la abrió.
    var pistaSinHallazgos: String? {
        codigoPedido == "descarga_fallida"
            ? TextosZona02a.t("zona02a.almacenreparacionasistenteswift.006")
            : nil
    }

    /// El código de un id `codigo:clave`; sin prefijo, se entrega tal cual.
    static func codigoDe(_ instancia: String?) -> String? {
        guard let instancia, !instancia.isEmpty else { return nil }
        return instancia.split(separator: ":", maxSplits: 1).first.map(String.init)
    }

    static func mensajeDePlan(_ plan: RespuestaPlanReparacionAsistente) -> String {
        if case let .fallo(_, mensaje) = plan.error { return ErrorLegible.legible(mensaje) }
        return TextosZona02a.t("zona02a.almacenreparacionasistenteswift.007")
    }

    static func detalleDeReversion(_ salida: RespuestaAplicarReparacionAsistente) -> String? {
        if let detalle = salida.reversion?.detalle, !detalle.isEmpty { return detalle }
        if salida.revertido == true { return TextosZona02a.t("zona02a.almacenreparacionasistenteswift.010") }
        if salida.revertido == false { return TextosZona02a.t("zona02a.almacenreparacionasistenteswift.008") }
        return nil
    }

    static func texto(_ error: Error) -> String {
        if let backend = error as? ErrorBackend, case let .fallo(_, mensaje) = backend {
            return ErrorLegible.legible(mensaje)
        }
        return ErrorLegible.presentar(error).causa
    }
}

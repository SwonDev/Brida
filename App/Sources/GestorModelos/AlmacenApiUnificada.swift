//
//  AlmacenApiUnificada.swift — estado del interruptor «API local unificada»
//
//  Dos decisiones separadas de la vista: qué estado muestra (lo que informa el
//  backend, nunca uno supuesto) y qué mutación está pendiente. Arrancar al
//  iniciar sesión exige preparar, leer la explicación y confirmar con la huella
//  que se mostró; sin esa confirmación no se escribe ningún LaunchAgent.
//
//  La etiqueta y la acción del interruptor salen de aquí, no de la vista: cada
//  botón dice lo que hace («Encender» en parada, «Detener» con proceso, «Reintentar»
//  si no hay proceso y la última orden falló).
//

import GestorModelosCore
import Observation

enum FaseApiUnificada: Sendable, Equatable {
    case inicial, cargando, listo, error(String)
}

enum AccionApiUnificada: Sendable, Equatable {
    case iniciando, parando, instalando, retirando
}

/// Qué hace el interruptor según lo que informa el backend.
enum AccionInterruptorApi: Sendable, Equatable {
    case encender, detener, reintentar
}

@Observable
@MainActor
final class AlmacenApiUnificada {
    private let cliente: BackendCliente
    /// Modo de captura (`--api-unificada=…`); nil en uso normal. Solo lo consulta la vista para las capturas.
    let modoCaptura: String?
    private(set) var fase: FaseApiUnificada = .inicial
    private(set) var estado: RespuestaUnificada?
    private(set) var accion: AccionApiUnificada?
    /// Mensaje de la última orden (éxito o fallo), para el feedback junto al interruptor.
    private(set) var aviso: String?
    private(set) var avisoEsError = false
    /// Lo que se mostraría si se confirma el arranque al iniciar sesión. Nada se escribe antes.
    private(set) var arranquePreparado: RespuestaArranqueUnificada?

    init(cliente: BackendCliente? = nil) {
        let modo = ArgumentosCaptura.apiUnificada()
        modoCaptura = modo
        if let cliente {
            self.cliente = cliente
        } else {
#if BRIDA_SIN_CAPTURAS
            self.cliente = BackendCliente()
#else
            if let modo {
                self.cliente = BackendCliente(ejecutor: SemillaApiUnificada(modo: modo))
            } else {
                self.cliente = BackendCliente()
            }
#endif
        }
    }

    /// Verdadero solo con la API en marcha (sin error).
    var estaEncendida: Bool { estado?.estadoApp == .enMarcha }
    /// Verdadero si hay un proceso de la API que es nuestro (en marcha, o en error pero vivo).
    var procesoPresente: Bool {
        guard let estado else { return false }
        if estado.estadoApp == .enMarcha { return true }
        if case .error = estado.estadoApp { return estado.pid != nil }
        return false
    }
    var ocupada: Bool { accion != nil }

    /// Qué hace el interruptor ahora. Nil mientras no hay ningún dato del backend.
    var accionInterruptor: AccionInterruptorApi? {
        guard let estado else { return nil }
        switch estado.estadoApp {
        case .parada: return .encender
        case .enMarcha: return .detener
        case .error: return estado.pid != nil ? .detener : .reintentar
        }
    }

    /// Etiqueta del interruptor: describe la acción que dispara.
    var etiquetaInterruptor: String {
        accionInterruptor == .detener ? TextosZona02a.t("zona02a.almacenapiunificadaswift.007") : TextosZona02a.t("zona02a.almacenapiunificadaswift.008")
    }

    func cargar() async {
        guard accion == nil else { return }
        if estado == nil { fase = .cargando }
        do {
            let respuesta = try await cliente.estadoApiUnificada()
            estado = respuesta
            fase = .listo
        } catch {
            fase = .error(AlmacenApiUnificada.texto(error))
        }
    }

    /// «Volver a leer»: relee el estado y nada más. Nunca enciende ni apaga la API.
    func releer() async {
        await cargar()
    }

    func alternar() async {
        guard accion == nil else { return }
        switch accionInterruptor {
        case .detener:
            await ejecutar(.parando, mensajeOk: TextosZona02a.t("zona02a.almacenapiunificadaswift.006")) {
                try await $0.pararApiUnificada()
            }
        case .encender, .reintentar, nil:
            await ejecutar(.iniciando, mensajeOk: TextosZona02a.t("zona02a.almacenapiunificadaswift.001")) {
                try await $0.iniciarApiUnificada()
            }
        }
    }

    /// Paso 1 del arranque al iniciar sesión: solo prepara y devuelve la explicación y la huella.
    func prepararArranque(activar: Bool) async {
        guard accion == nil else { return }
        do {
            let preparado = try await cliente.arranqueApiUnificada(
                EntradaArranqueUnificada(accion: "preparar", activar: activar))
            if let mensaje = AlmacenApiUnificada.mensaje(preparado.error) {
                // Sin explicación válida no hay nada que confirmar: se muestra el error y no el botón.
                arranquePreparado = nil
                avisoEsError = true
                aviso = mensaje
            } else {
                arranquePreparado = preparado
                avisoEsError = false
                aviso = nil
            }
        } catch {
            arranquePreparado = nil
            avisoEsError = true
            aviso = AlmacenApiUnificada.texto(error)
        }
    }

    func cancelarArranque() {
        arranquePreparado = nil
    }

    /// Paso 2: confirma con la huella exacta que se mostró en la explicación.
    func confirmarArranque() async {
        guard accion == nil, let preparado = arranquePreparado else { return }
        let activar = preparado.activar
        accion = activar ? .instalando : .retirando
        defer { accion = nil }
        do {
            let respuesta = try await cliente.arranqueApiUnificada(
                EntradaArranqueUnificada(accion: "confirmar", activar: activar, huella: preparado.huella))
            if let mensaje = AlmacenApiUnificada.mensaje(respuesta.error) {
                avisoEsError = true
                aviso = mensaje
            } else {
                avisoEsError = false
                aviso = activar ? TextosZona02a.t("zona02a.almacenapiunificadaswift.002") : TextosZona02a.t("zona02a.almacenapiunificadaswift.003")
                arranquePreparado = nil
            }
            await cargar()
        } catch {
            avisoEsError = true
            aviso = AlmacenApiUnificada.texto(error)
        }
    }

    private func ejecutar(
        _ nueva: AccionApiUnificada,
        mensajeOk: String,
        _ orden: (BackendCliente) async throws -> RespuestaUnificada
    ) async {
        accion = nueva
        defer { accion = nil }
        do {
            let respuesta = try await orden(cliente)
            estado = respuesta
            fase = .listo
            if let mensaje = AlmacenApiUnificada.mensaje(respuesta.error) {
                avisoEsError = true
                aviso = mensaje
            } else {
                avisoEsError = false
                aviso = mensajeOk
            }
        } catch {
            avisoEsError = true
            aviso = AlmacenApiUnificada.texto(error)
        }
    }

    static func mensaje(_ error: ErrorContrato) -> String? {
        if case let .fallo(_, mensaje) = error { return ErrorLegible.legible(mensaje) }
        return nil
    }

    static func texto(_ error: Error) -> String {
        if let backend = error as? ErrorBackend {
            switch backend {
            case let .fallo(_, mensaje), let .datosNoValidos(mensaje): return ErrorLegible.legible(mensaje)
            case .confirmacionInvalida: return TextosZona02a.t("zona02a.almacenapiunificadaswift.004")
            }
        }
        return TextosZona02a.t("zona02a.almacenapiunificadaswift.005")
    }
}

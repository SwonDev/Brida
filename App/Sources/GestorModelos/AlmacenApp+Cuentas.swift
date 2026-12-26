//
//  AlmacenApp+Cuentas.swift — cuentas HF/Civitai
//
//  Extensión propia sobre el almacén compartido. Vincular manda el token SOLO
//  por el cuerpo de stdin; nunca viaja en argv, entorno, archivo, log ni estado.
//  Desvincular no lleva token. Sin sondeos: la cuenta se relee al entrar, al
//  pulsar «Actualizar» o tras una vinculación/desvinculación confirmada.
//
import Foundation
import GestorModelosCore

extension AlmacenApp {
    /// Carga o recarga la lista de cuentas vinculadas.
    public func cargarCuentas() async {
        // Lo ya leído sigue a la vista mientras llega lo nuevo.
        if cuentas.valor == nil { cuentas.fase = .cargando } else { cuentas.refrescando = true }
        cuentas.detalle = nil
        defer { cuentas.refrescando = false }
        do {
            let valor = try await cliente.cuentas()
            registrarLectura()
            let marca = MarcaFrescura(
                capturado: ahora(),
                fuente: "modelos-control cuentas",
                tipo: .lecturaViva
            )
            let tieneAlguna = valor.hf != nil || valor.civitai != nil
            cuentas.valor = valor
            cuentas.marca = marca
            cuentas.fase = tieneAlguna ? .listo : .vacio
MedicionArranque.registrar("datos-listos", seccion: "cuentas", origen: "vivo")
        } catch {
            cuentas.fase = .error(Self.textoCuenta(error))
        }
    }

    /// Vincula un proveedor. El token NUNCA se persiste ni se refleja.
    /// Devuelve true si se vinculó, false si el proveedor rechazó o la red falló.
    public func vincularCuenta(proveedor: Proveedor, token: String) async -> Bool {
        guard proveedorEnVinculacion == nil, proveedorEnDesvinculacion == nil else { return false }
        guard !token.isEmpty else {
            mensajeAccion = TextosZona02a.t("zona02a.almacenappcuentasswift.001")
            mensajeAccionEsError = true
            return false
        }
        proveedorEnVinculacion = proveedor.etiqueta
        mensajeAccion = nil
        mensajeAccionEsError = false
        invalidarComprobacion(proveedor)
        defer {
            proveedorEnVinculacion = nil
            invalidarComprobacion(proveedor)
        }
        do {
            _ = try await cliente.vincularCuenta(proveedor: proveedor, token: token)
            registrarLectura()
            await cargarCuentas()
            mensajeAccion = TextosZona02a.t("zona02a.almacenappcuentasswift.002", String(describing: (proveedor.etiqueta)))
            mensajeAccionEsError = false
            return true
        } catch {
            mensajeAccion = Self.textoCuenta(error)
            mensajeAccionEsError = true
            return false
        }
    }

    /// Sustituye el token de una cuenta ya vinculada: valida y vincula el token
    /// nuevo sin revocar antes el anterior. El backend actualiza el Llavero de forma
    /// atómica solo tras comprobar la nueva credencial; si falla, la anterior sigue activa.
    public func cambiarCuenta(proveedor: Proveedor, token: String) async -> Bool {
        guard proveedorEnVinculacion == nil, proveedorEnDesvinculacion == nil else { return false }
        guard !token.isEmpty else {
            mensajeAccion = TextosZona02a.t("zona02a.almacenappcuentasswift.003")
            mensajeAccionEsError = true
            return false
        }
        proveedorEnVinculacion = proveedor.etiqueta
        mensajeAccion = nil
        mensajeAccionEsError = false
        invalidarComprobacion(proveedor)
        defer {
            proveedorEnVinculacion = nil
            invalidarComprobacion(proveedor)
        }
        do {
            _ = try await cliente.vincularCuenta(proveedor: proveedor, token: token)
            registrarLectura()
            await cargarCuentas()
            mensajeAccion = TextosZona02a.t("zona02a.almacenappcuentasswift.004", String(describing: (proveedor.etiqueta)))
            mensajeAccionEsError = false
            return true
        } catch {
            mensajeAccion = TextosZona02a.t("zona02a.almacenappcuentasswift.005", String(describing: (Self.textoCuenta(error))))
            mensajeAccionEsError = true
            return false
        }
    }

    /// Desvincula un proveedor tras confirmación del usuario.
    public func desvincularCuenta(proveedor: Proveedor) async -> Bool {
        guard proveedorEnVinculacion == nil, proveedorEnDesvinculacion == nil else { return false }
        proveedorEnDesvinculacion = proveedor.etiqueta
        mensajeAccion = nil
        mensajeAccionEsError = false
        invalidarComprobacion(proveedor)
        defer {
            proveedorEnDesvinculacion = nil
            invalidarComprobacion(proveedor)
        }
        do {
            let respuesta = try await cliente.desvincularCuenta(proveedor: proveedor)
            registrarLectura()
            await cargarCuentas()
            // CRED-AVISO: si el archivo de secretos aún entrega una clave, decirlo aquí y no
            // dar por hecho que desvincular la retiró.
            mensajeAccion = EstadoCuentaAjustes(
                proveedor: proveedor, respuesta: respuesta
            ).mensajeDesvinculacion
            mensajeAccionEsError = false
            return true
        } catch {
            mensajeAccion = Self.textoCuenta(error)
            mensajeAccionEsError = true
            return false
        }
    }

    /// Comprueba la clave guardada contra el servicio. No cambia la cuenta, no la sustituye y no
    /// toca el Llavero: solo guarda el resultado que informa el backend.
    public func comprobarCuenta(proveedor: Proveedor) async {
        comprobandoCuenta = proveedor
        defer { comprobandoCuenta = nil }
        let version = versionesClave[proveedor, default: 0]
        let resultado: ResultadoComprobacionCuenta
        do {
            let respuesta = try await cliente.comprobarCuenta(proveedor: proveedor)
            if let comprobacion = respuesta.comprobacion {
                resultado = .comprobada(comprobacion)
            } else {
                resultado = .fallida(TextosZona02a.t("zona02a.almacenappcuentasswift.006"))
            }
        } catch {
            resultado = .fallida(Self.textoCuenta(error))
        }
        // La clave guardada cambió mientras se comprobaba: el resultado ya no describe la cuenta vigente.
        guard versionesClave[proveedor, default: 0] == version else { return }
        comprobacionesCuenta[proveedor] = resultado
    }

    /// Retira el resultado de «Comprobar» de un proveedor cuya clave guardada va a cambiar (o
    /// acaba de cambiar) y avanza su versión para descartar los resultados que estén en vuelo.
    private func invalidarComprobacion(_ proveedor: Proveedor) {
        versionesClave[proveedor, default: 0] += 1
        comprobacionesCuenta[proveedor] = nil
    }

    /// Mensaje acotado y fijo por código del backend; nunca incluye el token.
    private static func textoCuenta(_ error: Error) -> String {
        if let fallo = error as? ErrorBackend {
            switch fallo {
            case .fallo(let codigo, _) where codigo == "formato":
                return TextosZona02a.t("zona02a.almacenappcuentasswift.007")
            case .fallo(let codigo, _) where codigo == "rechazada":
                return TextosZona02a.t("zona02a.almacenappcuentasswift.008")
            case .fallo(let codigo, _) where codigo == "red":
                return TextosZona02a.t("zona02a.almacenappcuentasswift.009")
            default:
                return TextosZona02a.t("zona02a.almacenappcuentasswift.010")
            }
        }
        // Plazo del runner agotado (p. ej. «Comprobar» sin respuesta): texto propio, sin detalle técnico.
        if let fallo = error as? RunnerError, fallo == .tiempoAgotado {
            return TextosZona02a.t("zona02a.almacenappcuentasswift.011")
        }
        return TextosZona02a.t("zona02a.almacenappcuentasswift.010")
    }
}

/// Último resultado de «Comprobar»: lo que informa el backend o un fallo ya traducido.
public enum ResultadoComprobacionCuenta: Equatable, Sendable {
    case comprobada(ComprobacionCuenta)
    case fallida(String)

    /// Texto visible en español; nunca contiene la clave ni el error crudo del proveedor.
    public var resumen: String {
        switch self {
        case .fallida(let mensaje):
            return mensaje
        case .comprobada(let comprobacion):
            switch comprobacion.estado {
            case .valida:
                let usuario = comprobacion.usuario ?? TextosZona02a.t("zona02a.almacenappcuentasswift.012")
                let alcance = comprobacion.alcance.map { " · \($0)" } ?? ""
                return TextosZona02a.t("zona02a.almacenappcuentasswift.013", String(describing: (usuario)), String(describing: (alcance)), String(describing: (FormatoNumeros.fecha(texto: comprobacion.comprobado))))
            case .caducadaOInvalida:
                return TextosZona02a.t("zona02a.almacenappcuentasswift.014")
            case .sinRed:
                return TextosZona02a.t("zona02a.almacenappcuentasswift.015")
            case .sinClave:
                return TextosZona02a.t("zona02a.almacenappcuentasswift.016")
            case .errorServicio:
                return TextosZona02a.t("zona02a.almacenappcuentasswift.017")
            }
        }
    }

    /// Verdadero si el resultado no es una validación correcta (se muestra en rojo).
    public var esError: Bool {
        if case .comprobada(let comprobacion) = self { return comprobacion.estado != .valida }
        return true
    }
}

extension Proveedor {
    /// Etiqueta visible del proveedor ("Hugging Face" / "Civitai").
    public var etiqueta: String {
        switch self {
        case .hf: return "Hugging Face"
        case .civitai: return "Civitai"
        }
    }
}

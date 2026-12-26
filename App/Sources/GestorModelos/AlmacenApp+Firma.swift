//
//  AlmacenApp+Firma.swift — alta, comprobación y rotación del registro local.
//

import Foundation
import GestorModelosCore

public enum EstadoFirmaAplicacion: Sendable, Equatable {
    case sinVerificar
    case consultando
    case compatible
    case activa(String)
    case discrepancia(backend: String, local: String)
    case error(String)

    var descripcion: String {
        switch self {
        case .sinVerificar: return TextosZona02a.t("firma.estado.sin-verificar")
        case .consultando: return TextosZona02a.t("firma.estado.consultando")
        case .compatible: return TextosZona02a.t("firma.estado.compatible")
        case .activa(let huella): return TextosZona02a.t("firma.estado.activa", huella)
        case .discrepancia: return TextosZona02a.t("firma.estado.discrepancia")
        case .error(let mensaje): return mensaje
        }
    }

    var requiereIntervencion: Bool {
        if case .discrepancia = self { return true }
        return false
    }

    var puedeRotar: Bool {
        if case .activa = self { return true }
        return false
    }
}

extension AlmacenApp {
    public func comprobarFirmaBrida() async {
        guard !comprobandoFirmaBrida else { return }
        comprobandoFirmaBrida = true
        estadoFirmaBrida = .consultando
        defer { comprobandoFirmaBrida = false }
        var operadorPendienteDeBrida = false

        do {
            let remoto = try await cliente.estadoFirma()
            if case let .fallo(codigo, mensaje) = remoto.error {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
            }
            try await aplicarContratoFirma(remoto)
            if Self.permiteProvisionarFirmadorOperador {
                let resultado = await ProvisionadorGestorOperador.compartido.comprobar(
                    cliente: cliente, firmador: firmador
                )
                if case .pendienteBrida = resultado { operadorPendienteDeBrida = true }
                aplicarResultadoProvisionOperador(resultado)
            }
            let clave: ClavePublicaFirmaBrida
            if let local = try await firmador.claveLocal() {
                clave = local
            } else {
                clave = try await firmador.asegurarClave()
            }

            if remoto.registrada {
                guard let huellaRemota = remoto.huellaClave else {
                    estadoFirmaBrida = .error(TextosZona02a.t("firma.error.sin-huella-remota"))
                    return
                }
                if huellaRemota != clave.huella {
                    guard try await firmador.activarClavePendiente(si: huellaRemota) else {
                        estadoFirmaBrida = .discrepancia(backend: huellaRemota, local: clave.huella)
                        return
                    }
                }
                if remoto.anclaPendiente {
                    // Instalación anterior al ancla. Solo la prueba de alta la ancla; ninguna firma de acción vale.
                    let activa = try await firmador.claveLocal()
                    guard let activa, activa.huella == huellaRemota,
                          let alta = try await firmador.firmarAlta(huella: activa.huella) else {
                        estadoFirmaBrida = .error(TextosZona02a.t("firma.error.alta-llavero"))
                        return
                    }
                    let anclada = try await cliente.registrarFirma(
                        EntradaRegistrarFirmaBrida(clavePublica: activa.base64, alta: alta)
                    )
                    guard !anclada.anclaPendiente else {
                        estadoFirmaBrida = .error(TextosZona02a.t("firma.error.alta-no-confirmada"))
                        return
                    }
                }
                estadoFirmaBrida = .activa(huellaRemota)
                return
            }

            // El alta inicial lleva la prueba firmada por la clave nueva; sin ella el ancla no da de alta.
            let alta = try await firmador.firmarAlta(huella: clave.huella)
            let registrada = try await cliente.registrarFirma(
                EntradaRegistrarFirmaBrida(clavePublica: clave.base64, alta: alta)
            )
            try await aplicarContratoFirma(registrada)
            guard registrada.registrada, registrada.huellaClave == clave.huella else {
                estadoFirmaBrida = .error(TextosZona02a.t("firma.error.registro-no-confirmado"))
                return
            }
            _ = try await firmador.activarClavePendiente(si: clave.huella)
            if operadorPendienteDeBrida {
                let resultado = await ProvisionadorGestorOperador.compartido.comprobar(
                    cliente: cliente, firmador: firmador
                )
                if case .pendienteBrida = resultado {
                    operadorPendienteDeBrida = true
                } else {
                    operadorPendienteDeBrida = false
                }
                aplicarResultadoProvisionOperador(resultado)
            }
            estadoFirmaBrida = .activa(clave.huella)
        } catch {
            if operadorPendienteDeBrida {
                let mensaje = TextosZona02a.t("firma.error.clave-operador-registro")
                mensajeFirmaOperador = mensaje
                RegistroEnviosA.compartido.registrar(mensaje, error: true)
            }
            estadoFirmaBrida = .error(Self.textoFirma(error))
        }
    }

    private static var permiteProvisionarFirmadorOperador: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
            && Bundle.main.bundleURL.lastPathComponent == "Brida.app"
            && !ArgumentosCaptura.esCaptura
    }

    private func aplicarResultadoProvisionOperador(_ resultado: ResultadoProvisionGestorOperador) {
        switch resultado {
        case .listo(let operador), .revocada(let operador):
            estadoOperadorFirmaBrida = operador
            mensajeFirmaOperador = nil
        case .pendienteBrida:
            break
        case .fallo(let mensaje):
            mensajeFirmaOperador = mensaje
            RegistroEnviosA.compartido.registrar(mensaje, error: true)
        case .reintentoAplazado(let mensaje):
            if mensajeFirmaOperador == nil { mensajeFirmaOperador = mensaje }
        }
    }

    func revocarOperadorFirmaBrida(confirmacion humana: ConfirmacionHumana?) async {
        guard !comprobandoFirmaBrida, !revocandoFirmaOperador else { return }
        guard case let .activa(huellaBrida) = estadoFirmaBrida,
              let estadoOperadorFirmaBrida, estadoOperadorFirmaBrida.registrada,
              let huellaOperador = estadoOperadorFirmaBrida.huellaClave,
              humana?.autoriza(accion: AccionFirmableBrida.operadorRevocar.rawValue, huella: huellaOperador) == true
        else {
            mensajeFirmaOperador = TextosZona02a.t("firma.error.confirmar-revocacion")
            return
        }

        revocandoFirmaOperador = true
        mensajeFirmaOperador = nil
        defer { revocandoFirmaOperador = false }
        do {
            let remoto = try await cliente.estadoFirma()
            if case let .fallo(codigo, mensaje) = remoto.error {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
            }
            try await aplicarContratoFirma(remoto)
            guard remoto.registrada, remoto.huellaClave == huellaBrida,
                  let operador = remoto.operador, operador.registrada,
                  operador.huellaClave == huellaOperador,
                  let claveLocal = try await firmador.claveLocal(), claveLocal.huella == huellaBrida
            else {
                throw ErrorFirmaBrida.errorSistema(TextosZona02a.t("firma.error.claves-cambiadas"))
            }
            let firma = try await firmador.firmar(
                accion: AccionFirmableBrida.operadorRevocar.rawValue,
                huella: huellaOperador,
                confirmacion: humana
            )
            let resultado = try await cliente.revocarOperador(firma: firma)
            guard !resultado.operador.registrada,
                  resultado.operador.revocadaEl != nil
            else {
                throw ErrorFirmaBrida.errorSistema(TextosZona02a.t("firma.error.revocacion-no-confirmada"))
            }
            self.estadoOperadorFirmaBrida = resultado.operador
            mensajeFirmaOperador = TextosZona02a.t("firma.operador.revocada")
        } catch {
            mensajeFirmaOperador = Self.textoFirma(error)
        }
    }

    func rotarFirmaBrida(confirmacion humana: ConfirmacionHumana?) async {
        guard !comprobandoFirmaBrida else { return }
        guard humana != nil else {
            estadoFirmaBrida = .error(TextosZona02a.t("firma.error.rotacion-sin-confirmacion"))
            return
        }
        guard case let .activa(huellaRegistrada) = estadoFirmaBrida else {
            estadoFirmaBrida = .error(TextosZona02a.t("firma.error.rotacion-sin-clave"))
            return
        }
        comprobandoFirmaBrida = true
        estadoFirmaBrida = .consultando
        defer { comprobandoFirmaBrida = false }
        do {
            guard let actual = try await firmador.claveLocal() else {
                throw ErrorFirmaBrida.claveNoDisponible
            }
            guard actual.huella == huellaRegistrada else {
                estadoFirmaBrida = .discrepancia(backend: huellaRegistrada, local: actual.huella)
                return
            }
            let nueva = try await firmador.crearClavePendiente()
            let firmaRotacion = try await firmador.firmarRotacion(
                clavePublicaNueva: nueva.base64, huellaClaveActual: huellaRegistrada,
                confirmacion: humana
            )
            let remoto = try await cliente.registrarFirma(
                EntradaRegistrarFirmaBrida(clavePublica: nueva.base64, rotacion: firmaRotacion)
            )
            guard remoto.registrada, remoto.huellaClave == nueva.huella else {
                estadoFirmaBrida = .discrepancia(backend: remoto.huellaClave ?? TextosZona02a.t("firma.sin-huella"), local: nueva.huella)
                return
            }
            try await firmador.activarClavePendiente()
            estadoFirmaBrida = .activa(nueva.huella)
        } catch {
            // Se conserva la clave pendiente para recuperar una rotación aceptada si falló el último guardado.
            estadoFirmaBrida = .error(Self.textoFirma(error))
        }
    }

    static func validarContrato(_ remoto: RespuestaEstadoFirmaBrida) throws -> [String] {
        guard remoto.versionContrato.valor == 1,
              remoto.algoritmo == "ecdsa-p256-sha256",
              remoto.maxDesfaseS == 600,
              remoto.modo == "obligatoria" else {
            throw ErrorFirmaBrida.errorSistema(
                TextosZona02a.t("firma.error.contrato-incompatible")
            )
        }
        return Set(remoto.acciones.keys).subtracting(AccionFirmableBrida.nombresContrato).sorted()
    }

    private func aplicarContratoFirma(_ remoto: RespuestaEstadoFirmaBrida) async throws {
        let desconocidas: [String]
        do {
            desconocidas = try Self.validarContrato(remoto)
        } catch {
            await firmador.actualizarAccionesPermitidas([])
            throw error
        }
        await firmador.actualizarAccionesPermitidas(Set(remoto.acciones.keys))
        estadoOperadorFirmaBrida = remoto.operador
        if desconocidas.isEmpty {
            advertenciaAccionesFirmaBrida = nil
        } else {
            advertenciaAccionesFirmaBrida = TextosZona02a.t("firma.aviso.acciones-desconocidas")
        }
    }

    private static func textoFirma(_ error: Error) -> String {
        if let backend = error as? ErrorBackend, case let .fallo(_, mensaje) = backend { return mensaje }
        if let firma = error as? ErrorFirmaBrida {
            switch firma {
            case .confirmacionHumanaAusente: return TextosZona02a.t("firma.error.confirmacion-ausente")
            case .accionNoPermitida: return TextosZona02a.t("firma.error.accion-no-permitida")
            case .huellaVacia: return TextosZona02a.t("firma.error.huella-vacia")
            case .claveNoDisponible: return TextosZona02a.t("firma.error.clave-no-disponible")
            case .errorSistema(let mensaje): return mensaje
            }
        }
        return TextosZona02a.t("firma.error.comprobar")
    }
}

//
//  RegistroClaveBridaPruebas.swift — alta local, explícita y auditada de la clave del bundle de pruebas.
//

import CryptoKit
import Darwin
import Foundation
import GestorModelosCore

nonisolated private struct ClavePublicaBridaPruebas: Sendable {
    let base64: String
    let huella: String

    init(json: Data) throws {
        guard json.count <= 4 * 1024,
              let objeto = try JSONSerialization.jsonObject(with: json) as? [String: Any],
              Set(objeto.keys) == Set(["version_contrato", "clave_publica", "huella_clave"]),
              (objeto["version_contrato"] as? Int) == 1,
              let base64 = objeto["clave_publica"] as? String,
              let esperada = objeto["huella_clave"] as? String,
              let der = Data(base64Encoded: base64), der.count == 91,
              let clave = try? P256.Signing.PublicKey(derRepresentation: der)
        else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02e.t("app.registro-clave-brida-pruebas.entrada-no-es-clave-publica-brida"))
        }
        let calculada = ClavePublicaFirmaBrida(der: clave.derRepresentation).huella
        guard esperada == calculada else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02e.t("app.registro-clave-brida-pruebas.huella-clave-publica-no-coincide"))
        }
        self.base64 = base64
        self.huella = calculada
    }
}

private nonisolated enum ResultadoRegistroClaveBrida: Sendable {
    case registrada(huellaPruebas: String, huellaPrincipal: String)
    case yaActiva(huella: String)
    case fallo(String)
}

private nonisolated final class CajaResultadoRegistroClaveBrida: @unchecked Sendable {
    private let cerrojo = NSLock()
    private var resultado: ResultadoRegistroClaveBrida?

    func guardar(_ resultado: ResultadoRegistroClaveBrida) {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        self.resultado = resultado
    }

    func leer() -> ResultadoRegistroClaveBrida? {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return resultado
    }
}

nonisolated enum RegistroClaveBridaPruebas {
    static let argumento = SeleccionAlmacenFirmaBrida.argumentoRegistroClavePruebas
    static let variableEntorno = "BRIDA_REGISTRAR_CLAVE_BRIDA_PRUEBAS"
    private static let accion = "firma.brida.pruebas.registrar"

    static func solicitudRecibida(argumentos: [String], entorno: [String: String]) -> Bool {
        entorno[variableEntorno] == "1" || argumentos.dropFirst().contains(argumento)
    }

    static func argumentosPermitidos(_ argumentos: [String]) -> Bool {
        argumentos.isEmpty || argumentos == [argumento]
    }

    /// Este modo solo funciona desde la Brida instalada estable, con entrada pública por stdin y confirmación TTY.
    static func ejecutarSiSePide(_ argumentos: [String] = CommandLine.arguments) {
        let orden = Array(argumentos.dropFirst())
        let entorno = ProcessInfo.processInfo.environment
        guard solicitudRecibida(argumentos: argumentos, entorno: entorno) else { return }
        // Modo de vida corta: resuelve la firma aquí, sin depender del precalentamiento.
        _ = SeleccionAlmacenFirmaBrida.identidadCodigoDeterminista()
        guard argumentosPermitidos(orden) else { fallar("La orden de alta no admite argumentos adicionales.", codigo: 2) }
        guard Bundle.main.bundleIdentifier == SeleccionAlmacenFirmaBrida.bundleIDInstalado,
              SeleccionAlmacenFirmaBrida.modoActual() == .instalado else {
            fallar("El alta local solo está disponible en la Brida instalada con firma estable.", codigo: 2)
        }
        guard isatty(STDIN_FILENO) == 0 else {
            fallar("Entrega los datos públicos exportados por Brida Pruebas.", codigo: 2)
        }

        let clave: ClavePublicaBridaPruebas
        do {
            clave = try ClavePublicaBridaPruebas(json: leerEntrada())
        } catch let error as ErrorFirmaBrida {
            fallar(Self.texto(error), codigo: 2)
        } catch {
            fallar("No se pudo leer la clave pública de Brida Pruebas.", codigo: 2)
        }

        let caja = CajaResultadoRegistroClaveBrida()
        let semaforo = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            defer { semaforo.signal() }
            do {
                let resultado = try await Self.registrar(clave)
                caja.guardar(resultado)
            } catch {
                caja.guardar(.fallo(Self.texto(error)))
            }
        }
        guard semaforo.wait(timeout: .now() + .seconds(45)) == .success,
              let resultado = caja.leer() else {
            fallar("La operación agotó el plazo; comprueba el estado de las claves antes de repetirla.", codigo: 1)
        }
        switch resultado {
        case .registrada(let huellaPruebas, let huellaPrincipal):
            escribir("Brida Pruebas registrada y auditada. Brida instalada sigue activa (\(huellaPrincipal)); "
                     + "clave de pruebas \(huellaPruebas).\n")
            exit(0)
        case .yaActiva(let huella):
            escribir("Brida Pruebas ya estaba activa (\(huella)); no se modificó el registro.\n")
            exit(0)
        case .fallo(let mensaje):
            fallar(mensaje, codigo: 1)
        }
    }

    private static func registrar(_ clave: ClavePublicaBridaPruebas) async throws -> ResultadoRegistroClaveBrida {
        let cliente = BackendCliente()
        let firmador = FirmaBrida.compartida
        guard let principal = try await firmador.claveLocal() else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02e.t("app.registro-clave-brida-pruebas.clave-instalada-no-esta-disponible-llavero"))
        }
        let remoto = try await cliente.estadoFirma()
        if case let .fallo(codigo, mensaje) = remoto.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        guard remoto.registrada, remoto.huellaClave == principal.huella,
              remoto.claves?.contains(where: {
                  $0.huellaClave == principal.huella && $0.esActiva(.principal)
              }) == true else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02e.t("app.registro-clave-brida-pruebas.clave-principal-local-no-coincide-con"))
        }

        if let existente = remoto.claves?.first(where: { $0.huellaClave == clave.huella }) {
            guard existente.esActiva(.pruebas) else {
                throw ErrorFirmaBrida.errorSistema(TextosZona02e.t("app.registro-clave-brida-pruebas.clave-indicada-ya-existe-con-otra"))
            }
            return .yaActiva(huella: clave.huella)
        }
        guard !(remoto.claves ?? []).contains(where: { $0.esActiva(.pruebas) }) else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02e.t("app.registro-clave-brida-pruebas.ya-hay-otra-clave-activa-brida"))
        }
        guard remoto.acciones[accion] != nil else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02e.t("app.registro-clave-brida-pruebas.servicio-local-aun-no-publica-accion"))
        }
        await firmador.actualizarAccionesPermitidas(Set(remoto.acciones.keys))

        let frase = "REGISTRAR Brida Pruebas \(clave.huella.suffix(8))"
        guard let respuesta = confirmarEnTerminal(frase),
              let confirmacion = ConfirmacionHumana.trasConfirmacionTerminal(
                  accion: accion, huella: clave.huella, respuesta: respuesta, fraseEsperada: frase
              ) else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02e.t("app.registro-clave-brida-pruebas.alta-cancelada-frase-confirmacion-no-coincide"))
        }
        let firma = try await firmador.firmar(accion: accion, huella: clave.huella, confirmacion: confirmacion)
        let resultado = try await cliente.registrarClavePruebas(
            EntradaRegistrarPruebasBrida(clavePublica: clave.base64, firma: firma)
        )
        guard resultado.huellaClave == principal.huella,
              resultado.claves?.contains(where: {
                  $0.huellaClave == clave.huella && $0.esActiva(.pruebas)
              }) == true else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02e.t("app.registro-clave-brida-pruebas.servicio-local-no-confirmo-alta-ni"))
        }
        return .registrada(huellaPruebas: clave.huella, huellaPrincipal: principal.huella)
    }

    private static func leerEntrada() throws -> Data {
        var salida = Data()
        while salida.count <= 4 * 1024 {
            let limite = min(1024, 4 * 1024 + 1 - salida.count)
            guard let bloque = try FileHandle.standardInput.read(upToCount: limite), !bloque.isEmpty else { break }
            salida.append(bloque)
        }
        guard salida.count <= 4 * 1024 else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02e.t("app.registro-clave-brida-pruebas.entrada-publica-supera-maximo", FormatoNumeros.bytes(4 * 1024)))
        }
        return salida
    }

    private static func confirmarEnTerminal(_ frase: String) -> String? {
        let descriptor = Darwin.open("/dev/tty", O_RDWR)
        guard descriptor >= 0 else { return nil }
        defer { _ = Darwin.close(descriptor) }
        let aviso = "Alta local: se registrará únicamente la clave pública de Brida Pruebas.\n"
            + "Para continuar, escribe exactamente: \(frase)\n> "
        _ = aviso.withCString { Darwin.write(descriptor, $0, strlen($0)) }
        var bytes = [UInt8](repeating: 0, count: 160)
        let leidos = bytes.withUnsafeMutableBytes { buffer in
            Darwin.read(descriptor, buffer.baseAddress, buffer.count)
        }
        guard leidos > 0, leidos < bytes.count,
              let salto = bytes[..<leidos].firstIndex(of: 0x0A), salto == leidos - 1,
              let respuesta = String(bytes: bytes[..<salto], encoding: .utf8) else { return nil }
        return respuesta.trimmingCharacters(in: .init(charactersIn: "\r"))
    }

    private static func texto(_ error: Error) -> String {
        if let error = error as? ErrorFirmaBrida {
            switch error {
            case .errorSistema(let mensaje): return mensaje
            default: return TextosZona02e.t("app.registro-clave-brida-pruebas.no-pudo-usar-clave-brida-instalada")
            }
        }
        if let error = error as? ErrorBackend {
            switch error {
            case .fallo(_, let mensaje): return mensaje
            case .datosNoValidos: return TextosZona02e.t("app.registro-clave-brida-pruebas.servicio-local-devolvio-datos-claves-no")
            case .confirmacionInvalida: return TextosZona02e.t("app.registro-clave-brida-pruebas.servicio-local-rechazo-confirmacion-local")
            }
        }
        return TextosZona02e.t("app.registro-clave-brida-pruebas.no-pudo-registrar-clave-brida-pruebas")
    }

    private static func escribir(_ texto: String) {
        FileHandle.standardOutput.write(Data(texto.utf8))
    }

    private static func fallar(_ texto: String, codigo: Int32) -> Never {
        FileHandle.standardError.write(Data((texto + "\n").utf8))
        exit(codigo)
    }
}

//
//  AsistenteConfirmadorTests — decisión firmada de una confirmación del Asistente.
//
//  Se usa un intérprete falso que graba sus argumentos y su stdin: así se comprueba que la
//  firma llega por stdin en hexadecimal, que nunca va como argumento y que el rechazo del
//  servidor llega a la app con su motivo. La firma cubre la herramienta y la huella de los
//  argumentos que el usuario vio (v2): sin ellas no se firma nada.
//

import CryptoKit
import Foundation
import Testing
@testable import GestorModelos

/// Hexadecimal minúscula a bytes: lo que llega por stdin al servidor.
private func bytesDeHex(_ hex: String) -> Data? {
    var datos = Data()
    var indice = hex.startIndex
    while indice < hex.endIndex {
        let siguiente = hex.index(indice, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
        guard siguiente != indice, let byte = UInt8(hex[indice..<siguiente], radix: 16) else { return nil }
        datos.append(byte)
        indice = siguiente
    }
    return datos
}

@Suite("Asistente · decisión firmada de confirmaciones", .estadoDePruebaPropio)
struct AsistenteConfirmadorTests {

    private final class AlmacenMemoria: AlmacenClaveFirmaBrida, @unchecked Sendable {
        var datos: [String: Data] = [:]
        func leer(slot: String) throws -> Data? { datos[slot] }
        func leerConAutorizacion(slot: String) async throws -> Data? { datos[slot] }
        func guardar(_ valor: Data, slot: String) throws { datos[slot] = valor }
        func borrar(slot: String) throws { datos[slot] = nil }
    }

    /// Intérprete falso: graba argumentos y stdin en `registro`, y sale con `codigo` y `stderr`.
    private func pythonFalso(registro: URL, codigo: Int32, stderr: String, salida: String) throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("py-falso-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ejecutable = dir.appendingPathComponent("python3")
        let guion = """
        #!/bin/sh
        printf '%s\\n' "$@" > '\(registro.path).args'
        cat > '\(registro.path).stdin'
        printf '%s' '\(stderr)' 1>&2
        printf '%s' '\(salida)'
        exit \(codigo)
        """
        try guion.write(to: ejecutable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ejecutable.path)
        return ejecutable.path
    }

    private func confirmador(python: String,
                             firmante: FirmanteDecisionEd25519? = nil,
                             firmadorAcciones: any FirmadorConfirmacionesBrida = FirmadorConversionDoble()
    ) -> ConfirmadorAccionAsistente {
        // La carpeta del paquete debe existir: si no, Process no arranca y el fallo sería de la fixture.
        let servidor = ServidorMCPBrida(python: "/usr/bin/python3",
                                        carpetaPaquete: FileManager.default.temporaryDirectory.path,
                                        entorno: ["PATH": "/usr/bin:/bin"])
        return ConfirmadorAccionAsistente(
            firmante: firmante ?? FirmanteDecisionEd25519(almacen: AlmacenMemoria()),
            servidor: servidor, python: python, firmadorAcciones: firmadorAcciones)
    }

    private func pendiente(de herramienta: String, firma: AccionPorFirmarAsistente?, argumentos: String? = "{}") -> ConfirmacionPendienteAsistente {
        ConfirmacionPendienteAsistente(
            id: "Ab3_xY9-qW2-zQ7mNp5tR", impacto: "Cargar un modelo", nivel: "accion", objetivo: nil,
            herramienta: herramienta, huella: huella, expiraMs: expiraMs, firma: firma, argumentos: argumentos)
    }

    @Test("solo se firma sin preguntar lo que el catálogo no hace esperar, y con una acción suya")
    func firmaAutomatica() {
        let cargar = AccionPorFirmarAsistente(accion: "modelo.cargar", huella: "h-1")
        #expect(ConfirmadorAccionAsistente.esAutomatica(pendiente(de: "modelo_cargar", firma: cargar),
                                                        llamada: "mcp__brida_modelo_cargar"))
        // Si para encenderlo se apaga otro, el servidor manda el efecto y no los datos: decide la persona.
        #expect(!ConfirmadorAccionAsistente.esAutomatica(pendiente(de: "modelo_cargar", firma: cargar, argumentos: nil),
                                                         llamada: "modelo_cargar"))
        // Descargar pide permiso; otra acción, otra herramienta o ninguna firma no se dan por buenas.
        let descargar = AccionPorFirmarAsistente(accion: "plan.ejecutar", huella: "h-1")
        #expect(!ConfirmadorAccionAsistente.esAutomatica(pendiente(de: "modelo_descargar", firma: descargar),
                                                         llamada: "modelo_descargar"))
        #expect(!ConfirmadorAccionAsistente.esAutomatica(pendiente(de: "modelo_cargar", firma: descargar),
                                                         llamada: "modelo_cargar"))
        #expect(!ConfirmadorAccionAsistente.esAutomatica(pendiente(de: "modelo_cargar", firma: cargar),
                                                         llamada: "modelo_liberar"))
        #expect(!ConfirmadorAccionAsistente.esAutomatica(pendiente(de: "modelo_cargar", firma: nil),
                                                         llamada: "modelo_cargar"))
    }

    @Test("la acción del backend va firmada en la segunda línea y solo si es de esa herramienta")
    func firmaDeLaAccion() async throws {
        let registro = FileManager.default.temporaryDirectory.appendingPathComponent("reg-\(UUID().uuidString)")
        let python = try pythonFalso(registro: registro, codigo: 0, stderr: "", salida: "aprobada\n")
        let firmador = FirmadorConversionDoble()
        let confirmador = confirmador(python: python, firmadorAcciones: firmador)
        let cargar = AccionPorFirmarAsistente(accion: "modelo.cargar", huella: "h-1")

        _ = try await confirmador.decidir(pendiente(de: "modelo_cargar", firma: cargar), aprobada: true)

        let lineas = try String(contentsOfFile: registro.path + ".stdin", encoding: .utf8).split(separator: "\n")
        #expect(lineas.count == 2)
        #expect(lineas.first?.count == 128)
        let firma = try JSONDecoder().decode([String: String].self, from: Data((lineas.last ?? "").utf8))
        #expect(Set(firma.keys).isSuperset(of: ["algoritmo", "fecha", "nonce", "valor"]))
        #expect(firmador.firmadas().map(\.accion) == ["modelo.cargar"])
        #expect(firmador.firmadas().map(\.huella) == ["h-1"])

        let ajena = AccionPorFirmarAsistente(accion: "limpieza.ejecutar", huella: "h-1")
        await #expect(throws: ErrorDecisionAsistente.self) {
            _ = try await confirmador.decidir(pendiente(de: "modelo_cargar", firma: ajena), aprobada: true)
        }
        #expect(firmador.firmadas().count == 1)
    }

    private let huella = String(repeating: "a", count: 64)
    private let expiraMs: Int64 = 1_800_000_000_000
    private var accion: ConfirmacionPendienteAsistente {
        ConfirmacionPendienteAsistente(
            id: "Ab3_xY9-qW2-zQ7mNp5tR", impacto: "Recarga el modelo", nivel: "accion",
            objetivo: "m1", herramienta: "ui_filtrar", huella: huella, expiraMs: expiraMs)
    }

    @Test("un servidor que sale sin leer la firma da un rechazo y no cierra la app")
    func servidorQueSaleSinLeer() async throws {
        for _ in 0..<3 {
            await #expect(throws: ErrorDecisionAsistente.self) {
                try await confirmador(python: "/usr/bin/false").decidir(accion, aprobada: true)
            }
        }
    }

    @Test("aprobar llama a confirmar con el id, la orden y la firma por stdin en hexadecimal")
    func aprobarFirmaPorStdin() async throws {
        let registro = FileManager.default.temporaryDirectory.appendingPathComponent("reg-\(UUID().uuidString)")
        let python = try pythonFalso(registro: registro, codigo: 0, stderr: "", salida: "aprobada\n")
        let resultado = try await confirmador(python: python).decidir(accion, aprobada: true)

        #expect(resultado == "aprobada")
        let argumentos = try String(contentsOfFile: registro.path + ".args", encoding: .utf8)
        #expect(argumentos == "-B\n-m\nbrida_mcp\nconfirmar\nAb3_xY9-qW2-zQ7mNp5tR\naprobar\n")
        let stdin = try String(contentsOfFile: registro.path + ".stdin", encoding: .utf8)
        #expect(stdin.count == 128)
        #expect(stdin.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        #expect(!argumentos.contains(stdin), "la firma no debe aparecer como argumento")
    }

    @Test("la firma por stdin es la del mensaje v2 con la herramienta y la huella de la tarjeta")
    func firmaCubreHerramientaYHuella() async throws {
        let registro = FileManager.default.temporaryDirectory.appendingPathComponent("reg-\(UUID().uuidString)")
        let python = try pythonFalso(registro: registro, codigo: 0, stderr: "", salida: "aprobada\n")
        let almacen = AlmacenMemoria()
        let firmante = FirmanteDecisionEd25519(almacen: almacen)
        let publica = try Curve25519.Signing.PublicKey(rawRepresentation: firmante.clavePublica())

        _ = try await confirmador(python: python, firmante: firmante).decidir(accion, aprobada: true)

        let hex = try String(contentsOfFile: registro.path + ".stdin", encoding: .utf8)
        let firma = try #require(bytesDeHex(hex))
        let mensaje = DecisionEd25519.mensaje(confirmacion: accion.id, herramienta: "ui_filtrar",
                                              huella: huella, expiraMs: expiraMs, decision: .aprobada)
        #expect(publica.isValidSignature(firma, for: mensaje))
        // La misma firma no vale para otra herramienta, para otros argumentos ni para otra caducidad.
        #expect(!publica.isValidSignature(firma, for: DecisionEd25519.mensaje(
            confirmacion: accion.id, herramienta: "ui_comando", huella: huella, expiraMs: expiraMs,
            decision: .aprobada)))
        #expect(!publica.isValidSignature(firma, for: DecisionEd25519.mensaje(
            confirmacion: accion.id, herramienta: "ui_filtrar",
            huella: String(repeating: "b", count: 64), expiraMs: expiraMs, decision: .aprobada)))
        #expect(!publica.isValidSignature(firma, for: DecisionEd25519.mensaje(
            confirmacion: accion.id, herramienta: "ui_filtrar", huella: huella,
            expiraMs: expiraMs + 10_000_000, decision: .aprobada)))
    }

    @Test("el nombre de herramienta de omp se firma sin su prefijo MCP")
    func prefijoMcp() async throws {
        let registro = FileManager.default.temporaryDirectory.appendingPathComponent("reg-\(UUID().uuidString)")
        let python = try pythonFalso(registro: registro, codigo: 0, stderr: "", salida: "aprobada\n")
        let almacen = AlmacenMemoria()
        let firmante = FirmanteDecisionEd25519(almacen: almacen)
        let publica = try Curve25519.Signing.PublicKey(rawRepresentation: firmante.clavePublica())
        let conPrefijo = ConfirmacionPendienteAsistente(
            id: accion.id, impacto: accion.impacto, nivel: accion.nivel, objetivo: nil,
            herramienta: "mcp__brida_ui_filtrar", huella: huella, expiraMs: expiraMs)

        _ = try await confirmador(python: python, firmante: firmante).decidir(conPrefijo, aprobada: true)

        let hex = try String(contentsOfFile: registro.path + ".stdin", encoding: .utf8)
        let firma = try #require(bytesDeHex(hex))
        #expect(publica.isValidSignature(firma, for: DecisionEd25519.mensaje(
            confirmacion: accion.id, herramienta: "ui_filtrar", huella: huella, expiraMs: expiraMs,
            decision: .aprobada)))
    }

    @Test("sin herramienta, huella o caducidad válidas no se firma y el servidor no se ejecuta")
    func sinHerramientaNiHuella() async throws {
        let registro = FileManager.default.temporaryDirectory.appendingPathComponent("reg-\(UUID().uuidString)")
        let python = try pythonFalso(registro: registro, codigo: 0, stderr: "", salida: "aprobada\n")
        let confirmador = confirmador(python: python)
        // Hexadecimal de ancho completo: `isHexDigit` lo acepta, pero no es el SHA-256 que emite el
        // servidor (64 caracteres `ａ` y 64 `０`). La app no debe firmar un mensaje que no verifica.
        let anchoCompletoA = String(repeating: "\u{FF41}", count: 64)
        let anchoCompletoCero = String(repeating: "\u{FF10}", count: 64)

        for incompleta in [
            ConfirmacionPendienteAsistente(id: accion.id, impacto: "i", nivel: "accion",
                                           objetivo: nil, herramienta: nil, huella: huella,
                                           expiraMs: expiraMs),
            ConfirmacionPendienteAsistente(id: accion.id, impacto: "i", nivel: "accion",
                                           objetivo: nil, herramienta: "ui_filtrar", huella: nil,
                                           expiraMs: expiraMs),
            ConfirmacionPendienteAsistente(id: accion.id, impacto: "i", nivel: "accion",
                                           objetivo: nil, herramienta: "ui_filtrar", huella: "no-es-hex",
                                           expiraMs: expiraMs),
            ConfirmacionPendienteAsistente(id: accion.id, impacto: "i", nivel: "accion",
                                           objetivo: nil, herramienta: "ui_../x", huella: huella,
                                           expiraMs: expiraMs),
            ConfirmacionPendienteAsistente(id: accion.id, impacto: "i", nivel: "accion",
                                           objetivo: nil, herramienta: "ui_filtrar", huella: anchoCompletoA,
                                           expiraMs: expiraMs),
            ConfirmacionPendienteAsistente(id: accion.id, impacto: "i", nivel: "accion",
                                           objetivo: nil, herramienta: "ui_filtrar", huella: anchoCompletoCero,
                                           expiraMs: expiraMs),
            ConfirmacionPendienteAsistente(id: accion.id, impacto: "i", nivel: "accion",
                                           objetivo: nil, herramienta: "ui_filtrar", huella: huella,
                                           expiraMs: nil),
            ConfirmacionPendienteAsistente(id: accion.id, impacto: "i", nivel: "accion",
                                           objetivo: nil, herramienta: "ui_filtrar", huella: huella,
                                           expiraMs: 0),
        ] {
            await #expect(throws: ErrorDecisionAsistente.self) {
                _ = try await confirmador.decidir(incompleta, aprobada: true)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: registro.path + ".stdin"),
                "sin herramienta, huella y caducidad válidas no debe llegar nada al servidor")
    }

    @Test("cancelar usa la orden cancelar")
    func cancelar() async throws {
        let registro = FileManager.default.temporaryDirectory.appendingPathComponent("reg-\(UUID().uuidString)")
        let python = try pythonFalso(registro: registro, codigo: 0, stderr: "", salida: "cancelada\n")
        let resultado = try await confirmador(python: python).decidir(accion, aprobada: false)
        #expect(resultado == "cancelada")
        let argumentos = try String(contentsOfFile: registro.path + ".args", encoding: .utf8)
        #expect(argumentos.hasSuffix("confirmar\nAb3_xY9-qW2-zQ7mNp5tR\ncancelar\n"))
    }

    @Test("el rechazo del servidor llega con su motivo y no se da por aprobada")
    func rechazo() async throws {
        let registro = FileManager.default.temporaryDirectory.appendingPathComponent("reg-\(UUID().uuidString)")
        let python = try pythonFalso(registro: registro, codigo: 1,
                                     stderr: "sin clave pública de la app: ninguna decisión se acepta", salida: "")
        await #expect(throws: ErrorDecisionAsistente.rechazada("sin clave pública de la app: ninguna decisión se acepta")) {
            _ = try await confirmador(python: python).decidir(accion, aprobada: true)
        }
    }

    @Test("el id sigue la regla del servidor: 16 a 64 caracteres de [A-Za-z0-9_-]")
    func idMalformado() async throws {
        #expect(ConfirmadorAccionAsistente.idValido("Ab3_xY9-qW2-zQ7mNp5tR_AB"))
        // token_urlsafe puede empezar por guion: es válido si cumple la regla.
        #expect(ConfirmadorAccionAsistente.idValido("--Ab3_xY9-qW2-zQ7mNp5tR"))
        #expect(!ConfirmadorAccionAsistente.idValido("--cancelar"))
        #expect(!ConfirmadorAccionAsistente.idValido("Ab3_xY9-qW2-zQ7"), "15 caracteres: por debajo del mínimo")
        #expect(!ConfirmadorAccionAsistente.idValido("../x"))
        #expect(!ConfirmadorAccionAsistente.idValido(""))
        #expect(!ConfirmadorAccionAsistente.idValido(String(repeating: "a", count: 65)))
        #expect(!ConfirmadorAccionAsistente.idValido("ñandú"))
        let malo = ConfirmacionPendienteAsistente(id: "../x", impacto: "i", nivel: "accion",
                                                  objetivo: nil, herramienta: "ui_filtrar",
                                                  huella: String(repeating: "a", count: 64))
        await #expect(throws: ErrorDecisionAsistente.rechazada("El identificador de la confirmación no es válido.")) {
            _ = try await confirmador(python: "/no/existe").decidir(malo, aprobada: true)
        }
    }

    @Test("sin intérprete ejecutable la decisión falla sin fingir aprobación")
    func servidorNoEjecutado() async {
        await #expect(throws: ErrorDecisionAsistente.servidorNoEjecutado) {
            _ = try await confirmador(python: "/no/existe/python").decidir(accion, aprobada: true)
        }
    }
}

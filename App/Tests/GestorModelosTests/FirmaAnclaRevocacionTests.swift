import CryptoKit
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Cada orden mutante del auxiliar acepta solo su propia clase de prueba y ninguna prueba vale dos veces. Se habla
/// con `ServicioAnclaBrida.responder` por JSON, como lo haría un proceso ajeno con el binario instalado. Solo
/// almacén y motor temporales: ni llavero real ni Secure Enclave.
@Suite("Cada orden, su prueba y una sola vez", .serialized, .estadoDePruebaPropio)
struct FirmaAnclaRevocacionTests {
    private static let accion = AccionFirmableBrida.benchmarkEjecutar.rawValue
    private static let huella = "sha256:" + String(repeating: "cd", count: 32)

    private struct Entorno {
        let almacen = AlmacenClaveFirmaBridaTemporal()
        let motor = MotorCriptograficoFirmaBridaTemporal()
        var firmador: FirmaBrida { FirmaBrida(almacenamiento: almacen, motor: motor, dominio: { "real" }) }
        var servicio: ServicioAnclaBrida { ServicioAnclaBrida(almacen: almacen, motor: motor) }
    }

    private func pedir(_ servicio: ServicioAnclaBrida, _ peticion: [String: Any]) throws -> [String: Any] {
        servicio.responder(try JSONSerialization.data(withJSONObject: peticion))
    }

    private func prueba(_ datos: DatosFirmaBrida, accion: String, huella: String) -> [String: Any] {
        let mensaje = FirmaBrida.mensajeDominio("real", accion: accion, huella: huella, fecha: datos.fecha,
                                                nonce: datos.nonce)
        return ["mensaje": mensaje.base64EncodedString(), "valor": datos.valor, "firmante": "brida"]
    }

    private func firmaDeAccion(_ firmador: FirmaBrida) async throws -> DatosFirmaBrida {
        try await firmador.firmar(accion: Self.accion, huella: Self.huella,
                                  confirmacion: .trasClicExplicito(accion: Self.accion, huella: Self.huella))
    }

    /// Alta con su propia prueba; devuelve la prueba del alta y el ledger anclado.
    private func darDeAlta(_ e: Entorno) async throws -> (DatosFirmaBrida, String) {
        let clave = try await e.firmador.asegurarClave()
        let alta = try #require(try await e.firmador.firmarAlta(huella: clave.huella))
        let ledger = "{\"\(alta.nonce)\":1}"
        let r = try pedir(e.servicio, ["orden": "alta", "generacion_registro": 0, "ledger_nuevo": ledger,
                                       "prueba": prueba(alta, accion: ServicioAnclaBrida.accionAlta,
                                                        huella: clave.huella)])
        #expect(r["error"] == nil, "\(r)")
        return (alta, ledger)
    }

    @Test("alta con la prueba firmada de otra orden (benchmark.ejecutar) se rechaza y no crea el ancla")
    func altaConPruebaDeOtraOrdenSeRechaza() async throws {
        let e = Entorno()
        _ = try await e.firmador.asegurarClave()
        let otra = try await firmaDeAccion(e.firmador)
        let r = try pedir(e.servicio, ["orden": "alta", "generacion_registro": 0,
                                       "ledger_nuevo": "{\"\(otra.nonce)\":1}",
                                       "prueba": prueba(otra, accion: Self.accion, huella: Self.huella)])
        #expect(r["error"] as? String == "prueba", "\(r)")
        #expect(try AnclaFirmaBrida.leer(de: e.almacen) == nil)
    }

    @Test("alta: la misma prueba no da un segundo alta")
    func altaReutilizada() async throws {
        let e = Entorno()
        let (alta, ledger) = try await darDeAlta(e)
        let antes = try AnclaFirmaBrida.leer(de: e.almacen)
        let clave = try #require(try await e.firmador.claveLocal())
        let r = try pedir(e.servicio, ["orden": "alta", "generacion_registro": 0, "ledger_nuevo": ledger,
                                       "prueba": prueba(alta, accion: ServicioAnclaBrida.accionAlta,
                                                        huella: clave.huella)])
        #expect(r["error"] != nil, "\(r)")
        #expect(try AnclaFirmaBrida.leer(de: e.almacen) == antes)
    }

    @Test("avanzar: una prueba ya consumida no avanza otra vez")
    func avanzarReutilizada() async throws {
        let e = Entorno()
        let (alta, anclado) = try await darDeAlta(e)
        let s = try await firmaDeAccion(e.firmador)
        let nuevo = "{\"\(alta.nonce)\":1,\"\(s.nonce)\":2}"
        let base: [String: Any] = ["orden": "avanzar", "generacion_ledger": 1, "ledger_anterior": anclado,
                                   "ledger_nuevo": nuevo, "prueba": prueba(s, accion: Self.accion, huella: Self.huella)]
        #expect(try pedir(e.servicio, base)["error"] == nil)
        let antes = try AnclaFirmaBrida.leer(de: e.almacen)
        // Contra un ledger «restaurado» sin S (la huella anclada no coincide) y contra el anclado: ambas fallan.
        var repetida = base
        repetida["generacion_ledger"] = 2
        repetida["ledger_anterior"] = nuevo
        repetida["ledger_nuevo"] = "{\"\(alta.nonce)\":1,\"\(s.nonce)\":3}"
        #expect(try pedir(e.servicio, repetida)["error"] != nil)
        #expect(try AnclaFirmaBrida.leer(de: e.almacen) == antes)
    }

    @Test("reiniciar: una prueba ya consumida por avanzar se rechaza y el ancla no cambia")
    func reiniciarConPruebaConsumida() async throws {
        let e = Entorno()
        let (alta, anclado) = try await darDeAlta(e)
        let s = try await firmaDeAccion(e.firmador)
        let pruebaS = prueba(s, accion: Self.accion, huella: Self.huella)
        _ = try pedir(e.servicio, ["orden": "avanzar", "generacion_ledger": 1, "ledger_anterior": anclado,
                                   "ledger_nuevo": "{\"\(alta.nonce)\":1,\"\(s.nonce)\":2}", "prueba": pruebaS])
        let antes = try AnclaFirmaBrida.leer(de: e.almacen)
        let barrera = Date().timeIntervalSince1970.rounded(.up) + 1
        let r = try pedir(e.servicio, ["orden": "reiniciar", "generacion_ledger": 2,
                                       "ledger_nuevo": "{\"#barrera\":\(barrera)}", "prueba": pruebaS])
        #expect(r["error"] as? String == "nonce_usado", "\(r)")
        #expect(try AnclaFirmaBrida.leer(de: e.almacen) == antes)
    }

    @Test("reiniciar: una prueba nueva reinicia una vez; la misma, otra vez, no")
    func reiniciarReutilizada() async throws {
        let e = Entorno()
        _ = try await darDeAlta(e)
        let t = try await firmaDeAccion(e.firmador)
        let pruebaT = prueba(t, accion: Self.accion, huella: Self.huella)
        let barrera = Date().timeIntervalSince1970.rounded(.up) + 1
        let primera = try pedir(e.servicio, ["orden": "reiniciar", "generacion_ledger": 1,
                                             "ledger_nuevo": "{\"#barrera\":\(barrera)}", "prueba": pruebaT])
        #expect(primera["error"] == nil, "\(primera)")
        let antes = try AnclaFirmaBrida.leer(de: e.almacen)
        let segunda = try pedir(e.servicio, ["orden": "reiniciar", "generacion_ledger": 2,
                                             "ledger_nuevo": "{\"#barrera\":\(barrera + 1)}", "prueba": pruebaT])
        #expect(segunda["error"] as? String == "nonce_usado", "\(segunda)")
        #expect(try AnclaFirmaBrida.leer(de: e.almacen) == antes)
    }

    @Test("avanzar_registro: solo la prueba recién consumida y una sola vez")
    func avanzarRegistroReutilizada() async throws {
        let e = Entorno()
        let (alta, anclado) = try await darDeAlta(e)
        let s = try await firmaDeAccion(e.firmador)
        let pruebaS = prueba(s, accion: Self.accion, huella: Self.huella)
        _ = try pedir(e.servicio, ["orden": "avanzar", "generacion_ledger": 1, "ledger_anterior": anclado,
                                   "ledger_nuevo": "{\"\(alta.nonce)\":1,\"\(s.nonce)\":2}", "prueba": pruebaS])
        let primera = try pedir(e.servicio, ["orden": "avanzar_registro", "generacion_registro": 1, "prueba": pruebaS])
        #expect(primera["error"] == nil, "\(primera)")
        let antes = try AnclaFirmaBrida.leer(de: e.almacen)
        let segunda = try pedir(e.servicio, ["orden": "avanzar_registro", "generacion_registro": 2, "prueba": pruebaS])
        #expect(segunda["error"] as? String == "prueba_reutilizada", "\(segunda)")
        #expect(try AnclaFirmaBrida.leer(de: e.almacen) == antes)
    }

    // ── Autorrevocación del operador sin aval ────────────────────────────────────────────────────────────────
    private static func fechaUTC(_ fecha: Date = Date()) -> String {
        let formato = DateFormatter()
        formato.locale = Locale(identifier: "en_US_POSIX")
        formato.timeZone = TimeZone(secondsFromGMT: 0)
        formato.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return formato.string(from: fecha)
    }

    private static func nonceNuevo() -> String {
        "r7" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(22)
    }

    /// Prueba firmada por la clave de operador `operador`; `aval` nil = registro de operador sin aval de la principal.
    private func pruebaOperador(_ operador: P256.Signing.PrivateKey, texto: String,
                                aval: [String: Any]? = nil) throws -> [String: Any] {
        let valor = try operador.signature(for: Data(texto.utf8)).derRepresentation.base64EncodedString()
        var datos: [String: Any] = ["clave_publica": operador.publicKey.derRepresentation.base64EncodedString()]
        datos["aval"] = aval ?? NSNull()
        return ["mensaje": Data(texto.utf8).base64EncodedString(), "valor": valor, "firmante": "operador",
                "operador": datos]
    }

    /// Avanza el ledger anclado con `prueba` (nonce al final del mensaje) y devuelve la respuesta del auxiliar.
    private func avanzarCon(_ e: Entorno, anclado: String, prueba: [String: Any]) throws -> [String: Any] {
        let texto = String(decoding: Data(base64Encoded: prueba["mensaje"] as! String)!, as: UTF8.self)
        let nonce = String(texto.split(separator: "\n").last!)
        let nuevo = String(anclado.dropLast()) + ",\"\(nonce)\":\(Int(Date().timeIntervalSince1970))}"
        return try pedir(e.servicio, ["orden": "avanzar", "generacion_ledger": 1, "ledger_anterior": anclado,
                                      "ledger_nuevo": nuevo, "prueba": prueba])
    }

    @Test("autorrevocación: un operador sin aval revoca su propia clave (gestor-operador-revocar:v1)")
    func autorrevocacionSinAvalAceptada() async throws {
        let e = Entorno()
        let (_, anclado) = try await darDeAlta(e)
        let operador = P256.Signing.PrivateKey()
        let huella = ClavePublicaFirmaBrida(der: operador.publicKey.derRepresentation).huella
        let texto = "gestor-operador-revocar:v1\n\(huella)\n\(Self.fechaUTC())\n\(Self.nonceNuevo())"
        let r = try avanzarCon(e, anclado: anclado, prueba: try pruebaOperador(operador, texto: texto))
        #expect(r["error"] == nil, "\(r)")
        #expect(r["generacion_ledger"] as? Int == 1)
    }

    @Test("La autorrevocación sin aval no sirve para reiniciar el ledger")
    func autorrevocacionSinAvalNoReinicia() async throws {
        let e = Entorno()
        _ = try await darDeAlta(e)
        let antes = try AnclaFirmaBrida.leer(de: e.almacen)
        let operador = P256.Signing.PrivateKey()
        let huella = ClavePublicaFirmaBrida(der: operador.publicKey.derRepresentation).huella
        let texto = "gestor-operador-revocar:v1\n\(huella)\n\(Self.fechaUTC())\n\(Self.nonceNuevo())"
        let barrera = Date().timeIntervalSince1970.rounded(.up) + 1
        let r = try pedir(e.servicio, ["orden": "reiniciar", "generacion_ledger": 1,
                                       "ledger_nuevo": "{\"#barrera\":\(barrera)}",
                                       "prueba": try pruebaOperador(operador, texto: texto)])
        #expect(r["error"] as? String == "prueba", "\(r)")
        #expect(try AnclaFirmaBrida.leer(de: e.almacen) == antes)
    }

    @Test("La autorrevocación sin aval avanza el ledger, pero no la generación del registro")
    func autorrevocacionSinAvalNoAvanzaRegistro() async throws {
        let e = Entorno()
        let (_, anclado) = try await darDeAlta(e)
        let operador = P256.Signing.PrivateKey()
        let huella = ClavePublicaFirmaBrida(der: operador.publicKey.derRepresentation).huella
        let texto = "gestor-operador-revocar:v1\n\(huella)\n\(Self.fechaUTC())\n\(Self.nonceNuevo())"
        let prueba = try pruebaOperador(operador, texto: texto)
        #expect(try avanzarCon(e, anclado: anclado, prueba: prueba)["error"] == nil)
        let antes = try AnclaFirmaBrida.leer(de: e.almacen)
        let r = try pedir(e.servicio, ["orden": "avanzar_registro", "generacion_registro": 1, "prueba": prueba])
        #expect(r["error"] as? String == "prueba", "\(r)")
        #expect(try AnclaFirmaBrida.leer(de: e.almacen) == antes)
    }

    @Test("revocación sin aval de otra huella (o con la clave activa) se rechaza y el ancla no cambia")
    func revocacionSinAvalDeOtraHuellaRechazada() async throws {
        let e = Entorno()
        let (_, anclado) = try await darDeAlta(e)
        let antes = try AnclaFirmaBrida.leer(de: e.almacen)
        let operador = P256.Signing.PrivateKey()
        let otra = ClavePublicaFirmaBrida(der: P256.Signing.PrivateKey().publicKey.derRepresentation).huella
        let texto = "gestor-operador-revocar:v1\n\(otra)\n\(Self.fechaUTC())\n\(Self.nonceNuevo())"
        #expect(try avanzarCon(e, anclado: anclado, prueba: try pruebaOperador(operador, texto: texto))["error"]
                as? String == "prueba")
        // La clave activa no puede presentarse como operador, ni siquiera para «revocarse».
        let activa = try #require(try e.almacen.leer(slot: "activa"))
        let derActiva = try e.motor.recuperar(activa).clavePublicaDER
        let huellaActiva = ClavePublicaFirmaBrida(der: derActiva).huella
        let comoActiva = "gestor-operador-revocar:v1\n\(huellaActiva)\n\(Self.fechaUTC())\n\(Self.nonceNuevo())"
        let prueba: [String: Any] = [
            "mensaje": Data(comoActiva.utf8).base64EncodedString(), "firmante": "operador",
            "valor": try e.motor.firmar(Data(comoActiva.utf8), clave: activa).base64EncodedString(),
            "operador": ["clave_publica": derActiva.base64EncodedString(), "aval": NSNull()]]
        #expect(try avanzarCon(e, anclado: anclado, prueba: prueba)["error"] as? String == "prueba")
        #expect(try AnclaFirmaBrida.leer(de: e.almacen) == antes)
    }

    @Test("gestor-operador:v1 sin aval se rechaza: solo la autorrevocación prescinde del aval")
    func operadorV1SinAvalRechazado() async throws {
        let e = Entorno()
        let (_, anclado) = try await darDeAlta(e)
        let antes = try AnclaFirmaBrida.leer(de: e.almacen)
        let operador = P256.Signing.PrivateKey()
        let texto = "gestor-operador:v1\n\(Self.accion)\n\(Self.huella)\n\(Self.fechaUTC())\n\(Self.nonceNuevo())"
        #expect(try avanzarCon(e, anclado: anclado, prueba: try pruebaOperador(operador, texto: texto))["error"]
                as? String == "prueba")
        #expect(try AnclaFirmaBrida.leer(de: e.almacen) == antes)
    }

    @Test("un aval de dominio ajeno (ranura), aunque lo firme la clave activa, se rechaza")
    func avalDeDominioAjenoRechazado() async throws {
        let e = Entorno()
        let (_, anclado) = try await darDeAlta(e)
        let antes = try AnclaFirmaBrida.leer(de: e.almacen)
        let operador = P256.Signing.PrivateKey()
        let huellaOp = ClavePublicaFirmaBrida(der: operador.publicKey.derRepresentation).huella
        let (fechaAval, nonceAval) = (Self.fechaUTC(), Self.nonceNuevo())
        let firmado = "brida-confirmacion:v2\nranura:1\noperador.registrar\n\(huellaOp)\n\(fechaAval)\n\(nonceAval)"
        let activa = try #require(try e.almacen.leer(slot: "activa"))
        let aval: [String: Any] = ["fecha": fechaAval, "nonce": nonceAval, "dominio": "ranura:1",
                                   "valor": try e.motor.firmar(Data(firmado.utf8), clave: activa).base64EncodedString()]
        let texto = "gestor-operador:v1\n\(Self.accion)\n\(Self.huella)\n\(Self.fechaUTC())\n\(Self.nonceNuevo())"
        #expect(try avanzarCon(e, anclado: anclado, prueba: try pruebaOperador(operador, texto: texto, aval: aval))["error"]
                as? String == "prueba")
        #expect(try AnclaFirmaBrida.leer(de: e.almacen) == antes)
    }

    @Test("migración: con ancla_pendiente la app vuelve a registrar su clave con la prueba de alta; sin él, no")
    @MainActor
    func migracionCompletaElAltaDesdeLaApp() async throws {
        for pendiente in [true, false] {
            let e = Entorno()
            let clave = try await e.firmador.asegurarClave()
            let ejecutor = EjecutorMigracionAncla(huella: clave.huella, pendiente: pendiente)
            let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor), lector: LectorLocalDoble(),
                                     ahora: Date.init, firmador: e.firmador)
            await almacen.comprobarFirmaBrida()
            #expect(almacen.estadoFirmaBrida == .activa(clave.huella), "\(almacen.estadoFirmaBrida)")
            let ordenes = await ejecutor.registro.ordenes()
            if pendiente {
                #expect(ordenes == [.firmaEstado, .firmaRegistrar])
                let entrada = try #require(await ejecutor.registro.entrada())
                let objeto = try #require(try JSONSerialization.jsonObject(with: entrada) as? [String: Any])
                let alta = try #require(objeto["alta"] as? [String: Any])
                #expect(alta["dominio"] as? String == "real")
                #expect(objeto["clave_publica"] as? String == clave.base64)
            } else {
                #expect(ordenes == [.firmaEstado])
            }
        }
    }
}

private actor RegistroMigracionAncla {
    private var valores: [OrdenBackend] = []
    private var stdin: Data?
    func agregar(_ orden: OrdenBackend, _ datos: Data?) {
        valores.append(orden)
        if orden == .firmaRegistrar { stdin = datos }
    }
    func ordenes() -> [OrdenBackend] { valores }
    func entrada() -> Data? { stdin }
}

/// Backend de una instalación anterior al ancla: clave ya registrada y `ancla_pendiente` hasta que llega el alta.
private struct EjecutorMigracionAncla: EjecutorBackend, Sendable {
    let registro = RegistroMigracionAncla()
    private let estado: Data
    private let anclado: Data

    init(huella: String, pendiente: Bool) {
        let base = try! Fixture.datos("firma_estado_backend_real")
        var objeto = try! JSONSerialization.jsonObject(with: base) as! [String: Any]
        objeto["registrada"] = true
        objeto["huella_clave"] = huella
        objeto["registrada_el"] = "2026-12-08 00:00:00"
        objeto["ancla_pendiente"] = pendiente
        estado = try! JSONSerialization.data(withJSONObject: objeto)
        objeto["ancla_pendiente"] = false
        anclado = try! JSONSerialization.data(withJSONObject: objeto)
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        await registro.agregar(orden, jsonStdin)
        switch orden {
        case .firmaEstado: return RespuestaRunner(orden: orden, codigoSalida: 0, datos: estado)
        case .firmaRegistrar: return RespuestaRunner(orden: orden, codigoSalida: 0, datos: anclado)
        default: throw RunnerError.ordenDenegada
        }
    }
}

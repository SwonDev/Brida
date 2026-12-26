import CryptoKit
import Foundation
import Testing
@testable import GestorModelos

/// Ancla de la firma en el almacén de Brida. Usa solo el almacén y el motor temporales del proceso de pruebas: ni
/// llavero real ni Secure Enclave.
///
/// Cualquier proceso puede ejecutar la Brida instalada en modo auxiliar, así que estas pruebas hablan con
/// `ServicioAnclaBrida.responder` solo por JSON, como lo haría un proceso ajeno. Las peticiones de ataque llevan
/// también los campos del contrato anterior con valores que aquel aceptaba: se rechazan por falta de prueba, prueba
/// reutilizada o generación. El alta se da siempre con su propia prueba (`firma.brida.alta`); lo consumido antes
/// del alta va en el ledger anclado.
@Suite("Ancla de la firma", .serialized, .estadoDePruebaPropio)
struct FirmaAnclaTests {
    private static let vacio = "{}"
    /// Vector fijo calculado con `firmas._canon_ledger`/`_huella_ledger` (Python): el auxiliar debe anclar el sha256
    /// de los bytes recibidos, sin reserializar.
    private static let vectorTexto = "{\"#barrera\":1000.5,\"vectorfijo-00000001\":1796712000.25}"
    private static let vectorHuella = "sha256:965f3f9eefea03cae52e11fce0f46060fa05b4ece573f1d76f9ba9dc3bb9a3d4"

    private struct Entorno {
        let almacen = AlmacenClaveFirmaBridaTemporal()
        let motor = MotorCriptograficoFirmaBridaTemporal()
        var servicio: ServicioAnclaBrida { ServicioAnclaBrida(almacen: almacen, motor: motor) }
        var firmador: FirmaBrida { FirmaBrida(almacenamiento: almacen, motor: motor) }

        func pedir(_ peticion: [String: Any]) throws -> [String: Any] {
            servicio.responder(try JSONSerialization.data(withJSONObject: peticion))
        }

        func error(_ peticion: [String: Any]) throws -> String? { try pedir(peticion)["error"] as? String }

        func anclado() throws -> [String: Any] { try pedir(["orden": "atestar"]) }

        /// Firma con la clave activa (lo que hace la app tras la confirmación humana).
        func firmarActiva(_ texto: String) throws -> String {
            let activa = try #require(try almacen.leer(slot: "activa"))
            return try motor.firmar(Data(texto.utf8), clave: activa).base64EncodedString()
        }
    }

    private struct Prueba {
        let objeto: [String: Any]
        let nonce: String
        let instante: Int
    }

    private static func fecha(_ fecha: Date = Date()) -> String {
        let formato = DateFormatter()
        formato.locale = Locale(identifier: "en_US_POSIX")
        formato.timeZone = TimeZone(secondsFromGMT: 0)
        formato.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return formato.string(from: fecha)
    }

    private static func nonce() -> String {
        "n" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(23)
    }

    private static func sha(_ texto: String) -> String {
        "sha256:" + SHA256.hash(data: Data(texto.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func huellaClave(_ der: Data) -> String {
        "sha256:" + SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined().prefix(32)
    }

    /// Prueba de la principal: v2 «real» sobre `accion` y `huella` (por omisión, una acción real cualquiera).
    private func prueba(_ e: Entorno, accion: String = "plan.ejecutar",
                        huella: String = "sha256:" + String(repeating: "7", count: 32),
                        nonce: String = FirmaAnclaTests.nonce(), dominio: String = "real") throws -> Prueba {
        let ahora = Date()
        let texto = "brida-confirmacion:v2\n\(dominio)\n\(accion)\n\(huella)\n\(Self.fecha(ahora))\n\(nonce)"
        return Prueba(objeto: ["mensaje": Data(texto.utf8).base64EncodedString(), "valor": try e.firmarActiva(texto),
                               "firmante": "brida"],
                      nonce: nonce, instante: Int(ahora.timeIntervalSince1970))
    }

    private func preparado() async throws -> (Entorno, String) {
        let e = Entorno()
        let clave = try await e.firmador.asegurarClave()
        return (e, clave.huella)
    }

    /// Alta con su propia prueba (`firma.brida.alta`); `consumida`, si se da, es una firma que ya figura en el
    /// ledger anclado (consumida antes del alta: migración). Lleva también los campos anteriores para montar el
    /// ancla en ambas versiones. Devuelve el ledger anclado y la prueba del alta.
    @discardableResult
    private func darDeAlta(_ e: Entorno, huella: String, consumida: Prueba? = nil) throws -> (String, Prueba) {
        let alta = try prueba(e, accion: ServicioAnclaBridaContrato.accionAlta, huella: huella)
        let ledger = consumida.map { "{\"\($0.nonce)\":\($0.instante),\"\(alta.nonce)\":\(alta.instante)}" }
            ?? "{\"\(alta.nonce)\":\(alta.instante)}"
        let r = try e.pedir(["orden": "alta", "prueba": alta.objeto, "generacion_registro": 0, "ledger_nuevo": ledger,
                             "huella": huella, "huella_ledger": Self.sha(ledger)])
        #expect(r["estado"] as? String == "alta", "\(r)")
        return (ledger, alta)
    }

    @Test("sin alta: atestar da sin_alta y la huella de la clave activa; sin clave, error")
    func atestarSinAlta() async throws {
        let vacio = Entorno()
        #expect(try vacio.error(["orden": "atestar"]) == "sin_clave")
        let (e, huella) = try await preparado()
        let r = try e.anclado()
        #expect(r["estado"] as? String == "sin_alta")
        #expect(r["huella_activa"] as? String == huella)
        #expect(r["error"] == nil)
    }

    @Test("alta desde un proceso ajeno: sin prueba, con prueba de otra clave, v1 o de otra huella → rechazo")
    func altaExigePrueba() async throws {
        let (e, huella) = try await preparado()
        let ledger = Self.vacio
        // Lo que aceptaba el auxiliar anterior: solo la huella activa y la del
        // ledger.
        #expect(try e.error(["orden": "alta", "huella": huella, "huella_ledger": Self.sha(ledger),
                             "generacion_registro": 0, "ledger_nuevo": ledger]) == "prueba")
        let otra = P256.Signing.PrivateKey()
        let nonce = Self.nonce()
        let textoAlta = "brida-confirmacion:v2\nreal\n\(ServicioAnclaBridaContrato.accionAlta)\n\(huella)\n"
            + "\(Self.fecha())\n\(nonce)"
        let deOtra: [String: Any] = ["mensaje": Data(textoAlta.utf8).base64EncodedString(), "firmante": "brida",
                                     "valor": try otra.signature(for: Data(textoAlta.utf8)).derRepresentation
                                         .base64EncodedString()]
        let ledgerConNonce = "{\"\(nonce)\":1}"
        #expect(try e.error(["orden": "alta", "prueba": deOtra, "generacion_registro": 0,
                             "ledger_nuevo": ledgerConNonce, "huella": huella,
                             "huella_ledger": Self.sha(ledgerConNonce)]) == "firma")
        let v1 = "brida-confirmacion:v1\nplan.ejecutar\n\(huella)\n\(Self.fecha())\n\(nonce)"
        #expect(try e.error(["orden": "alta", "generacion_registro": 0, "ledger_nuevo": ledgerConNonce,
                             "prueba": ["mensaje": Data(v1.utf8).base64EncodedString(), "firmante": "brida",
                                        "valor": try e.firmarActiva(v1)],
                             "huella": huella, "huella_ledger": Self.sha(ledgerConNonce)]) == "prueba")
        let ajena = "sha256:" + String(repeating: "f", count: 32)
        let altaAjena = try prueba(e, accion: ServicioAnclaBridaContrato.accionAlta, huella: ajena)
        let ledgerAjena = "{\"\(altaAjena.nonce)\":1}"
        #expect(try e.error(["orden": "alta", "prueba": altaAjena.objeto, "generacion_registro": 0,
                             "ledger_nuevo": ledgerAjena, "huella": huella,
                             "huella_ledger": Self.sha(ledgerAjena)]) == "prueba")
        let sinNonce = try prueba(e, accion: ServicioAnclaBridaContrato.accionAlta, huella: huella)
        #expect(try e.error(["orden": "alta", "prueba": sinNonce.objeto, "generacion_registro": 0,
                             "ledger_nuevo": Self.vacio]) == "ledger")
        #expect(try AnclaFirmaBrida.leer(de: e.almacen) == nil, "un alta rechazada no debe crear el ancla")
    }

    @Test("alta con la prueba de la clave activa: una sola vez y con el sha256 de los bytes recibidos (vector fijo)")
    func altaUnaVezYVectorFijo() async throws {
        let (e, huella) = try await preparado()
        let alta = try prueba(e, accion: ServicioAnclaBridaContrato.accionAlta, huella: huella,
                              nonce: "vectorfijo-00000001")
        let r = try e.pedir(["orden": "alta", "prueba": alta.objeto, "generacion_registro": 3,
                             "ledger_nuevo": Self.vectorTexto, "huella": huella, "huella_ledger": Self.vectorHuella])
        #expect(r["estado"] as? String == "alta")
        #expect(r["huella_principal"] as? String == huella)
        #expect(r["huella_ledger"] as? String == Self.vectorHuella)
        #expect(r["generacion_registro"] as? Int == 3, "la generación del registro la fija el backend")
        #expect(r["generacion_ledger"] as? Int == 0)
        #expect(r["ultimo_nonce"] as? String == "vectorfijo-00000001")
        let otra = try prueba(e, accion: ServicioAnclaBridaContrato.accionAlta, huella: huella)
        let ledger = "{\"\(otra.nonce)\":1}"
        #expect(try e.error(["orden": "alta", "prueba": otra.objeto, "generacion_registro": 0, "ledger_nuevo": ledger,
                             "huella": huella, "huella_ledger": Self.sha(ledger)]) == "alta_consumida")
    }

    @Test("proceso ajeno: avanzar sin prueba, con la prueba ya consumida o con generación saltada → rechazo")
    func avanzarExigePruebaNueva() async throws {
        let (e, huella) = try await preparado()
        let s = try prueba(e)
        let (anclado, _) = try darDeAlta(e, huella: huella, consumida: s)   // S consumida antes del alta (migración)
        let restaurado = Self.vacio                                  // el ledger sin S que el atacante restaura
        let r4: [String: Any] = ["generacion_ledger": 0, "huella_ledger_anterior": Self.sha(anclado),
                                 "huella_ledger": Self.sha(restaurado)]
        // El ataque, tal cual y con los campos actuales.
        #expect(try e.error(r4.merging(["orden": "avanzar", "ledger_anterior": anclado,
                                        "ledger_nuevo": restaurado]) { $1 }) != nil)
        #expect(try e.error(["orden": "avanzar", "generacion_ledger": 1, "ledger_anterior": anclado,
                             "ledger_nuevo": restaurado]) == "prueba")
        #expect(try e.error(r4.merging(["orden": "avanzar", "prueba": s.objeto, "ledger_anterior": anclado,
                                        "ledger_nuevo": restaurado]) { $1 }) != nil)
        #expect(try e.error(["orden": "avanzar", "prueba": s.objeto, "generacion_ledger": 1,
                             "ledger_anterior": anclado, "ledger_nuevo": restaurado]) == "nonce_usado")
        #expect(try e.anclado()["huella_ledger"] as? String == Self.sha(anclado), "el ancla cambió")
        #expect(try e.anclado()["generacion_ledger"] as? Int == 0)

        let t = try prueba(e)
        let conT = String(anclado.dropLast()) + ",\"\(t.nonce)\":\(t.instante)}"
        #expect(try e.error(["orden": "avanzar", "prueba": t.objeto, "generacion_ledger": 2,
                             "ledger_anterior": anclado, "ledger_nuevo": conT]) == "generacion")
        #expect(try e.error(["orden": "avanzar", "prueba": t.objeto, "generacion_ledger": 1,
                             "ledger_anterior": anclado, "ledger_nuevo": "{\"\(t.nonce)\":\(t.instante)}"])
                == "ledger", "un ledger nuevo que borra una marca reciente no deriva del anclado")
        #expect(try e.error(["orden": "avanzar", "prueba": t.objeto, "generacion_ledger": 1,
                             "ledger_anterior": restaurado, "ledger_nuevo": "{\"\(t.nonce)\":\(t.instante)}"])
                == "conflicto")
        let r = try e.pedir(["orden": "avanzar", "prueba": t.objeto, "generacion_ledger": 1,
                             "ledger_anterior": anclado, "ledger_nuevo": conT])
        #expect(r["error"] == nil, "\(r)")
        #expect(r["generacion_ledger"] as? Int == 1)
        #expect(r["ultimo_nonce"] as? String == t.nonce)
        #expect(try e.error(["orden": "avanzar", "prueba": t.objeto, "generacion_ledger": 2,
                             "ledger_anterior": conT, "ledger_nuevo": conT]) == "nonce_usado")
    }

    @Test("la prueba del alta (firmada sin confirmación humana) no avanza el ledger ni el registro")
    func pruebaDeAltaNoAvanza() async throws {
        let (e, huella) = try await preparado()
        let (anclado, alta) = try darDeAlta(e, huella: huella)
        let otra = try prueba(e, accion: ServicioAnclaBridaContrato.accionAlta, huella: huella)
        let nuevo = "{\"\(alta.nonce)\":\(alta.instante),\"\(otra.nonce)\":\(otra.instante)}"
        #expect(try e.error(["orden": "avanzar", "prueba": otra.objeto, "generacion_ledger": 1,
                             "ledger_anterior": anclado, "ledger_nuevo": nuevo]) == "prueba_de_alta")
        #expect(try e.error(["orden": "avanzar_registro", "prueba": alta.objeto, "generacion_registro": 1])
                == "prueba_de_alta")
    }

    @Test("operador: solo con el aval que firmó la clave activa y con una clave distinta de la activa")
    func pruebaDeOperador() async throws {
        let (e, huella) = try await preparado()
        let (anclado, _) = try darDeAlta(e, huella: huella)
        let operador = P256.Signing.PrivateKey()
        let derOperador = operador.publicKey.derRepresentation
        let huellaOperador = Self.huellaClave(derOperador)
        func aval(firmadoPor firmar: (String) throws -> String) throws -> [String: Any] {
            let (fecha, nonce) = (Self.fecha(), Self.nonce())
            let texto = "brida-confirmacion:v2\nreal\noperador.registrar\n\(huellaOperador)\n\(fecha)\n\(nonce)"
            return ["fecha": fecha, "nonce": nonce, "valor": try firmar(texto), "dominio": "real"]
        }
        func pruebaOperador(_ aval: [String: Any], publica: Data = derOperador) throws -> Prueba {
            let (fecha, nonce) = (Self.fecha(), Self.nonce())
            let texto = "gestor-operador:v1\nplan.ejecutar\nsha256:\(String(repeating: "7", count: 32))\n\(fecha)\n\(nonce)"
            let valor = try operador.signature(for: Data(texto.utf8)).derRepresentation.base64EncodedString()
            return Prueba(objeto: ["mensaje": Data(texto.utf8).base64EncodedString(), "valor": valor,
                                   "firmante": "operador",
                                   "operador": ["clave_publica": publica.base64EncodedString(), "aval": aval]],
                          nonce: nonce, instante: Int(Date().timeIntervalSince1970))
        }
        let otra = P256.Signing.PrivateKey()
        let avalFalso = try aval { try otra.signature(for: Data($0.utf8)).derRepresentation.base64EncodedString() }
        let falsa = try pruebaOperador(avalFalso)
        let conFalsa = String(anclado.dropLast()) + ",\"\(falsa.nonce)\":\(falsa.instante)}"
        #expect(try e.error(["orden": "avanzar", "prueba": falsa.objeto, "generacion_ledger": 1,
                             "ledger_anterior": anclado, "ledger_nuevo": conFalsa]) == "aval")
        let avalBueno = try aval { try e.firmarActiva($0) }
        let activa = try #require(try e.almacen.leer(slot: "activa"))
        let derActiva = try e.motor.recuperar(activa).clavePublicaDER
        let suplantada = try pruebaOperador(avalBueno, publica: derActiva)
        let conSuplantada = String(anclado.dropLast()) + ",\"\(suplantada.nonce)\":\(suplantada.instante)}"
        #expect(try e.error(["orden": "avanzar", "prueba": suplantada.objeto, "generacion_ledger": 1,
                             "ledger_anterior": anclado, "ledger_nuevo": conSuplantada]) == "prueba")
        let buena = try pruebaOperador(avalBueno)
        let conBuena = String(anclado.dropLast()) + ",\"\(buena.nonce)\":\(buena.instante)}"
        let r = try e.pedir(["orden": "avanzar", "prueba": buena.objeto, "generacion_ledger": 1,
                             "ledger_anterior": anclado, "ledger_nuevo": conBuena])
        #expect(r["error"] == nil, "\(r)")
    }

    @Test("reiniciar: solo una barrera ≥ la fecha máxima consumida y ≥ ahora; no reabre nada")
    func reiniciarSoloBarreraAlta() async throws {
        let (e, huella) = try await preparado()
        let s = try prueba(e)
        try darDeAlta(e, huella: huella, consumida: s)
        let t = try prueba(e)   // El reinicio exige una prueba nueva; S ya está consumida
        let maxima = try #require(e.anclado()["fecha_maxima"] as? Double)
        #expect(try e.error(["orden": "reiniciar", "prueba": s.objeto, "generacion_ledger": 1,
                             "ledger_nuevo": Self.vacio]) == "entrada")
        #expect(try e.error(["orden": "reiniciar", "prueba": t.objeto, "generacion_ledger": 1,
                             "ledger_nuevo": "{\"#barrera\":\(Int(maxima) - 60)}"]) == "barrera")
        #expect(try e.error(["orden": "reiniciar", "generacion_ledger": 1,
                             "ledger_nuevo": "{\"#barrera\":\(Int(maxima) + 1)}"]) == "prueba")
        #expect(try e.error(["orden": "reiniciar", "prueba": s.objeto, "generacion_ledger": 3,
                             "ledger_nuevo": "{\"#barrera\":\(Int(maxima) + 1)}"]) == "generacion")
        let barrera = "{\"#barrera\":\(Int(maxima) + 1)}"
        #expect(try e.error(["orden": "reiniciar", "prueba": s.objeto, "generacion_ledger": 1, "ledger_nuevo": barrera])
                == "nonce_usado")
        let r = try e.pedir(["orden": "reiniciar", "prueba": t.objeto, "generacion_ledger": 1, "ledger_nuevo": barrera])
        #expect(r["error"] == nil, "\(r)")
        #expect(r["ultimo_nonce"] == nil)
        // Tras el reinicio, S (fechada antes de la barrera) no puede consumirse de nuevo.
        let conS = "{\"#barrera\":\(Int(maxima) + 1),\"\(s.nonce)\":\(s.instante)}"
        #expect(try e.error(["orden": "avanzar", "prueba": s.objeto, "generacion_ledger": 2,
                             "ledger_anterior": barrera, "ledger_nuevo": conS]) == "barrera")
    }

    @Test("avanzar_registro: solo con la última prueba consumida, una vez y a la generación anclada + 1")
    func avanzarRegistroUnaVez() async throws {
        let (e, huella) = try await preparado()
        let s = try prueba(e)
        let (anclado, _) = try darDeAlta(e, huella: huella, consumida: s)
        let t = try prueba(e)
        let conT = String(anclado.dropLast()) + ",\"\(t.nonce)\":\(t.instante)}"
        _ = try e.pedir(["orden": "avanzar", "prueba": t.objeto, "generacion_ledger": 1, "ledger_anterior": anclado,
                         "ledger_nuevo": conT])
        #expect(try e.error(["orden": "avanzar_registro", "generacion_registro": 1]) == "prueba")
        #expect(try e.error(["orden": "avanzar_registro", "prueba": s.objeto, "generacion_registro": 1])
                == "prueba_no_consumida")
        #expect(try e.error(["orden": "avanzar_registro", "prueba": t.objeto, "generacion_registro": 2])
                == "generacion")
        let r = try e.pedir(["orden": "avanzar_registro", "prueba": t.objeto, "generacion_registro": 1])
        #expect(r["generacion_registro"] as? Int == 1, "\(r)")
        #expect(try e.error(["orden": "avanzar_registro", "prueba": t.objeto, "generacion_registro": 2])
                == "prueba_reutilizada")
    }

    @Test("un ancla dañada falla cerrado: nunca equivale a «sin alta»")
    func anclaDanada() async throws {
        let (e, huella) = try await preparado()
        try e.almacen.guardar(Data("{\"version\":1}".utf8), slot: AnclaFirmaBrida.slot)
        #expect(try e.error(["orden": "atestar"]) == "almacen")
        #expect(try e.error(["orden": "alta", "prueba": try prueba(e).objeto, "generacion_registro": 0,
                             "ledger_nuevo": Self.vacio, "huella": huella,
                             "huella_ledger": Self.sha(Self.vacio)]) == "almacen")
    }

    @Test("activar la clave pendiente solo cambia la principal del ancla (la generación la avanza el backend)")
    func rotacionActualizaElAncla() async throws {
        let (e, huella) = try await preparado()
        try darDeAlta(e, huella: huella)
        let antes = try e.anclado()
        let nueva = try await e.firmador.crearClavePendiente()
        try await e.firmador.activarClavePendiente()
        let despues = try e.anclado()
        #expect(despues["huella_principal"] as? String == nueva.huella)
        #expect(despues["huella_activa"] as? String == nueva.huella)
        #expect(despues["generacion_registro"] as? Int == antes["generacion_registro"] as? Int)
        #expect(despues["generacion_ledger"] as? Int == antes["generacion_ledger"] as? Int)
        #expect(despues["huella_ledger"] as? String == antes["huella_ledger"] as? String)
    }

    @Test("el contrato JSON es el que espera el backend (`firmas_registro._ancla`, versión 2)")
    func contratoJSON() async throws {
        let (e, huella) = try await preparado()
        try darDeAlta(e, huella: huella)
        let r = try e.anclado()
        #expect(Set(r.keys) == ["version", "estado", "huella_activa", "huella_principal", "generacion_registro",
                                 "generacion_ledger", "huella_ledger", "fecha_maxima", "ultimo_nonce"])
        #expect(r["version"] as? Int == 2)
        let guardado = try #require(try e.almacen.leer(slot: AnclaFirmaBrida.slot))
        let claves = try #require(try JSONSerialization.jsonObject(with: guardado) as? [String: Any]).keys
        #expect(Set(claves) == ["version", "huella_principal", "generacion_registro", "generacion_ledger",
                                "huella_ledger", "fecha_maxima", "ultimo_nonce", "pruebas_usadas"])
    }

    @Test("el modo auxiliar responde a cualquier proceso que ejecute la Brida instalada: por eso exige pruebas")
    func modoAuxiliarSoloInstalada() {
        let pedido = ["BRIDA_ANCLA_FIRMA": "1"]
        #expect(ModoAnclaBrida.permitido(argumentos: ["Brida"], entorno: pedido, modo: .instalado))
        #expect(ModoAnclaBrida.permitido(argumentos: ["Brida"], entorno: pedido, modo: .local))
        #expect(!ModoAnclaBrida.permitido(argumentos: ["Brida"], entorno: pedido, modo: .aislado))
        #expect(!ModoAnclaBrida.permitido(argumentos: ["Brida", "--almacen=/tmp/x"], entorno: pedido,
                                          modo: .instalado))
        #expect(!ModoAnclaBrida.permitido(argumentos: ["Brida"],
                                          entorno: pedido.merging(["BRIDA_ALMACEN_AISLADO": "1"]) { $1 },
                                          modo: .instalado))
        #expect(!ModoAnclaBrida.permitido(argumentos: ["Brida"], entorno: [:], modo: .instalado))
        // El proceso de pruebas nunca es la Brida instalada.
        #expect(SeleccionAlmacenFirmaBrida.modoActual() == .aislado)
    }

    @Test("las apps de pruebas (almacén de archivo) no tienen ancla y su rotación sigue funcionando")
    func almacenDeArchivoSinAncla() async throws {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("firma-ancla-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = AlmacenClaveFirmaBridaArchivo(directorio: carpeta)
        #expect(try almacen.leer(slot: AnclaFirmaBrida.slot) == nil)
        let firmador = FirmaBrida(almacenamiento: almacen, motor: MotorCriptograficoFirmaBridaTemporal())
        _ = try await firmador.asegurarClave()
        let nueva = try await firmador.crearClavePendiente()
        try await firmador.activarClavePendiente()
        #expect(try await firmador.claveLocal()?.huella == nueva.huella)
    }

    @Test("sin certificado, las claves, el ancla y la clave del Asistente viven en archivos privados y sobreviven")
    func almacenLocalCompleto() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("firma-local-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let motor = MotorCriptograficoFirmaBridaTemporal()
        let clave = try await FirmaBrida(almacenamiento: AlmacenClaveFirmaBridaArchivo.local(raiz: raiz), motor: motor)
            .asegurarClave()

        let ancla = AnclaFirmaBrida(
            huellaPrincipal: clave.huella, generacionRegistro: 1, generacionLedger: 0,
            huellaLedger: "sha256:" + String(repeating: "a", count: 64), fechaMaxima: 5
        )
        try ancla.guardar(en: AlmacenClaveFirmaBridaArchivo.local(raiz: raiz))
        let decision = try FirmanteDecisionEd25519(almacen: AlmacenClaveFirmaBridaArchivo.local(raiz: raiz)).clavePublica()

        // Otra instancia, como tras actualizar la app: las mismas claves.
        let otra = AlmacenClaveFirmaBridaArchivo.local(raiz: raiz)
        #expect(try await FirmaBrida(almacenamiento: otra, motor: motor).claveLocal()?.huella == clave.huella)
        #expect(try AnclaFirmaBrida.leer(de: otra) == ancla)
        #expect(try FirmanteDecisionEd25519(almacen: otra).clavePublica() == decision)

        let carpeta = raiz.appendingPathComponent("claves-locales")
        for nombre in try FileManager.default.contentsOfDirectory(atPath: carpeta.path) {
            let atributos = try FileManager.default.attributesOfItem(atPath: carpeta.appendingPathComponent(nombre).path)
            #expect((atributos[.posixPermissions] as? NSNumber)?.intValue == 0o600, "\(nombre)")
        }
        // Un ancla con permisos abiertos no vale: nunca equivale a «sin alta».
        #expect(chmod(carpeta.appendingPathComponent("ancla.json").path, 0o644) == 0)
        #expect(throws: ErrorFirmaBrida.self) { try AnclaFirmaBrida.leer(de: otra) }
    }
}

/// Constantes del contrato repetidas aquí a propósito: el test debe compilar también contra el auxiliar
/// anterior.
private enum ServicioAnclaBridaContrato {
    static let accionAlta = "firma.brida.alta"
}

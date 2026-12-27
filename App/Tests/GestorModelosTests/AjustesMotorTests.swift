//
//  AjustesMotorTests.swift: ficha, versiones, ajustes, autoarranque y registro por motor
//
//  Las pruebas de almacén usan un doble con la forma real del backend. La prueba de vía real monta
//  el `modelos-control` del repositorio con los `.py` del árbol en un HOME aislado y el motor de
//  prueba: ninguna prueba toca un servicio ni un dato del usuario.
//

import Darwin
import AppKit
import Foundation
import GestorModelosCore
import Synchronization
import SwiftUI
import Testing
@testable import GestorModelos

nonisolated private func decodifica<T: Decodable>(_ tipo: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(tipo, from: Data(json.utf8))
}

nonisolated private func fichaJSON(instancia: String = "simulado", activa: Bool = true,
                                   contexto: Int = 16384, versionActiva: String = "1.8.0",
                                   motor: String = "simulado", saludMtplx: String? = nil) -> String {
    let salud = saludMtplx.map { ",\"salud_mtplx\":\($0)" } ?? ""
    return """
    {"instancia":"\(instancia)","nombre":"Motor de prueba","puerto":8899,"servicio":null,"simulada":true,
     "activa":\(activa),"motor":"\(motor)"\(salud),"en_vuelo":0,"version_activa":"\(versionActiva)",
     "versiones":[{"id":"1.7.2","etiqueta":"1.7.2","activa":false,"detalle":"Motor de prueba"},
                  {"id":"1.8.0","etiqueta":"1.8.0","activa":true,"detalle":"Motor de prueba"}],
     "conmutable":true,
     "ajustes":{"contexto":\(contexto),"paralelismo":2,"puerto":8899,"ttl_s":600},
     "limites":{"contexto_min":1024,"contexto_max":262144,"contexto_fuente":"techo del gestor",
                "paralelismo_min":1,"paralelismo_max":8,"ttl_min_s":30,"ttl_max_s":86400,
                "puerto_min":8890,"puerto_max":8899,"puerto_editable":true,"motivo_puerto":null},
     "auto":{"arranque":\(activa),"reinicio":true,"origen_reinicio":"Brida",
             "reinicio_editable":true,"motivo_reinicio":null},
     "efectivo":{"contexto":\(contexto),"paralelismo":2,"ttl_s":600},
     "log":"/tmp/servidor-simulado.log"}
    """
}

nonisolated final class ClienteAjustesFalso: ClienteAjustesMotor, @unchecked Sendable {
    var ficha: String
    var respuestaGuardar: String?
    var respuestaConmutar: String?
    var respuestaAuto: String?
    private(set) var entradasAjustes: [EntradaGuardarAjustesMotor] = []
    private(set) var entradasConmutar: [EntradaConmutarVersion] = []
    private(set) var entradasAuto: [EntradaAutoMotor] = []
    private(set) var prepararLlamado = false

    init(ficha: String = fichaJSON()) {
        self.ficha = ficha
    }

    func fichaServidorMotor(instancia: String) async throws -> RespuestaFichaServidor {
        try decodifica(RespuestaFichaServidor.self,
                       """
                       {"version_contrato":1,"estado":"ok","error":null,"ficha":\(ficha)}
                       """)
    }

    func prepararConmutarVersion(instancia: String, version: String) async throws -> RespuestaPrepararConmutar {
        prepararLlamado = true
        return try decodifica(RespuestaPrepararConmutar.self,
                              """
                              {"version_contrato":1,"estado":"ok","error":null,
                               "preparacion":{"instancia":"\(instancia)","nombre":"Motor de prueba",
                                 "activa":true,"en_vuelo":0,"version_actual":"1.8.0",
                                 "destino":"\(version)","huella":"h-conmutar"}}
                              """)
    }

    func confirmarConmutarVersion(_ entrada: EntradaConmutarVersion) async throws -> RespuestaConmutarVersion {
        entradasConmutar.append(entrada)
        let json = respuestaConmutar ?? """
        {"version_contrato":1,"estado":"ok","error":null,"resultado":{"instancia":"\(entrada.instancia)",
         "version_anterior":"1.8.0","version_activa":"\(entrada.destino)","cambio":true,"reiniciado":true}}
        """
        return try decodifica(RespuestaConmutarVersion.self, json)
    }

    func guardarAjustesMotor(_ entrada: EntradaGuardarAjustesMotor) async throws -> RespuestaGuardarAjustesMotor {
        entradasAjustes.append(entrada)
        let json = respuestaGuardar ?? """
        {"version_contrato":1,"estado":"ok","error":null,
         "ajustes":{"contexto":\(entrada.ajustes.contexto),"paralelismo":\(entrada.ajustes.paralelismo),
                     "puerto":\(entrada.ajustes.puerto),"ttl_s":\(entrada.ajustes.ttlS)},
         "aplicado":"reinicio","aviso":"Los topes se aplican al reiniciar el servidor.",
         "ficha":\(ficha)}
        """
        return try decodifica(RespuestaGuardarAjustesMotor.self, json)
    }

    func guardarAutoMotor(_ entrada: EntradaAutoMotor) async throws -> RespuestaAutoMotor {
        entradasAuto.append(entrada)
        let json = respuestaAuto ?? """
        {"version_contrato":1,"estado":"ok","error":null,
         "auto":{"arranque":\(entrada.auto.arranque),"reinicio":true,"origen_reinicio":"Brida",
                 "reinicio_editable":true,"motivo_reinicio":null},
         "aplicado":true,"aviso":null,"ficha":\(ficha)}
        """
        return try decodifica(RespuestaAutoMotor.self, json)
    }

    func vigilarServidoresMotor() async throws -> RespuestaVigilarMotores {
        try decodifica(RespuestaVigilarMotores.self,
                       """
                       {"version_contrato":1,"estado":"ok","error":null,"instancias":[
                         {"instancia":"simulado","estaba":false,"activa":true,"reiniciado":true,"motivo":null,
                          "auto":{"arranque":true,"reinicio":true,"origen_reinicio":"Brida",
                                  "reinicio_editable":true,"motivo_reinicio":null}}]}
                       """)
    }

    func logsServidorMotor(instancia: String, lineas: Int) async throws -> RespuestaLogsServidor {
        try decodifica(RespuestaLogsServidor.self,
                       """
                       {"version_contrato":1,"estado":"ok","servidor":"\(instancia)",
                        "ruta":"/tmp/servidor-simulado.log","origen":"instancia",
                        "lineas":["[2026-12-02 12:00:00] ajustes guardados: contexto 16384",
                                  "[2026-12-02 12:00:01] versión activa: 1.8.0"],
                        "lineas_solicitadas":\(lineas),"lineas_devueltas":2,"bytes_leidos":100,
                        "limite_bytes":262144,"truncado":false,"por_tamano":false,"lineas_omitidas":0,
                        "redaccion":{"aplicada":true,"marca":"[REDACTADO]"},"error":null}
                       """)
    }
}

/// Cliente que retiene la primera llamada del tipo pedido hasta que la prueba
/// la libera: comprueba que una segunda acción mientras tanto no envía otra orden.
nonisolated final class ClienteAjustesRetenido: ClienteAjustesMotor, @unchecked Sendable {
    let base = ClienteAjustesFalso()
    private let retenerAuto: Bool
    private let retenerGuardar: Bool
    private let llegada = SeñalPrueba()
    private let liberar = SeñalPrueba()
    private let estado = Mutex<(auto: Int, guardar: Int, retenida: Bool)>((0, 0, false))

    init(retenerAuto: Bool = false, retenerGuardar: Bool = false) {
        self.retenerAuto = retenerAuto
        self.retenerGuardar = retenerGuardar
    }

    var autoLlamadas: Int { estado.withLock { $0.auto } }
    var guardarLlamadas: Int { estado.withLock { $0.guardar } }

    func esperarLlegada() async {
        _ = await llegada.esperar(techo: 5)
    }

    func liberarLlamada() {
        liberar.marcar()
    }

    private func retenerSiProcede(_ esAuto: Bool) async {
        let retener = estado.withLock { estado -> Bool in
            if esAuto { estado.auto += 1 } else { estado.guardar += 1 }
            guard !estado.retenida else { return false }
            let quiere = esAuto ? retenerAuto : retenerGuardar
            guard quiere else { return false }
            estado.retenida = true
            return true
        }
        if retener {
            llegada.marcar()
            _ = await liberar.esperar(techo: 5)
        }
    }

    func fichaServidorMotor(instancia: String) async throws -> RespuestaFichaServidor {
        try await base.fichaServidorMotor(instancia: instancia)
    }

    func prepararConmutarVersion(instancia: String, version: String) async throws -> RespuestaPrepararConmutar {
        try await base.prepararConmutarVersion(instancia: instancia, version: version)
    }

    func confirmarConmutarVersion(_ entrada: EntradaConmutarVersion) async throws -> RespuestaConmutarVersion {
        try await base.confirmarConmutarVersion(entrada)
    }

    func guardarAjustesMotor(_ entrada: EntradaGuardarAjustesMotor) async throws -> RespuestaGuardarAjustesMotor {
        await retenerSiProcede(false)
        return try await base.guardarAjustesMotor(entrada)
    }

    func guardarAutoMotor(_ entrada: EntradaAutoMotor) async throws -> RespuestaAutoMotor {
        await retenerSiProcede(true)
        return try await base.guardarAutoMotor(entrada)
    }

    func vigilarServidoresMotor() async throws -> RespuestaVigilarMotores {
        try await base.vigilarServidoresMotor()
    }

    func logsServidorMotor(instancia: String, lineas: Int) async throws -> RespuestaLogsServidor {
        try await base.logsServidorMotor(instancia: instancia, lineas: lineas)
    }
}

@Suite("Ficha de motor: contratos", .estadoCompartidoEnSerie)
struct FichaMotorContratosTests {
    @Test("Decodifica la ficha completa del backend")
    func decodificaFicha() throws {
        let respuesta = try decodifica(RespuestaFichaServidor.self,
                                       """
                                       {"version_contrato":1,"estado":"ok","error":null,"ficha":\(fichaJSON())}
                                       """)
        let ficha = try #require(respuesta.ficha)
        #expect(ficha.instancia == "simulado")
        #expect(ficha.versiones.map(\.id) == ["1.7.2", "1.8.0"])
        #expect(ficha.versiones.last?.activa == true)
        #expect(ficha.ajustes.ttlS == 600)
        #expect(ficha.limites.puertoEditable)
        #expect(ficha.auto.origenReinicio == "Brida")
        #expect(ficha.efectivo?.contexto == 16384)
        #expect(ficha.log?.hasSuffix(".log") == true)
    }

    @Test("Un error del backend se decodifica como dato y conserva su ficha")
    func errorComoDato() throws {
        let respuesta = try decodifica(RespuestaGuardarAjustesMotor.self,
                                       """
                                       {"version_contrato":1,"estado":"error",
                                        "error":{"codigo":"ajustes","mensaje":"contexto: usa 0 o hasta 262.144 tokens"},
                                        "ajustes":null,"aplicado":null,"aviso":null,"ficha":\(fichaJSON())}
                                       """)
        #expect(respuesta.error?.codigo == "ajustes")
        #expect(respuesta.ficha != nil)
    }

    @Test("Los verbos salen con el argv exacto que acepta el backend")
    func argumentos() {
        #expect(OrdenBackend.servidorMotorFicha("simulado").argumentos
                == ["servidor-motor", "ficha", "simulado", "--json"])
        #expect(OrdenBackend.servidorMotorConmutar(instancia: "simulado", version: "1.7.2").argumentos
                == ["servidor-motor", "conmutar", "simulado", "1.7.2", "--json"])
        #expect(OrdenBackend.servidorMotorConmutarConfirmar.argumentos
                == ["servidor-motor", "conmutar-confirmar", "--json-stdin"])
        #expect(OrdenBackend.servidorMotorAjustesGuardar.argumentos
                == ["servidor-motor", "ajustes-guardar", "--json-stdin"])
        #expect(OrdenBackend.servidorMotorAutoGuardar.argumentos
                == ["servidor-motor", "auto-guardar", "--json-stdin"])
        #expect(OrdenBackend.servidorMotorVigilar.argumentos == ["servidor-motor", "vigilar", "--json"])
        #expect(OrdenBackend.servidorMotorLogs(instancia: "simulado", lineas: 120).argumentos
                == ["servidor-motor", "logs", "simulado", "--lineas", "120", "--json"])
    }

    @Test("Las órdenes con stdin declaran el contrato y el tope")
    func stdin() throws {        for orden in [OrdenBackend.servidorMotorConmutarConfirmar, .servidorMotorAjustesGuardar,
                      .servidorMotorAutoGuardar] {
            #expect(orden.usaStdinJSON)
            #expect(orden.limiteStdin == 4 * 1024)
        }
        let datos = try JSONEncoder().encode(
            EntradaGuardarAjustesMotor(instancia: "simulado",
                                       ajustes: AjustesMotorServidor(contexto: 0, paralelismo: 1,
                                                                     puerto: 8899, ttlS: 300)))
        let objeto = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(objeto["version_contrato"] as? Int == 1)
        #expect((objeto["ajustes"] as? [String: Any])?["ttl_s"] as? Int == 300)
    }

    @Test("Un backend anterior sin las banderas decodifica con ambas OFF")
    func banderasRetrocompatibles() throws {
        // La ficha del contrato anterior no trae las dos banderas: decodifican como false (OFF por
        // defecto).
        let ficha = try decodifica(FichaServidorMotor.self, """
            {"instancia":"simulado","nombre":"Motor","puerto":8899,"servicio":null,"simulada":true,"activa":true,
             "motor":"simulado","en_vuelo":0,"version_activa":"1.8.0","versiones":[],"conmutable":false,
             "ajustes":{"contexto":16384,"paralelismo":2,"puerto":8899,"ttl_s":600},
             "limites":{"contexto_min":1024,"contexto_max":262144,"contexto_fuente":"techo","paralelismo_min":1,
                        "paralelismo_max":8,"ttl_min_s":30,"ttl_max_s":86400,"puerto_min":8890,"puerto_max":8899,
                        "puerto_editable":true,"motivo_puerto":null},
             "auto":{"arranque":true,"reinicio":true,"origen_reinicio":"Brida","reinicio_editable":true,
                     "motivo_reinicio":null},"efectivo":null,"log":null}
            """)
        #expect(ficha.ajustes.razonamientoProfundo == false)
        #expect(ficha.ajustes.ssdOffload == false)
        #expect(ficha.ajustes.mtplxSMode == "off")
    }

    @Test("La ficha decodifica la salud y conserva causas de vuelta atrás")
    func saludMTPLX() throws {
        let ficha = try decodifica(FichaServidorMotor.self, fichaJSON(
            motor: "mtplx",
            saludMtplx: #"{"estado":"degradado","motivo":"drafter no disponible","motor_nativo":true,"version_motor_nativo":"1.0","cobertura_rondas_pct":71.5,"modo_generacion":"MTP","drafter_activo":false,"motivo_drafter_no_disponible":"sin memoria","motivo_vuelta_atras":"se agotó el presupuesto"}"#))
        #expect(ficha.saludMtplx?.estado == "degradado")
        #expect(ficha.saludMtplx?.motorNativo == true)
        #expect(ficha.saludMtplx?.coberturaRondasPct == 71.5)
        #expect(ficha.saludMtplx?.motivoVueltaAtras == "se agotó el presupuesto")
        #expect(EstadoFichaMTPLX(ficha.saludMtplx?.estado) == .degradado)
    }

    @Test("La salud MTPLX rechaza tipos incorrectos en cada campo")
    func saludMTPLXCamposMalformados() throws {
        let casos: [(String, String)] = [
            ("drafter_activo", #""sí""#),
            ("motor_nativo", #""sí""#),
            ("cobertura_rondas_pct", #""71.5""#),
            ("estado", "true"),
            ("modo_generacion", "true"),
            ("motivo", "true"),
            ("motivo_drafter_no_disponible", "true"),
            ("motivo_vuelta_atras", "true"),
            ("version_motor_nativo", "true"),
        ]

        for (campo, valor) in casos {
            #expect(throws: DecodingError.self) {
                try decodifica(SaludMotorMTPLX.self, "{\"\(campo)\":\(valor)}")
            }
        }
        #expect(EstadoFichaMTPLX("cualquier-otro-valor") == .desconocido)
    }

    @Test("Los campos ausentes o nulos de salud MTPLX mantienen sus valores por defecto")
    func saludMTPLXCamposAusentes() throws {
        let payloads = [
            "{}",
            #"{"estado":null,"motor_nativo":null,"version_motor_nativo":null,"cobertura_rondas_pct":null,"modo_generacion":null,"drafter_activo":null,"motivo":null,"motivo_drafter_no_disponible":null,"motivo_vuelta_atras":null}"#,
        ]

        for payload in payloads {
            let salud = try decodifica(SaludMotorMTPLX.self, payload)
            #expect(salud.estado == "desconocido")
            #expect(salud.motorNativo == nil)
            #expect(salud.versionMotorNativo == nil)
            #expect(salud.coberturaRondasPct == nil)
            #expect(salud.modoGeneracion == nil)
            #expect(salud.drafterActivo == nil)
            #expect(salud.motivo == nil)
            #expect(salud.motivoDrafterNoDisponible == nil)
            #expect(salud.motivoVueltaAtras == nil)
        }
    }

    @Test("Una salud reportada como correcta con campos incompletos no se pinta verde")
    func saludCorrectaIncompleta() throws {
        let ficha = try decodifica(FichaServidorMotor.self, fichaJSON(
            motor: "mtplx", saludMtplx: #"{"estado":"correcto","motor_nativo":true,"version_motor_nativo":null,"cobertura_rondas_pct":150,"modo_generacion":"MTP","drafter_activo":false}"#))
        #expect(ficha.saludMtplx?.estado == "desconocido")
        #expect(ficha.saludMtplx?.coberturaRondasPct == nil)
        #expect(EstadoFichaMTPLX(ficha.saludMtplx?.estado) == .desconocido)
    }

    @Test("Un estado degradado sin causa no se presenta como explicado")
    func saludDegradadaSinCausaVisible() throws {
        let ficha = try decodifica(FichaServidorMotor.self, fichaJSON(
            motor: "mtplx", saludMtplx: #"{"estado":"degradado"}"#))
        #expect(ficha.saludMtplx?.estado == "desconocido")
        #expect(ficha.saludMtplx?.motivo == "MTPLX informa un estado degradado sin explicar el motivo.")
    }

    @Test("La ficha omite el resumen si repite una causa específica")
    func saludMTPLXNoDuplicaMotivos() throws {
        let salud = try decodifica(SaludMotorMTPLX.self, #"{"estado":"degradado","motivo":" drafter ausente ","drafter_activo":false,"motivo_drafter_no_disponible":"drafter ausente","motivo_vuelta_atras":"presupuesto agotado"}"#)
        #expect(motivoGeneralSaludVisible(salud) == nil)

        let distinta = try decodifica(SaludMotorMTPLX.self, #"{"estado":"degradado","motivo":"MTPLX redujo la cobertura.","drafter_activo":false,"motivo_drafter_no_disponible":"drafter ausente","motivo_vuelta_atras":"presupuesto agotado"}"#)
        #expect(motivoGeneralSaludVisible(distinta) == "MTPLX redujo la cobertura.")
    }

    @Test("La entrada de ajustes serializa las dos banderas del motor con sus claves exactas")
    func serializacionBanderasR5() throws {
        let datos = try JSONEncoder().encode(EntradaGuardarAjustesMotor(
            instancia: "simulado",
            ajustes: AjustesMotorServidor(contexto: 0, paralelismo: 1, puerto: 8899, ttlS: 300,
                                          razonamientoProfundo: true, ssdOffload: false)))
        let objeto = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
        let ajustes = try #require(objeto["ajustes"] as? [String: Any])
        #expect(ajustes["razonamiento_profundo"] as? Bool == true)
        #expect(ajustes["ssd_offload"] as? Bool == false)
    }

    @Test("S-Mode solo serializa la opción elegida y el legado usa Off")
    func serializacionSMTPLX() throws {
        let legado = try decodifica(AjustesMotorServidor.self,
                                    #"{"contexto":0,"paralelismo":1,"puerto":8899,"ttl_s":300}"#)
        #expect(legado.mtplxSMode == "off")
        let datos = try JSONEncoder().encode(EntradaGuardarAjustesMotor(
            instancia: "simulado",
            ajustes: AjustesMotorServidor(contexto: 0, paralelismo: 1, puerto: 8899, ttlS: 300,
                                          mtplxSMode: "standard")))
        let objeto = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        let ajustes = try #require(objeto["ajustes"] as? [String: Any])
        #expect(ajustes["mtplx_s_mode"] as? String == "standard")
    }

    @Test("El entorno aislado reenvía el bloque de puertos y las versiones solo si son válidos")
    func entornoSimulador() {
        let tmp = LimpiezaTemporalPruebas.base.resolvingSymlinksInPath().path
        let base = tmp + "/pruebas-gestor/e2e"
        let entorno = EntornoProceso.aislamientoPrueba(desde: [
            "BRIDA_TMP": tmp,
            "GESTOR_PRUEBA": base,
            "GESTOR_PUERTOS_PRUEBA_BASE": "8970",
            "GESTOR_SIMULADO_PUERTO": "8979",
            "GESTOR_SIMULADO_VERSIONES": "1.7.2,1.8.0",
        ])
        #expect(entorno["GESTOR_PUERTOS_PRUEBA_BASE"] == "8970")
        #expect(entorno["GESTOR_SIMULADO_PUERTO"] == "8979")
        #expect(entorno["GESTOR_SIMULADO_VERSIONES"] == "1.7.2,1.8.0")

        let fuera = EntornoProceso.aislamientoPrueba(desde: [
            "BRIDA_TMP": tmp,
            "GESTOR_PRUEBA": base,
            "GESTOR_PUERTOS_PRUEBA_BASE": "8970",
            "GESTOR_SIMULADO_PUERTO": "9999",
            "GESTOR_SIMULADO_VERSIONES": "../fuera,1.8.0",
        ])
        #expect(fuera["GESTOR_SIMULADO_PUERTO"] == nil)
        #expect(fuera["GESTOR_SIMULADO_VERSIONES"] == "1.8.0")
    }
}

@Suite("Ficha de motor: validación", .estadoCompartidoEnSerie)
struct FichaMotorValidacionTests {
    private let limites = LimitesAjustesMotor(
        contextoMin: 1024, contextoMax: 262_144, contextoFuente: "techo del gestor",
        paralelismoMin: 1, paralelismoMax: 8, ttlMinS: 30, ttlMaxS: 86_400,
        puertoMin: 8890, puertoMax: 8899, puertoEditable: true, motivoPuerto: nil)

    @Test("Los valores válidos se convierten en la entrada exacta")
    func validos() throws {
        let resultado = ReglaAjustesMotor.ajustes(contexto: "0", paralelismo: "3", puerto: "8892",
                                                  ttl: "600", limites: limites)
        let ajustes = try resultado.get()
        #expect(ajustes.contexto == 0)
        #expect(ajustes.paralelismo == 3)
        #expect(ajustes.puerto == 8892)
        #expect(ajustes.ttlS == 600)
    }

    @Test("Cada campo fuera de rango explica qué corregir")
    func fueraDeRango() {
        for (contexto, paralelo, puerto, ttl, esperado) in [
            ("no", "1", "8899", "300", "Memoria de conversación"),
            ("262145", "1", "8899", "300", "Memoria de conversación"),
            ("0", "0", "8899", "300", "Respuestas a la vez"),
            ("0", "1", "80", "300", "Puerto"),
            ("0", "1", "8899", "1", "Apagar sin uso"),
        ] {
            switch ReglaAjustesMotor.ajustes(contexto: contexto, paralelismo: paralelo,
                                             puerto: puerto, ttl: ttl, limites: limites) {
            case let .failure(error): #expect(error.texto.contains(esperado), "\(error.texto)")
            case .success: Issue.record("debía rechazar \(contexto)/\(paralelo)/\(puerto)/\(ttl)")
            }
        }
    }

    @Test("El contexto se acepta con el separador de miles que muestra la ficha")
    func contextoConSeparador() throws {
        let ajustes = try ReglaAjustesMotor.ajustes(contexto: "16.384", paralelismo: "2", puerto: "8899",
                                                    ttl: "600", limites: limites).get()
        #expect(ajustes.contexto == 16_384)
    }

    @Test("Con el puerto fijo, el valor guardado es el del servicio")
    func puertoFijo() throws {
        let fijo = LimitesAjustesMotor(
            contextoMin: 1024, contextoMax: 262_144, contextoFuente: "techo del gestor",
            paralelismoMin: 1, paralelismoMax: 8, ttlMinS: 30, ttlMaxS: 86_400,
            puertoMin: 8790, puertoMax: 8790, puertoEditable: false,
            motivoPuerto: "Lo fija el servicio de este Mac.")
        let ajustes = try ReglaAjustesMotor.ajustes(contexto: "8192", paralelismo: "1", puerto: "",
                                                    ttl: "300", limites: fijo).get()
        #expect(ajustes.puerto == 8790)
    }

    @Test("El razonamiento profundo y el SSD viajan en el ajuste y arrancan OFF")
    func razonamientoYSsd() throws {
        let activos = try ReglaAjustesMotor.ajustes(contexto: "0", paralelismo: "1", puerto: "8899",
                                                    ttl: "300", razonamiento: true, ssdOffload: true,
                                                    limites: limites).get()
        #expect(activos.razonamientoProfundo == true)
        #expect(activos.ssdOffload == true)
        // Por defecto van desactivados: Brida nunca los activa en silencio.
        let porDefecto = try ReglaAjustesMotor.ajustes(contexto: "0", paralelismo: "1", puerto: "8899",
                                                       ttl: "300", limites: limites).get()
        #expect(porDefecto.razonamientoProfundo == false)
        #expect(porDefecto.ssdOffload == false)
        #expect(porDefecto.mtplxSMode == "off")
        let elegido = try ReglaAjustesMotor.ajustes(contexto: "0", paralelismo: "1", puerto: "8899",
                                                     ttl: "300", mtplxSMode: "extreme",
                                                     limites: limites).get()
        #expect(elegido.mtplxSMode == "extreme")
        let invalido = ReglaAjustesMotor.ajustes(contexto: "0", paralelismo: "1", puerto: "8899",
                                                  ttl: "300", mtplxSMode: "fantasma", limites: limites)
        switch invalido {
        case .failure(let error):
            #expect(error == .mensaje("S-Mode: elige Desactivado, Estándar o Extremo."))
        case .success:
            Issue.record("S-Mode inválido no debe aceptarse")
        }
        #expect(ModoSMTPLX.off.etiqueta == "Desactivado")
        #expect(ModoSMTPLX.standard.etiqueta == "Estándar")
        #expect(ModoSMTPLX.extreme.etiqueta == "Extremo")
    }

    @Test("conserva el S-Mode guardado al guardar con el motor parado")
    func conservaSModeGuardadoConMotorParado() {
        #expect(modoSMTPLXAGuardar(motor: nil, seleccion: "off", guardado: "extreme") == "extreme")
    }
}

@MainActor
@Suite("Ficha de motor: mensajes", .estadoCompartidoEnSerie)
struct FichaMotorMensajesTests {
    @Test("El error de arranque dice si se restauró la versión anterior")
    func arranqueRestaurado() throws {
        let error = try JSONDecoder().decode(ErrorServidorMotor.self, from: Data("""
            {"codigo":"arranque","mensaje":"La versión nueva no arrancó. Se restauró la versión anterior."}
            """.utf8))
        let texto = AlmacenFichaServidorMotor.mensaje(error)
        #expect(texto.contains("Se restauró la versión anterior"), "\(texto)")
    }
}

@MainActor
@Suite("Ficha de motor: almacén", .estadoCompartidoEnSerie)
struct AlmacenFichaMotorTests {
    @Test("Carga la ficha y deja los campos listos")
    func carga() async {
        let almacen = AlmacenFichaServidorMotor(instancia: "simulado", cliente: ClienteAjustesFalso())
        await almacen.cargar()
        #expect(almacen.fase == .listo)
        #expect(almacen.ficha?.versiones.count == 2)
        #expect(almacen.ficha?.ajustes.paralelismo == 2)
    }

    @Test("Guardar envía los cuatro topes y el autoarranque")
    func guardar() async throws {
        let cliente = ClienteAjustesFalso()
        let almacen = AlmacenFichaServidorMotor(instancia: "simulado", cliente: cliente)
        await almacen.cargar()
        let aceptado = await almacen.guardar(contexto: "8192", paralelismo: "4", puerto: "8898",
                                             ttl: "900", auto: AutoEntradaMotor(arranque: true))
        #expect(aceptado)
        let entrada = try #require(cliente.entradasAjustes.first)
        #expect(entrada.ajustes == AjustesMotorServidor(contexto: 8192, paralelismo: 4,
                                                       puerto: 8898, ttlS: 900))
        #expect(entrada.auto?.arranque == true)
        #expect(almacen.avisoEsError == false)
    }

    @Test("Guardar envía las dos banderas del motor cuando están activas")
    func guardarBanderasR5() async throws {
        let cliente = ClienteAjustesFalso()
        let almacen = AlmacenFichaServidorMotor(instancia: "simulado", cliente: cliente)
        await almacen.cargar()
        let aceptado = await almacen.guardar(contexto: "0", paralelismo: "1", puerto: "8899",
                                             ttl: "300", razonamiento: true, ssdOffload: true, auto: nil)
        #expect(aceptado)
        let entrada = try #require(cliente.entradasAjustes.first)
        #expect(entrada.ajustes == AjustesMotorServidor(contexto: 0, paralelismo: 1, puerto: 8899,
                                                         ttlS: 300, razonamientoProfundo: true, ssdOffload: true))
        #expect(almacen.avisoEsError == false)
    }

    @Test("Guardar ajustes transmite el S-Mode elegido")
    func guardarSMTPLX() async throws {
        let cliente = ClienteAjustesFalso()
        let almacen = AlmacenFichaServidorMotor(instancia: "simulado", cliente: cliente)
        await almacen.cargar()
        let aceptado = await almacen.guardar(contexto: "0", paralelismo: "1", puerto: "8899",
                                             ttl: "300", mtplxSMode: "standard", auto: nil)
        #expect(aceptado)
        let entrada = try #require(cliente.entradasAjustes.first)
        #expect(entrada.ajustes.mtplxSMode == "standard")
    }

    @Test("Un error del backend al guardar se muestra y no se da por guardado")
    func errorAlGuardar() async {
        let cliente = ClienteAjustesFalso()
        cliente.respuestaGuardar = """
        {"version_contrato":1,"estado":"error",
         "error":{"codigo":"ajustes","mensaje":"contexto: usa 0 (automático) o entre 1.024 y 262.144 tokens"},
         "ajustes":null,"aplicado":null,"aviso":null,"ficha":\(fichaJSON())}
        """
        let almacen = AlmacenFichaServidorMotor(instancia: "simulado", cliente: cliente)
        await almacen.cargar()
        let aceptado = await almacen.guardar(contexto: "8192", paralelismo: "2", puerto: "8899",
                                             ttl: "300", auto: nil)
        #expect(!aceptado)
        #expect(almacen.avisoEsError)
        #expect(almacen.aviso?.contains("contexto") == true, "\(almacen.aviso ?? "sin aviso")")
    }

    @Test("Un valor inválido no llega al backend y se explica")
    func invalidoNoEnvia() async {
        let cliente = ClienteAjustesFalso()
        let almacen = AlmacenFichaServidorMotor(instancia: "simulado", cliente: cliente)
        await almacen.cargar()
        let aceptado = await almacen.guardar(contexto: "99999999", paralelismo: "2", puerto: "8899",
                                             ttl: "300", auto: nil)
        #expect(!aceptado)
        #expect(cliente.entradasAjustes.isEmpty)
        #expect(almacen.aviso?.contains("Memoria de conversación") == true)
        #expect(almacen.avisoEsError)
    }

    @Test("Conmutar sin peticiones ejecuta de una vez con la huella preparada")
    func conmutarDirecto() async throws {
        let cliente = ClienteAjustesFalso()
        let almacen = AlmacenFichaServidorMotor(instancia: "simulado", cliente: cliente)
        await almacen.cargar()
        await almacen.pedirConmutar("1.7.2")
        #expect(almacen.pendiente == nil)
        #expect(cliente.prepararLlamado)
        let entrada = try #require(cliente.entradasConmutar.first)
        #expect(entrada.destino == "1.7.2")
        #expect(entrada.huella == "h-conmutar")
        #expect(entrada.forzar == false)
        #expect(almacen.avisoEsError == false)
    }

    @Test("Un rechazo del backend se muestra y no se da por hecho")
    func rechazo() async {
        let cliente = ClienteAjustesFalso()
        cliente.respuestaConmutar = """
        {"version_contrato":1,"estado":"error","error":{"codigo":"version","mensaje":"no está instalada"},
         "resultado":null}
        """
        let almacen = AlmacenFichaServidorMotor(instancia: "simulado", cliente: cliente)
        await almacen.cargar()
        await almacen.pedirConmutar("9.9.9")
        #expect(almacen.avisoEsError)
        #expect(almacen.aviso?.contains("versión elegida") == true)
    }

    @Test("Vigilar informa del relanzamiento y recarga la ficha")
    func vigilar() async {
        let almacen = AlmacenFichaServidorMotor(instancia: "simulado", cliente: ClienteAjustesFalso())
        await almacen.cargar()
        await almacen.vigilar()
        #expect(almacen.aviso?.contains("se había caído") == true)
        #expect(almacen.avisoEsError == false)
    }

    @Test("El registro se acumula sin duplicar líneas ya vistas")
    func registro() async {
        let almacen = AlmacenFichaServidorMotor(instancia: "simulado", cliente: ClienteAjustesFalso())
        await almacen.cargarRegistro()
        #expect(almacen.lineas.count == 2)
        await almacen.cargarRegistro()
        #expect(almacen.lineas.count == 2, "la misma cola no debe duplicarse")
        #expect(almacen.lineas.last?.texto.contains("1.8.0") == true)
    }

    @Test("Un segundo cambio de autoarranque mientras corre no envía otra orden")
    func autoNoSeDuplica() async {
        let cliente = ClienteAjustesRetenido(retenerAuto: true)
        let almacen = AlmacenFichaServidorMotor(instancia: "simulado", cliente: cliente)
        await almacen.cargar()
        let primera = Task { await almacen.aplicarAuto(arranque: true, reinicio: nil) }
        await cliente.esperarLlegada()
        let segunda = await almacen.aplicarAuto(arranque: true, reinicio: nil)
        #expect(segunda == false)
        #expect(cliente.autoLlamadas == 1)
        #expect(almacen.trabajando)
        cliente.liberarLlamada()
        let resultado = await primera.value
        #expect(resultado)
        #expect(cliente.autoLlamadas == 1)
        #expect(!almacen.trabajando)
    }

    @Test("Guardar ajustes mientras corre el autoarranque no se cuela ni envía orden")
    func guardarNoSeCuela() async {
        let cliente = ClienteAjustesRetenido(retenerAuto: true)
        let almacen = AlmacenFichaServidorMotor(instancia: "simulado", cliente: cliente)
        await almacen.cargar()
        let primera = Task { await almacen.aplicarAuto(arranque: true, reinicio: nil) }
        await cliente.esperarLlegada()
        let guardado = await almacen.guardar(contexto: "8192", paralelismo: "2", puerto: "8899",
                                             ttl: "300", auto: nil)
        #expect(guardado == false)
        #expect(cliente.guardarLlamadas == 0)
        #expect(almacen.trabajando)
        cliente.liberarLlamada()
        _ = await primera.value
        #expect(!almacen.trabajando)
    }

    @Test("Un rechazo del autoarranque se cuenta y la ficha sigue con el autoarranque apagado")
    func autoRechazadoNoCambiaFicha() async {
        let cliente = ClienteAjustesFalso(ficha: fichaJSON(activa: false))
        cliente.respuestaAuto = """
        {"version_contrato":1,"estado":"error",
         "error":{"codigo":"arranque","mensaje":"no se pudo arrancar el motor"},
         "auto":null,"aplicado":false,"aviso":null,"ficha":\(fichaJSON(activa: false))}
        """
        let almacen = AlmacenFichaServidorMotor(instancia: "simulado", cliente: cliente)
        await almacen.cargar()
        let aceptado = await almacen.aplicarAuto(arranque: true, reinicio: nil)
        #expect(!aceptado)
        #expect(almacen.avisoEsError)
        #expect(almacen.ficha?.auto.arranque == false)
    }
}

// MARK: - Vía real

/// Prepara el CLI de la fusión o del repositorio con sus .py y el motor de prueba, en un HOME aislado.
nonisolated struct EntornoAjustesMotor {
    static let bloquePruebaBase = 9400
    let control: URL
    let entorno: [String: String]
    private let sandbox: URL
    let puerto: Int
    /// Cerrojo entre procesos del bloque Swift 9400-9409: se toma al preparar y se suelta al limpiar.
    let bloque: BloquePuertosSwift
    private var pidsSimulados: Set<Int32> = []

    var diagnosticoLog: String {
        ["log", "err"].map { tipo in
            let ruta = sandbox.appendingPathComponent("estado/servidor-simulado.\(tipo)")
            return (try? String(contentsOf: ruta, encoding: .utf8)) ?? "(sin \(tipo))"
        }.joined(separator: "\n")
    }

    static func preparar(baseBloque: Int = bloquePruebaBase) async throws -> EntornoAjustesMotor {
        guard let tmp = BloquePuertosSwift.raizTemporalPruebas else {
            throw ErrorBloquePuertosSwift(
                mensaje: "sin BRIDA_TMP ni una raíz temporal local: no se puede preparar la vía real")
        }
        // Swift usa un bloque propio, fuera del conjunto Python 8890/8900/8910.
        let bloque = try await BloquePuertosSwift.reservar(base: baseBloque, esperaSegundos: 30)
        guard let puerto = puertoLibre(base: baseBloque) else {
            bloque.liberar()
            throw ErrorBloquePuertosSwift(
                mensaje: "ninguno de los puertos \(baseBloque)-\(baseBloque + BloquePuertosSwift.tamanoBloque - 1) está libre aunque el cerrojo está tomado")
        }
        // El resolutor compartido usa el backend de la fusión o del repositorio; nunca consulta la instalación.
        guard let (paquete, carpetaBinarios) = EntornoRealServidorMotor.paqueteDelGestor() else {
            bloque.liberar()
            throw ErrorBloquePuertosSwift(
                mensaje: "no se encontró el backend del borrador o la fusión con CLI ejecutables")
        }
        let origenLib = URL(fileURLWithPath: paquete, isDirectory: true)
        let origenBin = URL(fileURLWithPath: carpetaBinarios, isDirectory: true)
        let control = origenBin.appendingPathComponent("modelos-control")
        let servidor = origenBin.appendingPathComponent("mcode-servidor")
        guard FileManager.default.fileExists(atPath: origenLib.appendingPathComponent("ajustes_motores.py").path),
              FileManager.default.isExecutableFile(atPath: control.path),
              FileManager.default.isExecutableFile(atPath: servidor.path) else {
            bloque.liberar()
            throw ErrorBloquePuertosSwift(
                mensaje: "el backend del borrador no contiene ajustes_motores.py y ambos CLI ejecutables")
        }

        let sandbox = URL(fileURLWithPath: tmp)
            .appendingPathComponent("pruebas-gestor/aislados/r625-swift-\(getpid())-\(UUID().uuidString.prefix(6))")
        let casa = sandbox.appendingPathComponent("home")
        let libCopia = casa.appendingPathComponent(".local/lib")
        do {
            let servidorPrueba = try EntornoRealServidorMotor.prepararBinarioServidorSimulado(origen: servidor, en: sandbox)
            try FileManager.default.createDirectory(at: libCopia, withIntermediateDirectories: true)
            let destino = libCopia.appendingPathComponent("gestor_modelos")
            try FileManager.default.copyItem(at: origenLib, to: destino)
            for archivo in try FileManager.default.contentsOfDirectory(atPath: destino.path)
            where archivo.hasSuffix(".py") {
                try FileManager.default.setAttributes(
                    [.immutable: true],
                    ofItemAtPath: destino.appendingPathComponent(archivo).path)
            }
            try quitarInmutable(en: libCopia)
            guard FileManager.default.fileExists(atPath: destino.appendingPathComponent("ajustes_motores.py").path)
            else {
                do {
                    try Self.limpiarSandbox(sandbox)
                } catch {
                    bloque.liberar()
                    throw ErrorBloquePuertosSwift(
                        mensaje: "el paquete del borrador no trae ajustes_motores.py y no se pudo limpiar el sandbox: \(error)")
                }
                bloque.liberar()
                throw ErrorBloquePuertosSwift(
                    mensaje: "el paquete del borrador no trae ajustes_motores.py (\(destino.path))")
            }
            let entorno = [
                "HOME": casa.path,
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                "BRIDA_TMP": tmp,
                "GESTOR_PRUEBA": sandbox.path,
                "GESTOR_LIB": libCopia.path,
                "GESTOR_SERVIDOR_SIMULADO_BIN": servidorPrueba.path,
                "GESTOR_PUERTOS_PRUEBA_BASE": String(baseBloque),
                "GESTOR_SIMULADO_PUERTO": String(puerto),
                "GESTOR_SIMULADO_VERSIONES": "1.7.2,1.8.0",
                // Sin esto pregunta por la GPU a `system_profiler`, que en un Mac virtual tarda más que el plazo de arranque.
                "BRIDA_HARDWARE_GPU": "40,metal4",
            ]
            return EntornoAjustesMotor(control: control,
                                       entorno: entorno, sandbox: sandbox, puerto: puerto, bloque: bloque)
        } catch {
            let errorOriginal = error
            var errorLimpieza: Error?
            do {
                try Self.limpiarSandbox(sandbox)
            } catch {
                errorLimpieza = error
            }
            bloque.liberar()
            if let errorLimpieza {
                throw ErrorBloquePuertosSwift(
                    mensaje: "no se pudo preparar la vía real (\(errorOriginal)) ni limpiar el sandbox (\(errorLimpieza))")
            }
            if let claro = errorOriginal as? ErrorBloquePuertosSwift { throw claro }
            throw ErrorBloquePuertosSwift(
                mensaje: "no se pudo preparar la vía real: \(errorOriginal)")
        }
    }

    var cliente: BackendCliente {
        BackendCliente(ejecutor: BackendProcessRunner(configuracion: .init(
            binario: control, entornoBase: entorno, limiteTiempo: .seconds(40),
            reenviaAislamientoPrueba: true)))
    }

    func pidSimulado() -> Int32? {
        let ruta = sandbox.appendingPathComponent("estado/servidor-simulado.pid")
        guard let texto = try? String(contentsOf: ruta, encoding: .utf8),
              let pid = Int32(texto.trimmingCharacters(in: .whitespaces)) else { return nil }
        return pid
    }

    mutating func registrarPidSimulado() {
        if let pid = pidSimulado() { pidsSimulados.insert(pid) }
    }

    func retirarMarcaPidSimulado() throws {
        let ruta = sandbox.appendingPathComponent("estado/servidor-simulado.pid")
        if FileManager.default.fileExists(atPath: ruta.path) {
            try FileManager.default.removeItem(at: ruta)
        }
    }

    mutating func limpiar() -> String? {
        registrarPidSimulado()
        var pidActivo: Int32?
        for pid in pidsSimulados {
            guard Self.procesoExiste(pid) else { continue }
            let resultado = kill(pid, SIGTERM)
            let causa = errno
            if resultado != 0 && causa != ESRCH {
                Issue.record("No se pudo enviar SIGTERM al motor simulado \(pid): \(String(cString: strerror(causa)))")
            }
        }
        for pid in pidsSimulados where !Self.esperarParada(pid) {
            let resultado = kill(pid, SIGKILL)
            let causa = errno
            if resultado != 0 && causa != ESRCH {
                Issue.record("No se pudo enviar SIGKILL al motor simulado \(pid): \(String(cString: strerror(causa)))")
            }
            if !Self.esperarParada(pid) {
                let motivo = "el motor simulado \(pid) sigue activo después de SIGKILL; se conserva su sandbox"
                Issue.record(Comment(rawValue: motivo))
                pidActivo = pid
            }
        }
        bloque.liberar()
        if let pidActivo { return "el motor simulado \(pidActivo) sigue activo; se conserva el sandbox" }
        do {
            try Self.limpiarSandbox(sandbox)
            return nil
        } catch {
            let motivo = "no se pudo limpiar el sandbox aislado de AjustesMotor: \(error)"
            Issue.record(Comment(rawValue: motivo))
            return motivo
        }
    }

    private static func esperarParada(_ pid: Int32) -> Bool {
        esperarMuerteDeProceso(pid)
    }

    private static func procesoExiste(_ pid: Int32) -> Bool {
        if kill(pid, 0) == 0 { return true }
        return errno != ESRCH
    }

    private static func retirarSandbox(_ sandbox: URL) {
        let gestor = FileManager.default
        guard gestor.fileExists(atPath: sandbox.path) else { return }
        do {
            try gestor.removeItem(at: sandbox)
        } catch {
            if gestor.fileExists(atPath: sandbox.path) {
                Issue.record("No se pudo retirar el entorno temporal de Ajustes: \(error)")
            }
        }
    }

    private static func limpiarSandbox(_ sandbox: URL) throws {
        guard FileManager.default.fileExists(atPath: sandbox.path) else { return }
        try quitarInmutable(en: sandbox)
        try FileManager.default.removeItem(at: sandbox)
    }

    static func limpiarSandboxConArchivoInmutable() throws -> Bool {
        guard let tmp = BloquePuertosSwift.raizTemporalPruebas else {
            throw ErrorBloquePuertosSwift(mensaje: "sin BRIDA_TMP para probar la limpieza de uchg")
        }
        let sandbox = URL(fileURLWithPath: tmp)
            .appendingPathComponent("pruebas-gestor/aislados/limpieza-uchg-\(getpid())-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        let archivo = sandbox.appendingPathComponent("marca.txt")
        try Data("prueba aislada".utf8).write(to: archivo)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: archivo.path)
        try Self.limpiarSandbox(sandbox)
        return !FileManager.default.fileExists(atPath: sandbox.path)
    }

    /// Retira las marcas de inmutabilidad de forma síncrona, fuera del flujo async de preparar().
    private static func quitarInmutable(en carpeta: URL) throws {
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: carpeta.path)
        guard let enumerador = FileManager.default.enumerator(atPath: carpeta.path) else {
            throw CocoaError(.fileReadNoPermission)
        }
        for case let relativo as String in enumerador {
            try FileManager.default.setAttributes([.immutable: false],
                                                  ofItemAtPath: carpeta.appendingPathComponent(relativo).path)
        }
    }

    private static func puertoLibre(base: Int) -> Int? {
        for puerto in base...(base + BloquePuertosSwift.tamanoBloque - 1) {
            let descriptor = socket(AF_INET, SOCK_STREAM, 0)
            guard descriptor >= 0 else { continue }
            defer { close(descriptor) }
            var direccion = sockaddr_in()
            direccion.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            direccion.sin_family = sa_family_t(AF_INET)
            direccion.sin_port = in_port_t(UInt16(puerto).bigEndian)
            direccion.sin_addr.s_addr = inet_addr("127.0.0.1")
            let libre = withUnsafePointer(to: &direccion) { puntero in
                puntero.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
                }
            }
            if libre { return puerto }
        }
        return nil
    }
}

@Suite("Capturas de la ficha MTPLX", .estadoCompartidoEnSerie)
struct CapturasMTPLXTests {
    @Test("ImageRenderer guarda salud degradada y datos ausentes en claro y oscuro",
          .enabled(if: ProcessInfo.processInfo.environment["MTPLX_CAPTURE_DIR"]?.isEmpty == false,
                   "MTPLX_CAPTURE_DIR debe señalar una carpeta de evidencias"))
    func fichaEnAmbosEsquemas() async throws {
        let destinoCapturas = try #require(ProcessInfo.processInfo.environment["MTPLX_CAPTURE_DIR"])

        let salud = #"{"estado":"degradado","motivo":"El drafter auxiliar no está instalado.","motor_nativo":true,"version_motor_nativo":"0.7.0","cobertura_rondas_pct":0.0,"modo_generacion":"MTP","drafter_activo":false,"motivo_drafter_no_disponible":"El drafter auxiliar no está instalado.","motivo_vuelta_atras":null}"#
        let json = fichaJSON(instancia: "mtplx-captura", activa: true, contexto: 32768,
                             versionActiva: "3.0.0", motor: "mtplx", saludMtplx: salud)
        let ficha = try decodifica(FichaServidorMotor.self, json)
        let saludCorrecta = #"{"estado":"correcto","motivo":null,"motor_nativo":true,"version_motor_nativo":"0.7.0","cobertura_rondas_pct":82.5,"modo_generacion":"MTP","drafter_activo":true,"motivo_drafter_no_disponible":null,"motivo_vuelta_atras":null}"#
        let fichaCorrecta = try decodifica(
            FichaServidorMotor.self,
            fichaJSON(instancia: "mtplx-captura-correcto", activa: true, contexto: 32768,
                      versionActiva: "3.0.1", motor: "mtplx", saludMtplx: saludCorrecta)
        )
        let saludVueltaAtras = #"{"estado":"degradado","motivo":"MTPLX rechazó la verificación del borrador especulativo compilado y volvió a la generación nativa.","motor_nativo":true,"version_motor_nativo":"0.7.0","cobertura_rondas_pct":0.0,"modo_generacion":"MTP","drafter_activo":true,"motivo_drafter_no_disponible":null,"motivo_vuelta_atras":"MTPLX rechazó la verificación del borrador especulativo compilado y volvió a la generación nativa."}"#
        let fichaVueltaAtras = try decodifica(
            FichaServidorMotor.self,
            fichaJSON(instancia: "mtplx-captura-vuelta-atras", activa: true, contexto: 32768,
                      versionActiva: "3.0.0", motor: "mtplx", saludMtplx: saludVueltaAtras)
        )
        await AlmacenIconoRaster.compartido.precargar(iconos: [.error, .aplicado], lados: [24])
        let raiz = URL(fileURLWithPath: destinoCapturas, isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)

        let tamanosHabituales = [(720, 500), (480, 560)]
        let variantes: [(nombre: String, salud: SaludMotorMTPLX?, ocupada: Bool,
                         alturaMinimaPixeles: Int, tamanos: [(Int, Int)])] = [
            ("degradado", ficha.saludMtplx, false, 500, tamanosHabituales),
            ("sin-datos", nil, true, 350, tamanosHabituales),
            ("correcto", fichaCorrecta.saludMtplx, false, 500, [(720, 500)]),
            ("vuelta-atras", fichaVueltaAtras.saludMtplx, false, 500, [(720, 500)]),
        ]
        let esquemas: [(ColorScheme, String)] = [(.light, "claro"), (.dark, "oscuro")]
        var imagenes: [Data] = []
        for variante in variantes {
            for (esquema, nombreEsquema) in esquemas {
                for (ancho, alto) in variante.tamanos {
                    let nombre = "salud-mtplx-\(variante.nombre)-\(nombreEsquema)-\(ancho).png"
                    let vista = PanelSaludMTPLX(salud: variante.salud, ocupada: variante.ocupada, consultar: {})
                        .padding(24)
                        .frame(width: CGFloat(ancho), alignment: .topLeading)
                        .background(Estilo.fondo)
                        .environment(\.colorScheme, esquema)
                        .environment(\.displayScale, 2)
                    let renderer = ImageRenderer(content: vista)
                    renderer.scale = 2
                    renderer.isOpaque = true
                    renderer.proposedSize = ProposedViewSize(width: CGFloat(ancho), height: nil)
                    let cgImage = try #require(renderer.cgImage, "ImageRenderer no produjo píxeles para \(nombre)")
                    let representacion = NSBitmapImageRep(cgImage: cgImage)
                    let png = try #require(representacion.representation(using: .png, properties: [:]))
                    try png.write(to: raiz.appendingPathComponent(nombre), options: .atomic)
                    #expect(cgImage.width == ancho * 2)
                    #expect(cgImage.height > variante.alturaMinimaPixeles && cgImage.height < alto * 2)
                    imagenes.append(png)
                }
            }
        }
        #expect(imagenes.count == 12)
        #expect(Set(imagenes).count == imagenes.count, "Cada estado, esquema y tamaño debe producir una imagen distinta")
    }
}

@Suite("Ficha de motor: vía real contra el CLI", .serialized, .estadoCompartidoEnSerie)
struct FichaMotorViaRealTests {
    @Test("La limpieza elimina un sandbox con un archivo uchg")
    func limpiezaSandboxInmutable() throws {
        #expect(try EntornoAjustesMotor.limpiarSandboxConArchivoInmutable(),
                "la carpeta con uchg debe borrarse tras retirar el indicador")
    }

    private struct FalloTrasArranque: Error {
        let pid: Int32
    }

    private func arrancarYFallar() async throws {
        var entorno = try await EntornoAjustesMotor.preparar()
        defer {
            if let error = entorno.limpiar() {
                Issue.record("no se pudo limpiar el entorno de ajustes: \(error)")
            }
        }

        do {
            defer { entorno.registrarPidSimulado() }
            let resultado = try await entorno.cliente.guardarAutoMotor(
                EntradaAutoMotor(instancia: "simulado",
                                 auto: AutoEntradaMotor(arranque: true, reinicio: true),
                                 aplicar: true))
            #expect(resultado.error == nil)
        }
        let ficha = try await entorno.cliente.fichaServidorMotor(instancia: "simulado")
        #expect(ficha.ficha?.activa == true, "el motor simulado debe arrancar antes del fallo inyectado")
        let pid = try #require(entorno.pidSimulado())
        entorno.registrarPidSimulado()
        try entorno.retirarMarcaPidSimulado()
        throw FalloTrasArranque(pid: pid)
    }

    @Test("el motor simulado se cierra al desenrollar la prueba por error")
    func limpiaMotorTrasFallo() async throws {
        var pid: Int32?
        do {
            try await arrancarYFallar()
            Issue.record("la prueba debía inyectar un error después de arrancar el motor")
        } catch let fallo as FalloTrasArranque {
            pid = fallo.pid
        }

        let pidCerrado = try #require(pid, "no se capturó el PID del motor simulado")
        #expect(!Self.procesoEstaActivo(pidCerrado), "el defer debe cerrar el PID antes de salir")
    }

    @Test("preparar libera el cerrojo si el bloque no tiene puertos libres")
    func prepararLiberaCerrojoAlFallarLaSonda() async throws {
        // Asignación determinista: la prueba no exige una base concreta, exige cualquier bloque
        // libre. Recorre un rango de candidatas (punto de partida aleatorio para que ejecuciones
        // paralelas no colisionen de forma sistemática) y toma la primera cuyo cerrojo se pueda
        // tomar y cuyos diez puertos estén libres, la misma comprobación que hace puertos_prueba
        // del backend. Un bloque tomado por otra suite se salta en vez de esperarse: un titular
        // puede conservarlo durante minutos y esperar solo alargaría la ejecución.
        let baseInicial = 31_000 + Int.random(in: 0..<1_500) * BloquePuertosSwift.tamanoBloque
        let bloque = try await BloquePuertosSwift.reservarLibre(desde: baseInicial, candidatos: 300)
        let base = bloque.base
        defer { bloque.liberar() }

        // Con el cerrojo tomado, se ocupan los diez puertos: mientras el cerrojo está tomado, ningún
        // proceso que respete el mecanismo puede llevarse el bloque, y estos sockets impiden que
        // otros ocupen los puertos. Un puerto en TIME_WAIT de una ejecución reciente se vuelve a
        // enlazar con SO_REUSEADDR: el socket sigue ocupándolo y la sonda de preparar (bind
        // estricto) lo encontrará en uso.
        var descriptores: [Int32] = []
        defer { descriptores.forEach { close($0) } }
        for puerto in base..<(base + BloquePuertosSwift.tamanoBloque) {
            guard let descriptor = BloquePuertosSwift.enlazarPuertoDePrueba(puerto) else {
                Issue.record("el puerto \(puerto) del bloque \(base)-\(base + BloquePuertosSwift.tamanoBloque - 1) no se pudo enlazar: un proceso fuera del mecanismo lo ocupa")
                return
            }
            descriptores.append(descriptor)
        }

        // Se suelta el cerrojo para que preparar pueda tomarlo, y el bloque queda sin puertos
        // libres: preparar debe informarlo y soltar el cerrojo antes de terminar.
        bloque.liberar()
        var mensaje: String?
        do {
            var entorno = try await EntornoAjustesMotor.preparar(baseBloque: base)
            if let error = entorno.limpiar() {
                Issue.record("limpieza inesperada: \(error)")
            }
        } catch {
            mensaje = String(describing: error)
        }
        #expect(mensaje?.contains("ninguno de los puertos \(base)-\(base + 9) está libre") == true,
                "fallo inesperado: \(mensaje ?? "ningún error")")

        // El cerrojo debe volver a quedar libre. Espera acotada: los puertos del bloque siguen
        // enlazados hasta el final de la prueba, así que ningún proceso que compruebe los puertos
        // (puertos_prueba) puede conservarlo; una retención más allá del plazo indica un
        // descriptor fugado de preparar o un proceso externo que ignoró el mecanismo.
        do {
            let bloqueDevuelto = try await BloquePuertosSwift.reservar(base: base, esperaSegundos: 5)
            bloqueDevuelto.liberar()
        } catch {
            Issue.record("el cerrojo del bloque \(base)-\(base + 9) no volvió a quedar libre en 5 s: preparar podría haber fugado el descriptor o un proceso externo lo tomó (\(error))")
        }
    }

    @Test("Guardar topes y conmutar versión llega al proceso y sobrevive a una lectura nueva",
          .disabled(if: ProcessInfo.processInfo.environment["FUSION_CONTROL"] != nil,
                    "fusión en curso: la vía real se ejecuta tras promover el backend"))
    func guardarConmutarYVigilar() async throws {
        var entorno = try await EntornoAjustesMotor.preparar()
        defer {
            if let error = entorno.limpiar() {
                Issue.record("no se pudo limpiar el entorno de ajustes: \(error)")
            }
        }

        let cliente = entorno.cliente
        let inicial = try await cliente.fichaServidorMotor(instancia: "simulado")
        let ficha = try #require(inicial.ficha)
        #expect(inicial.error == nil)
        #expect(ficha.versiones.map(\.id) == ["1.7.2", "1.8.0"])
        #expect(ficha.activa == false)
        #expect(ficha.ajustes.contexto == 0)

        let guardado = try await cliente.guardarAjustesMotor(
            EntradaGuardarAjustesMotor(instancia: "simulado",
                                       ajustes: AjustesMotorServidor(contexto: 16384, paralelismo: 2,
                                                                     puerto: entorno.puerto, ttlS: 600),
                                       auto: AutoEntradaMotor(arranque: false)))
        #expect(guardado.error == nil, "\(String(describing: guardado.error))")

        let conmutado = try await cliente.prepararConmutarVersion(instancia: "simulado", version: "1.7.2")
        let preparacion = try #require(conmutado.preparacion)
        let confirmado = try await cliente.confirmarConmutarVersion(
            EntradaConmutarVersion(instancia: "simulado", destino: "1.7.2",
                                   huella: preparacion.huella, forzar: false))
        #expect(confirmado.error == nil)
        #expect(confirmado.resultado?.versionActiva == "1.7.2")

        do {
            defer { entorno.registrarPidSimulado() }
            let auto = try await cliente.guardarAutoMotor(
                EntradaAutoMotor(instancia: "simulado", auto: AutoEntradaMotor(arranque: true, reinicio: true),
                                 aplicar: true))
            #expect(auto.error == nil)
            #expect(auto.aplicado == true)
        }

        let enMarcha = try await cliente.fichaServidorMotor(instancia: "simulado")
        let fichaEnMarcha = try #require(enMarcha.ficha)
        #expect(fichaEnMarcha.activa, "log del motor simulado: \(entorno.diagnosticoLog)")
        #expect(fichaEnMarcha.versionActiva == "1.7.2")
        #expect(fichaEnMarcha.efectivo?.contexto == 16384)
        #expect(fichaEnMarcha.efectivo?.paralelismo == 2)
        #expect(fichaEnMarcha.efectivo?.ttlS == 600)

        let estado = try await cliente.estadoServidoresMotor()
        #expect(estado.instancias?.first?.version == "1.7.2", "el proceso sirve la versión conmutada")

        // El motor se cae: el vigilante lo vuelve a arrancar (autoarranque).
        let pid = try #require(entorno.pidSimulado())
        entorno.registrarPidSimulado()
        kill(pid, SIGKILL)
        for _ in 0..<40 {
            if try await cliente.fichaServidorMotor(instancia: "simulado").ficha?.activa == false { break }
            try await Task.sleep(for: .milliseconds(150))
        }
        do {
            defer { entorno.registrarPidSimulado() }
            let vigilia = try await cliente.vigilarServidoresMotor()
            #expect(vigilia.error == nil)
            #expect(vigilia.instancias?.first(where: { $0.instancia == "simulado" })?.reiniciado == true)
        }

        let logs = try await cliente.logsServidorMotor(instancia: "simulado", lineas: 120)
        #expect(logs.estado == "ok")
        #expect(logs.lineas.contains { $0.contains("versión activa: 1.7.2") })

        // Una instancia nueva del runner (como la app reabierta) lee lo mismo: el estado sobrevive.
        let otra = entorno.cliente
        let reabierta = try await otra.fichaServidorMotor(instancia: "simulado")
        #expect(reabierta.ficha?.versionActiva == "1.7.2")
        #expect(reabierta.ficha?.ajustes.contexto == 16384)
        #expect(reabierta.ficha?.auto.arranque == true)

        let apagado = try await otra.guardarAutoMotor(
            EntradaAutoMotor(instancia: "simulado", auto: AutoEntradaMotor(arranque: false, reinicio: false),
                             aplicar: true))
        #expect(apagado.error == nil)
        let parado = try await otra.fichaServidorMotor(instancia: "simulado")
        #expect(parado.ficha?.activa == false)
    }

    private static func procesoEstaActivo(_ pid: Int32) -> Bool {
        if kill(pid, 0) == 0 { return true }
        return errno != ESRCH
    }
}

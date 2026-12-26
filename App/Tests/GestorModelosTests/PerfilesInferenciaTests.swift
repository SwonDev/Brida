//
//  PerfilesInferenciaTests.swift — contrato y allowlist de los perfiles de inferencia
//
//  Los dobles del ejecutor comprueban que la interfaz no puede enviar órdenes
//  arbitrarias ni campos libres: el perfil viaja como tipo cerrado por stdin.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Perfiles de inferencia", .estadoDePruebaPropio)
struct PerfilesInferenciaTests {
    private let listado = """
    {"version_contrato":1,"estado":"ok","error":null,
     "limites":{"omlx":{"temperatura":{"min":0,"max":2},"top_p":{"min":0.01,"max":1},
       "top_k":{"min":0,"max":512},"repeticion":{"min":1,"max":2},
       "contexto":{"min":512,"max":1048576},"max_tokens":{"min":1,"max":65536},
       "admite_top_k":false,"admite_repeticion":true}},
     "presets":[{"nombre":"preciso","detalle":"Determinista"}],
     "perfiles":[{"id":"modelo-g2","nombre":"Modelo G2","motor":"omlx","modalidad":"texto",
       "perfil":{"temperatura":0.2,"top_p":0.9,"top_k":0,"repeticion":1.05,
       "contexto":65536,"max_tokens":4096,"sistema":"","plantilla":"",
       "origen_plantilla":"motor","origen":"recomendado","origen_contexto":"medido",
       "motor":"omlx","contexto_modelo":65536},"personalizado":false,"activo":true}]}
    """

    @Test("El listado conserva rangos, presets y procedencia del contexto medido")
    func contratoListado() throws {
        let respuesta = try JSONDecoder().decode(RespuestaPerfilesBrida.self, from: Data(listado.utf8))
        #expect(respuesta.estado == "ok")
        #expect(respuesta.perfiles.count == 1)
        #expect(respuesta.perfiles[0].perfil.contexto == 65536)
        #expect(respuesta.perfiles[0].perfil.origenContexto == "medido")
        #expect(respuesta.perfiles[0].perfil.claveOrigen == "recomendado")
        let limites = try #require(respuesta.limites["omlx"])
        #expect(limites.admiteTopK == false)
        #expect(limites.contexto.max == 1_048_576)
        #expect(respuesta.presets.map(\.nombre) == ["preciso"])
    }

    @Test("La allowlist acepta las seis formas y rechaza variantes")
    func allowlist() {
        #expect(OrdenBackend(argv: ["perfiles", "--json"]) == .perfiles)
        #expect(OrdenBackend(argv: ["perfiles", "parametros", "--json-stdin"]) == .perfilesParametros)
        #expect(OrdenBackend(argv: ["perfiles", "guardar", "--json-stdin"]) == .perfilesGuardar)
        #expect(OrdenBackend(argv: ["perfiles", "preset", "--json-stdin"]) == .perfilesPreset)
        #expect(OrdenBackend(argv: ["perfiles", "activar", "--json-stdin"]) == .perfilesActivar)
        #expect(OrdenBackend(argv: ["perfiles", "restablecer", "--json-stdin"]) == .perfilesRestablecer)
        #expect(OrdenBackend(argv: ["perfiles", "borrar", "--json-stdin"]) == nil)
        #expect(OrdenBackend(argv: ["perfiles", "--json", "--forzar"]) == nil)
    }

    @Test("La solicitud de chat aplana el perfil activo con TODOS sus campos")
    func perfilEnLaSolicitudDeChat() throws {
        let perfil = ParametrosChatPerfil(modelo: "modelo-g2", motor: "omlx",
                                          temperatura: 0.1, topP: 0.8,
                                          minP: 0.05, semilla: 42, presencia: 0.2, frecuencia: -0.1,
                                          maxTokens: 2_048, sistema: "Responde breve.", plantilla: "")
        let solicitud = SolicitudChatVLM(mensajes: [MensajeSolicitudVLM(rol: .usuario, texto: "hola")],
                                         razonamiento: .off, perfil: perfil)
        let datos = try JSONEncoder().encode(CuerpoSolicitudFlujoVLM(solicitud))
        let objeto = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
        // El contrato roto enviaba un objeto `perfil` anidado que el ejecutor rechazaba.
        #expect(objeto["perfil"] == nil)
        #expect(objeto["temperatura"] as? Double == 0.1)
        #expect(objeto["max_tokens"] as? Int == 2_048)
        #expect(objeto["top_p"] as? Double == 0.8)
        #expect(objeto["min_p"] as? Double == 0.05)
        #expect(objeto["semilla"] as? Int == 42)
        #expect(objeto["presencia"] as? Double == 0.2)
        #expect(objeto["frecuencia"] as? Double == -0.1)
        #expect(objeto["sistema"] as? String == "Responde breve.")
    }

    @Test("Las seis órdenes de perfiles admiten stdin acotado con versión de contrato")
    func stdinDeLasOrdenes() {
        for orden in [OrdenBackend.perfilesParametros, .perfilesGuardar, .perfilesPreset,
                      .perfilesActivar, .perfilesRestablecer] {
            #expect(orden.usaStdinJSON)
            #expect(orden.limiteStdin == 64 * 1024)
            #expect(!orden.stdinSinVersionContrato)
        }
        #expect(!OrdenBackend.perfiles.usaStdinJSON)
    }

    @Test("Guardar viaja por stdin con claves cerradas y devuelve el perfil validado")
    func guardar() async throws {
        let registro = Registro()
        let cliente = BackendCliente(ejecutor: EjecutorRegistro(registro: registro) { orden in
            let cuerpo = """
            {"version_contrato":1,"estado":"ok","error":null,
             "perfil":{"temperatura":0.1,"top_p":0.8,"top_k":0,"repeticion":1.0,
             "contexto":32768,"max_tokens":2048,"sistema":"Responde en español.",
             "plantilla":"","origen_plantilla":"motor","origen":"manual",
             "origen_contexto":"recomendado","motor":"omlx","contexto_modelo":65536}}
            """
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(cuerpo.utf8))
        })
        let perfil = PerfilInferenciaBrida(temperatura: 0.1, topP: 0.8, contexto: 32_768,
                                           maxTokens: 2_048, sistema: "Responde en español.",
                                           motor: "omlx", contextoModelo: 65_536)
        let guardado = try await cliente.guardarPerfil(id: "modelo-g2", perfil: perfil)
        #expect(guardado.sistema == "Responde en español.")
        let snapshot = registro.snapshot()
        #expect(snapshot.ordenes == [.perfilesGuardar])
        let enviado = try #require(snapshot.stdin.first)
        let objeto = try #require(try JSONSerialization.jsonObject(with: enviado) as? [String: Any])
        #expect(Set(objeto.keys) == Set(["version_contrato", "id", "perfil"]))
        #expect(objeto["version_contrato"] as? Int == 1)
        let perfilEnviado = try #require(objeto["perfil"] as? [String: Any])
        #expect(Set(perfilEnviado.keys).isSubset(of: Set([
            "temperatura", "top_p", "top_k", "repeticion", "contexto", "max_tokens",
            "sistema", "plantilla", "origen_plantilla", "origen", "origen_contexto",
            "motor", "contexto_modelo", "min_p", "semilla", "presencia", "frecuencia",
        ])))
    }

    @Test("Se dice de quién son los valores: del autor solo si son los suyos, y si no constan se dice")
    @MainActor
    func deQuienSonLosValores() throws {
        func fila(_ temperatura: Double, origen: String = "recomendado", autor: String?) throws -> FilaPerfilInferencia {
            FilaPerfilInferencia(
                id: "m", nombre: "Modelo", motor: "omlx", modalidad: "texto",
                perfil: PerfilInferenciaBrida(temperatura: temperatura, origen: origen), personalizado: false, activo: false,
                autor: try autor.map { try JSONDecoder().decode(MuestreoAutor.self, from: Data($0.utf8)) })
        }
        let deBrida = try fila(0.2, autor: #"{"temperatura":1.0}"#)
        #expect(PresentacionPerfiles.deQuien(deBrida) == "De Brida")
        #expect(PresentacionPerfiles.delAutor(deBrida.autor) == "Temperatura 1")
        #expect(PresentacionPerfiles.deQuien(try fila(1, autor: #"{"temperatura":1.0}"#)) == "De su autor")
        #expect(PresentacionPerfiles.deQuien(try fila(1, autor: #"{"temperatura":1.0,"top_k":64}"#)) == "De Brida", "no se envía su top-k")
        let sinDato = try fila(0.2, autor: nil)
        #expect(PresentacionPerfiles.deQuien(sinDato) == "De Brida")
        #expect(PresentacionPerfiles.delAutor(sinDato.autor).hasPrefix("Sin dato"))
        #expect(PresentacionPerfiles.deQuien(try fila(0.7, origen: "manual", autor: nil)) == "Tuyos")
        #expect(deBrida.restablecida(con: PerfilInferenciaBrida()).autor == deBrida.autor)
    }

    @Test("La ficha dice de dónde salen los valores recomendados del autor")
    @MainActor
    func fuenteDelMuestreoDelAutor() throws {
        let conFuente = try JSONDecoder().decode(FilaPerfilInferencia.self, from: Data(#"""
        {"id":"m","nombre":"Modelo","motor":"llama.cpp","modalidad":"texto",
         "perfil":{"temperatura":0.7,"top_p":0.8,"contexto":32768,"max_tokens":2048},
         "personalizado":false,"activo":false,
         "autor":{"temperatura":0.7,"top_p":0.8},"autor_fuente":"gguf"}
        """#.utf8))
        #expect(conFuente.autorFuente == "gguf")
        #expect(PresentacionPerfiles.fuenteAutor(conFuente.autorFuente)
                == TextosZona02b.texto("zona02b.perfiles.fuente.gguf"))
        #expect(PresentacionPerfiles.fuenteAutor("generation_config")
                == TextosZona02b.texto("zona02b.perfiles.fuente.generation-config"))
        #expect(PresentacionPerfiles.fuenteAutor("ficha")
                == TextosZona02b.texto("zona02b.perfiles.fuente.ficha"))
        #expect(PresentacionPerfiles.fuenteAutor("inventada") == nil)
        #expect(PresentacionPerfiles.fuenteAutor(nil) == nil)
        let sinFuente = try JSONDecoder().decode(FilaPerfilInferencia.self, from: Data(#"""
        {"id":"m","nombre":"Modelo","motor":"llama.cpp","modalidad":"texto",
         "perfil":{"temperatura":0.7},"personalizado":false,"activo":false}
        """#.utf8))
        #expect(sinFuente.autorFuente == nil)
        #expect(conFuente.restablecida(con: PerfilInferenciaBrida()).autorFuente == "gguf")
    }

    @Test("«Restablecer» limpia personalizado y activo como el backend")
    func restablecerLimpiaPersonalizadoYActivo() {
        let original = FilaPerfilInferencia(
            id: "m", nombre: "Modelo", motor: "omlx", modalidad: "texto",
            perfil: PerfilInferenciaBrida(temperatura: 0.85, origen: "preset:creativo"),
            personalizado: true, activo: true)
        let defecto = PerfilInferenciaBrida()
        let fila = original.restablecida(con: defecto)
        #expect(fila.perfil.temperatura == defecto.temperatura)
        #expect(fila.perfil.origen == "recomendado")
        #expect(fila.personalizado == false)
        #expect(fila.activo == false)
        #expect(fila.id == original.id)
    }

    @Test("El listado y los límites aceptan los cuatro campos nuevos")
    func camposNuevosEnElContrato() throws {
        let completo = """
        {"temperatura":0.2,"top_p":0.9,"top_k":0,"repeticion":1.05,"min_p":0.05,
         "semilla":42,"presencia":0.2,"frecuencia":-0.1,"contexto":32768,
         "max_tokens":2048,"sistema":"","plantilla":"","origen_plantilla":"motor",
         "origen":"recomendado","origen_contexto":"medido","motor":"omlx",
         "contexto_modelo":32768}
        """
        let perfil = try JSONDecoder().decode(PerfilInferenciaBrida.self, from: Data(completo.utf8))
        #expect(perfil.minP == 0.05)
        #expect(perfil.semilla == 42)
        #expect(perfil.presencia == 0.2)
        #expect(perfil.frecuencia == -0.1)
        let limites = try JSONDecoder().decode(LimitesMotorPerfil.self, from: Data(#"""
        {"temperatura":{"min":0,"max":2},"top_p":{"min":0.01,"max":1},
         "top_k":{"min":0,"max":512},"repeticion":{"min":1,"max":2},
         "min_p":{"min":0,"max":1},"semilla":{"min":-1,"max":2147483647},
         "presencia":{"min":-2,"max":2},"frecuencia":{"min":-2,"max":2},
         "contexto":{"min":512,"max":1048576},"max_tokens":{"min":1,"max":65536},
         "admite_top_k":false,"admite_repeticion":true,"admite_min_p":true,
         "admite_semilla":true,"admite_penalizaciones":true}
        """#.utf8))
        #expect(limites.admiteMinP == true)
        #expect(limites.admiteSemilla == true)
        #expect(limites.admitePenalizaciones == true)
        #expect(limites.minP.max == 1)
        #expect(limites.semilla.min == -1)
    }

    @Test("Un rechazo por rango se convierte en error con el campo")
    func rangoRechazado() async throws {
        let cliente = BackendCliente(ejecutor: EjecutorRegistro(registro: Registro()) { orden in
            let cuerpo = """
            {"version_contrato":1,"estado":"error","error":{"codigo":"rango","campo":"temperatura",
             "mensaje":"«temperatura» debe estar entre 0 y 2 para este motor."},"perfil":null}
            """
            return RespuestaRunner(orden: orden, codigoSalida: 1, datos: Data(cuerpo.utf8))
        })
        do {
            _ = try await cliente.guardarPerfil(id: "m", perfil: PerfilInferenciaBrida())
            Issue.record("El backend rechazó el perfil y el cliente debió fallar")
        } catch let ErrorBackend.fallo(codigo, mensaje) {
            #expect(codigo == "rango")
            #expect(mensaje.contains("temperatura"))
        }
    }
}

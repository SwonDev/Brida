//
//  EstudioTextoAlmacenTests.swift — estado del Estudio de Texto con ejecutor falso
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Estudio Texto — almacén", .serialized, .estadoDePruebaPropio)
@MainActor
struct EstudioTextoAlmacenTests {
    private func crear(_ ejecutor: EjecutorTextoEstudioFalso) -> AlmacenTextoEstudio {
        AlmacenTextoEstudio(cliente: BackendCliente(ejecutor: ejecutor))
    }

    @Test("cargar deja los modelos, las reglas y el modelo ocioso elegido")
    func cargarEstado() async throws {
        let ejecutor = EjecutorTextoEstudioFalso(datos: RespuestasTextoFixture.estado)
        let almacen = crear(ejecutor)
        await almacen.cargar()
        #expect(almacen.carga == .listo)
        #expect(almacen.modelos.count == 2)
        #expect(almacen.modeloId == "qwen3-8b-4bit")
        #expect(almacen.rangoTemperatura == 0...2)
        #expect(almacen.pasoTemperatura == 0.1)
        #expect(almacen.pasoTopP == 0.05)
        #expect(almacen.rangoMaxTokens == 1...4096)
        #expect(almacen.motivoBloqueoTexto == "Escribe lo que quieres.")
        almacen.prompt = "Hola"
        #expect(almacen.motivoBloqueoTexto == nil)
    }

    @Test("Sin modelos explica el bloqueo; con el modelo apagado u ocupado se puede generar")
    func bloqueosDeModelo() async throws {
        let sinModelos = crear(EjecutorTextoEstudioFalso(datos: """
            {"version_contrato":1,"accion":"estado","estado":"ok","modelos":[],"parametros":null}
            """))
        await sinModelos.cargar()
        #expect(sinModelos.motivoBloqueoTexto?.contains("Falta un modelo") == true)

        for (cargado, enVuelo) in [(false, 0), (true, 2)] {
            let almacen = crear(EjecutorTextoEstudioFalso(datos: Self.uno(cargado: cargado, enVuelo: enVuelo)))
            await almacen.cargar()
            #expect(almacen.modeloId == "llama-3.1-8b-q4")
            almacen.prompt = "Hola"
            #expect(almacen.motivoBloqueoTexto == nil)
        }
    }

    private static func uno(cargado: Bool, enVuelo: Int = 0, accion: String = "estado") -> String {
        """
        {"version_contrato":1,"accion":"\(accion)","estado":"ok","modelos":[
          {"ident":"llama-3.1-8b-q4","nombre":"Llama 3.1 8B Q4","motor":"llamacpp","motores":["llamacpp"],"puerto":8081,
           "cargado":\(cargado),"en_vuelo":\(enVuelo),"instalado":true,"vision":false,"contexto":8192,"pesos_gib":4.9}],
         "parametros":null}
        """
    }

    @Test("Generar con el modelo apagado lo enciende, lo dice y escribe")
    func generarEnciendeElModelo() async throws {
        let ejecutor = EjecutorTextoEstudioFalso(datos: Self.uno(cargado: false))
        let almacen = crear(ejecutor)
        await almacen.cargar()
        almacen.prompt = "Hola"
        var fases: [String] = []
        ejecutor.alEjecutar = { [weak almacen] entrada in
            let accion = (try? JSONSerialization.jsonObject(with: entrada) as? [String: Any])?["accion"] as? String
            fases.append(almacen?.textoFase ?? "")
            return accion == "encender" ? Self.uno(cargado: true, accion: "encender") : RespuestasTextoFixture.generado
        }
        await almacen.generar()
        #expect(fases.count == 2)
        #expect(fases.first?.hasPrefix("Encendiendo Llama") == true)
        #expect(fases.last == "Escribiendo…")
        #expect(almacen.texto == "Hola desde local")
        #expect(almacen.error == nil && almacen.encendiendo == nil && !almacen.generando)
    }

    @Test("Si no se puede encender, se dice la causa y no se pide el texto")
    func encenderFalla() async throws {
        let ejecutor = EjecutorTextoEstudioFalso(datos: Self.uno(cargado: false))
        let almacen = crear(ejecutor)
        await almacen.cargar()
        almacen.prompt = "Hola"
        let antes = ejecutor.entradas.count
        ejecutor.responder(codigo: 1, datos: """
            {"version_contrato":1,"accion":"encender","estado":"error","modelos":[],
             "error":{"codigo":"sin-modelo","mensaje":"No cabe junto a otro modelo."}}
            """)
        await almacen.generar()
        #expect(ejecutor.entradas.count == antes + 1)
        #expect(almacen.error?.mensaje == "No cabe junto a otro modelo.")
        #expect(!almacen.generando && almacen.encendiendo == nil)
    }

    @Test("un fallo de lectura deja el error y permite reintentar")
    func falloDeCarga() async throws {
        let ejecutor = EjecutorTextoEstudioFalso(datos: "no es json")
        let almacen = crear(ejecutor)
        await almacen.cargar()
        guard case .error(let causa) = almacen.carga else {
            Issue.record("La carga debía quedar en error")
            return
        }
        #expect(!causa.isEmpty)
        #expect(almacen.motivoBloqueoTexto == "Brida no pudo ver qué modelos de texto tienes. Vuelve a intentarlo.")
        ejecutor.responder(datos: RespuestasTextoFixture.estado)
        await almacen.cargar(forzar: true)
        #expect(almacen.carga == .listo)
        #expect(almacen.modelos.count == 2)
    }

    @Test("generar guarda el texto, el modelo usado y las métricas")
    func generarTexto() async throws {
        let ejecutor = EjecutorTextoEstudioFalso(datos: RespuestasTextoFixture.estado)
        let almacen = crear(ejecutor)
        await almacen.cargar()
        almacen.prompt = "Hola"
        ejecutor.responder(datos: RespuestasTextoFixture.generado)
        await almacen.generar()
        #expect(almacen.generando == false)
        #expect(almacen.texto == "Hola desde local")
        #expect(almacen.modeloUsado?.ident == "qwen3-8b-4bit")
        #expect(almacen.modeloUsado?.motor == "mlx-serve")
        #expect(almacen.metricas?.palabras == 3)
        #expect(almacen.metricas?.tokensSalida == 4)
        #expect(almacen.error == nil)
        #expect(almacen.errorEnvio == nil)
        let enviado = try #require(ejecutor.entradas.last)
        let objeto = try #require(JSONSerialization.jsonObject(with: enviado) as? [String: Any])
        #expect(objeto["accion"] as? String == "generar")
        #expect(objeto["modelo"] as? String == "qwen3-8b-4bit")
    }

    @Test("un error del contrato conserva su código y no borra lo que ya había")
    func errorDelContrato() async throws {
        let ejecutor = EjecutorTextoEstudioFalso(datos: RespuestasTextoFixture.estado)
        let almacen = crear(ejecutor)
        await almacen.cargar()
        almacen.prompt = "Hola"
        almacen.texto = "Resultado anterior"
        ejecutor.responder(codigo: 1, datos: RespuestasTextoFixture.ocupado)
        await almacen.generar()
        #expect(almacen.texto == "Resultado anterior")
        #expect(almacen.modeloUsado == nil)
        #expect(almacen.metricas == nil)
        #expect(almacen.error?.codigo == "ocupado")
        #expect(almacen.error?.mensaje == "El modelo está respondiendo ahora mismo.")
        #expect(almacen.errorEnvio == nil)
    }

    @Test("una salida vacía se convierte en error de motor")
    func salidaVaciaEsError() async throws {
        let ejecutor = EjecutorTextoEstudioFalso(datos: RespuestasTextoFixture.estado)
        let almacen = crear(ejecutor)
        await almacen.cargar()
        almacen.prompt = "Hola"
        ejecutor.responder(datos: RespuestasTextoFixture.textoVacio)
        await almacen.generar()
        #expect(almacen.texto == nil)
        #expect(almacen.error?.codigo == "motor")
    }

    @Test("un fallo del ejecutor se expone como error de envío legible")
    func falloDelEjecutor() async throws {
        let ejecutor = EjecutorTextoEstudioFalso(datos: RespuestasTextoFixture.estado)
        let almacen = crear(ejecutor)
        await almacen.cargar()
        almacen.prompt = "Hola"
        ejecutor.responder(fallo: ErrorBackend.fallo(codigo: "x", mensaje: "Sin conexión con el servicio."))
        await almacen.generar()
        #expect(almacen.texto == nil)
        #expect(almacen.error == nil)
        #expect(almacen.errorEnvio?.contains("Sin conexión") == true)
    }

    @Test("con el bloqueo activo no se llama al servicio de texto")
    func bloqueoNoLlama() async throws {
        let ejecutor = EjecutorTextoEstudioFalso(datos: RespuestasTextoFixture.estado)
        let almacen = crear(ejecutor)
        await almacen.cargar()
        let antes = ejecutor.ordenes.count
        almacen.prompt = "   "
        await almacen.generar()
        #expect(ejecutor.ordenes.count == antes)
        #expect(almacen.texto == nil)
        #expect(almacen.error == nil)
        #expect(almacen.motivoBloqueoTexto == "Escribe lo que quieres.")
    }

    @Test("el contrato de error con código sin-modelo se conserva hasta la vista")
    func errorSinModelo() async throws {
        let ejecutor = EjecutorTextoEstudioFalso(datos: RespuestasTextoFixture.estado)
        let almacen = crear(ejecutor)
        await almacen.cargar()
        almacen.prompt = "Hola"
        ejecutor.responder(codigo: 1, datos: RespuestasTextoFixture.sinModelo)
        await almacen.generar()
        #expect(almacen.error?.codigo == "sin-modelo")
        #expect(almacen.texto == nil)
    }
}

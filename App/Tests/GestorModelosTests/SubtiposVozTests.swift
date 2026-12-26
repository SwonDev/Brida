//
//  SubtiposVozTests.swift — subtipos de voz y métrica de conversación
//
//  Fixture real del inventario de voz; canal y servicio simulados, sin red,
//  sin micrófono y sin modelos.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Subtipos de voz", .estadoDePruebaPropio)
struct SubtiposVozTests {
    private func recursos() throws -> RespuestaRecursosVoz {
        try Fixture.decodificar(RespuestaRecursosVoz.self, "recursos_voz_real")
    }

    @Test("Los cinco subtipos tienen estado, acción y métrica propios")
    func resumenCompleto() throws {
        let estados = PlanVoz.resumenSubtipos(try recursos(), metricasPorModo: [:])
        #expect(estados.count == 5)
        #expect(Set(estados.map(\.subtipo)) == Set(SubtipoVoz.allCases))
        for estado in estados {
            #expect(!estado.accion.isEmpty)
            #expect(!estado.metrica.isEmpty)
        }
    }

    @Test("Un subtipo sin plantilla queda no disponible con su causa")
    func subtipoSinPlantilla() throws {
        var objeto = try Fixture.objeto("recursos_voz_real")
        var plantillas = try #require(objeto["plantillas"] as? [[String: Any]])
        plantillas.removeAll { ($0["modo"] as? String) == "conversion" }
        objeto["plantillas"] = plantillas
        let r = try JSONDecoder().decode(RespuestaRecursosVoz.self, from: Fixture.datos(objeto))
        let estados = PlanVoz.resumenSubtipos(r, metricasPorModo: [:])
        let conversion = try #require(estados.first { $0.subtipo == .conversion })
        #expect(!conversion.disponible)
        #expect(conversion.motivo?.contains("no publica una plantilla") == true)
        #expect(conversion.metrica == "sin dato")
    }

    @Test("Un motor no instalado deshabilita el subtipo y lo explica")
    func motorNoInstalado() throws {
        var objeto = try Fixture.objeto("recursos_voz_real")
        var motores = try #require(objeto["motores"] as? [String: Any])
        motores["seed-vc"] = ["instalado": false, "version": NSNull()]
        objeto["motores"] = motores
        let r = try JSONDecoder().decode(RespuestaRecursosVoz.self, from: Fixture.datos(objeto))
        let estados = PlanVoz.resumenSubtipos(r, metricasPorModo: [:])
        let conversion = try #require(estados.first { $0.subtipo == .conversion })
        #expect(!conversion.disponible)
        #expect(conversion.motivo?.contains("no está instalado") == true)
    }

    @Test("La métrica del subtipo sale del último trabajo de su modo, con «sin dato» por campo")
    func metricaPorSubtipo() throws {
        let metricas = MetricasVoz(duracionAudioS: 1.5, factorTiempoReal: 9.6,
                                   muestreoHz: 24_000, memoriaPicoGib: 2.2, duracionS: 0.9)
        let estados = PlanVoz.resumenSubtipos(
            try recursos(), metricasPorModo: ["tts": metricas], locale: Locale(identifier: "es")
        )
        let tts = try #require(estados.first { $0.subtipo == .tts })
        #expect(tts.metrica.contains("1,5 s"))
        #expect(tts.metrica.contains("9,6×"))
        #expect(tts.metrica.contains("24 kHz"))
        let vacia = PlanVoz.describirMetricaVoz(
            MetricasVoz(duracionAudioS: nil, factorTiempoReal: nil, muestreoHz: nil,
                        memoriaPicoGib: nil, duracionS: nil))
        #expect(vacia == "sin dato")
    }

    @Test("El tiempo real se anuncia con su acción, no como generación por lotes")
    func tiempoReal() throws {
        let estados = PlanVoz.resumenSubtipos(try recursos(), metricasPorModo: [:])
        let realtime = try #require(estados.first { $0.subtipo == .tiempoReal })
        #expect(realtime.disponible)
        #expect(realtime.accion.contains("Iniciar"))
        #expect(realtime.metrica.contains("sin dato"))
        #expect(!SubtipoVoz.tiempoReal.esPorLote)
        #expect(SubtipoVoz.tts.esPorLote)
    }

    @Test("La métrica de conversación se calcula solo con latencias reales")
    func metricaConversacion() {
        #expect(MetricasConversacionVoz.resumen(latenciasMs: []) == nil)
        #expect(MetricasConversacionVoz.texto(latenciasMs: []) == "Latencia de conversación: sin dato")
        let resumen = MetricasConversacionVoz.resumen(latenciasMs: [120, 380, 250])
        #expect(resumen?.muestras == 3)
        #expect(resumen?.media == 250)
        #expect(resumen?.peor == 380)
        let texto = MetricasConversacionVoz.texto(latenciasMs: [120, 380, 250])
        #expect(texto.contains("250 ms"))
        #expect(texto.contains("380 ms"))
        #expect(texto.contains("3 turnos"))
        // Valores inválidos no fabrican una cifra.
        #expect(MetricasConversacionVoz.resumen(latenciasMs: [-1, .infinity]) == nil)
    }

    @Test("Cada subtipo conserva su modo del contrato `generar`")
    func modosDelContrato() {
        #expect(SubtipoVoz.tts.modoContrato == "tts")
        #expect(SubtipoVoz.sttStream.modoContrato == "stt")
        #expect(SubtipoVoz.tiempoReal.modoContrato == "realtime")
        #expect(SubtipoVoz.clonacion.modoContrato == "clonacion")
        #expect(SubtipoVoz.conversion.modoContrato == "conversion")
    }

    // MARK: Audio local y efímero

    @Test("La entrada de voz es efímera por defecto y permanente con «guardar siempre»")
    func entradaEfimera() throws {
        let r = try recursos()
        let plantilla = try #require(r.plantilla("qwen3tts-tts@v1"))
        let modelo = RecursoVoz(
            id: "hf:kokoro@rev", motor: "mlx-audio", nombre: "Kokoro", archivo: nil,
            bytes: 1_000, sha256: nil, revision: "rev", familia: "qwen3_tts_custom",
            plantillas: ["qwen3tts-tts@v1"], voces: ["serena"], idiomas: ["spanish"],
            verificado: true)
        let parametros = PlanVoz.inicial(plantilla: plantilla, modelo: modelo)
        let efimera = try #require(PlanVoz.entrada(
            plantilla: plantilla, modelo: modelo, prompt: "Hola", parametros: parametros,
            archivos: [], textoReferencia: nil, instrucciones: nil, consentimiento: nil,
            efimero: true))
        #expect(efimera.efimero)
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(efimera)) as? [String: Any])
        #expect(json["efimero"] as? Bool == true)
        let permanente = try #require(PlanVoz.entrada(
            plantilla: plantilla, modelo: modelo, prompt: "Hola", parametros: parametros,
            archivos: [], textoReferencia: nil, instrucciones: nil, consentimiento: nil,
            efimero: false))
        #expect(!permanente.efimero)
    }

    @Test("Guardar y descartar la salida de voz son acciones firmadas y solo con huella")
    @MainActor
    func guardarVozFirmado() {
        // La compuerta de la vista exige trabajo terminado, efímero y con huella.
        #expect(GeneracionEfimeraEdicion.permiteGestion(
            efimero: true, guardada: false, descartada: false, terminada: true,
            salidaDisponible: true, huella: "sha256:voz"))
        #expect(!GeneracionEfimeraEdicion.permiteGestion(
            efimero: true, guardada: false, descartada: false, terminada: true,
            salidaDisponible: true, huella: nil))
        #expect(AccionGeneracionEfimera.guardar.verboFirmable == "generar.guardar")
        #expect(AccionGeneracionEfimera.descartar.verboFirmable == "generar.descartar")
        #expect(OrdenBackend.generarGuardar.argumentos == ["generar", "guardar", "--json-stdin"])
        #expect(OrdenBackend.generarDescartar.argumentos == ["generar", "descartar", "--json-stdin"])
    }
}

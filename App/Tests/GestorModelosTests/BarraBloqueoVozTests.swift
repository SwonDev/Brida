//
//  BarraBloqueoVozTests — la barra de «Generar» muestra la causa real
//
//  Salía «Falta el motor o el modelo» en carga y en tiempo real, cuando la causa
//  era otra. Estas pruebas fijan el texto visible por estado y el modelo sembrado
//  de captura.
//

import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Barra de bloqueo de Voz", .estadoDePruebaPropio)
struct BarraBloqueoVozTests {
    private static func recursos(motorInstalado: Bool = true, conModelo: Bool = true,
                                 requierePrompt: Bool = false) throws -> RespuestaRecursosVoz {
        let recursos = conModelo
            ? #"[{"id":"modelo-captura","motor":"captura","nombre":"Modelo de captura","archivo":null,"bytes":1048576,"sha256":null,"revision":null,"familia":"captura","plantillas":["tts-captura@v1"],"voces":["Voz neutra"],"idiomas":["es"],"verificado":true}]"#
            : "[]"
        let json = #"""
        {"plantillas":[{"id":"tts-captura","version":1,"motor":"captura","tipo":"audio_voz","modo":"tts",
          "familias":["captura"],"descripcion":"Plantilla de captura","parametros":{},
          "requiere_modelo":true,"requiere_prompt":\#(requierePrompt),"entradas_requeridas":[],
          "requiere_texto_referencia":false,"admite_instrucciones":true,
          "requiere_consentimiento":false,"consentimientos":[]}],
         "recursos":\#(recursos),
         "motores":{"captura":{"instalado":\#(motorInstalado),"version":"1.0"}},
         "limites":{"entrada_bytes_max":67108864}}
        """#
        return try JSONDecoder().decode(RespuestaRecursosVoz.self, from: Data(json.utf8))
    }

    @Test("Cargando, la barra dice que espera al inventario y no que falta el modelo")
    @MainActor
    func cargandoMuestraCausaReal() {
        let almacen = AlmacenEstudioVoz()
        almacen.carga = .cargando
        #expect(almacen.textoBarraBloqueo == "Esperando al inventario de generación.")
    }

    @Test("En tiempo real, la barra indica «Iniciar» y no el motor o el modelo")
    @MainActor
    func tiempoRealMuestraCausaReal() throws {
        let almacen = AlmacenEstudioVoz()
        almacen.recursos = try Self.recursos()
        almacen.carga = .listo
        almacen.modo = "realtime"
        #expect(almacen.textoBarraBloqueo == almacen.motivoTiempoReal)
        #expect(almacen.textoBarraBloqueo != "Falta el motor o el modelo")
    }

    @Test("Con motor sin instalar y el inventario listo, la barra usa la forma corta")
    @MainActor
    func motorSinInstalarFormaCorta() throws {
        let almacen = AlmacenEstudioVoz()
        almacen.recursos = try Self.recursos(motorInstalado: false, conModelo: false)
        almacen.carga = .listo
        almacen.elegir(modo: "tts")
        #expect(almacen.textoBarraBloqueo == "Falta el motor o el modelo")
        #expect(almacen.motivoBloqueo?.hasPrefix("Falta instalar") == true)
    }

    @Test("Con motor instalado y sin modelo, la barra usa la forma corta")
    @MainActor
    func modeloAusenteFormaCorta() throws {
        let almacen = AlmacenEstudioVoz()
        almacen.recursos = try Self.recursos(conModelo: false)
        almacen.carga = .listo
        almacen.elegir(modo: "tts")
        #expect(almacen.textoBarraBloqueo == "Falta el motor o el modelo")
    }

    @Test("Una causa que no es de motor se muestra completa")
    @MainActor
    func otraCausaSeMuestraCompleta() throws {
        let almacen = AlmacenEstudioVoz()
        almacen.recursos = try Self.recursos(requierePrompt: true)
        almacen.carga = .listo
        almacen.elegir(modo: "tts")
        almacen.prompt = ""
        #expect(almacen.textoBarraBloqueo == "Escribe el texto que debe decir la voz.")
    }

    @Test("El modelo sembrado de captura pasa el filtro de modelos de su plantilla")
    func modeloSembradoPasaElFiltro() throws {
        let inventario = try #require(SemillaCapturaVoz.recursos(en: ["app", "--seccion=estudio", "--estudio=voz-tts"]))
        let plantilla = try #require(PlanVoz.plantillas(inventario, modo: "tts").first)
        #expect(PlanVoz.modelos(inventario, plantilla: plantilla).map(\.id) == ["modelo-captura"])
    }
}

import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Las frases del servicio en el idioma de la persona", .estadoDePruebaPropio)
struct FrasesServicioTests {
    private static let servicio = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { ruta, _ in
        ruta.deletingLastPathComponent()
    }.appendingPathComponent("backend/gestor_modelos")
    private let frases = FrasesServicio(carpeta: servicio.appendingPathComponent("frases"))

    @Test("Dice lo mismo que el servicio en los casos comunes")
    func casosComunes() throws {
        let datos = try Data(contentsOf: Self.servicio.appendingPathComponent("pruebas/frases_casos.json"))
        let casos = try JSONDecoder().decode([[String]].self, from: datos)
        #expect(casos.count > 20)
        for caso in casos {
            #expect(frases.t(caso[0], locale: Locale(identifier: "en")) == caso[1])
            #expect(frases.t(caso[0], locale: Locale(identifier: "zh-Hans")) == caso[2])
            #expect(frases.t(caso[0], locale: Locale(identifier: "es")) == caso[0])
        }
    }

    @Test("Una frase se reconoce en los tres idiomas, sola o entre otras")
    func reconocer() {
        let formato = "ningún motor instalado sabe servir el formato «{1}»"
        for texto in ["ningún motor instalado sabe servir el formato «gguf»",
                      "Falló: no installed engine can serve the “gguf” format",
                      "已安装的引擎均不支持“gguf”格式"] {
            #expect(frases.valores(de: formato, en: texto) == ["gguf"])
        }
        #expect(frases.valores(de: "el motor salió con {1}: {2}", en: "the engine exited with 1: no memory") == ["1", "no memory"])
        #expect(frases.valores(de: "error interno de preparación", en: "internal preparation error") == [])
        #expect(frases.valores(de: "error interno de preparación", en: "otro error") == nil)
    }

    @Test("Lo que explica un servidor al fallar sale en el idioma de la persona")
    func erroresDeUnServidor() {
        let registro = RegistroIdiomaActivo()
        registro.poner(.ingles)
        RegistroIdiomaActivo.$compartido.withValue(registro) {
            let motivo = "Hay otro modelo cargado fuera de Brida y no caben los dos en la memoria. Ciérralo y vuelve a intentarlo."
            let dicho = frases.t(motivo)
            #expect(dicho.hasPrefix("Another model is loaded outside Brida"))
            let cuerpo = Data(#"{"error": {"message": "\#(motivo)"}}"#.utf8)
            #expect(ClienteGatewayComparacion.explicacion(cuerpo) == FrasesServicio.compartidas.t(motivo))
            #expect(ClienteGatewayComparacion.explicacion(Data("Bad gateway\n".utf8)) == "Bad gateway")
            #expect(TransporteModeloDirectoVLM.mensajeErrorServicio(codigo: nil, mensaje: motivo)
                == FrasesServicio.compartidas.t(motivo))
        }
    }

    @Test("Un aviso de bloqueo se resume igual venga en el idioma que venga", arguments: ["en", "zh-Hans"])
    func bloqueos(codigo: String) {
        let locale = Locale(identifier: codigo)
        for aviso in ["bloqueado hasta 2026-12-30", "bloqueado por síntomas del 2026-12-20 (watchdog)",
                      "bloqueado: el Mac se reinició con el motor en marcha",
                      "bloqueado por síntomas de watchdog/IOGPU (decide el usuario)", "bloqueado: fallo de memoria"] {
            let dicho = frases.t(aviso, locale: locale)
            #expect(dicho != aviso)
            #expect(frases.empieza(dicho, por: "bloqueado"), "\(dicho)")
        }
        #expect(!frases.empieza(frases.t("el motor no arrancó", locale: locale), por: "bloqueado"))
        let texto = frases.t("bloqueado por síntomas del 2026-12-20 (watchdog)", locale: locale)
        let resumido = PresentacionEvento.motor("bloqueado (watchdog)", motor: nil)
        #expect(PresentacionEvento.motor(texto, motor: nil, frases: frases) == resumido)
        #expect(PresentacionEvento.textoPlano(PresentacionEvento.segmentosAviso(texto, nombres: [:], frases: frases)) == resumido)
    }

    @Test("Las frases del servicio dicen el servicio local y la búsqueda por significado, sin jerga")
    func frasesSinJerga() throws {
        func catalogo(_ nombre: String) throws -> [String: [String]] {
            let datos = try Data(contentsOf: Self.servicio.appendingPathComponent("frases/\(nombre).json"))
            return try JSONSerialization.jsonObject(with: datos) as? [String: [String]] ?? [:]
        }
        let resto = try catalogo("resto")
        #expect(resto["la búsqueda por significado no respondió"]?.count == 2)
        #expect(resto["el motor no respondió"]?.count == 2)
        #expect(resto["Valores estándar, útiles para casi todo."]?.count == 2)
        #expect(resto["Respuestas más estables y contexto amplio para código."]?.count == 2)
        #expect(resto["la respuesta del servicio local llegó cortada"]?.count == 2)
        #expect(resto["cursor no emitido por el servicio local"]?.count == 2)
        #expect(resto["el servicio de embeddings no respondió"] == nil)
        #expect(resto["asegurar_backend no respondió"] == nil)
        #expect(resto["Muestreo estándar, útil para casi todo."] == nil)
        #expect(resto["respuesta truncada del gateway"] == nil)
        let instalacion = try catalogo("instalacion")
        #expect(instalacion["Estado del servicio"]?.count == 2)
        #expect(instalacion["Estado del backend"] == nil)
    }

    @Test("Un descarte por memoria se resume igual venga en el idioma que venga")
    func descarte() {
        let crudo = "no cabe ni con 32768 tokens: 421,8 GB + wired base 4,3 > techo 104 GB"
        let falta = MemoriaQueFalta(contexto: 32768, necesitaGib: 421.8, topeGib: 104)
        let registro = RegistroIdiomaActivo()
        registro.poner(.ingles)
        RegistroIdiomaActivo.$compartido.withValue(registro) {
            #expect(VistaRecomendados.descarteLegible(crudo, falta: falta).contains("421.8 GB"))
            #expect(VistaRecomendados.motivoLegible("cabe: 12,5 GB").contains("12.5"))
        }
    }
}

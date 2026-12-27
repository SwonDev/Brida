//
//  RecomendacionPorPerfilTests.swift — contrato y helpers de la recomendación por perfil.
//
//  Verifica que el struct Swift decodifica el `recomendacion_por_perfil` que escribe el
//  backend (nombres de campo exactos) y que los helpers de presentación mapean estados y
//  títulos. No toca red, modelos ni el llavero real.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Recomendación por perfil", .serialized, .estadoDePruebaPropio)
struct RecomendacionPorPerfilTests {
    private static let servicio = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { ruta, _ in
        ruta.deletingLastPathComponent()
    }.appendingPathComponent("backend/gestor_modelos")
    private let frases = FrasesServicio(carpeta: servicio.appendingPathComponent("frases"))

    @Test("El contrato decodifica el recomendación_por_perfil del backend")
    func decodificaContrato() throws {
        let json = """
        {"version": 1, "perfiles": {
          "texto": {"descripcion": {"es": "Charla.", "en": "Chat.", "zh": "聊天。"},
                    "estado": "recomendado", "motivo": "KEV 9B para el perfil texto",
                    "modelo": "kev-9b-8bit", "nombre": "KEV 9B (8-bit)", "licencia": "Apache-2.0",
                    "aviso_licencia": "No se pudo leer la región de este Mac.",
                    "linea_base": true, "tok_s": 90.0, "calidad_pp": 84.0, "pico_ram_gib": 10.0},
          "vision": {"descripcion": {"es": "Imágenes.", "en": "Images.", "zh": "图像。"},
                     "estado": "sin-línea-base", "motivo": "sin línea base",
                     "modelo": "inkling-2-mini", "nombre": null, "licencia": null,
                     "linea_base": false, "tok_s": null, "calidad_pp": null, "pico_ram_gib": null}
        }}
        """
        let ciega = try JSONDecoder().decode(RecomendacionPorPerfil.self, from: Data(json.utf8))
        #expect(ciega.version == 1)
        #expect(ciega.error == nil)
        let texto = ciega.perfiles["texto"]
        #expect(texto?.estado == "recomendado")
        #expect(texto?.modelo == "kev-9b-8bit")
        #expect(texto?.nombre == "KEV 9B (8-bit)")
        #expect(texto?.lineaBase == true)
        #expect(texto?.descripcion["es"] == "Charla.")
        #expect(texto?.avisoLicencia == "No se pudo leer la región de este Mac.")
        let vision = ciega.perfiles["vision"]
        #expect(vision?.avisoLicencia == nil)
        #expect(vision?.estado == "sin-línea-base")
        #expect(vision?.lineaBase == false)
        #expect(vision?.modelo == "inkling-2-mini")
        #expect(RecomendacionPorPerfil.ordenPerfiles == ["texto", "codigo", "vision"])
    }

    @Test("La caché completa adjunta la recomendación por perfil")
    func decodificaCachéCompleta() throws {
        let json = """
        {"fecha": "2026-12-13 10:00", "chip": "doble", "ram_gib": 16.0, "techo_gib": 100.0,
         "calibracion": {}, "candidatos": [], "evaluados": 0, "descartes": {}, "con_token": false,
         "recomendacion_por_perfil": {"version": 1, "perfiles": {
           "texto": {"descripcion": {"es": "Charla."}, "estado": "sin-dato"}}}}
        """
        let cache = try JSONDecoder().decode(CacheRecomendaciones.self, from: Data(json.utf8))
        #expect(cache.recomendacionPorPerfil != nil)
        #expect(cache.recomendacionPorPerfil?.perfiles["texto"]?.estado == "sin-dato")
        // Una caché anterior sin el campo no falla: queda nil.
        let antigua = """
        {"fecha": "2026-12-13 10:00", "chip": "doble", "ram_gib": 16.0, "techo_gib": 100.0,
         "calibracion": {}, "candidatos": [], "evaluados": 0, "descartes": {}, "con_token": false}
        """
        let vieja = try JSONDecoder().decode(CacheRecomendaciones.self, from: Data(antigua.utf8))
        #expect(vieja.recomendacionPorPerfil == nil)
    }

    @Test("Los helpers mapean estados y títulos de perfil")
    func helpersPresentacion() {
        #expect(VistaRecomendados.estadoPerfil("recomendado") == "Recomendado")
        #expect(VistaRecomendados.estadoPerfil("sin-línea-base") == "Es el que usa Brida; aún no se ha comparado con otros.")
        #expect(VistaRecomendados.estadoPerfil("sin-dato") == "Aún no hay ninguno medido en este Mac.")
        #expect(VistaRecomendados.tituloPerfil("texto") == "Texto")
        #expect(VistaRecomendados.tituloPerfil("codigo") == "Código")
        #expect(VistaRecomendados.tituloPerfil("vision") == "Visión")
    }

    @Test("El aviso de licencia del servicio sale en los tres idiomas")
    func avisoLicenciaTraducido() {
        let aviso = "No se pudo leer la región de este Mac; MiniMax H3 Community License Agreement tiene restricciones por territorio, así que Brida no la da por permitida: revísala y decide."
        #expect(VistaRecomendados.avisoLicenciaLegible(aviso, frases: frases, locale: Locale(identifier: "es")) == aviso)
        let en = VistaRecomendados.avisoLicenciaLegible(aviso, frases: frases, locale: Locale(identifier: "en"))
        #expect(en?.contains("This Mac’s region could not be read") == true)
        #expect(en?.contains("MiniMax H3 Community License Agreement") == true)
        #expect(en?.contains("does not treat it as permitted") == true)
        let zh = VistaRecomendados.avisoLicenciaLegible(aviso, frases: frases, locale: Locale(identifier: "zh-Hans"))
        #expect(zh?.contains("无法读取这台 Mac 的地区设置") == true)
        #expect(zh?.contains("MiniMax H3 Community License Agreement") == true)
        #expect(zh?.contains("不会将其视为允许") == true)
        #expect(VistaRecomendados.avisoLicenciaLegible("   ", frases: frases) == nil)
        #expect(VistaRecomendados.avisoLicenciaLegible(nil, frases: frases) == nil)
    }

    @Test("La descripción elige un idioma disponible y no inventa cuando falta")
    func descripcionIdioma() {
        // Con solo el fuente disponible, siempre se devuelve ese (independe del idioma pedido).
        #expect(VistaRecomendados.descripcionEnIdioma(["es": "solo español"], idiomaPreferido: "en") == "solo español")
        #expect(VistaRecomendados.descripcionEnIdioma([:], idiomaPreferido: "es") == nil)
        #expect(VistaRecomendados.descripcionEnIdioma(["es": "  ", "en": "  "], idiomaPreferido: "es") == nil)
        // Fijada a «en», gana el inglés; fijada a «zh», gana el chino y cae al español si falta.
        #expect(VistaRecomendados.descripcionEnIdioma(["es": "a", "en": "b"], idiomaPreferido: "en") == "b")
        #expect(VistaRecomendados.descripcionEnIdioma(["es": "a", "zh": "c"], idiomaPreferido: "zh") == "c")
        #expect(VistaRecomendados.descripcionEnIdioma(["es": "a"], idiomaPreferido: "zh") == "a")
    }

    @Test("La descripción se elige con la fuente de idioma de los títulos (TextosBrida)")
    func fuenteIdiomaDeLasDescripciones() {
        // La fuente es TextosBrida.idiomaVigente (el idioma del Mac entre los que trae el catálogo de Core): la
        // descripción no se separa del idioma de los títulos. El del Mac de las pruebas se fija aquí.
        let previos = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        UserDefaults.standard.setVolatileDomain(previos.merging(["AppleLanguages": ["es-ES"]]) { $1 }, forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(previos, forName: UserDefaults.argumentDomain) }
        #expect(VistaRecomendados.idiomaDeLasDescripciones == TextosBrida.idiomaVigente)
        #expect(VistaRecomendados.idiomaDeLasDescripciones == "es")
        // Con esa fuente, la descripción gana el español aunque el catálogo traiga inglés.
        #expect(VistaRecomendados.descripcionEnIdioma(["es": "a", "en": "b"],
                                                      idiomaPreferido: VistaRecomendados.idiomaDeLasDescripciones) == "a")
    }

    @Test("El módulo de perfiles vacío muestra «No disponible» en vez de desaparecer")
    func moduloPerfilesVacioMuestraNoDisponible() throws {
        // La parte ciega falló y no hay perfiles: hay fila «No disponible» con su motivo.
        let ciega = try JSONDecoder().decode(RecomendacionPorPerfil.self, from: Data("""
        {"version": 1, "perfiles": {}, "error": "La comparación ciega no está disponible: catálogo corrupto"}
        """.utf8))
        let fila = VistaRecomendados.filaNoDisponible(ciega)
        #expect(fila != nil)
        #expect(fila?.titulo == "No disponible")
        #expect(fila?.motivo?.contains("comparación ciega") == true)
        // Con perfiles no hay fila de error: el módulo muestra sus filas.
        let conPerfiles = try JSONDecoder().decode(RecomendacionPorPerfil.self, from: Data("""
        {"version": 1, "perfiles": {"texto": {"descripcion": {"es": "Charla."}, "estado": "sin-dato"}}}
        """.utf8))
        #expect(VistaRecomendados.filaNoDisponible(conPerfiles) == nil)
    }

    @Test("El error del backend se muestra en vez de hacer desaparecer el módulo")
    func estadoErrorVisible() throws {
        // La parte ciega falló y no hay perfiles: hay estado de error con su motivo.
        let ciega = try JSONDecoder().decode(RecomendacionPorPerfil.self, from: Data("""
        {"version": 1, "perfiles": {}, "error": "La comparación ciega no está disponible: catálogo corrupto"}
        """.utf8))
        #expect(ciega.perfiles.isEmpty)
        let motivo = VistaRecomendados.motivoErrorPerfiles(ciega)
        #expect(motivo != nil)
        #expect(motivo?.contains("comparación ciega") == true)
        // Con perfiles, el módulo se muestra con sus filas y no hay estado de error.
        let conPerfiles = try JSONDecoder().decode(RecomendacionPorPerfil.self, from: Data("""
        {"version": 1, "perfiles": {"texto": {"descripcion": {"es": "Charla."}, "estado": "sin-dato"}}}
        """.utf8))
        #expect(VistaRecomendados.motivoErrorPerfiles(conPerfiles) == nil)
        // Sin motivo en el error, el módulo sigue visible; el helper no trae causa.
        let sinMotivo = try JSONDecoder().decode(RecomendacionPorPerfil.self, from: Data("""
        {"version": 1, "perfiles": {}}
        """.utf8))
        #expect(VistaRecomendados.motivoErrorPerfiles(sinMotivo) == nil)
    }
}
#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaVoz.swift — inventario de voz sembrado solo para capturas
//
//  Solo actúa con `--seccion=…` y `--estudio=voz-*`. Sin esos argumentos devuelve nil y el
//  almacén lee el backend real. El inventario es sintético: una plantilla y un modelo de
//  captura, nunca un modelo instalado en el equipo.
//

import Foundation
import GestorModelosCore

enum SemillaCapturaVoz {
    /// Plantilla y modelo sintéticos para las capturas de Voz.
    private static let json = #"""
    {
      "plantillas": [{
        "id": "tts-captura", "version": 1, "motor": "captura", "tipo": "audio_voz", "modo": "tts",
        "familias": ["captura"], "descripcion": "Plantilla de captura", "parametros": {},
        "requiere_modelo": true, "requiere_prompt": true, "entradas_requeridas": [],
        "requiere_texto_referencia": false, "admite_instrucciones": true,
        "requiere_consentimiento": false, "consentimientos": []
      }],
      "recursos": [{
        "id": "modelo-captura", "motor": "captura", "nombre": "Modelo de captura",
        "archivo": null, "bytes": 1048576, "sha256": null, "revision": null, "familia": "captura",
        "plantillas": ["tts-captura@v1"], "voces": ["Voz neutra"], "idiomas": ["es"],
        "verificado": true
      }],
      "motores": { "captura": { "instalado": true, "version": "1.0" } },
      "limites": { "entrada_bytes_max": 67108864 }
    }
    """#

    /// Inventario sembrado si la app está en captura de Voz; nil en uso normal.
    static func recursos(en argumentos: [String] = CommandLine.arguments) -> RespuestaRecursosVoz? {
        guard escenario(en: argumentos)?.hasPrefix("voz") == true else { return nil }
        return leer(json)
    }

    /// `voz-cargando` retiene la carga para capturar el estado de espera.
    static func demoraCarga(en argumentos: [String] = CommandLine.arguments) -> Bool {
        escenario(en: argumentos) == "voz-cargando"
    }

    /// Elección de voz con medidas sintéticas; `voz-tiempo-real-sin-voces` no tiene ningún modelo.
    static func opciones(en argumentos: [String] = CommandLine.arguments) -> OpcionesVoz? {
        let vacio = escenario(en: argumentos) == "voz-tiempo-real-sin-voces"
        let sinModelos = #"{"elegido": null, "automatico": true, "instalados": []}"#
        func celda(_ error: Double, _ primero: Double, _ completo: Double, corte: Double?) -> String {
            """
            {"error": \(error), "primer_trozo_s": \(primero), "espera_s": \(completo),
             "interrupcion_s": \(corte.map { "\($0)" } ?? "null"), "fallos": 0, "peticiones": 8}
            """
        }
        func ficha(_ alias: String, _ nombre: String, _ voces: String, _ resto: String) -> String {
            """
            {"alias": "\(alias)", "modelo": "captura:\(alias)", "nombre": "\(nombre)", "voces": \(voces),
             "voz": null, "idioma": null, \(resto)}
            """
        }
        let voz = ficha("voz-a", "Voz de captura A", #"["serena", "ryan"]"#, #""motivo_texto": "Es la que mejor se entiende en español en este Mac.""#)
        let dictado = ficha("dictado-a", "Dictado de captura", "[]", #""motivo_texto": "Es el que menos se equivoca en español en este Mac.""#)
        let medidasA = #""medidas": {"es": \#(celda(0.021, 0.42, 1.1, corte: 0.06)), "en": \#(celda(0.018, 0.4, 1.0, corte: 0.06)), "zh": \#(celda(0.034, 0.45, 1.2, corte: 0.06))}"#
        let medidasB = #""medidas": {"es": \#(celda(0.094, 0.12, 0.3, corte: 0.04)), "en": \#(celda(0.03, 0.11, 0.3, corte: 0.04)), "zh": {"no_medido": "Este modelo no habla chino."}}"#
        let medidasD = #""medidas": {"es": \#(celda(0.028, 0.5, 0.2, corte: nil)), "en": \#(celda(0.025, 0.5, 0.2, corte: nil)), "zh": \#(celda(0.04, 0.6, 0.2, corte: nil))}"#
        let lleno = """
        {"version_contrato": 1, "idioma": "es", "medido": "2026-12-22 18:00:00", "medidas_vigentes": true, "midiendo": null,
         "tts": {"elegido": \(voz), "automatico": true, "instalados": [
            \(ficha("voz-a", "Voz de captura A", #"["serena", "ryan"]"#, medidasA)),
            \(ficha("voz-b", "Voz de captura B", "[]", medidasB))]},
         "dictado": {"elegido": \(dictado), "automatico": true, "instalados": [\(ficha("dictado-a", "Dictado de captura", "[]", medidasD))]}}
        """
        let json = vacio ? """
        {"version_contrato": 1, "idioma": "es", "medido": null, "medidas_vigentes": false, "midiendo": null,
         "tts": \(sinModelos), "dictado": \(sinModelos)}
        """ : lleno
        return leer(json)
    }

    /// Los tres modelos de Fish sin descargar, para `voz-tiempo-real-conversacion-fish`.
    static func loteFish() -> RespuestaComponentes? {
        func pieza(_ nombre: String, _ bytes: Int) -> String {
            #"{"nombre": "\#(nombre)", "carpeta": null, "repo": "captura/\#(nombre)", "ruta": null, "bytes": \#(bytes)}"#
        }
        let faltan = [pieza("piensa", 72_360_200_022), pieza("turnos", 9_750_229_597), pieza("habla", 11_007_889_488)]
        return leer(#"""
        {"version_contrato": 1, "estado": "preparado", "titulo": "Fish Realtime1-Mini", "faltan": [\#(faltan.joined(separator: ","))],
         "bytes": 93118319107, "grupo_id": "0123456789abcdef", "confirmacion": {"requerida": true, "huella": "sha256:captura"},
         "condiciones": [
           {"repo": "captura/piensa", "licencia": "Fish Audio Community License 1.1", "url": "https://huggingface.co/captura/piensa",
            "uso_comercial": "con_limite", "acceso": false},
           {"repo": "captura/habla", "licencia": "Fish Audio Research License", "url": "https://huggingface.co/captura/habla",
            "uso_comercial": "no", "acceso": false}]}
        """#)
    }

    /// SherryOmni por descargar en un Mac que aún no tiene su motor ni el Qwen4.
    static func loteSherry() -> RespuestaComponentes? {
        leer(#"""
        {"version_contrato": 1, "estado": "preparado", "titulo": "SherryOmni 1.0", "bytes": 73572461246, "motor_falta": "llamacpp-sherry",
         "grupo_id": "0123456789abcdef", "confirmacion": {"requerida": true, "huella": "sha256:captura"},
         "faltan": [{"nombre": "sherryomni-1.0", "carpeta": null, "repo": "captura/sherry", "ruta": null, "bytes": 73572461246}],
         "condiciones": [
           {"repo": "captura/sherry", "licencia": "MIT, Apache-2.0", "url": "https://huggingface.co/captura/sherry",
            "uso_comercial": "libre", "acceso": false}]}
        """#)
    }

    static func loteVozAsistente() -> RespuestaComponentes? {
        leer(#"""
        {"version_contrato": 1, "estado": "preparado", "titulo": "SherryOmni 1.0", "bytes": 10177483992, "grupo_id": "0123456789abcdef",
         "confirmacion": {"requerida": true, "huella": "sha256:captura"},
         "faltan": [{"nombre": "sherryomni-1.0", "carpeta": null, "repo": "captura/sherry", "ruta": null, "bytes": 10177483992}],
         "condiciones": [
           {"repo": "captura/sherry", "licencia": "MIT, Apache-2.0", "url": "https://huggingface.co/captura/sherry",
            "uso_comercial": "libre", "acceso": false},
           {"repo": "captura/dictado", "licencia": "Apache-2.0", "url": "https://huggingface.co/captura/dictado",
            "uso_comercial": "libre", "acceso": false}]}
        """#)
    }

    static func loteCompleto() -> RespuestaComponentes? { leer(#"{"version_contrato": 1, "estado": "completo", "titulo": "SherryOmni 1.0"}"#) }

    /// Banco en marcha para `voz-tiempo-real-midiendo`.
    static func banco(en argumentos: [String] = CommandLine.arguments) -> EstadoBancoVoz? {
        guard escenario(en: argumentos) == "voz-tiempo-real-midiendo" else { return nil }
        return leer(#"""
        {"job_id": "captura", "estado": "ejecutando", "modelo": {"numero": 2, "total": 3, "nombre": "Voz de captura B"},
         "saltados": [], "cancelable": true, "error": null}
        """#)
    }

    private static func leer<T: Decodable>(_ json: String) -> T? {
        try? JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private static func escenario(en argumentos: [String]) -> String? {
        guard ArgumentosCaptura.esCaptura(en: argumentos) else { return nil }
        return ArgumentosCaptura.valor("estudio", en: argumentos)
    }
}
#endif

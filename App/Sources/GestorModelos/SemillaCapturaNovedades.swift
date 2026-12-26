#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaNovedades.swift — estados forzados para capturas
//  `motores-descubrir`
//
//  Sobres PROVISIONALES con la forma exacta de `muestra_motores_descubrir.json`.
//  Solo se aplican con `--novedades=…`; la lectura normal sigue viniendo del
//  backend con `motores-descubrir --json`, sin `--refrescar`.
//

import Foundation
import GestorModelosCore

enum SemillaCapturaNovedades {
    static func aplicar(_ modo: String?, en almacen: AlmacenNovedadesMotores) {
        switch modo {
        case "vacio":
            guard let sobre = decodificar(vacio) else { return }
            almacen.aplicar(sobre)
        case "aviso", "retirar", "activar":
            guard let sobre = decodificar(aviso) else { return }
            almacen.aplicar(sobre)
        case "error":
            almacen.errorTexto = "El servicio de novedades no respondió a tiempo."
            almacen.fase = .error
        case "vigilancia":
            guard let sobre = decodificar(vigilancia) else { return }
            almacen.aplicar(sobre)
        default:
            break
        }
    }

    /// El panel de motores descubiertos sigue el mismo modo que la lista.
    static func aplicarIntegrados(_ modo: String?, en almacen: AlmacenMotoresIntegrados) {
        let texto: String
        switch modo {
        case "vacio": texto = #"{"version_contrato":1,"estado":"ok","error":null,"automatica":true,"motores":[]}"#
        case "error": texto = #"{"version_contrato":1,"estado":"error","error":{"codigo":"motores_integrados","mensaje":"El estado de los motores descubiertos no se pudo leer."}}"#
        case "aviso", "retirar", "activar": texto = integrados
        default: return
        }
        let sobre: RespuestaMotoresIntegrados
        do {
            sobre = try JSONDecoder().decode(RespuestaMotoresIntegrados.self, from: Data(texto.utf8))
        } catch {
            return
        }
        if modo == "error" {
            // La lectura real ya pudo terminar bien: la captura del error parte de cero.
            almacen.reiniciar()
        }
        almacen.aplicar(sobre)
    }

    private static let integrados = """
    {
      "version_contrato": 1, "estado": "ok", "error": null, "automatica": true,
      "motores": [
        {"id":"gen-ejemplo-motor-rapido","nombre":"motor-rapido","repo":"ejemplo/motor-rapido","enlace":"https://github.com/ejemplo/motor-rapido","estado":"integrado","causa":null,"version":"1.4.2","licencia":"MIT","verificacion":"catálogo de confianza","sha256":"3f2a9c1b04de77aa91c5e02b6d418f3a9b7c2e15d0864fa1c3b95e7d2a604f18","prueba":"responde en el Mac","retirable":true,"confirmacion":null},
        {"id":"gen-ejemplo-motor-nuevo","nombre":"motor-nuevo","repo":"ejemplo/motor-nuevo","enlace":"https://github.com/ejemplo/motor-nuevo","estado":"propuesto","causa":"esperando tu confirmación","version":"0.9.0","licencia":"MIT","verificacion":"sha256 publicado por GitHub","sha256":"9b1d4e7a20c3f58611ad07e4b92c6f13d85a0e7c4421bf96a3d70c58e1f2b604","prueba":null,"retirable":true,"confirmacion":{"requerida":true,"huella":"5c0e1f"}},
        {"id":"gen-ejemplo-motor-abierto","nombre":"motor-abierto","repo":"ejemplo/motor-abierto","enlace":"https://github.com/ejemplo/motor-abierto","estado":"cuarentena","causa":"escuchaba fuera de este Mac (*:8123)","version":"2.1.0","licencia":"Apache-2.0","verificacion":"sha256 publicado por GitHub","sha256":"c47a02f5e8913bd6405a7e1c9d28b3f0a6e51c94d7028bfa35e60d19c8a4f7b2","prueba":null,"retirable":true,"confirmacion":null}
      ]
    }
    """

    private static func decodificar(_ texto: String) -> RespuestaMotoresDescubrir? {
        try? JSONDecoder().decode(RespuestaMotoresDescubrir.self, from: Data(texto.utf8))
    }

    private static let vacio = """
    {
      "version_contrato": 1,
      "capturado": "2026-11-24 23:42:00",
      "estado": "ok",
      "error": null,
      "fuentes": ["x"],
      "errores": [],
      "desde_cache": true,
      "por_categoria": {},
      "novedades": [],
      "red": {"usa": true, "proveedores": ["x"], "peticiones_estimadas": 1, "coste_conocido": null},
      "instala": false,
      "aviso": null,
      "proximo_permitido": null
    }
    """

    private static let aviso = """
    {
      "version_contrato": 1,
      "capturado": "2026-11-24 23:42:00",
      "estado": "ok",
      "error": null,
      "fuentes": ["x"],
      "errores": [],
      "desde_cache": true,
      "por_categoria": {"motor_texto": 1, "cliente": 1},
      "novedades": [
        {"nombre":"llama.cpp","repo":null,"enlace":"https://example.invalid/llama","fuente":"x","fecha":"2026-11-24T19:56:31+00:00","actualizado":null,"resumen":"Novedades del motor de texto con soporte ampliado para documentos.","estrellas":12400,"ya_gestionado":true,"topics":[],"categoria":"motor_texto","categoria_motivo":"Fuente consultada","modalidades":["texto"]},
        {"nombre":"Proyecto de cliente","repo":null,"enlace":"https://example.invalid/cliente","fuente":"x","fecha":"2026-11-24T18:10:00+00:00","actualizado":null,"resumen":"Una herramienta de escritorio que incorpora modelos locales.","estrellas":1200,"ya_gestionado":false,"topics":[],"categoria":"cliente","categoria_motivo":"Fuente consultada","modalidades":[]}
      ],
      "red": {"usa": true, "proveedores": ["x"], "peticiones_estimadas": 1, "coste_conocido": null},
      "instala": false,
      "aviso": "La actualización manual está limitada a una por hora.",
      "proximo_permitido": "2026-11-25 00:42"
    }
    """

    private static let vigilancia = """
    {
      "version_contrato": 1,
      "capturado": "2026-11-25 07:50:00",
      "estado": "ok",
      "error": null,
      "fuentes": ["x"],
      "errores": [],
      "desde_cache": true,
      "por_categoria": {"motor_audio": 1},
      "novedades": [
        {"nombre":"ACE Music v1 Flash","repo":"ace-community/ace-music-v1-flash","enlace":"https://example.invalid/ace","fuente":"x","fecha":"2026-11-25T06:00:00+00:00","actualizado":null,"resumen":"Anuncio de la comunidad sin pesos verificados todavía.","estrellas":3100,"ya_gestionado":false,"topics":[],"categoria":"motor_audio","categoria_motivo":"Fuente consultada","modalidades":["audio"]}
      ],
      "red": {"usa": true, "proveedores": ["x"], "peticiones_estimadas": 1, "coste_conocido": null},
      "instala": false,
      "aviso": null,
      "proximo_permitido": null
    }
    """
}
#endif

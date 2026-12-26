//
//  RecomendacionesSenalesTests.swift — decodificación aditiva
//
//  Señales, frescura por fuente y pesos_regla llegan solo con la lectura
//  completa (`recomendaciones --json` del backend); la caché local guardada no
//  las trae. La decodificación es aditiva: ausentes no fallan la lectura y la
//  vista dice «Sin dato». Fixture real capturado.
//
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Decodificación de señales de recomendaciones", .estadoDePruebaPropio)
struct RecomendacionesSenalesTests {

    // MARK: - Fixture real

    @Test("Decodifica señales, frescura y pesos_regla del fixture real")
    func decodeReal() throws {
        let datos = try Fixture.datos("recomendaciones-senales")
        let cache = try JSONDecoder().decode(CacheRecomendaciones.self, from: datos)

        // Los 12 candidatos del fixture deben portar al menos una señal.
        #expect(cache.candidatos.count == 12)
        #expect(cache.candidatos.allSatisfy { ($0.senales?.isEmpty == false) })

        // Primer candidato: hf + release, como en la captura.
        let primero = cache.candidatos[0]
        let senales = primero.senales ?? []
        #expect(senales.count == 2)
        #expect(senales[0].fuente == "hf")
        #expect(senales[0].peso == 0.0)
        #expect(senales[0].edadDias == 0.0)
        #expect(senales[1].fuente == "release")
        #expect(senales[1].edadDias == 1.2)

        // Frescura por fuente: las tres fuentes con captura y horas.
        let frescura = cache.frescura ?? [:]
        #expect(frescura["hf"]?.capturado == "2026-12-01 14:16")
        #expect(frescura["release"]?.capturado == "2026-12-01T12:03:16+00:00")
        #expect(frescura["x"]?.edadH == 3.0)

        // Pesos_regla: las cinco claves documentadas por el backend.
        let pesos = cache.pesosRegla ?? [:]
        for clave in ["hf", "release", "x", "leaderboard", "frescura"] {
            #expect(pesos[clave] != nil, "Falta regla «\(clave)»")
        }
    }

    @Test("No inventa pesos cuando la fuente no trae datos")
    func sinInventarPesos() throws {
        let datos = try Fixture.datos("recomendaciones-senales")
        let cache = try JSONDecoder().decode(CacheRecomendaciones.self, from: datos)
        for candidato in cache.candidatos {
            for senal in candidato.senales ?? [] {
                // Peso siempre en el rango público o sin dato, nunca un número
                // inventado por la vista: 0…1 o nil.
                if let peso = senal.peso {
                    #expect(peso >= 0.0 && peso <= 1.0)
                }
                if let edadDias = senal.edadDias {
                    #expect(edadDias >= 0)
                }
            }
        }
    }

    @Test("Las menciones salen de su campo, no de un texto que llega traducido")
    func menciones() throws {
        func senal(_ campos: String) throws -> SenalRecomendacion {
            try JSONDecoder().decode(SenalRecomendacion.self, from: Data(#"{"fuente": "x"\#(campos)}"#.utf8))
        }
        let contada = try senal(#", "menciones": 3, "resumen": "3 mentions in 7 days; the latest: …""#)
        #expect(VistaRecomendados.menciones(contada).contains("3"))
        let sinContar = try senal("")
        #expect(VistaRecomendados.menciones(sinContar) == TextosZona02d.t("recomendados.menciones-x"))
    }

    // MARK: - Tolerancia

    @Test("Un caché sin señales decodifica con senales en nil")
    func sinSenales() throws {
        let datos = try Fixture.datos("recomendaciones_exito")
        let cache = try JSONDecoder().decode(CacheRecomendaciones.self, from: datos)
        #expect(cache.candidatos.allSatisfy { $0.senales == nil })
        #expect(cache.frescura == nil)
        #expect(cache.pesosRegla == nil)
    }

    @Test("Descubrimiento conserva madurez, licencia, archivo y radar declarados")
    func descubrimientoAditivo() throws {
        var objeto = try Fixture.objeto("recomendaciones_exito")
        objeto["catalogo_motores"] = [[
            "id": "diffusionkit", "tipo": "motor", "nombre": "DiffusionKit",
            "repo": "argmaxinc/DiffusionKit", "enlace": "https://github.com/argmaxinc/DiffusionKit",
            "madurez": "Archivado", "licencia": "MIT", "modalidades": ["imagen"],
            "requisitos": "Archivado", "adaptador": false, "archivado": true,
            "alerta_archivado": true, "compatibilidad_m5": "Sin prueba local",
        ]]
        objeto["radar_loras"] = [
            "estado": "ok", "bases_instaladas": ["SDXL 1.0"], "capturado": "2026-11-30 09:00",
            "items": [[
                "id": "1234", "nombre": "LoRA de prueba", "revision": "5678",
                "base_models": ["SDXL 1.0"], "modalidad": "imagen", "bytes_total": 4096,
                "descargas": 321, "permisos_civitai": [
                    "allow_no_credit": true, "allow_commercial_use": ["Image"],
                    "allow_derivatives": true, "allow_different_license": false,
                ],
            ]],
        ]

        let cache = try JSONDecoder().decode(CacheRecomendaciones.self, from: Fixture.datos(objeto))
        #expect(cache.catalogoMotores?.first?.madurez == "Archivado")
        #expect(cache.catalogoMotores?.first?.alertaArchivado == true)
        #expect(cache.radarLoras?.basesInstaladas == ["SDXL 1.0"])
        #expect(cache.radarLoras?.items.first?.permisosCivitai?.allowCommercialUse == ["Image"])
    }
}

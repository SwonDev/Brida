//
//  CatalogoOperacionesBackendTests.swift — pruebas del catálogo de operaciones del backend (VISION §6.1)
//
//  El catálogo de operaciones vive en el backend y se publica por `operaciones --json`. Estas pruebas
//  decodifican ese contrato con el lector tipado y lo cruzan con lo que la app conoce: los nombres del
//  reflejo de herramientas, la orden CLI de cada operación del backend y la superficie de la interfaz
//  (secciones, pestañas, filtros y comandos) contra las fuentes de la app —`Seccion.todas`, los enums
//  de pestañas de cada sección, `ComandosBrida` y el parser de enlaces—, en ambos sentidos. El fixture
//  es la salida real del backend, así que cualquier deriva entre catálogo y app la delata.
//

import Foundation
@testable import GestorModelosCore
@testable import GestorModelos
import SwiftUI
import Testing

@Suite("Catálogo de operaciones del backend", .estadoDePruebaPropio)
struct CatalogoOperacionesBackendTests {

    private var urlCatalogo: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/catalogo_operaciones_backend.json")
    }

    private func catalogo() throws -> CatalogoBackend {
        let datos = try Data(contentsOf: urlCatalogo)
        return try JSONDecoder().decode(CatalogoBackend.self, from: datos)
    }

    @Test("El lector tipado decodifica el contrato del backend")
    func lectorTipadoDecodifica() throws {
        let catalogo = try catalogo()
        #expect(catalogo.versionContrato == 1)
        #expect(!catalogo.operaciones.isEmpty)
    }

    @Test("El catálogo cruza con el reflejo de herramientas de la app")
    func cruzaConElReflejo() throws {
        let catalogo = try catalogo()
        let ids = Set(catalogo.operaciones.map(\.id))
        let reflejados = Set(CatalogoHerramientasBrida.nombres)
        #expect(ids.count == catalogo.operaciones.count, "el catálogo contiene IDs duplicados")
        #expect(reflejados.count == CatalogoHerramientasBrida.nombres.count,
                "el reflejo de Swift contiene nombres duplicados")
        #expect(ids == reflejados,
                "el catálogo y el reflejo Swift deben coincidir en ambos sentidos")
    }

    @Test("Solo las operaciones del backend llevan orden CLI")
    func ordenCliSoloDelBackend() throws {
        let catalogo = try catalogo()
        for operacion in catalogo.operaciones {
            if operacion.owner.hasPrefix("backend.") {
                #expect(operacion.ordenCLI != nil, "operación del backend sin orden CLI: \(operacion.id)")
            } else {
                #expect(operacion.ordenCLI == nil, "orden CLI en una operación de la app: \(operacion.id)")
            }
        }
    }

    // MARK: - Superficie de la interfaz: paridad en ambos sentidos

    @Test("Las secciones del catálogo son las de la app en ambos sentidos")
    func seccionesParanConLaApp() throws {
        let superficie = try catalogo().superficieUI
        let deLaApp = Set(Seccion.conjunto(conTerminal: true).map(\.id))
        let delCatalogo = Set(superficie.secciones.keys)
        #expect(deLaApp == delCatalogo,
                "el catálogo y la app deben declarar las mismas secciones en ambos sentidos")
        // Las primeras nueve llevan atajo ⌘1…⌘9 y son las que ver.seccion.* expone.
        let conAtajo = Seccion.todas.filter { $0.numeroAtajo != nil }.map(\.id)
        #expect(conAtajo.count == 9)
        for id in conAtajo {
            #expect(superficie.comandos["ver.seccion.\(id)"] != nil,
                    "sección con atajo sin comando de menú en el catálogo: \(id)")
        }
        for id in delCatalogo.subtracting(conAtajo) {
            #expect(superficie.comandos["ver.seccion.\(id)"] == nil,
                    "sección sin atajo con comando ver.seccion.* en el catálogo: \(id)")
        }
    }

    @Test("Hugging Face se llama así en los tres idiomas, en la app y en el catálogo")
    @MainActor
    func nombreDeHuggingFace() throws {
        let superficie = try catalogo().superficieUI
        #expect(superficie.secciones["hf"] == "Hugging Face")
        #expect(superficie.alias?["Explorador HF"] == "hf")
        #expect(Seccion.todasPorId["hf"]?.id == "hf")
        for seleccion in [SeleccionIdiomaApp.espanol, .ingles, .chinoSimplificado] {
            _ = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: seleccion.rawValue), activar: true)
            #expect(Seccion.todasPorId["hf"]?.titulo == "Hugging Face")
            #expect(TextosZona02a.t("zona02a.asistentepresentacionasistentesw.049") == "Hugging Face")
            #expect(TextosZona02d.t("explorador.seccion-hf") == "Hugging Face")
        }
    }

    @Test("Las pestañas del catálogo son las de los enums de la app en ambos sentidos")
    func pestanasParanConLosEnumsDeLaApp() throws {
        let superficie = try catalogo().superficieUI
        let esperadas: [String: Set<String>] = [
            "estudio": Set(ModalidadEstudio.allCases.map(\.rawValue)),
            "galeria": Set(PestanaGaleria.allCases.map(\.rawValue)),
            "civitai": Set(PestanaCivitai.allCases.map(\.rawValue)),
            "asistente": Set(ModoVistaAsistente.allCases.map(\.rawValue)),
            "harnesses": Set(PestanaVistaHarnesses.allCases.map(\.rawValue)),
            "x": Set(VistaX.Modo.allCases.map(\.rawValue)),
            "motores": Set(ModoVistaMotores.allCases.map(\.rawValue))
                .union(Set(PestanaBenchmark.allCases.map { "benchmark_\($0.rawValue)" })),
        ]
        #expect(Set(superficie.pestanas.keys) == Set(esperadas.keys),
                "el catálogo declara pestañas de secciones que la app no tiene")
        for (seccion, esperado) in esperadas {
            let declarado = Set(superficie.pestanas[seccion] ?? [])
            #expect(declarado == esperado,
                    "pestañas de \(seccion): catálogo \(declarado.sorted()) ≠ app \(esperado.sorted())")
        }
    }

    @Test("Los comandos del catálogo son los que el menú de la app acepta en ambos sentidos")
    func comandosParanConElMenu() throws {
        let superficie = try catalogo().superficieUI
        let estado = EstadoMenuBrida(columnas: .all, tema: .brida, modoVista: .rejilla,
                                     hayModelos: true, motivoActuarSobreModelos: nil,
                                     hayFichaAbierta: true)
        let delMenu = Set(items(estado: estado).compactMap { comandoUI(id: $0.id)?.id })
        let delCatalogo = Set(superficie.comandos.keys)
        #expect(delMenu == delCatalogo,
                "comandos distintos: solo menú \(delMenu.subtracting(delCatalogo).sorted()), solo catálogo \(delCatalogo.subtracting(delMenu).sorted())")
    }

    @Test("El filtro del enlace funciona solo en las secciones filtrables del catálogo")
    func filtroDelEnlaceSoloEnFiltrables() throws {
        let superficie = try catalogo().superficieUI
        for seccion in Seccion.todas {
            let enlace = "brida://seccion/\(seccion.id)?q=modelo"
            let exito: Bool
            if case .success = EnlaceBrida.parsear(enlace) {
                exito = true
            } else {
                exito = false
            }
            #expect(exito == superficie.filtrables.contains(seccion.id),
                    "el enlace y el catálogo discrepan sobre el filtro de \(seccion.id)")
        }
    }

    @Test("La pestaña del enlace existe en el catálogo y la app la acepta")
    func pestanaDelEnlaceExisteEnCatalogoYMenu() throws {
        let superficie = try catalogo().superficieUI
        for (seccion, pestanas) in superficie.pestanas {
            for pestana in pestanas {
                if case .success = EnlaceBrida.parsear("brida://seccion/\(seccion)?pestana=\(pestana)") {
                    continue
                }
                Issue.record("el catálogo declara una pestaña que la app no acepta: \(seccion)/\(pestana)")
            }
        }
        // Negativos: valores que ninguna sección acepta y reuso entre secciones.
        for (seccion, pestana) in [("estudio", "aplicar-plan"), ("asistente", "reiniciar"),
                                   ("motores", "benchmark_ejecutar"), ("inventario", "video")] {
            if case .success = EnlaceBrida.parsear("brida://seccion/\(seccion)?pestana=\(pestana)") {
                Issue.record("el enlace aceptó una pestaña fuera del catálogo: \(seccion)/\(pestana)")
            }
        }
    }

    @Test("Las órdenes que la app comparte con el catálogo son las mismas")
    func ordenesEmitidasCruzanConElCatalogo() throws {
        let operaciones = try catalogo().operaciones
        // La cobertura completa de órdenes la comprueba el backend en `test_catalogo_cobertura.py`.
        let emitidasPorLaApp: [String: OrdenBackend] = [
            "estado": .estadoApp,
            "reparar_rutas": .repararRutas,
            "modelo_mantener": .retencionCambio(
                try #require(CambioRetencion(modelo: "modelo-1", campo: "mantener", valor: "on"))),
        ]
        for (id, orden) in emitidasPorLaApp {
            let ordenCLI = try #require(operaciones.first { $0.id == id }?.ordenCLI, "sin orden en el catálogo: \(id)")
            #expect(orden.argumentos.starts(with: ordenCLI.dropFirst()),
                    "la orden que emite la app no empieza por la del catálogo: \(id)")
        }
    }

    // MARK: - Títulos y límites generados

    @Test("Los títulos y los límites que usa la app son los del catálogo")
    func titulosYLimitesDelCatalogo() throws {
        let raiz = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: urlCatalogo)) as? [String: Any])
        let operaciones = try #require(raiz["operaciones"] as? [[String: Any]])
        for operacion in operaciones {
            let id = try #require(operacion["id"] as? String)
            let herramienta = try #require(CatalogoHerramientasBrida.herramienta(id), "falta en la app: \(id)")
            for (codigo, titulo) in try #require(operacion["titles"] as? [String: String]) {
                #expect(herramienta.titulo(locale: Locale(identifier: codigo)) == titulo)
            }
            #expect(herramienta.area == operacion["area"] as? String)
            #expect(herramienta.pideAprobacion == (operacion["approval"] is [String: Any]), "aprobación distinta en \(id)")
            let esquema = try #require(operacion["inputSchema"] as? [String: Any])
            for (campo, reglas) in esquema["properties"] as? [String: [String: Any]] ?? [:] {
                let entero = reglas["type"] as? String == "integer"
                let limite = (entero ? reglas["minimum"] as? Int : nil).flatMap { minimo in
                    (reglas["maximum"] as? Int).map { minimo...$0 }
                }
                #expect(herramienta.limite(de: campo) == limite, "límite distinto en \(id).\(campo)")
            }
        }
        #expect(FormularioEntrenamientoLoRA.limitePasos
            == CatalogoHerramientasBrida.herramienta("entrenamiento_lora_lanzar")?.limite(de: "steps"))
        #expect(FormularioEntrenamientoLoRA.limitePasos.upperBound < Int.max)
        #expect(FormularioEntrenamientoLoRA.limiteEpocas.upperBound < FormularioEntrenamientoLoRA.limitePasos.upperBound)
    }
}

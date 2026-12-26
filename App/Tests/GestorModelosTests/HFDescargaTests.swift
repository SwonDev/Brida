//
//  HFDescargaTests.swift — descargar una cuantización desde la ficha
//
//  Cubre el modelo puro que traduce cada fila a una petición `planificar`, el
//  flujo real de `AlmacenExplorador.prepararPlan` con un HF simulado (ejecutor
//  guionado) y la fila renderizada en sus tres estados. Sin red, sin app real y
//  sin tocar el almacén del usuario.
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelosCore
@testable import GestorModelos

// MARK: - Item HF simulado

private func itemHF(
    id: String = "bartowski/SmolLM2-135M-Instruct-GGUF",
    revision: String = "6dd44a1f5c0b7c6d5e4f3a2b1c0d9e8f7a6b5c4d",
    formatos: [String] = ["gguf"],
    cuantizaciones: [String] = [],
    archivos: [[String: Any]] = [],
    arbol: [[String: Any]] = [],
    cabe: [[String: Any]] = [],
    local: [[String: Any]]? = nil,
    instalado: Bool? = nil,
    gated: Any = false,
    destino: String? = "/Volumes/Simulado/AI/huggingface/hub",
    bytesTotal: Int? = nil,
    cabeAhora: Bool? = nil,
    libraryName: String? = nil
) throws -> ItemCatalogo {
    var objeto: [String: Any] = [
        "id": id, "nombre": id.split(separator: "/").last.map(String.init) ?? id, "revision": revision,
        "tipo": NSNull(), "tarea": NSNull(), "formatos": formatos,
        "cuantizaciones": cuantizaciones, "library_name": libraryName.map { $0 as Any } ?? NSNull(),
        "parametros_por_tipo": [], "gguf_architecture": NSNull(), "gguf_context_length": NSNull(),
        "gguf_total_file_size": NSNull(), "bytes_total": bytesTotal.map { $0 as Any } ?? NSNull(),
        "cabe_ahora": cabeAhora.map { $0 as Any } ?? NSNull(), "compatibilidad_motivo": NSNull(),
        "compatibilidad_fuente": NSNull(), "metadatos_completos": true,
        "tags": [], "base_models": [], "licencia_hf": NSNull(),
        "permisos_civitai": NSNull(), "gated": gated, "availability": NSNull(),
        "nsfw": NSNull(), "descargas": NSNull(), "likes": NSNull(),
        "actualizado": NSNull(), "archivos": archivos, "model_card_markdown": NSNull(),
        "galeria": [], "versiones": [], "arbol": arbol, "derivados": [],
        "cabe_por_cuantizacion": cabe,
    ]
    if let destino { objeto["destino_hf"] = destino }
    if let instalado { objeto["instalado"] = instalado }
    if let local {
        objeto["local"] = ["rol": "principal", "modalidad": NSNull(), "utilizable": true,
                           "motivo": NSNull(), "archivos": local]
    } else {
        objeto["local"] = NSNull()
    }
    return try JSONDecoder().decode(ItemCatalogo.self, from: JSONSerialization.data(withJSONObject: objeto))
}

private func archivoHF(_ nombre: String, bytes: Int) -> [String: Any] {
    ["id": NSNull(), "nombre": nombre, "ruta": nombre, "bytes": bytes, "sha256": NSNull(),
     "formato": "gguf", "principal": NSNull(), "pickle_scan": NSNull(), "virus_scan": NSNull()]
}

private func entradaArbol(_ ruta: String, tipo: String = "file", bytes: Int? = nil) -> [String: Any] {
    ["ruta": ruta, "tipo": tipo,
     "bytes": bytes.map { $0 as Any } ?? NSNull(),
     "ultimo_commit": ["id": String(repeating: "a", count: 40), "titulo": "carga de pesos",
                       "fecha": "2026-11-20T10:00:00.000Z"]]
}

private func entradaHF(_ ruta: String, tipo: String = "file", bytes: Int? = nil) throws -> EntradaArbolHF {
    try JSONDecoder().decode(
        EntradaArbolHF.self,
        from: JSONSerialization.data(withJSONObject: entradaArbol(ruta, tipo: tipo, bytes: bytes)))
}

private func localHF(_ nombre: String) -> [String: Any] {
    ["nombre": nombre, "revision": "abc", "bytes": 1024, "rol": "principal",
     "modalidad": NSNull(), "fuente": NSNull()]
}

private let partesQ4 = [
    "smollm2-q4_k_m-00001-of-00003.gguf",
    "smollm2-q4_k_m-00002-of-00003.gguf",
    "smollm2-q4_k_m-00003-of-00003.gguf",
]

// MARK: - Modelo puro

@Suite("Fila a plan", .estadoCompartidoEnSerie)
struct HFDescargaPresentacionTests {
    @Test("Una cuantización partida es un solo trabajo con todas sus partes")
    func cuantizacionPartida() throws {
        let item = try itemHF(
            cuantizaciones: ["Q4_K_M", "Q8_0"],
            archivos: partesQ4.map { archivoHF($0, bytes: 100) },
            cabe: [["cuantizacion": "Q4_K_M", "bytes": 300, "archivos": partesQ4,
                    "cabe": true, "motivo": "Cabe con 32K de contexto"]]
        )
        let opcion = try #require(PresentacionDescargaHF.opcion(cuantizacion: "Q4_K_M", item: item))
        #expect(opcion.alcance == .cuantizacion)
        #expect(opcion.archivo == partesQ4[0], "el backend exige la primera parte exacta")
        #expect(opcion.archivos == partesQ4)
        #expect(opcion.partes == 3)
        #expect(opcion.bytes == 300)
        #expect(opcion.cabe == true)
        let resumen = PresentacionDescargaHF.resumen(opcion, item: item)
        #expect(resumen.contains("Cabe en este Mac"))
        #expect(resumen.contains("Simulado/AI/huggingface/hub"))
        #expect(resumen.contains("300"))
    }

    @Test("Sin tabla de encaje se cruzan los GGUF por nombre, sin confundir Q4_K_M con IQ4_XS")
    func sinTablaDeEncaje() throws {
        let item = try itemHF(
            cuantizaciones: ["Q4_K_M"],
            archivos: [archivoHF("model.IQ4_XS.gguf", bytes: 90),
                       archivoHF("model.Q4_K_M.gguf", bytes: 100)]
        )
        let opcion = try #require(PresentacionDescargaHF.opcion(cuantizacion: "Q4_K_M", item: item))
        #expect(opcion.archivo == "model.Q4_K_M.gguf")
        #expect(opcion.archivos == ["model.Q4_K_M.gguf"])
        #expect(opcion.partes == 0)
        #expect(!PresentacionDescargaHF.coincide("model.IQ4_XS.gguf", cuantizacion: "Q4_K_M"))
        #expect(PresentacionDescargaHF.coincide("model.Q4_K_M.gguf", cuantizacion: "Q4_K_M"))
        #expect(!PresentacionDescargaHF.coincide("model-Q4_K_M-extra.gguf", cuantizacion: "Q4_K_M"),
                "la cuantización tiene que cerrar el nombre del peso, no aparecer en medio")
        #expect(PresentacionDescargaHF.coincide("model-Q4_K_M-00001-of-00003.gguf", cuantizacion: "Q4_K_M"),
                "las marcas de un GGUF partido no rompen el emparejamiento")
    }

    @Test("Un repo MLX se planifica como una carpeta completa, no archivo por archivo")
    func repositorioMLX() throws {
        let item = try itemHF(
            formatos: ["mlx", "safetensors"],
            archivos: [archivoHF("4bit/model.safetensors", bytes: 80),
                       archivoHF("4bit/tokenizer.json", bytes: 2)],
            arbol: [entradaArbol("4bit/model.safetensors", bytes: 80),
                    entradaArbol("4bit/config.json", bytes: 2)],
            bytesTotal: 82, cabeAhora: true, libraryName: "mlx"
        )
        let entrada = try #require(item.entradasArbolHF.first { $0.nombre == "model.safetensors" })
        // La fila del archivo no finge que se puede bajar sola: su tamaño, y la
        // descarga real es la carpeta completa.
        #expect(PresentacionDescargaHF.opcion(entrada: entrada, item: item) == nil)
        let texto = PresentacionDescargaHF.resumen(entrada: entrada, opcion: nil, item: item)
        #expect(texto.contains("80 B"))
        #expect(texto.contains("carpeta completa"))
        let completa = PresentacionDescargaHF.opcionRepositorio(item: item)
        #expect(completa.alcance == OpcionDescargaHF.Alcance.repositorio)
        #expect(completa.archivo == nil)
        #expect(completa.titulo == "Carpeta MLX completa")
        #expect(completa.bytes == 82)
        #expect(PresentacionDescargaHF.resumen(completa, item: item).contains("82 B"))
        #expect(PresentacionDescargaHF.estado(completa, item: item) == .descargar)
        #expect(PresentacionDescargaHF.esMLX(item))
    }

    @Test("Un archivo GGUF partido apunta a su cuantización, no a la recomendada")
    func archivoPartido() throws {
        let item = try itemHF(
            cuantizaciones: ["Q4_K_M"],
            archivos: partesQ4.map { archivoHF($0, bytes: 100) },
            arbol: [entradaArbol(partesQ4[1], bytes: 100)]
        )
        let entrada = try #require(item.entradasArbolHF.first)
        let opcion = try #require(PresentacionDescargaHF.opcion(entrada: entrada, item: item))
        #expect(opcion.alcance == .cuantizacion)
        #expect(opcion.archivo == partesQ4[0])
        #expect(opcion.archivos.count == 3)
    }

    @Test("Con varios modelos en la misma cuantización se descarga el de su fila, no el primero")
    func mismoNombreDeCuantizacion() throws {
        let item = try itemHF(
            cuantizaciones: ["Q8_0"],
            archivos: [archivoHF("HighNoise/w-HighNoise-Q8_0.gguf", bytes: 100), archivoHF("LowNoise/w-LowNoise-Q8_0.gguf", bytes: 90)],
            arbol: [entradaArbol("LowNoise/w-LowNoise-Q8_0.gguf", bytes: 90)],
            cabe: [["cuantizacion": "Q8_0", "bytes": 100, "archivos": ["HighNoise/w-HighNoise-Q8_0.gguf"], "cabe": true,
                    "motivo": NSNull()]])
        let entrada = try #require(item.entradasArbolHF.first)
        let opcion = try #require(PresentacionDescargaHF.opcion(entrada: entrada, item: item))
        #expect(opcion.archivo == "LowNoise/w-LowNoise-Q8_0.gguf")
        #expect(opcion.bytes == 90)
        #expect(opcion.cabe == nil)
    }

    @Test("Un archivo auxiliar muestra su propio tamaño y no planifica otra cosa")
    func archivoAuxiliar() throws {
        let item = try itemHF(
            cuantizaciones: ["Q4_K_M"], archivos: partesQ4.map { archivoHF($0, bytes: 100) },
            arbol: [entradaArbol("mmproj-model-f16.gguf", bytes: 12)],
            bytesTotal: 300, cabeAhora: true
        )
        let entrada = try #require(item.entradasArbolHF.first)
        // Sin el arreglo, la fila devolvía la recomendada con los 300 B del repo
        // y su «Descargar» planificaba la cuantización: dos mentiras en una fila.
        #expect(PresentacionDescargaHF.opcion(entrada: entrada, item: item) == nil)
        let texto = PresentacionDescargaHF.resumen(entrada: entrada, opcion: nil, item: item)
        #expect(texto.contains("12 B"))
        #expect(!texto.contains("300"))
        #expect(texto.contains("Incluido con su cuantización"))
    }

    @Test("Un draft MTP con el nombre de la cuantización no es la cuantización principal")
    func draftMTPDelFixture() throws {
        // Fixture real del proyecto: MTP/mtp-Qwen3.8-27B-Q4_0.gguf (1,4 GB) no es
        // Qwen3.8-27B-Q4_0.gguf (16,1 GB). Antes se emparejaba por substring y la
        // fila enseñaba los 16 GB y planificaba la cuantización entera.
        let ficha = try Fixture.decodificar(RespuestaExplorar.self, "hf_ficha_exito")
        let item = try #require(ficha.items.first)
        let draft = try entradaHF("MTP/mtp-Qwen3.8-27B-Q4_0.gguf", bytes: 1_369_590_656)
        #expect(PresentacionDescargaHF.opcion(entrada: draft, item: item) == nil)
        let texto = PresentacionDescargaHF.resumen(entrada: draft, opcion: nil, item: item)
        #expect(texto.contains("1,4 GB"))
        #expect(!texto.contains("16,1 GB"))
        #expect(texto.contains("Incluido con su cuantización"))

        let principal = try #require(PresentacionDescargaHF.opcion(cuantizacion: "Q4_0", item: item))
        #expect(principal.archivos == ["Qwen3.8-27B-Q4_0.gguf"])
        #expect(principal.bytes == 16_056_478_688)
        let mmproj = try entradaHF("mmproj-F16.gguf", bytes: 927_607_488)
        #expect(PresentacionDescargaHF.opcion(entrada: mmproj, item: item) == nil)
    }

    @Test("Un draft con nombre genérico dentro de una carpeta de draft no es la cuantización principal")
    func draftGenericoEnCarpetaDeDraft() throws {
        // Sin mirar la carpeta, `MTP/Qwen3.8-27B-Q4_0.gguf` cerraba con `Q4_0` y la fila
        // enseñaba los 16 GB del peso principal y planificaba ese archivo.
        let ficha = try Fixture.decodificar(RespuestaExplorar.self, "hf_ficha_exito")
        let item = try #require(ficha.items.first)
        for ruta in ["MTP/Qwen3.8-27B-Q4_0.gguf", "draft/Qwen3.8-27B-Q4_0.gguf",
                     "models/dflash/Qwen3.8-27B-Q4_0.gguf"] {
            let entrada = try entradaHF(ruta, bytes: 1_369_590_656)
            #expect(PresentacionDescargaHF.cuantizacion(de: ruta, item: item) == nil, "\(ruta)")
            #expect(PresentacionDescargaHF.opcion(entrada: entrada, item: item) == nil, "\(ruta)")
            let texto = PresentacionDescargaHF.resumen(entrada: entrada, opcion: nil, item: item)
            #expect(texto.contains("1,4 GB"), "\(ruta)")
            #expect(!texto.contains("16,1 GB"), "\(ruta)")
        }
        let principal = try #require(PresentacionDescargaHF.opcion(cuantizacion: "Q4_0", item: item))
        #expect(principal.archivos == ["Qwen3.8-27B-Q4_0.gguf"])
    }

    @Test("Auxiliares y drafts se reconocen por token, también MTP, DFlash, Eagle y Medusa")
    func marcadoresAuxiliares() {
        for ruta in ["mmproj-F16.gguf", "imatrix_unsloth.gguf", "mtp-Qwen-Q4_0.gguf",
                     "MTP/mtp-Qwen-Q4_0.gguf", "model-dflash.gguf", "model-eagle3.gguf",
                     "model-medusa.gguf", "model-draft.gguf", "model-dspark.gguf",
                     "MTP/Qwen-Q4_0.gguf", "models/draft/Qwen-Q4_0.gguf"] {
            #expect(PresentacionDescargaHF.esAuxiliar(ruta), "debía ser auxiliar: \(ruta)")
        }
        for ruta in ["Qwen3.8-27B-Q4_0.gguf", "model-Drafting-7B-Q4_K_M.gguf"] {
            #expect(!PresentacionDescargaHF.esAuxiliar(ruta), "no es auxiliar: \(ruta)")
        }
    }

    @Test("Un nombre repetido en el repo no rompe la suma y conserva el primer tamaño")
    func sumaSinDuplicados() throws {
        let item = try itemHF(
            cuantizaciones: ["Q4_K_M"],
            archivos: [archivoHF("model.Q4_K_M.gguf", bytes: 100),
                       archivoHF("model.Q4_K_M.gguf", bytes: 999)]
        )
        let opcion = try #require(PresentacionDescargaHF.opcion(cuantizacion: "Q4_K_M", item: item))
        #expect(opcion.archivos == ["model.Q4_K_M.gguf"])
        #expect(opcion.bytes == 100)
    }

    @Test("Ya descargado: todas las partes en el inventario; a medias: parcial")
    func estadosInstalado() throws {
        let completas = try itemHF(
            cuantizaciones: ["Q4_K_M"], archivos: partesQ4.map { archivoHF($0, bytes: 100) },
            cabe: [["cuantizacion": "Q4_K_M", "bytes": 300, "archivos": partesQ4,
                    "cabe": true, "motivo": "cabe"]],
            local: partesQ4.map(localHF)
        )
        let opcion = try #require(PresentacionDescargaHF.opcion(cuantizacion: "Q4_K_M", item: completas))
        #expect(PresentacionDescargaHF.estado(opcion, item: completas) == .instalado)

        let parcial = try itemHF(
            cuantizaciones: ["Q4_K_M"], archivos: partesQ4.map { archivoHF($0, bytes: 100) },
            cabe: [["cuantizacion": "Q4_K_M", "bytes": 300, "archivos": partesQ4,
                    "cabe": true, "motivo": "cabe"]],
            local: [localHF(partesQ4[0])]
        )
        #expect(PresentacionDescargaHF.estado(opcion, item: parcial) == .parcial(presentes: 1, total: 3))

        let mlxInstalado = try itemHF(formatos: ["mlx"],
                                      archivos: [archivoHF("4bit/model.safetensors", bytes: 80)],
                                      instalado: true)
        let repositorio = PresentacionDescargaHF.opcionRepositorio(item: mlxInstalado)
        #expect(PresentacionDescargaHF.estado(repositorio, item: mlxInstalado) == .instalado)
    }

    @Test("La raíz del destino se acorta solo para la fila; el tooltip conserva la completa")
    func destinoCorto() {
        #expect(PresentacionDescargaHF.destinoCorto("/Volumes/Simulado/AI/huggingface/hub")
                == "Simulado/AI/huggingface/hub")
        #expect(PresentacionDescargaHF.destinoCorto("/Volumes/Otro") == "Otro")
        #expect(PresentacionDescargaHF.destinoCorto(nil) == nil)
    }

    @Test("Sin destino publicado no se inventa una ruta")
    func sinDestino() throws {
        let item = try itemHF(cuantizaciones: ["Q4_K_M"],
                              archivos: [archivoHF("model.Q4_K_M.gguf", bytes: 100)],
                              destino: nil)
        let opcion = try #require(PresentacionDescargaHF.opcion(cuantizacion: "Q4_K_M", item: item))
        #expect(PresentacionDescargaHF.resumen(opcion, item: item).contains("caché de Hugging Face"))
        #expect(!PresentacionDescargaHF.resumen(opcion, item: item).contains("/Users/"))
    }

    @Test("El gating se declara para el aviso de licencia")
    func gating() throws {
        let manual = try itemHF(cuantizaciones: ["Q4_K_M"],
                                archivos: [archivoHF("model.Q4_K_M.gguf", bytes: 100)],
                                gated: "manual")
        #expect(manual.gated == GatedHF.manual)
        let abierto = try itemHF(gated: false)
        #expect(abierto.gated == .abierto)
    }
}

// MARK: - Flujo real con HF simulado

private struct CapturaPlan: Sendable {
    let datos: Data?
    let orden: OrdenBackend
}

nonisolated private final class GuionPlan: EjecutorBackend, @unchecked Sendable {
    let respuesta: @Sendable (OrdenBackend, Data?) -> RespuestaRunner
    let capturas = CajaCapturas()

    init(_ respuesta: @escaping @Sendable (OrdenBackend, Data?) -> RespuestaRunner) {
        self.respuesta = respuesta
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        capturas.guardar(CapturaPlan(datos: jsonStdin, orden: orden))
        return respuesta(orden, jsonStdin)
    }
}

nonisolated private final class CajaCapturas: @unchecked Sendable {
    private let candado = NSLock()
    private var valores: [CapturaPlan] = []

    func guardar(_ valor: CapturaPlan) {
        candado.lock(); defer { candado.unlock() }
        valores.append(valor)
    }

    func todas() -> [CapturaPlan] {
        candado.lock(); defer { candado.unlock() }
        return valores
    }
}

private func planJSON(_ cambios: (inout [String: Any]) -> Void) throws -> Data {
    var objeto = try Fixture.objeto("plan_exito")
    cambios(&objeto)
    return try JSONSerialization.data(withJSONObject: objeto)
}

@Suite("Flujo del plan", .estadoCompartidoEnSerie)
@MainActor
struct HFDescargaFlujoTests {
    @Test("Planificar una cuantización envía el repo, la revisión y la parte exacta")
    func planificarCuantizacion() async throws {
        let item = try itemHF(cuantizaciones: ["Q4_K_M"],
                              archivos: partesQ4.map { archivoHF($0, bytes: 100) },
                              cabe: [["cuantizacion": "Q4_K_M", "bytes": 300, "archivos": partesQ4,
                                      "cabe": true, "motivo": "cabe"]])
        let datosPlan = try Fixture.datos("plan_exito")
        let guion = GuionPlan { orden, _ in
            RespuestaRunner(orden: orden, codigoSalida: 0, datos: datosPlan)
        }
        let almacen = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: guion))
        let estado = await almacen.prepararPlan(proveedor: .hf, item: item, archivo: partesQ4[1])
        #expect(estado.fase == .listo)
        #expect(estado.respuesta?.estado == .listo)
        // No ha pisado el plan visible de «Usar con».
        #expect(almacen.plan.fase == .inicial)

        let captura = try #require(guion.capturas.todas().first)
        guard case let .planificar(texto) = captura.orden else {
            Issue.record("la orden debía ser planificar"); return
        }
        let objeto = try JSONSerialization.jsonObject(with: Data(texto.utf8))
        let entrada = try #require(objeto as? [String: Any])
        #expect(entrada["origen"] as? String == "hf")
        #expect(entrada["repo"] as? String == item.id)
        #expect(entrada["revision"] as? String == item.revision)
        #expect(entrada["archivo"] as? String == partesQ4[1])
    }

    @Test("Sin conexión: el código del backend llega a la hoja")
    func sinConexion() async throws {
        let item = try itemHF()
        let datos = try planJSON {
            $0["estado"] = "error"
            $0["error"] = ["codigo": "red", "mensaje": "no se pudo conectar con Hugging Face"]
        }
        let guion = GuionPlan { orden, _ in
            RespuestaRunner(orden: orden, codigoSalida: 1, datos: datos)
        }
        let almacen = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: guion))
        let estado = await almacen.prepararPlan(proveedor: .hf, item: item, archivo: nil)
        #expect(estado.fase == .error("no se pudo conectar con Hugging Face"))
        #expect(estado.codigo == "red")
    }

    @Test("Licencia: requiere_cuenta conserva su mensaje y su código")
    func licencia() async throws {
        let item = try itemHF()
        let datos = try planJSON {
            $0["estado"] = "requiere_cuenta"
            $0["error"] = ["codigo": "cuenta", "mensaje": "Hugging Face exige aceptar la licencia"]
        }
        let guion = GuionPlan { orden, _ in
            RespuestaRunner(orden: orden, codigoSalida: 1, datos: datos)
        }
        let almacen = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: guion))
        let estado = await almacen.prepararPlan(proveedor: .hf, item: item, archivo: nil)
        #expect(estado.fase == .requiereCuenta("Hugging Face exige aceptar la licencia"))
        #expect(estado.codigo == "cuenta")
    }

    @Test("Sin espacio: el plan se detiene con su estado propio y la hoja lo explica")
    func sinEspacio() async throws {
        let item = try itemHF()
        let mensaje = "El destino necesita 1,0 GB y solo quedan 0,5 GB libres; libera espacio o elige otro destino."
        let datos = try planJSON {
            $0["estado"] = "error"
            $0["error"] = ["codigo": "espacio", "mensaje": mensaje]
            var destino = ($0["destino"] as? [String: Any]) ?? [:]
            destino["bytes_necesarios"] = 1_073_741_824
            destino["bytes_disponibles"] = 536_870_912
            destino["volumen_montado"] = true
            $0["destino"] = destino
        }
        let guion = GuionPlan { orden, _ in
            RespuestaRunner(orden: orden, codigoSalida: 1, datos: datos)
        }
        let almacen = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: guion))
        let estado = await almacen.prepararPlan(proveedor: .hf, item: item, archivo: nil)
        #expect(estado.fase == .error(mensaje))
        #expect(estado.codigo == "espacio")
        #expect(estado.respuesta == nil)
    }

    @Test("El plan conserva el archivo fijado al ir a Descargas")
    func entradaConservaArchivo() throws {
        var objeto = try Fixture.objeto("plan_exito")
        var referencia = try #require(objeto["referencia"] as? [String: Any])
        var hf = try #require(referencia["hf"] as? [String: Any])
        hf["archivo"] = partesQ4[0]
        referencia["hf"] = hf
        objeto["referencia"] = referencia
        let plan = try JSONDecoder().decode(RespuestaPlan.self, from: JSONSerialization.data(withJSONObject: objeto))
        let entrada = AlmacenDescargas.entrada(desde: plan)
        #expect(entrada.json.contains("\"archivo\":\"\(partesQ4[0])\""))
    }
}

// MARK: - Aviso de espacio

@Suite("Aviso de espacio", .estadoCompartidoEnSerie)
struct HFAvisoEspacioTests {
    @Test("Distingue volumen sin montar, espacio insuficiente, libre y sin dato")
    func estados() {
        #expect(AvisoEspacioPlan.estado(
            DestinoPlan(ruta: nil, volumenMontado: nil, bytesNecesarios: nil, bytesDisponibles: 100)
        ) == .sinNecesario)
        #expect(AvisoEspacioPlan.estado(
            DestinoPlan(ruta: nil, volumenMontado: false, bytesNecesarios: 100, bytesDisponibles: nil)
        ) == .sinVolumen)
        #expect(AvisoEspacioPlan.estado(
            DestinoPlan(ruta: nil, volumenMontado: true, bytesNecesarios: 100, bytesDisponibles: 40)
        ) == .sinEspacio(necesario: 100, disponible: 40))
        #expect(AvisoEspacioPlan.estado(
            DestinoPlan(ruta: nil, volumenMontado: true, bytesNecesarios: 100, bytesDisponibles: 400)
        ) == .disponible(400))
        #expect(AvisoEspacioPlan.estado(
            DestinoPlan(ruta: nil, volumenMontado: nil, bytesNecesarios: 100, bytesDisponibles: nil)
        ) == .sinDato(necesario: 100))
    }
}

// MARK: - La vista

@Suite("Fila pintada", .estadoCompartidoEnSerie)
struct HFDescargaVistaTests {
    @Test("El etiquetado accesible no anuncia descarga cuando la fila no tiene acción")
    func etiquetaSinAccion() {
        #expect(FilaDescargaHF.estadoTexto(.descargar, hayDescarga: true) == "listo para descargar")
        #expect(FilaDescargaHF.estadoTexto(.descargar, hayDescarga: false) == "sin descarga propia")
        #expect(FilaDescargaHF.estadoTexto(.parcial(presentes: 1, total: 3), hayDescarga: false)
                == "1 de 3 ya en el inventario")
        #expect(FilaDescargaHF.estadoTexto(.instalado, hayDescarga: false) == "en el inventario")
    }

    @Test("La cabecera del plan distingue carga, error y propuesta lista")
    func subtituloDeFase() {
        #expect(HojaPlan.subtitulo(.cargando)?.contains("está mirando") == true)
        #expect(HojaPlan.subtitulo(.error("fallo", codigo: "red")) == nil, "el error lo cuenta su bloque, una sola vez")
        #expect(HojaPlan.subtitulo(.listo) == "Todavía no se ha descargado nada.")
    }

    @Test("La fila se pinta en sus cuatro estados, con y sin acción")
    @MainActor
    func renderFila() async throws {
        _ = FuentesBrida.registrar()
        let salida = FileManager.default.temporaryDirectory
            .appendingPathComponent("hf-desc-filas-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: salida) }
        await AlmacenIconoRaster.compartido.precargar(
            iconos: [.planificarDescarga, .inventario], lados: [12, 24]
        )
        let filas: [(String, EstadoDescargaHF, (() -> Void)?)] = [
            ("descargar", .descargar, {}),
            ("sin-accion", .descargar, nil),
            ("parcial", .parcial(presentes: 1, total: 3), {}),
            ("inventario", .instalado, nil),
        ]
        for (nombre, estado, accion) in filas {
            let vista = VStack(alignment: .leading, spacing: 0) {
                FilaDescargaHF(
                    titulo: "Q4_K_M",
                    detalle: "100,6 MB · Cabe en este Mac · va a DiscoTrabajo/AI/huggingface/hub",
                    estado: estado,
                    descargar: accion,
                    verInventario: {}
                )
                ReglaBrida()
            }
            .padding(.horizontal, Estilo.espacioMargen)
            .frame(width: 520, alignment: .leading)
            .background(Estilo.fondo)
            let ancho = try Self.render(
                vista, ancho: 520, destino: salida.appending(path: "\(nombre).png"), alto: 84)
            #expect(ancho == 520)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: salida.path).count == filas.count)
    }

    @MainActor
    static func render<V: View>(_ vista: V, ancho: Int, destino: URL, alto: Int) throws -> Int {
        let renderer = ImageRenderer(content: vista)
        renderer.scale = 1
        guard let cgImage = renderer.cgImage else {
            throw NSError(domain: "HFDescarga", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "ImageRenderer no produjo píxeles"])
        }
        let mapa = NSBitmapImageRep(cgImage: cgImage)
        guard let png = mapa.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "HFDescarga", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "AppKit no pudo codificar el PNG"])
        }
        try png.write(to: destino, options: .atomic)
        return mapa.pixelsWide
    }
}

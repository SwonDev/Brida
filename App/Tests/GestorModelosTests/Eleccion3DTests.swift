//
//  Eleccion3DTests.swift — con qué modelo empieza el Estudio 3D y qué falta para usarlo
//
//  `generar_recursos_3d_real.json` es la parte 3D de una captura de
//  `generar-recursos --json`. Los pesos los simula un lote sembrado.
//

import Foundation
import GestorModelosCore
@testable import GestorModelos
import Testing

@Suite("Estudio 3D: elección de modelo y descarga de sus pesos", .estadoDePruebaPropio)
@MainActor
struct Eleccion3DTests {
    static func recursos(instalados: Set<String> = []) throws -> RespuestaRecursos3D {
        var objeto = try Fixture.objeto("generar_recursos_3d_real")
        var motores = try #require(objeto["motores"] as? [String: [String: Any]])
        for id in instalados { motores[id]?["instalado"] = true }
        objeto["motores"] = motores
        // El nombre que publican las plantillas.
        let nombres = ["trellis-malla": "TRELLIS.2 4B", "idol-splat": "Idol"]
        objeto["plantillas"] = try #require(objeto["plantillas"] as? [[String: Any]]).map { plantilla in
            guard let nombre = nombres[plantilla["id"] as? String ?? ""] else { return plantilla }
            return plantilla.merging(["modelo_oficial": ["nombre": nombre]]) { $1 }
        }
        return try JSONDecoder().decode(RespuestaRecursos3D.self, from: Fixture.datos(objeto))
    }

    static let completo = #"{"version_contrato": 1, "estado": "completo", "faltan": [], "bytes": 0}"#
    static let faltan = #"""
        {"version_contrato": 1, "estado": "preparado", "titulo": "TRELLIS.2 4B", "grupo_id": "0123456789abcdef",
         "confirmacion": {"requerida": true, "huella": "sha256:x", "confirmado": false},
         "faltan": [{"nombre": "TRELLIS.2-4B", "repo": "microsoft/TRELLIS.2-4B", "bytes": 16200000000},
                    {"nombre": "dinov3-vitl16", "repo": "facebook/dinov3-vitl16-pretrain-lvd1689m", "bytes": 1212559808}],
         "bytes": 18042196658,
         "condiciones": [{"repo": "microsoft/TRELLIS.2-4B", "licencia": "MIT", "url": "https://huggingface.co/microsoft/TRELLIS.2-4B",
                          "uso_comercial": "libre", "acceso": false},
                         {"repo": "facebook/dinov3-vitl16-pretrain-lvd1689m", "licencia": "DINOv3 License",
                          "url": "https://huggingface.co/facebook/dinov3-vitl16-pretrain-lvd1689m", "uso_comercial": "libre", "acceso": true}]}
        """#

    static func almacen(instalados: Set<String>, pesos: String = completo) throws -> AlmacenEstudio3D {
        let respuesta = try JSONDecoder().decode(RespuestaComponentes.self, from: Data(pesos.utf8))
        var lotes: [String: AlmacenLoteDescarga] = [:]
        let almacen = AlmacenEstudio3D(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
                                       raizGaleria: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        almacen.loteDePlantilla = { plantilla in
            if let lote = lotes[plantilla.id] { return lote }
            let lote = AlmacenLoteDescarga(lote: plantilla.id, cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }))
            lote.sembrar(respuesta)
            lotes[plantilla.id] = lote
            return lote
        }
        almacen.recursos = try recursos(instalados: instalados)
        almacen.carga = .listo
        return almacen
    }

    @Test("Se empieza por TRELLIS.2, salvo que solo esté instalado el motor de IDOL",
          arguments: [([], "trellis-malla"), (["idol-sdk"], "idol-splat"), (["trellis-silicon"], "trellis-malla"),
                      (["idol-sdk", "trellis-silicon"], "trellis-malla")] as [(Set<String>, String)])
    func partida(instalados: Set<String>, esperada: String) throws {
        let recursos = try Self.recursos(instalados: instalados)
        #expect(Plan3D.plantillas(recursos).map(\.id) == ["trellis-malla", "idol-splat"])
        #expect(Plan3D.dePartida(recursos)?.id == esperada)
        #expect(try Self.almacen(instalados: instalados).plantilla?.id == esperada)
    }

    @Test("Cambiar de modelo cambia sus parámetros, su ficha y sus pesos")
    func cambio() throws {
        let almacen = try Self.almacen(instalados: ["idol-sdk", "trellis-silicon"])
        almacen.elegir(plantilla: "trellis-malla")
        #expect(almacen.parametros.texto("pipeline") == "512" && almacen.parametros.numero("gaussianos") == nil)
        #expect(almacen.pesos?.lote == "trellis-malla")
        #expect(almacen.ficha.formato == "GLB (malla texturizada)")
        #expect(almacen.ficha.instalacion == "Motor y pesos instalados")

        almacen.elegir(plantilla: "idol-splat")
        #expect(almacen.parametros.texto("pipeline") == nil && almacen.parametros.numero("gaussianos") == 262_144)
        #expect(almacen.pesos?.lote == "idol-splat")
        #expect(almacen.ficha.formato == "PLY (Gaussian Splatting)")
    }

    @Test("Sin los pesos no se genera, y se dice qué falta")
    func faltanPesos() throws {
        let almacen = try Self.almacen(instalados: ["trellis-silicon"], pesos: Self.faltan)
        #expect(almacen.motivoBloqueo?.contains("TRELLIS.2") == true)
        #expect(almacen.ficha.instalacion == "Motor instalado · faltan los pesos")
        let listo = try Self.almacen(instalados: ["trellis-silicon"])
        #expect(listo.motivoBloqueo == TextosZona02c.t("3d.elige-imagen"))
    }

    @Test("Una receta de IDOL se recupera aunque el Estudio esté en TRELLIS.2")
    func recetaDelOtroModelo() throws {
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let carpeta = raiz.appendingPathComponent("3d/2026-12-01/splat", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let salida = carpeta.appendingPathComponent("salida.ply")
        try Data().write(to: salida)
        let receta: [String: Any] = ["tipo": "3d", "modo": "img2splat", "plantilla": ["id": "idol-splat", "version": 1],
                                     "parametros": ["pasos": 10], "salidas": [["ruta": salida.path]]]
        try JSONSerialization.data(withJSONObject: receta).write(to: carpeta.appendingPathComponent("receta.json"))

        let almacen = AlmacenEstudio3D(raizGaleria: raiz)
        almacen.recursos = try Self.recursos(instalados: ["idol-sdk", "trellis-silicon"])
        almacen.elegir(plantilla: "trellis-malla")
        almacen.leerGaleria()
        almacen.seleccionGaleria = "splat"
        #expect(almacen.errorEnvio == nil)
        #expect(almacen.plantilla?.id == "idol-splat" && almacen.pasos == 10)
    }
}

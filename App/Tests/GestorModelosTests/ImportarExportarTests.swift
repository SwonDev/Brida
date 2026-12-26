//
//  ImportarExportarTests.swift — copia versionada
//
//  La fixture con secretos comprueba que el esquema cerrado los descarta; el
//  JSON corrupto se rechaza sin efectos y la ida y vuelta conserva lo que sí
//  debe viajar. El manifiesto solo prepara planes de `planificar`, nunca
//  descarga.
//

import Foundation
@testable import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Importar y exportar", .estadoDePruebaPropio)
struct ImportarExportarTests {
    private let secretos = [
        "token": "sk-super-secreto",
        "ruta": "/Users/usuario-prueba/privado",
        "prompt": "prompt confidencial del usuario",
    ]

    private func manifiestoConSecretos() -> [String: Any] {
        var objeto: [String: Any] = [
            "origen": "hf", "id": "org/modelo", "revision": "abc123",
            "hash": "sha256:1234", "motor": "mlx-lm",
        ]
        for (clave, valor) in secretos { objeto[clave] = valor }
        return objeto
    }

    @Test("La fixture con secretos no exporta token, ruta ni prompt")
    func secretosNoSeExportan() throws {
        let modelo = try #require(ExportadorBrida.modeloManifiesto(desde: manifiestoConSecretos()))
        let documento = DocumentoBrida(manifiesto: [modelo], favoritos: EstadoFavoritos.vacio)
        let texto = String(decoding: try #require(documento.codificada()), as: UTF8.self)
        for valor in secretos.values {
            #expect(!texto.contains(valor), "Se filtró \(valor)")
        }
        for clave in secretos.keys {
            #expect(!texto.contains(clave), "Se exportó la clave \(clave)")
        }
        #expect(texto.contains("sha256:1234"))
        #expect(texto.contains("mlx-lm"))
    }

    @Test("El perfil viaja en la copia y vuelve idéntico")
    func perfilEnLaCopia() throws {
        let perfil = PerfilInferenciaRespaldo(
            modeloId: "modelo-g2", motor: "omlx", preset: "equilibrado",
            temperatura: 0.35, topP: 0.8, topK: 0, penalizacionRepeticion: 1.05,
            contexto: 32_768, maxTokens: 2_048,
            promptSistema: "Responde en español.", plantillaChat: ""
        )
        let documento = try ExportadorBrida.construirDocumentoCompleto(
            generado: "2026-11-28T18:00:00Z",
            preferencias: PreferenciasExportadas(),
            ajustesExtendidos: AjustesExtendidosExportados(),
            manifiesto: [], favoritos: EstadoFavoritos.vacio, conversaciones: [], coleccionesX: [],
            perfilesInferencia: [perfil], recetasModelos: [], cuentasReferencia: []
        )
        let datos = try #require(documento.codificada())
        let leido = try #require(try ExportadorBrida.importar(datos).get())
        #expect(leido.perfilesInferencia == [perfil])
        let texto = String(decoding: datos, as: UTF8.self)
        #expect(!texto.contains("/Users/") && !texto.contains("sk-"))
    }

    @Test("Un perfil fuera de rango se rechaza antes de aplicarse")
    func perfilFueraDeRangoRechazado() throws {
        let malo = PerfilInferenciaRespaldo(modeloId: "m", temperatura: 3.0)
        #expect(!malo.esValido)
        let documento = try ExportadorBrida.construirDocumentoCompleto(
            generado: "2026-11-28T18:00:00Z",
            preferencias: PreferenciasExportadas(),
            ajustesExtendidos: AjustesExtendidosExportados(),
            manifiesto: [], favoritos: EstadoFavoritos.vacio, conversaciones: [], coleccionesX: [],
            perfilesInferencia: [malo], recetasModelos: [], cuentasReferencia: []
        )
        guard case .failure(let error) = ExportadorBrida.importar(documento.codificada()) else {
            Issue.record("Se aceptó un perfil con temperatura 3,0")
            return
        }
        #expect(error == .esquemaInvalido)
    }

    @Test("Un JSON corrupto o de otra versión se rechaza sin efectos")
    func corruptoRechazado() {
        #expect(ExportadorBrida.importar(nil).isFailure)
        #expect(ExportadorBrida.importar(Data("no es json".utf8)).isFailure)
        #expect(ExportadorBrida.importar(Data("{}".utf8)).isFailure)
        var otro = DocumentoBrida()
        otro.version = 99
        guard case .failure(let error) = ExportadorBrida.importar(otro.codificada()) else {
            Issue.record("Se aceptó una versión futura")
            return
        }
        #expect(error == .versionNoSoportada(99))
    }

    @Test("La lectura conserva el descriptor si cambian la ruta por un enlace")
    func lecturaPorDescriptorAbierto() throws {
        let gestor = FileManager.default
        let temporal = ProcessInfo.processInfo.environment["TMPDIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? gestor.temporaryDirectory
        let carpeta = temporal.appendingPathComponent("jd-fix-s95-\(UUID())", isDirectory: true)
        try gestor.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? gestor.removeItem(at: carpeta) }

        let url = carpeta.appendingPathComponent("brida.json")
        let reemplazo = carpeta.appendingPathComponent("decoy.json")
        let original = Data("{\"tipo\":\"original\"}".utf8)
        try original.write(to: url)
        try Data("{\"tipo\":\"reemplazo\"}".utf8).write(to: reemplazo)

        let resultado = ExportadorBrida.leerSeguro(de: url, despuesDeAbrir: {
            try? gestor.removeItem(at: url)
            try? gestor.createSymbolicLink(at: url, withDestinationURL: reemplazo)
        })

        #expect((try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true)
        #expect(resultado == .success(original))
    }

    @Test("La ida y vuelta conserva preferencias, manifiesto y favoritos")
    func idaYVuelta() throws {
        var preferencias = PreferenciasExportadas()
        preferencias.tema = "coral"
        preferencias.icono = "violeta"
        preferencias.tamanoTexto = "amplio"
        let favoritos = EstadoFavoritos(
            favoritos: [FavoritoBrida(proveedor: .civitai, modeloId: "77", titulo: "Estilo")],
            colecciones: [ColeccionBrida(id: "c1", nombre: "Pruebas")]
        )
        let documento = DocumentoBrida(
            generado: "2026-11-25T00:00:00Z", preferencias: preferencias,
            manifiesto: [ModeloManifiesto(origen: "civitai", id: "77", revision: "v2", motor: "comfyui")],
            favoritos: favoritos
        )
        guard case .success(let leido) = ExportadorBrida.importar(documento.codificada()) else {
            Issue.record("No se pudo importar una copia válida")
            return
        }
        #expect(leido == documento)
        #expect(leido.preferencias.tema == "coral")
        #expect(leido.favoritos?.favoritos.count == 1)
    }

    @Test("El manifiesto genera planes de `planificar` sin ejecutarlos")
    func planesB2() {
        let planes = ExportadorBrida.planesB2(desde: [
            ModeloManifiesto(origen: "hf", id: "org/modelo", revision: "abc"),
            ModeloManifiesto(origen: "civitai", id: "77", revision: "v2"),
            ModeloManifiesto(origen: "otro", id: "xxx"),
        ])
        #expect(planes.count == 2)
        #expect(planes[0].json.contains("\"repo\""))
        #expect(planes[1].json.contains("\"modelo\""))
    }
}

private extension Result {
    var isFailure: Bool {
        if case .failure = self { return true }
        return false
    }
}

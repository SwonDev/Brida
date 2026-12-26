//
//  LectorGLBTests.swift — lector de GLB
//
//  Cubre las tres fixtures GLB sintéticas (texturizada, sólo geometría y
//  segmentada) y los rechazos del contenedor: archivo ausente, corto, firma
//  incorrecta, versión distinta de 2 y recursos externos al archivo. Ninguna
//  prueba lanza TRELLIS ni descarga pesos; los GLB son diminutos y sintéticos.
//

import Foundation
import GestorModelosCore
import Testing

@Suite("LectorGLB abre las fixtures y rechaza lo inválido", .estadoDePruebaPropio)
struct LectorGLBTests {
    /// Las fixtures viven junto a esta prueba; la ruta se resuelve desde el propio
    /// archivo para no depender del bundle de pruebas.
    private func fixture(_ nombre: String) throws -> URL {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
            .appendingPathComponent(nombre)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw FixtureError.faltaFixture(nombre)
        }
        return url
    }

    @Test("La malla texturizada se resume como PBR con su textura e imagen")
    func texturizada() throws {
        let resumen = try LectorGLB.leer(try fixture("malla_texturizada.glb"))
        #expect(resumen.version == 2)
        #expect(resumen.meshes == 1)
        #expect(resumen.primitivas == 1)
        #expect(resumen.texturizada)
        #expect(resumen.texturas >= 1)
        #expect(resumen.imagenes >= 1)
    }

    @Test("La malla sólo de geometría no se marca como texturizada")
    func soloGeometria() throws {
        let resumen = try LectorGLB.leer(try fixture("malla_geometria.glb"))
        #expect(resumen.meshes >= 1)
        #expect(!resumen.texturizada)
    }

    @Test("La malla segmentada cuenta sus varias mallas y primitivas")
    func segmentada() throws {
        let resumen = try LectorGLB.leer(try fixture("malla_segmentada.glb"))
        #expect(resumen.meshes >= 2)
        #expect(resumen.primitivas >= resumen.meshes)
    }

    @Test("Un archivo ausente falla como ilegible")
    func ausente() {
        #expect(throws: LectorGLError.ilegible) {
            try LectorGLB.leer(URL(fileURLWithPath: "/no-existe-\(UUID().uuidString).glb"))
        }
    }

    @Test("Un archivo menor de 20 bytes es corto, no GLB")
    func corto() throws {
        let url = try escribir(Data("corto".utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: LectorGLError.corto) { try LectorGLB.leer(url) }
    }

    @Test("Una firma que no es «glTF» se rechaza")
    func magia() throws {
        let url = try escribir(Data("NOESGLTF!!!________________".utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: LectorGLError.magia) { try LectorGLB.leer(url) }
    }

    @Test("Una versión glTF distinta de 2 se rechaza")
    func versionDistinta() throws {
        let url = try escribir(try glb(raiz: raizMinima, version: 1))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: LectorGLError.version(1)) { try LectorGLB.leer(url) }
    }

    @Test("La longitud declarada que no coincide con el archivo se rechaza")
    func longitudErronea() throws {
        let url = try escribir(try glb(raiz: raizMinima, longitud: 999_999))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: LectorGLError.longitud) { try LectorGLB.leer(url) }
    }

    @Test("El primer chunk que no es JSON se rechaza")
    func chunkNoJSON() throws {
        let url = try escribir(try glb(raiz: raizMinima, tipoJSON: 0x004E_4942))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: LectorGLError.chunkJSON) { try LectorGLB.leer(url) }
    }

    @Test("Un chunk BIN que anuncia más bytes de los que quedan se rechaza")
    func chunkFueraDeRango() throws {
        let url = try escribir(try glb(raiz: raizMinima, bin: Data([0xAB, 0xCD]), longitudBin: 5000))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: LectorGLError.chunkRango) { try LectorGLB.leer(url) }
    }

    @Test("Un JSON sin la escena glTF mínima se rechaza")
    func jsonSinEscena() throws {
        let url = try escribir(try glb(raiz: ["asset": ["version": "2.0"]]))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: LectorGLError.jsonInvalido) { try LectorGLB.leer(url) }
    }

    @Test("Un GLB por encima del límite de lectura se rechaza")
    func demasiadoGrande() throws {
        let url = try escribir(try glb(raiz: raizMinima))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: LectorGLError.demasiadoGrande) { try LectorGLB.leer(url, limite: 10) }
    }

    @Test("Un buffer con uri externo al archivo se rechaza")
    func referenciaExterna() throws {
        let raiz: [String: Any] = ["asset": ["version": "2.0"], "scenes": [["nodes": []]], "nodes": [[:]],
                                   "meshes": [[:]], "buffers": [["uri": "fuera.bin", "byteLength": 4]]]
        let json = try JSONSerialization.data(withJSONObject: raiz)
        var glb = Data("glTF".utf8)
        glb.append(contentsOf: u32(2))                 // versión
        glb.append(contentsOf: u32(UInt32(12 + 8 + json.count)))
        glb.append(contentsOf: u32(UInt32(json.count)))
        glb.append(Data("JSON".utf8))
        glb.append(json)
        let url = try escribir(glb)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: LectorGLError.referenciaExterna) { try LectorGLB.leer(url) }
    }

    private func escribir(_ datos: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("glb-prueba-\(UUID().uuidString).glb")
        try datos.write(to: url)
        return url
    }

    private func u32(_ valor: UInt32) -> [UInt8] {
        withUnsafeBytes(of: valor.littleEndian) { Array($0) }
    }

    /// Escena glTF mínima válida: asset, scenes, nodes y meshes (lo que exige el lector).
    private var raizMinima: [String: Any] {
        ["asset": ["version": "2.0"], "scene": 0,
         "scenes": [["nodes": [0]]],
         "nodes": [["mesh": 0]],
         "meshes": [["primitives": [["attributes": ["POSITION": 0]]]]]
        ]
    }

    /// Construye un GLB a partir de su JSON y un chunk BIN opcional; versión, longitud y tipos
    /// de chunk se pueden forjar para provocar cada rechazo del contenedor.
    private func glb(raiz: [String: Any], version: UInt32 = 2, longitud: UInt32? = nil,
                     tipoJSON: UInt32 = 0x4E4F_534A, bin: Data? = nil, longitudBin: UInt32? = nil) throws -> Data {
        let json = try JSONSerialization.data(withJSONObject: raiz, options: [])
        var cuerpo = Data()
        cuerpo.append(contentsOf: u32(UInt32(json.count)))
        cuerpo.append(contentsOf: u32(tipoJSON))
        cuerpo.append(json)
        if let bin {
            cuerpo.append(contentsOf: u32(longitudBin ?? UInt32(bin.count)))
            cuerpo.append(contentsOf: u32(0x004E_4942))
            cuerpo.append(bin)
        }
        var salida = Data("glTF".utf8)
        salida.append(contentsOf: u32(version))
        salida.append(contentsOf: u32(longitud ?? UInt32(12 + cuerpo.count)))
        salida.append(cuerpo)
        return salida
    }
}
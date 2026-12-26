//
//  TresDTests.swift — pestaña 3D contra el contrato real de `generar`
//
//  La fixture `recursos_3d_real.json` es una captura en solo lectura de
//  `generar-recursos --json`. El PLY y la cámara son sintéticos y pequeños;
//  ninguna prueba lanza IDOL ni descarga pesos.
//

import AppKit
import Foundation
import GestorModelosCore
import MetalKit
import SceneKit
import SwiftUI
@testable import GestorModelos
import Testing

nonisolated private enum EntornoPLYReal {
    static func contiene(_ nombre: String) -> Bool {
        guard let valor = ProcessInfo.processInfo.environment[nombre] else { return false }
        return !valor.isEmpty
    }

    static func valor(_ nombre: String) -> String? {
        guard let valor = ProcessInfo.processInfo.environment[nombre], !valor.isEmpty else { return nil }
        return valor
    }

    static var mallasCompletas: Bool {
        contiene("BRIDA_MALLA_GLB") && contiene("BRIDA_MALLA_OBJ") && contiene("BRIDA_MALLA_USDZ")
    }
}

@Suite("3D — contrato real, parámetros y PLY", .serialized, .estadoDePruebaPropio)
struct TresDTests {
    private func recursos() throws -> RespuestaRecursos3D {
        try Fixture.decodificar(RespuestaRecursos3D.self, "recursos_3d_real")
    }

    private func objeto(_ datos: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
    }

    @Test("El inventario real publica img2splat sin prompt ni modelo")
    func plantilla() throws {
        let r = try recursos()
        let plantillas = Plan3D.plantillas(r)
        #expect(plantillas.count == 1)
        let plantilla = try #require(plantillas.first)
        #expect(plantilla.id == "idol-splat" && plantilla.version == 1)
        #expect(plantilla.tipo == "3d" && plantilla.modo == "img2splat")
        #expect(plantilla.motor == "idol-sdk")
        #expect(plantilla.entradasRequeridas == ["imagen"])
        #expect(!plantilla.requierePrompt && !plantilla.requiereModelo)
        #expect(plantilla.parametros["modo_entrada"]?.valores == ["synthetic", "real"])
        #expect(plantilla.parametros["gaussianos"]?.multiplo == 32)
        #expect(plantilla.parametros["gaussianos"]?.defecto == .numero(262_144))
        #expect(r.motores["idol-sdk"]?.instalado == true)
    }

    @Test("La entrada usa 3d/img2splat y solo las claves aceptadas")
    func entrada() throws {
        let plantilla = try #require(Plan3D.plantillas(recursos()).first)
        #expect(plantilla.parametros["seed"]?.tipo == "semilla")
        #expect(plantilla.parametros["seed"]?.tipo == "semilla")
        var parametros = Plan3D.inicial(plantilla)
        let entrada = try #require(Plan3D.entrada(plantilla: plantilla, parametros: parametros,
                                                  rutaImagen: "/volumen-simulado/AI/generaciones/entradas/a.png",
                                                  semilla: 424_242))
        #expect(Set(entrada.parametros.keys) == Set(["modo_entrada", "pasos", "gaussianos", "cfg", "seed"]))
        let json = try objeto(JSONEncoder().encode(entrada))
        #expect(json["tipo"] as? String == "3d")
        #expect(json["modo"] as? String == "img2splat")
        #expect(json["motor_id"] as? String == "idol-sdk")
        #expect(json["prompt"] == nil)
        let plantillaJson = try #require(json["plantilla"] as? [String: Any])
        #expect(Set(plantillaJson.keys) == Set(["id", "version"]))
        #expect(json.keys.contains("modelo"))
        #expect(json["modelo"] is NSNull)
        let parametrosJson = try #require(json["parametros"] as? [String: Any])
        #expect(Set(parametrosJson.keys) == Set(["modo_entrada", "pasos", "gaussianos", "cfg", "seed"]))
        let entradas = try #require(json["entradas"] as? [[String: Any]])
        #expect(entradas.count == 1 && entradas.first?["rol"] as? String == "imagen")
        // Un prompt inventado no se envía y un modo distinto no se construye.
        parametros.valores["modo_entrada"] = .texto("fuera-del-lista")
        #expect(Plan3D.entrada(plantilla: plantilla, parametros: parametros,
                               rutaImagen: "/a.png", semilla: nil) == nil)
    }

    @Test("El preajuste Rápido respeta la rejilla y la plantilla")
    func preajustes() throws {
        let plantilla = try #require(Plan3D.plantillas(recursos()).first)
        #expect(Plan3D.preajustes.map(\.titulo) == ["Predeterminado", "Rápido"])
        var parametros = Plan3D.inicial(plantilla)
        Plan3D.aplicar(Plan3D.preajustes[1], a: &parametros, plantilla: plantilla)
        #expect(parametros.numero("pasos") == 10)
        #expect(parametros.numero("gaussianos") == 65_536)
        #expect(Int(parametros.numero("gaussianos") ?? 0) % 32 == 0)
        #expect(Plan3D.entero(65_537, regla: plantilla.parametros["gaussianos"]) == 65_536)
        #expect(Plan3D.real(10.7, regla: plantilla.parametros["cfg"]) == 10)
        #expect(Plan3D.estimacionMemoria(gaussianos: 262_144).contains("26 GB"))
    }

    @Test("Solo PNG, JPEG y WebP reales")
    func formatos() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        #expect(Plan3D.FormatoImagen.detectar(png) == .png)
        #expect(Plan3D.FormatoImagen.detectar(Data([0xFF, 0xD8, 0xFF])) == .jpeg)
        #expect(Plan3D.FormatoImagen.detectar(Data("RIFF....WEBP".utf8)) == .webp)
        #expect(Plan3D.FormatoImagen.detectar(Data("OggS....".utf8)) == nil)
        let url = URL(fileURLWithPath: "/tmp/imagen.gif")
        #expect(Plan3D.motivoImagen(url, bytes: 100, firma: nil,
                                    limite: 32 * 1024 * 1024)?.contains("Solo PNG") == true)
        let pngURL = URL(fileURLWithPath: "/tmp/imagen.png")
        #expect(Plan3D.motivoImagen(pngURL, bytes: 100, firma: .png, limite: 32 * 1024 * 1024) == nil)
        #expect(Plan3D.motivoImagen(pngURL, bytes: 33 * 1024 * 1024, firma: .png,
                                    limite: 32 * 1024 * 1024)?.contains("límite") == true)
    }

    @Test("El lector obtiene la nube del PLY sintético sin inventar datos")
    func lectorPLY() throws {
        guard let url = Bundle.module.url(forResource: "idol_muestra", withExtension: "ply") else {
            throw FixtureError.faltaFixture("idol_muestra.ply")
        }
        let datos = try Data(contentsOf: url)
        #expect(LectorPLY.esPLY(datos))
        let nube = try LectorPLY.leer(datos)
        #expect(nube.cantidad == 256)
        #expect(nube.posiciones.count == 768)
        #expect(nube.colores.count == 768)
        #expect(nube.opacidad.count == 256)
        #expect(nube.escalas.count == 768 && nube.rotaciones.count == 1024)
        #expect(nube.cantidadArchivo == 256 && nube.gaussianosOcultos == 0)
        #expect(nube.posiciones.allSatisfy { abs($0) <= 1.01 })
        #expect(nube.colores.allSatisfy { $0 >= 0 && $0 <= 1 })
        #expect(nube.opacidad.allSatisfy { $0 > 0 && $0 <= 1 })
        let malo = try? LectorPLY.leer(Data("no es ply".utf8))
        #expect(malo == nil)
    }

    @Test("El visor convierte la nube OpenCV sin invertir su forma ni las SH")
    func convertirOpenCV() throws {
        let qz = Float(0.3)
        let qy = Float(0.2)
        let qx = Float(0.1)
        let qw = sqrt(1 - qx * qx - qy * qy - qz * qz)
        let coeficientes = (0..<45).map(Float.init)
        let nube = try NubeSplat(posiciones: [1, 2, 3], colores: [0.2, 0.4, 0.6],
                                 opacidad: [1], escalas: [-2, -2, -2],
                                 rotaciones: [qx, qy, qz, qw],
                                 coeficientesSH: coeficientes, gradoSH: 3)

        let convertida = try nube.convertidaDeOpenCV()
        let signos: [Float] = [-1, -1, 1, -1, 1, 1, -1, 1, -1, 1, -1, -1, 1, -1, 1]
        let shEsperadas = coeficientes.enumerated().map { indice, valor in
            valor * signos[indice % 15]
        }
        #expect(convertida.posiciones == [1, -2, -3])
        #expect(convertida.rotaciones[0] == qx)
        #expect(convertida.rotaciones[1] == -qy)
        #expect(convertida.rotaciones[2] == -qz)
        #expect(convertida.rotaciones[3] == qw)
        #expect(convertida.coeficientesSH == shEsperadas)
    }

    @Test("El lector del visor convierte la salida de IDOL a Y arriba y -Z")
    func lectorParaVisorConvierteOpenCV() throws {
        let cabecera = [
            "ply", "format ascii 1.0", "element vertex 1",
            "property float x", "property float y", "property float z",
            "property float f_dc_0", "property float f_dc_1", "property float f_dc_2",
            "property float opacity", "property float scale_0", "property float scale_1",
            "property float scale_2", "property float rot_0", "property float rot_1",
            "property float rot_2", "property float rot_3", "end_header", ""
        ].joined(separator: "\n")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("o3h-opencv-\(UUID().uuidString).ply")
        try Data((cabecera + "1 2 3 0 0 0 1 -2 -2 -2 1 0 0 0\n").utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let nube = try LectorPLY.leerParaVisor(url)
        #expect(nube.cantidad == 1)
        #expect(nube.posiciones == [1, -2, -3])
    }

    @Test("La cámara IDOL convierte posición y orientación a la base del visor")
    func camaraOpenCV() throws {
        let datos = Data(#"{"position":[0,0.6,3.2],"target":[0,0,0],"fov":51.6}"#.utf8)
        let cruda = try JSONDecoder().decode(Camara3D.self, from: datos)
        let convertida = cruda.convertidaDeOpenCV()

        #expect(convertida.posicion == [0, -0.6, -3.2])
        #expect(convertida.objetivo == [0, 0, 0])
        #expect(convertida.yaw.map { abs($0 - .pi) < 0.001 } == true)
        #expect(convertida.pitch.map { $0 < 0 } == true)
    }

    @Test("El lector omite gaussianos con NaN, opacidad vacía o escala extrema")
    func filtrarGaussianosDegenerados() throws {
        let nombres = ["x", "y", "z", "f_dc_0", "f_dc_1", "f_dc_2", "opacity",
                       "scale_0", "scale_1", "scale_2", "rot_0", "rot_1", "rot_2", "rot_3"]
        let filas = [
            "0 0 0 0 0 0 1 -2 -2 -2 1 0 0 0",
            "1 0 0 0 0 0 1 -2 -2 -2 1 0 0 0",
            "0.5 0 0 0 0 0 1 1 -2 -2 1 0 0 0",
            "0.5 0 0 0 0 0 -10 -2 -2 -2 1 0 0 0",
            "nan 0 0 0 0 0 1 -2 -2 -2 1 0 0 0",
            "0.5 0 0 0 0 0 1 3 -2 -2 1 0 0 0",
        ]
        let cabecera = (["ply", "format ascii 1.0", "element vertex \(filas.count)"]
            + nombres.map { "property float \($0)" } + ["end_header", ""] ).joined(separator: "\n")

        let nube = try LectorPLY.leer(Data((cabecera + filas.joined(separator: "\n") + "\n").utf8))
        #expect(nube.cantidad == 2)
        #expect(nube.cantidadArchivo == 6 && nube.gaussianosOcultos == 4)
        #expect(nube.posiciones == [0, 0, 0, 1, 0, 0])
    }

    @Test("El encuadre usa percentiles y conserva aproximadamente el 70 % del visor")
    func encuadreRobustoSplat() throws {
        var posiciones: [Float] = []
        for indice in 0..<1_000 {
            let x = Float(indice % 20) / 10 - 0.95
            let y = Float((indice / 20) % 20) / 10 - 0.95
            let z = Float(indice / 400) - 1
            posiciones.append(contentsOf: [x, y, z])
        }
        posiciones.append(contentsOf: [1_000, -1_000, 500, -1_000, 1_000, -500])
        let nube = try NubeSplat(
            posiciones: posiciones,
            colores: Array(repeating: 0.5, count: posiciones.count),
            opacidad: Array(repeating: 1, count: posiciones.count / 3),
            escalas: Array(repeating: -3, count: posiciones.count),
            rotaciones: (0..<(posiciones.count / 3)).flatMap { _ in [Float(0), 0, 0, 1] }
        )

        let caja = nube.cajaEnvolventeRobusta
        #expect(caja.minimo.x > -1.1 && caja.maximo.x < 1.1)
        #expect(caja.minimo.y > -1.1 && caja.maximo.y < 1.1)
        #expect(caja.minimo.z > -1.1 && caja.maximo.z < 1.1)

        let distancia = caja.distanciaDeEncuadre(
            objetivo: caja.centro,
            direccion: SIMD3<Float>(0, 0, 1),
            ejeHorizontal: SIMD3<Float>(1, 0, 0),
            ejeVertical: SIMD3<Float>(0, 1, 0),
            fovGrados: 50,
            aspecto: 1.375,
            ocupacion: 0.70
        )
        let tangenteVertical = tan(Float(50) * .pi / 360)
        let tangenteHorizontal = tangenteVertical * 1.375
        var ocupacionMaxima: Float = 0
        for x in [caja.minimo.x, caja.maximo.x] {
            for y in [caja.minimo.y, caja.maximo.y] {
                for z in [caja.minimo.z, caja.maximo.z] {
                    let punto = SIMD3<Float>(x, y, z) - caja.centro
                    let profundidad = distancia - punto.z
                    ocupacionMaxima = max(ocupacionMaxima,
                                          abs(punto.x) / (profundidad * tangenteHorizontal))
                    ocupacionMaxima = max(ocupacionMaxima,
                                          abs(punto.y) / (profundidad * tangenteVertical))
                }
            }
        }
        #expect(ocupacionMaxima <= 0.701)
        #expect(ocupacionMaxima >= 0.55)
    }

    @Test("El lector conserva las escalas logarítmicas para el renderer")
    func escalasLogaritmicas() throws {
        let cabecera = """
        ply
        format binary_little_endian 1.0
        element vertex 1
        property float x
        property float y
        property float z
        property float f_dc_0
        property float f_dc_1
        property float f_dc_2
        property float opacity
        property float scale_0
        property float scale_1
        property float scale_2
        property float rot_0
        property float rot_1
        property float rot_2
        property float rot_3
        end_header

        """
        var datos = Data(cabecera.utf8)
        for valor: Float in [1, 2, 3, 0, 0, 0, 0, -2, -1, 0, 1, 0, 0, 0] {
            var bits = valor.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { datos.append(contentsOf: $0) }
        }

        let nube = try LectorPLY.leer(datos)
        #expect(nube.escalas == [-2, -1, 0])
    }

    @Test("El lector informa truncamiento antes de acceder fuera del búfer")
    func plyTruncado() throws {
        let cabecera = """
        ply
        format binary_little_endian 1.0
        element vertex 1
        property float x
        property float y
        property float z
        property float f_dc_0
        property float f_dc_1
        property float f_dc_2
        property float opacity
        property float scale_0
        property float scale_1
        property float scale_2
        property float rot_0
        property float rot_1
        property float rot_2
        property float rot_3
        end_header

        """
        var datos = Data(cabecera.utf8)
        datos.append(Data(repeating: 0, count: 23))

        var errorPLY: LectorPLY.ErrorPLY?
        do { _ = try LectorPLY.leer(datos) }
        catch let error as LectorPLY.ErrorPLY { errorPLY = error }
        #expect(errorPLY == .truncado)
    }

    @Test("El lector rechaza archivos mayores que su límite antes de cargarlos")
    func limiteArchivoPLY() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).ply")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(FileManager.default.createFile(atPath: url.path, contents: Data()))
        let archivo = try FileHandle(forWritingTo: url)
        try archivo.truncate(atOffset: 17)
        try archivo.close()

        var errorPLY: LectorPLY.ErrorPLY?
        do { _ = try LectorPLY.leerArchivo(url, maxBytes: 16) }
        catch let error as LectorPLY.ErrorPLY { errorPLY = error }
        #expect(errorPLY == .demasiadoGrande)
    }

    @Test("El lector rechaza tipos desconocidos y propiedades duplicadas")
    func columnasInvalidas() throws {
        let cabeceras = [
            """
            ply
            format binary_little_endian 1.0
            element vertex 1
            property float x
            property float x
            property float z
            end_header

            """,
            """
            ply
            format binary_little_endian 1.0
            element vertex 1
            property list x
            property float y
            property float z
            end_header

            """,
        ]

        for texto in cabeceras {
            var errorPLY: LectorPLY.ErrorPLY?
            do { _ = try LectorPLY.leer(Data(texto.utf8)) }
            catch let error as LectorPLY.ErrorPLY { errorPLY = error }
            #expect(errorPLY == .formato)
        }
    }

    @Test("PLY binario omite una fila NaN y conserva las filas válidas")
    func plyBinarioNaN() throws {
        let nombres = ["x", "y", "z", "f_dc_0", "f_dc_1", "f_dc_2", "opacity",
                       "scale_0", "scale_1", "scale_2", "rot_0", "rot_1", "rot_2", "rot_3"]
        let cabecera = ( ["ply", "format binary_little_endian 1.0", "element vertex 2"]
            + nombres.map { "property float \($0)" } + ["end_header", ""] ).joined(separator: "\n")
        var datos = Data(cabecera.utf8)
        for (indice, _) in nombres.enumerated() {
            let valores: [Float] = [0, Float.nan, 0, 0, 0, 0, 1, -2, -2, -2, 1, 0, 0, 0]
            var bits = valores[indice].bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { datos.append(contentsOf: $0) }
        }
        for valor: Float in [1, 2, 3, 0, 0, 0, 1, -2, -2, -2, 1, 0, 0, 0] {
            var bits = valor.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { datos.append(contentsOf: $0) }
        }
        let nube = try LectorPLY.leer(datos)
        #expect(nube.cantidad == 1)
        #expect(nube.posiciones == [1, 2, 3])
    }

    @Test("PLY exige cada eje antes de leer filas")
    func ejesObligatorios() throws {
        let requeridas = ["x", "y", "z", "f_dc_0", "f_dc_1", "f_dc_2", "opacity",
                          "scale_0", "scale_1", "scale_2", "rot_0", "rot_1", "rot_2", "rot_3"]
        for eje in ["x", "y", "z"] {
            let nombres = requeridas.filter { $0 != eje }
            let cabecera = (["ply", "format ascii 1.0", "element vertex 1"]
                + nombres.map { "property float \($0)" } + ["end_header", ""] ).joined(separator: "\n")
            var errorPLY: LectorPLY.ErrorPLY?
            do { _ = try LectorPLY.leer(Data(cabecera.utf8)) }
            catch let error as LectorPLY.ErrorPLY { errorPLY = error }
            #expect(errorPLY == .propiedadFaltante(eje))
        }
    }

    @Test("El aviso del visor muestra el máximo absoluto y rechaza 1.100.001")
    func limiteDeGaussianosDeVisores() throws {
        let limite = 1_100_000
        let cantidad = 1_100_001
        #expect(LectorPLY.limiteAbsolutoVisor == limite)
        let cabecera = (["ply", "format ascii 1.0", "element vertex \(cantidad)"]
            + ["x", "y", "z", "f_dc_0", "f_dc_1", "f_dc_2", "opacity",
               "scale_0", "scale_1", "scale_2", "rot_0", "rot_1", "rot_2", "rot_3"]
                .map { "property float \($0)" }
            + ["end_header", ""] ).joined(separator: "\n")
        let archivo = FileManager.default.temporaryDirectory
            .appendingPathComponent("o3-visores-limite-\(UUID().uuidString).ply")
        try Data(cabecera.utf8).write(to: archivo)
        defer { try? FileManager.default.removeItem(at: archivo) }
        var errorPLY: LectorPLY.ErrorPLY?
        do { _ = try LectorPLY.leerParaVisor(archivo) }
        catch let error as LectorPLY.ErrorPLY { errorPLY = error }
        #expect(errorPLY == .demasiadosGaussianos(actual: cantidad, limite: limite))
        let aviso = errorPLY?.localizedDescription ?? ""
        #expect(aviso.contains(limite.formatted(.number.locale(Locale(identifier: "es_ES")))))
        #expect(aviso.contains(cantidad.formatted(.number.locale(Locale(identifier: "es_ES")))))
    }

    @Test("El lector compartido admite las 65.536 Gaussian Splat de IDOL")
    func lectorDeVisoresAdmite65k() throws {
        let cantidad = 65_536
        let nombres = ["x", "y", "z", "f_dc_0", "f_dc_1", "f_dc_2", "opacity",
                       "scale_0", "scale_1", "scale_2", "rot_0", "rot_1", "rot_2", "rot_3"]
        let cabecera = (["ply", "format ascii 1.0", "element vertex \(cantidad)"]
            + nombres.map { "property float \($0)" } + ["end_header", ""] ).joined(separator: "\n")
        let fila = "0 0 0 0 0 0 1 -2 -2 -2 1 0 0 0\n"
        let archivo = FileManager.default.temporaryDirectory
            .appendingPathComponent("o3-visores-65k-\(UUID().uuidString).ply")
        try Data((cabecera + String(repeating: fila, count: cantidad)).utf8).write(to: archivo)
        defer { try? FileManager.default.removeItem(at: archivo) }

        let nube = try LectorPLY.leerParaVisor(archivo)
        #expect(nube.cantidad == cantidad)
    }

    @Test("El PLY rechaza atributos esenciales ausentes en vez de inventar valores")
    func atributosObligatoriosNoSeInventan() throws {
        let requeridas = ["x", "y", "z", "f_dc_0", "f_dc_1", "f_dc_2", "opacity",
                          "scale_0", "scale_1", "scale_2", "rot_0", "rot_1", "rot_2", "rot_3"]
        let casos = [
            ("f_dc_0", "colores (rojo, verde y azul)"),
            ("opacity", "opacity o alpha"),
            ("scale_1", "scale_1"),
            ("rot_2", "rot_2"),
        ]
        for (faltante, esperado) in casos {
            let nombres = requeridas.filter { $0 != faltante }
            let cabecera = (["ply", "format ascii 1.0", "element vertex 1"]
                + nombres.map { "property float \($0)" } + ["end_header", ""] ).joined(separator: "\n")
            var errorPLY: LectorPLY.ErrorPLY?
            do { _ = try LectorPLY.leer(Data(cabecera.utf8)) }
            catch let error as LectorPLY.ErrorPLY { errorPLY = error }
            #expect(errorPLY == .propiedadFaltante(esperado))
        }

        var errorNube: NubeSplat.Error?
        do {
            _ = try NubeSplat(posiciones: [0, 0, 0], colores: [0.5, 0.5, 0.5],
                              opacidad: [1], escalas: [], rotaciones: [])
        } catch let error as NubeSplat.Error {
            errorNube = error
        }
        #expect(errorNube == .atributosIncompletos)
    }

    @Test("PLY rechaza f_rest con un recuento inválido o índices incompletos")
    func coeficientesRestInvalidos() throws {
        let base = ["x", "y", "z", "f_dc_0", "f_dc_1", "f_dc_2", "opacity",
                    "scale_0", "scale_1", "scale_2", "rot_0", "rot_1", "rot_2", "rot_3"]
        for sufijos in [["0", "1", "2"], ["0", "1", "2", "3", "5", "6", "7", "8", "9"]] {
            let nombres = base + sufijos.map { "f_rest_\($0)" }
            let cabecera = (["ply", "format ascii 1.0", "element vertex 1"]
                + nombres.map { "property float \($0)" } + ["end_header", ""] ).joined(separator: "\n")
            var errorPLY: LectorPLY.ErrorPLY?
            do { _ = try LectorPLY.leer(Data(cabecera.utf8)) }
            catch let error as LectorPLY.ErrorPLY { errorPLY = error }
            #expect(errorPLY == .coeficientesSH)
        }
    }

    @Test("Los visores de splat y malla responden al teclado y aceptan el foco")
    @MainActor
    func visores3DAccesiblesPorTeclado() throws {
        let teclaCero = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "0", charactersIgnoringModifiers: "0",
            isARepeat: false, keyCode: 29
        ))
        let flechaIzquierda = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "\u{F702}",
            charactersIgnoringModifiers: "\u{F702}", isARepeat: false, keyCode: 123
        ))
        let opcionFlecha = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.option], timestamp: 0,
            windowNumber: 0, context: nil, characters: "\u{F702}",
            charactersIgnoringModifiers: "\u{F702}", isARepeat: false, keyCode: 123
        ))
        let teclaMas = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "+", charactersIgnoringModifiers: "+",
            isARepeat: false, keyCode: 24
        ))

        let malla = VisorMallaSCNView(frame: .zero)
        #expect(malla.acceptsFirstResponder)
        var reinicioMalla = false
        malla.alReiniciar = { reinicioMalla = true }
        malla.keyDown(with: teclaCero)
        #expect(reinicioMalla)
        var orbitaMalla: (CGPoint, Bool)?
        var zoomMalla: (CGPoint, Bool)?
        malla.alArrastrar = { orbitaMalla = ($0, $1) }
        malla.alDesplazar = { zoomMalla = ($0, $1) }
        malla.keyDown(with: flechaIzquierda)
        #expect(orbitaMalla?.0.x == -18 && orbitaMalla?.1 == false)
        malla.keyDown(with: opcionFlecha)
        #expect(orbitaMalla?.0.x == -24 && orbitaMalla?.1 == true)
        malla.keyDown(with: teclaMas)
        #expect(zoomMalla?.0.y == 24 && zoomMalla?.1 == false)

        let splat = VisorMTKView(frame: .zero, device: nil)
        #expect(splat.acceptsFirstResponder)
        var reinicioSplat = false
        splat.alReiniciar = { reinicioSplat = true }
        splat.keyDown(with: teclaCero)
        #expect(reinicioSplat)
        var orbitaSplat: (CGFloat, CGFloat, Bool)?
        var zoomSplat: (CGPoint, Bool)?
        splat.alArrastrar = { orbitaSplat = ($0, $1, $2) }
        splat.alDesplazar = { zoomSplat = ($0, $1) }
        splat.keyDown(with: flechaIzquierda)
        #expect(orbitaSplat?.0 == -18 && orbitaSplat?.2 == false)
        splat.keyDown(with: opcionFlecha)
        #expect(orbitaSplat?.0 == -24 && orbitaSplat?.2 == true)
        splat.keyDown(with: teclaMas)
        #expect(zoomSplat?.0.y == 24 && zoomSplat?.1 == false)

        let dispositivo = try #require(MTLCreateSystemDefaultDevice())
        let vistaConCoordinador = VisorMTKView(frame: .zero, device: dispositivo)
        let coordinador = VisorSplatMetal.Coordinator(error: .constant(nil))
        coordinador.instalar(vistaConCoordinador, fondo: .black)
        let mouseDown = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        let mouseUp = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 2, clickCount: 1, pressure: 0
        ))
        vistaConCoordinador.mouseDown(with: mouseDown)
        #expect(coordinador.calidadSolicitada == .interactiva)
        vistaConCoordinador.mouseUp(with: mouseUp)
        #expect(coordinador.calidadSolicitada == .completa)
        coordinador.detener()
    }

    @Test("El visor abre las 3 fixtures y las renderiza fuera de pantalla (evidencia visual)")
    @MainActor
    func visorAbreLasFixturesYRenderiza() async throws {
        // La carga siempre pasa por el cargador real del visor y se comprueba que hay
        // geometría; CAPTURAS_RUTA solo decide si además se escriben los PNG de
        // evidencia. El render usa el camino fuera de pantalla del visor
        // (RenderizadorMallaGaleriaOffscreen), con su iluminación y encuadre: el
        // SCNRenderer propio de la prueba antigua no tenía luz y dejaba las mallas en
        // negro plano (un cuadrado negro).
        let directorio = ProcessInfo.processInfo.environment["CAPTURAS_RUTA"]
        for nombre in ["malla_texturizada.glb", "malla_geometria.glb", "malla_segmentada.glb"] {
            let url = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .appendingPathComponent("Fixtures", isDirectory: true)
                .appendingPathComponent(nombre)
            let escena = try await CargadorMalla3D.cargar(url: url)
            #expect(!escena.rootNode.childNodes.isEmpty, "\(nombre): el visor debe tener nodos")
            #expect(algunaGeometria(escena.rootNode), "\(nombre): el visor debe tener geometría")
            if nombre != "malla_geometria.glb" {
                // La textura del fixture debe llegar al material del visor: el diffuse
                // no puede quedar nulo ni ser un color plano.
                #expect(diffusesDeImagen(escena.rootNode) > 0,
                        "\(nombre): la textura no llegó al material del visor")
            }
            for etiqueta in ["claro", "oscuro"] {
                for (ancho, alto) in [(1440, 900), (900, 700), (900, 600)] {
                    let textura = try RenderizadorMallaGaleriaOffscreen.renderizar(
                        escena: escena, ancho: ancho, alto: alto,
                        fondo: Color(white: etiqueta == "claro" ? 0.85 : 0.12))
                    let pixeles = try pixelesDeContenido(textura)
                    #expect(pixeles > 0, "\(nombre) debe verse en el render \(etiqueta)")
                    if nombre != "malla_geometria.glb" {
                        let colores = try coloresDistintos(textura)
                        #expect(colores > 1,
                                "\(nombre): más de un color dentro de la malla (textura visible)")
                    }
                    if let directorio {
                        let crudo = try pngDe(textura)
                        let png = try #require(crudo)
                        try png.write(to: URL(fileURLWithPath: directorio)
                            .appendingPathComponent("\(nombre).\(etiqueta).\(ancho)x\(alto).png"))
                    }
                    removerCamaras(escena.rootNode)
                }
            }
        }
    }

    /// Hay geometría si algún nodo de la escena trae una geometría con volumen visible.
    private func algunaGeometria(_ nodo: SCNNode) -> Bool {
        if let geometria = nodo.geometry {
            let (minimo, maximo) = geometria.boundingBox
            if maximo.x != minimo.x || maximo.y != minimo.y || maximo.z != minimo.z { return true }
        }
        return nodo.childNodes.contains { algunaGeometria($0) }
    }

    /// Cuenta los materiales cuyo diffuse trae contenido que no es nulo ni un color
    /// plano: así la prueba falla si la textura del fixture no llega al material.
    private func diffusesDeImagen(_ nodo: SCNNode) -> Int {
        var cuentas = 0
        if let geometria = nodo.geometry {
            for material in geometria.materials {
                let contenido = material.diffuse.contents
                if contenido != nil, !(contenido is NSColor) { cuentas += 1 }
            }
        }
        for hijo in nodo.childNodes { cuentas += diffusesDeImagen(hijo) }
        return cuentas
    }

    private func removerCamaras(_ nodo: SCNNode) {
        for hijo in nodo.childNodes where hijo.camera != nil { hijo.removeFromParentNode() }
        for hijo in nodo.childNodes { removerCamaras(hijo) }
    }

    private func bytesDe(textura: MTLTexture) throws -> Data {
        let bytesPorFila = textura.width * 4
        var datos = Data(count: bytesPorFila * textura.height)
        try datos.withUnsafeMutableBytes { destino in
            guard let base = destino.baseAddress else { throw ErrorRenderizado3DOffscreen.textura }
            textura.getBytes(base, bytesPerRow: bytesPorFila,
                             from: MTLRegionMake2D(0, 0, textura.width, textura.height), mipmapLevel: 0)
        }
        return datos
    }

    /// Píxeles que se apartan del color de fondo: la malla renderizada.
    private func pixelesDeContenido(_ textura: MTLTexture) throws -> Int {
        let datos = try bytesDe(textura: textura)
        let fondo = (Int(datos[0]), Int(datos[1]), Int(datos[2]))
        var diferentes = 0
        datos.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let bytesPorFila = textura.width * 4
            for y in 0..<textura.height {
                for x in 0..<textura.width {
                    let i = y * bytesPorFila + x * 4
                    let distancia = abs(Int(base[i]) - fondo.0) + abs(Int(base[i + 1]) - fondo.1)
                        + abs(Int(base[i + 2]) - fondo.2)
                    if distancia > 18 { diferentes += 1 }
                }
            }
        }
        return diferentes
    }

    /// Colores distintos dentro de la malla: una textura que llega al material produce
    /// varios colores; un material plano sin textura, solo el sombreado del fondo.
    private func coloresDistintos(_ textura: MTLTexture) throws -> Int {
        let datos = try bytesDe(textura: textura)
        let fondo = (Int(datos[0]), Int(datos[1]), Int(datos[2]))
        var vistos = Set<Int>()
        datos.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let bytesPorFila = textura.width * 4
            for y in 0..<textura.height {
                for x in 0..<textura.width {
                    let i = y * bytesPorFila + x * 4
                    let r = Int(base[i]), g = Int(base[i + 1]), b = Int(base[i + 2])
                    if abs(r - fondo.0) + abs(g - fondo.1) + abs(b - fondo.2) <= 18 { continue }
                    vistos.insert((r >> 4) << 8 | (g >> 4) << 4 | (b >> 4))
                }
            }
        }
        return vistos.count
    }

    private func pngDe(_ textura: MTLTexture) throws -> Data? {
        let datos = try bytesDe(textura: textura)
        let ancho = textura.width
        let alto = textura.height
        guard let proveedor = CGDataProvider(data: datos as CFData),
              let imagen = CGImage(
                width: ancho, height: alto, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: ancho * 4, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
                    .union(.byteOrder32Little),
                provider: proveedor, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: imagen)
        return bitmap.representation(using: .png, properties: [:])
    }

    @Test("El encuadre del splat se vuelve a calcular al cambiar la relación de aspecto")
    @MainActor
    func reencuadreSplatAlRedimensionar() throws {
        let dispositivo = try #require(MTLCreateSystemDefaultDevice())
        let nube = try NubeSplat(
            posiciones: [-1, 0, 0, 1, 0, 0, 0, -0.5, 0],
            colores: Array(repeating: 0.5, count: 9),
            opacidad: Array(repeating: 1, count: 3),
            escalas: Array(repeating: -3, count: 9),
            rotaciones: [0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1]
        )
        let view = VisorMTKView(frame: CGRect(x: 0, y: 0, width: 800, height: 800), device: dispositivo)
        view.drawableSize = CGSize(width: 800, height: 800)
        let coordinador = VisorSplatMetal.Coordinator(error: .constant(nil))
        coordinador.instalar(view, fondo: .black)
        coordinador.actualizar(nube: nube, camara: nil, fondo: .black, reinicio: 1,
                               prepararEnSegundoPlano: false)
        let distanciaCuadrada = coordinador.distanciaActual

        view.drawableSize = CGSize(width: 1600, height: 600)
        coordinador.mtkView(view, drawableSizeWillChange: view.drawableSize)
        let distanciaApaisada = coordinador.distanciaActual
        #expect(abs(distanciaCuadrada - distanciaApaisada) > 0.05)
        coordinador.detener()
    }

    @Test("Al seleccionar una generación 3D, Estudio recupera sus parámetros reales")
    @MainActor
    func seleccionGaleriaRestauraParametrosDeReceta() throws {
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let carpeta = raiz.appendingPathComponent("3d/2026-11-27/trabajo-real", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }

        let salida = carpeta.appendingPathComponent("salida.ply")
        #expect(FileManager.default.createFile(atPath: salida.path, contents: Data()))
        let receta: [String: Any] = [
            "tipo": "3d",
            "modo": "img2splat",
            "plantilla": ["id": "idol-splat", "version": 1],
            "parametros": ["modo_entrada": "real", "pasos": 10, "gaussianos": 65_536,
                           "cfg": 3.0, "seed": 9182],
            "metricas": ["tipo": "3d", "gaussianos": 65_536, "pasos": 10],
            "salidas": [["ruta": salida.path]],
        ]
        let datos = try JSONSerialization.data(withJSONObject: receta)
        try datos.write(to: carpeta.appendingPathComponent("receta.json"))

        let almacen = AlmacenEstudio3D(raizGaleria: raiz)
        almacen.recursos = try recursos()
        almacen.leerGaleria()
        #expect(almacen.parametros.texto("modo_entrada") == nil)
        almacen.seleccionGaleria = "trabajo-real"

        #expect(almacen.parametros.texto("modo_entrada") == "real")
        #expect(almacen.gaussianos == 65_536)
        #expect(almacen.pasos == 10)
        #expect(almacen.parametros.numero("cfg") == 3)
        #expect(almacen.semillaFija && almacen.semilla == 9182)
        #expect(almacen.preajuste == "rapido")
        // Lo guardado por versiones anteriores lleva el título en español.
        #expect(Plan3D.identificadorPreajuste("Rápido") == "rapido")
    }

    @Test("La actualización de la galería conserva los cambios sin guardar del formulario")
    @MainActor
    func actualizarGaleriaNoSobrescribeFormularioEditado() throws {
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: raiz) }

        func crearTrabajo(_ id: String, pasos: Int) throws -> URL {
            let carpeta = raiz.appendingPathComponent("3d/2026-11-28/\(id)", isDirectory: true)
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
            let salida = carpeta.appendingPathComponent("salida.ply")
            #expect(FileManager.default.createFile(atPath: salida.path, contents: Data()))
            let receta: [String: Any] = [
                "tipo": "3d",
                "modo": "img2splat",
                "plantilla": ["id": "idol-splat", "version": 1],
                "parametros": ["modo_entrada": "real", "pasos": pasos,
                               "gaussianos": 65_536, "cfg": 3.0],
                "salidas": [["ruta": salida.path]],
            ]
            try JSONSerialization.data(withJSONObject: receta)
                .write(to: carpeta.appendingPathComponent("receta.json"))
            return salida
        }

        let salidaAnterior = try crearTrabajo("trabajo-anterior", pasos: 10)
        _ = try crearTrabajo("trabajo-en-curso", pasos: 50)
        let almacen = AlmacenEstudio3D(raizGaleria: raiz)
        almacen.recursos = try recursos()
        almacen.leerGaleria()
        almacen.seleccionGaleria = "trabajo-anterior"
        #expect(almacen.pasos == 10)

        almacen.poner(17, parametro: "pasos")
        almacen.trabajo = Trabajo3DState(jobId: "trabajo-en-curso", estado: "generando", paso: nil,
                                          salidas: [], aplazado: nil, error: nil, metricas: nil)
        let estado = try JSONDecoder().decode(Estado3D.self, from: Data("""
        {"job_id":"trabajo-en-curso","estado":"completado","salidas":[{"ruta":"\(raiz.appendingPathComponent("3d/2026-11-28/trabajo-en-curso/salida.ply").path)"}]}
        """.utf8))

        almacen.aplicar(estado)

        #expect(almacen.seleccionGaleria == "trabajo-en-curso")
        #expect(almacen.pasos == 17)
        #expect(almacen.errorEnvio == nil)

        almacen.seleccionGaleria = "trabajo-anterior"
        #expect(almacen.pasos == 17)
        #expect(almacen.errorEnvio == nil)
        #expect(almacen.avisoSeleccionGaleria?.contains("cambios sin guardar") == true)
        #expect(FileManager.default.fileExists(atPath: salidaAnterior.path))
    }

    @Test("Una receta incompatible se conserva y muestra un aviso visible")
    @MainActor
    func recetaIncompatibleMuestraAvisoSinCambiarFormulario() throws {
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let carpeta = raiz.appendingPathComponent("3d/2026-11-28/receta-incompatible", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }

        let salida = carpeta.appendingPathComponent("salida.ply")
        #expect(FileManager.default.createFile(atPath: salida.path, contents: Data()))
        let receta: [String: Any] = [
            "tipo": "3d",
            "modo": "modalidad-retirada",
            "plantilla": ["id": "idol-splat", "version": 1],
            "parametros": ["pasos": 10],
            "salidas": [["ruta": salida.path]],
        ]
        try JSONSerialization.data(withJSONObject: receta)
            .write(to: carpeta.appendingPathComponent("receta.json"))

        let almacen = AlmacenEstudio3D(raizGaleria: raiz)
        almacen.recursos = try recursos()
        almacen.parametros = Parametros3D(valores: ["pasos": .numero(23)])
        almacen.leerGaleria()
        almacen.seleccionGaleria = "receta-incompatible"

        #expect(almacen.pasos == 23)
        #expect(almacen.errorEnvio?.contains("otra plantilla o modalidad") == true)
    }

    @Test("El visor reintenta la preparación al quedar lista la nube en el mismo viewport")
    @MainActor
    func visorReintentaPreparacionViewportMismoTamano() throws {
        let dispositivo = try #require(MTLCreateSystemDefaultDevice())
        let rect = CGRect(x: 0, y: 0, width: 640, height: 480)
        let ventana = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: true)
        let contenedor = NSView(frame: rect)
        ventana.contentView = contenedor
        let view = VisorMTKView(frame: rect, device: dispositivo)
        view.autoResizeDrawable = false
        view.drawableSize = CGSize(width: 640, height: 480)

        var nubeLista = false
        var intentos = 0
        view.alPrepararViewport = {
            intentos += 1
            return nubeLista
        }
        contenedor.addSubview(view)
        view.layout()
        let intentosAntesDeLaNube = intentos
        #expect(intentosAntesDeLaNube == 1)

        nubeLista = true
        view.notificarViewportDisponible(reintentar: true)
        #expect(intentos == 2)

        view.removeFromSuperview()
        ventana.contentView = nil
    }

    @Test("El visor prepara la nube completa al entrar en una ventana con tamaño listo")
    @MainActor
    func visorDibujaLaNubeCompletaAlAdjuntarse() async throws {
        let dispositivo = try #require(MTLCreateSystemDefaultDevice())
        let nube = try NubeSplat(
            posiciones: [-1, 0, 0, 1, 0, 0, 0, -0.5, 0],
            colores: Array(repeating: 0.5, count: 9),
            opacidad: Array(repeating: 1, count: 3),
            escalas: Array(repeating: -3, count: 9),
            rotaciones: [0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1]
        )
        let rect = CGRect(x: 0, y: 0, width: 640, height: 480)
        let ventana = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: true)
        let contenedor = NSView(frame: rect)
        ventana.contentView = contenedor
        let view = VisorMTKView(frame: .zero, device: dispositivo)
        view.autoResizeDrawable = false
        let coordinador = VisorSplatMetal.Coordinator(error: .constant(nil))
        defer {
            coordinador.detener()
            view.removeFromSuperview()
            ventana.contentView = nil
        }

        coordinador.instalar(view, fondo: .black)
        coordinador.actualizar(nube: nube, camara: nil, fondo: .black, reinicio: 1)
        #expect(coordinador.ultimaMetricas?.gaussianos == nil)

        // Simula el orden de SwiftUI/MetalKit: el modelo llega antes de que la
        // ventana publique un drawable; después se adjunta con la textura lista.
        view.frame = contenedor.bounds
        view.delegate = nil
        view.drawableSize = CGSize(width: 640, height: 480)
        view.delegate = coordinador
        contenedor.addSubview(view)
        ventana.contentView?.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()

        for _ in 0..<200 {
            if let _ = coordinador.ultimaMetricas { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coordinador.ultimaMetricas?.calidad == .completa)
        #expect(coordinador.ultimaMetricas?.gaussianos == nube.cantidad)
    }

    @Test("Una imagen sobredimensionada se rechaza antes de copiar su contenido")
    @MainActor
    func imagenSobredimensionada() throws {
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let url = raiz.appendingPathComponent("grande.png")
        #expect(FileManager.default.createFile(atPath: url.path, contents: Data()))
        let archivo = try FileHandle(forWritingTo: url)
        try archivo.truncate(atOffset: 32 * 1024 * 1024 + 1)
        try archivo.close()

        let almacen = AlmacenEstudio3D(raizGaleria: raiz)
        almacen.recursos = try recursos()
        almacen.usar(archivo: url)
        almacen.confirmarArchivo()
        #expect(almacen.entrada == nil)
        #expect(almacen.errorEntrada?.contains("límite de 33,6 MB") == true)
    }

    @Test("El lector reconoce la cabecera real del PLY de IDOL")
    func cabeceraReal() throws {
        guard let url = Bundle.module.url(forResource: "idol_cabecera_real", withExtension: "txt") else {
            throw FixtureError.faltaFixture("idol_cabecera_real.txt")
        }
        let texto = try String(contentsOf: url, encoding: .utf8)
        #expect(texto.hasPrefix("ply\nformat binary_little_endian 1.0"))
        let cabecera = try #require(LectorPLY.cabecera(Data(texto.utf8)))
        #expect(cabecera.vértices == 65_536)
        #expect(cabecera.propiedades.count == 17)
        #expect(cabecera.propiedades.prefix(3) == ["x", "y", "z"])
        #expect(cabecera.propiedades.contains("f_dc_0"))
        #expect(cabecera.propiedades.contains("opacity"))
        #expect(cabecera.propiedades.contains("rot_3"))
    }

    @Test("PLY ASCII con CRLF conserva orden de campos, opacidad, escala y cuaternión 3DGS")
    func plyASCIIyCuaternion() throws {
        let texto = """
        ply
        format ascii 1.0
        element vertex 1
        property float z
        property float x
        property float y
        property float f_dc_2
        property float f_dc_0
        property float f_dc_1
        property float opacity
        property float scale_0
        property float scale_1
        property float scale_2
        property float rot_0
        property float rot_1
        property float rot_2
        property float rot_3
        end_header
        3 1 2 0 0.5 -0.5 0 0 0 0 2 2 0 0
        """.replacingOccurrences(of: "\n", with: "\r\n")
        let datos = Data(texto.utf8)
        #expect(LectorPLY.cabecera(datos)?.vértices == 1)
        let nube = try LectorPLY.leer(datos)
        #expect(nube.posiciones == [1, 2, 3])
        #expect(abs(nube.colores[0] - (0.5 + 0.282_094_8 * 0.5)) < 0.0001)
        #expect(abs(nube.colores[1] - (0.5 - 0.282_094_8 * 0.5)) < 0.0001)
        #expect(nube.colores[2] == 0.5)
        #expect(abs(nube.opacidad[0] - 0.5) < 0.0001)
        #expect(abs(nube.rotaciones[0] - 0.70710678) < 0.0001)
        #expect(abs(nube.rotaciones[3] - 0.70710678) < 0.0001)
        #expect(abs(nube.rotaciones.reduce(Float.zero) { $0 + $1 * $1 } - 1) < 0.0001)
        #expect(nube.centro.allSatisfy { $0.isFinite } && nube.radio > 1)
        #expect(LectorPLY.cabecera(Data(texto.utf8))?.vértices == 1)
    }

    @Test("PLY RGB mantiene los valores sRGB de salida")
    func plyRGBsRGB() throws {
        let texto = """
        ply
        format ascii 1.0
        element vertex 1
        property float x
        property float y
        property float z
        property uchar red
        property uchar green
        property uchar blue
        property uchar alpha
        property float scale_0
        property float scale_1
        property float scale_2
        property float rot_0
        property float rot_1
        property float rot_2
        property float rot_3
        end_header
        0 0 0 128 64 255 255 0 0 0 1 0 0 0
        """
        let nube = try LectorPLY.leer(Data(texto.utf8))
        #expect(abs(nube.colores[0] - 128.0 / 255) < 0.0001)
        #expect(abs(nube.colores[1] - 64.0 / 255) < 0.0001)
        #expect(nube.colores[2] == 1)
    }

    @Test("PLY binario big-endian y alias de escala float32")
    func plyBigEndian() throws {
        let cabecera = """
        ply
        format binary_big_endian 1.0
        element vertex 1
        property float32 x
        property float32 y
        property float32 z
        property float32 f_dc_0
        property float32 f_dc_1
        property float32 f_dc_2
        property float32 opacity
        property float32 scale_0
        property float32 scale_1
        property float32 scale_2
        property float32 rot_0
        property float32 rot_1
        property float32 rot_2
        property float32 rot_3
        end_header

        """
        var datos = Data(cabecera.utf8)
        for valor: Float in [1, 2, 3, 0, 0, 0, 0, -2, -1, 0, 1, 0, 0, 0] {
            var bits = valor.bitPattern.bigEndian
            withUnsafeBytes(of: &bits) { datos.append(contentsOf: $0) }
        }
        let nube = try LectorPLY.leer(datos)
        #expect(nube.posiciones == [1, 2, 3])
        #expect(nube.escalas == [-2, -1, 0])
        #expect(nube.rotaciones == [0, 0, 0, 1])
        #expect(abs(nube.opacidad[0] - 0.5) < 0.0001)
    }

    @Test("PLY con SH de grado uno guarda coeficientes por canal")
    func plyConSH() throws {
        let propiedades = (0..<9).map { "property float f_rest_\($0)" }.joined(separator: "\n")
        let valores = (1...9).map(String.init).joined(separator: " ")
        let texto = """
        ply
        format ascii 1.0
        element vertex 1
        property float x
        property float y
        property float z
        property float f_dc_0
        property float f_dc_1
        property float f_dc_2
        \(propiedades)
        property float opacity
        property float scale_0
        property float scale_1
        property float scale_2
        property float rot_0
        property float rot_1
        property float rot_2
        property float rot_3
        end_header
        0 0 0 0 0 0 \(valores) 0 0 0 0 1 0 0 0
        """
        let nube = try LectorPLY.leer(Data(texto.utf8))
        #expect(nube.gradoSH == 1)
        #expect(nube.coeficientesSH.count == 45)
        #expect(Array(nube.coeficientesSH[0..<3]) == [1, 2, 3])
        #expect(Array(nube.coeficientesSH[15..<18]) == [4, 5, 6])
        #expect(Array(nube.coeficientesSH[30..<33]) == [7, 8, 9])
        #expect(nube.coeficientesSH[3..<15].allSatisfy { $0 == 0 })
    }

    @Test(.enabled(if: EntornoPLYReal.contiene("BRIDA_SPLAT_IDOL"),
                   "Define BRIDA_SPLAT_IDOL para cargar la salida local de IDOL."))
    func salidaRealIDOL() throws {
        let ruta = try #require(EntornoPLYReal.valor("BRIDA_SPLAT_IDOL"))
        let nube = try LectorPLY.leerArchivo(URL(fileURLWithPath: ruta))
        #expect(nube.cantidad == 65_536)
        #expect(nube.posiciones.allSatisfy { $0.isFinite })
        #expect(nube.colores.allSatisfy { $0.isFinite && (0...1).contains($0) })
        #expect(nube.opacidad.allSatisfy { $0.isFinite && (0...1).contains($0) })
        #expect(nube.radio.isFinite && nube.radio > 0)
    }

    @Test(.enabled(if: EntornoPLYReal.contiene("BRIDA_SPLAT_REFERENCIA"),
                   "Define BRIDA_SPLAT_REFERENCIA para cargar la muestra pública local."))
    func referenciaPublica() throws {
        let ruta = try #require(EntornoPLYReal.valor("BRIDA_SPLAT_REFERENCIA"))
        let nube = try LectorPLY.leerArchivo(URL(fileURLWithPath: ruta))
        #expect(nube.cantidad > 0)
        #expect(nube.posiciones.allSatisfy { $0.isFinite })
        #expect(nube.colores.allSatisfy { $0.isFinite && (0...1).contains($0) })
        #expect(nube.opacidad.allSatisfy { $0.isFinite && (0...1).contains($0) })
        #expect(nube.radio.isFinite && nube.radio > 0)
    }

    @Test(.enabled(if: EntornoPLYReal.mallasCompletas,
                   "Define BRIDA_MALLA_GLB, BRIDA_MALLA_OBJ y BRIDA_MALLA_USDZ para validar las referencias locales."))
    func salidasRealesMallas() async throws {
        for (variable, extensión) in [("BRIDA_MALLA_GLB", "glb"),
                                      ("BRIDA_MALLA_OBJ", "obj"),
                                      ("BRIDA_MALLA_USDZ", "usdz")] {
            let ruta = try #require(EntornoPLYReal.valor(variable))
            let archivo = URL(fileURLWithPath: ruta)
            #expect(archivo.pathExtension.lowercased() == extensión)
            #expect(try CargadorMalla3D.tipo(url: archivo).rawValue == extensión)
            let escena = try await CargadorMalla3D.cargar(url: archivo)
            #expect(!escena.rootNode.childNodes.isEmpty)
        }
    }

    @Test("El cargador rechaza GLB con URI externa antes de cargarlo")
    func rechazaGLBExterno() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).glb")
        defer { try? FileManager.default.removeItem(at: url) }
        var json = Data(#"{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[]}],"nodes":[],"meshes":[],"buffers":[{"uri":"https://example.invalid/model.bin","byteLength":0}]}"#.utf8)
        while !json.count.isMultiple(of: 4) { json.append(0x20) }
        var archivo = Data()
        func agregar(_ valor: UInt32) {
            var little = valor.littleEndian
            withUnsafeBytes(of: &little) { archivo.append(contentsOf: $0) }
        }
        agregar(0x4654_6C67)
        agregar(2)
        agregar(UInt32(20 + json.count))
        agregar(UInt32(json.count))
        agregar(0x4E4F_534A)
        archivo.append(json)
        try archivo.write(to: url)

        var errorMalla: CargadorMalla3D.Error?
        do { _ = try CargadorMalla3D.tipo(url: url) }
        catch let error as CargadorMalla3D.Error { errorMalla = error }
        #expect(errorMalla == .referenciaExterna)
    }

    @Test("La cámara real de IDOL usa yaw, pitch, radio y fov")
    func camaraReal() throws {
        let json = #"{"yaw":1.4238,"pitch":0.1381,"radius":1.5784,"fov":59.7321}"#
        let camara = try JSONDecoder().decode(Camara3D.self, from: Data(json.utf8))
        #expect(camara.yaw == 1.4238)
        #expect(camara.pitch == 0.1381)
        #expect(camara.radio == 1.5784)
        #expect(camara.fov == 59.7321)
        #expect(camara.posicion == nil)
    }

    @Test("La cámara publicada se lee de forma tolerante")
    func camara() throws {
        guard let url = Bundle.module.url(forResource: "idol_camara", withExtension: "json") else {
            throw FixtureError.faltaFixture("idol_camara.json")
        }
        let camara = try JSONDecoder().decode(Camara3D.self, from: Data(contentsOf: url))
        #expect(camara.posicion?.count == 3)
        #expect(camara.objetivo?.count == 3)
        #expect(camara.fov == 51.6)
        let vacia = try JSONDecoder().decode(Camara3D.self, from: Data("{}".utf8))
        #expect(vacia.posicion == nil && vacia.fov == nil)
    }

    @Test("El trabajo aplazado gana a la carga y se ve como aplazado")
    func estadoAplazadoTienePrioridadSobreCarga() throws {
        let motivo = "Esperando memoria libre: IDOL pide 26 GB y no cabe junto a los modelos en uso."
        let aplazado = Trabajo3DState(jobId: "idol-captura", estado: "aplazado", paso: "en cola",
                                      salidas: [], aplazado: motivo, error: nil, metricas: nil)
        // El estado «aplazado» no es terminal: encaja también en la rama de carga.
        #expect(!aplazado.terminado)
        #expect(EstadoResultado3D.elegido(enviando: false, trabajo: aplazado, haySalidaDeGaleria: false)
                == .aplazado(motivo))

        // Aplazado y ya cerrado por el backend (completado con motivo) sigue siendo aplazado.
        var cerrado = aplazado
        cerrado.estado = "completado"
        #expect(cerrado.terminado)
        #expect(EstadoResultado3D.elegido(enviando: false, trabajo: cerrado, haySalidaDeGaleria: false)
                == .aplazado(motivo))

        // Sin aplazamiento, un trabajo en curso sí es carga, con su paso y su cancelación.
        let cargando = Trabajo3DState(jobId: "idol-carga", estado: "en_curso",
                                      paso: "generando gaussianos", salidas: [], aplazado: nil,
                                      error: nil, metricas: nil, cancelable: true)
        #expect(EstadoResultado3D.elegido(enviando: false, trabajo: cargando, haySalidaDeGaleria: false)
                == .enMarcha)
        // Enviar la imagen gana a todo mientras se envía.
        #expect(EstadoResultado3D.elegido(enviando: true, trabajo: cargando, haySalidaDeGaleria: false)
                == .enMarcha)
        // Un fallo terminal sin aplazamiento se informa como fallo.
        var fallido = cargando
        fallido.estado = "fallido"
        fallido.error = "memoria: no hay suficiente memoria libre para cargar IDOL"
        #expect(EstadoResultado3D.elegido(enviando: false, trabajo: fallido, haySalidaDeGaleria: false)
                == .fallo(fallido.error ?? ""))
        // Sin trabajo ni galería, el panel queda vacío.
        #expect(EstadoResultado3D.elegido(enviando: false, trabajo: nil, haySalidaDeGaleria: false) == .vacio)
        // La galería con PLY gana al trabajo completado.
        #expect(EstadoResultado3D.elegido(enviando: false, trabajo: nil, haySalidaDeGaleria: true) == .guardado)
    }

    @Test("La tienda solo bloquea con motivos concretos")
    @MainActor
    func bloqueos() throws {
        let almacen = AlmacenEstudio3D()
        almacen.recursos = try recursos()
        #expect(almacen.plantilla != nil)
        #expect(almacen.motivoBloqueo?.contains("imagen") == true)
        almacen.entrada = EntradaImagenEstudio(id: "i", ruta: "/volumen-simulado/AI/generaciones/entradas/a.png",
                                                nombre: "a.png", bytes: 100, mime: "image/png", desdeGaleria: false)
        #expect(almacen.motivoBloqueo == nil)
        #expect(OrdenBackend.generar.argumentos == ["generar", "--json-stdin"])
        #expect(OrdenBackend.generarRecursos.argumentos == ["generar-recursos", "--json"])
    }
}

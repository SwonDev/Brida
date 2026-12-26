//
//  PiezasEstudio3DTests.swift — «Construir con piezas» en el Estudio: el contrato, los pasos y las versiones
//
//  Nada llama al servicio, a un modelo ni a Sculta: el doble contesta lo que contestaría `generar_construccion.py`.
//

import Foundation
import GestorModelosCore
@testable import GestorModelos
import ImageIO
import Testing
import UniformTypeIdentifiers

/// Contesta a las órdenes de una construcción y guarda lo que recibió.
private actor ServicioPiezas: EjecutorBackend {
    private(set) var recibido: [(orden: OrdenBackend, cuerpo: String)] = []
    var estados: [String]
    var salida: Int32 = 0

    init(_ estados: [String], salida: Int32 = 0) { (self.estados, self.salida) = (estados, salida) }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        recibido.append((orden, jsonStdin.map { String(decoding: $0, as: UTF8.self) } ?? ""))
        let texto = estados.count > 1 ? estados.removeFirst() : estados[0]
        return RespuestaRunner(orden: orden, codigoSalida: salida, datos: Data(texto.utf8))
    }
}

@Suite("3D — construir con piezas", .serialized, .estadoDePruebaPropio)
@MainActor
struct PiezasEstudio3DTests {
    static func estado(_ job: String = "abcdef12", _ estado: String = "completado", elegida: Int? = 1, versiones: Int = 2, raiz: String = "/r",
                       fase: String = "terminado") -> String {
        let vs = (0..<versiones).map { n in
            """
            {"numero":\(n),"segundos":\(n * 20),"piezas":\(n + 4),"cerradas":\(n + 4),"triangulos":1200,"faltan":0,"sueltas":0,"sirve":true,"gana":true,
             "cambios":["Falta la puerta."],"malla":"\(raiz)/version-0\(n).glb","imagen":"\(raiz)/version-0\(n)-mini.png","vistas":null}
            """
        }.joined(separator: ",")
        return """
        {"version_contrato":1,"job_id":"\(job)","tipo":"generar","estado":"\(estado)","paso":"x","cancelable":\(estado == "ejecutando"),"salidas":[],
         "efimero":true,"efimera_huella":"sha256:1","error":null,
         "construccion":{"fase":"\(fase)","vuelta":1,"vueltas":5,"piezas":3,"elegida":\(elegida.map(String.init) ?? "null"),"motivo":"no_mejora","vivo":null,
                         "versiones":[\(vs)]}}
        """
    }

    private static let modelos: [ModeloTextoLocal] = {
        let json = """
        [{"ident":"ciego","nombre":"Ciego","motor":"llamacpp","vision":false,"pesos_gib":60},
         {"ident":"chico","nombre":"Chico","motor":"splash","vision":true,"pesos_gib":4},
         {"ident":"grande","nombre":"Grande","motor":"splash","vision":true,"pesos_gib":20}]
        """
        return (try? JSONDecoder().decode([ModeloTextoLocal].self, from: Data(json.utf8))) ?? []
    }()

    private func almacen(_ estados: String...) throws -> (AlmacenEstudio3D, ServicioPiezas) {
        let servicio = ServicioPiezas(estados)
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent("piezas-\(UUID().uuidString)", isDirectory: true)
        let a = AlmacenEstudio3D(cliente: BackendCliente(ejecutor: servicio), raizGaleria: raiz, firmador: FirmadorFalsoBrida(),
                                 estilos: AlmacenEstilosEstudio(soloMemoria: true))
        a.recursos = try JSONDecoder().decode(RespuestaRecursos3D.self, from: Data(#"{"motores":{"sculta":{"instalado":true,"version":"0.5.1"}}}"#.utf8))
        a.carga = .listo
        a.modo = .piezas
        return (a, servicio)
    }

    @Test("El estado trae las versiones, la elegida y por qué terminó")
    func contrato() throws {
        let e = try JSONDecoder().decode(Estado3D.self, from: Data(Self.estado().utf8))
        let c = try #require(e.construccion)
        #expect(c.mejor?.numero == 1 && c.mejor?.piezas == 5 && c.motivo == .noMejora && c.fase == .terminado)
        #expect(c.versiones[0].cambios == ["Falta la puerta."])
    }

    @Test("Dice con qué imágenes se hizo y desde cuándo trabaja, y sin esos datos no se inventa nada")
    func procedencia() throws {
        func leer(_ extra: String) throws -> ConstruccionPiezas {
            try JSONDecoder().decode(ConstruccionPiezas.self, from: Data(#"{"fase":"mirando","vuelta":5,"vueltas":5\#(extra)}"#.utf8))
        }
        let c = try leer(#","empezada":1000.5,"con_imagenes":2,"imagenes":["/r/a.png"]"#)
        #expect(c.empezada == Date(timeIntervalSince1970: 1000.5) && c.conImagenes == 2 && c.imagenes == ["/r/a.png"])
        let vacio = try leer("")
        #expect(vacio.empezada == nil && vacio.conImagenes == 0 && vacio.imagenes.isEmpty)
    }

    @Test("Una generación que no es por piezas no trae construcción")
    func sinConstruccion() throws {
        let e = try JSONDecoder().decode(Estado3D.self, from: Data(#"{"job_id":"a","estado":"completado","construccion":null}"#.utf8))
        #expect(e.construccion == nil)
    }

    @Test("Cada imagen va en su hueco y sin modelo elegido lo decide el servicio")
    func entrada() throws {
        let datos = try JSONEncoder().encode(EntradaPiezas(prompt: "una casa", modelo: nil, imagenes: ["/a.png", "/b.png"], vueltas: 3, minutos: 4,
                                                           partida: PartidaPiezas(jobId: "abcdef12", version: 2), efimero: true))
        let j = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(j["modo"] as? String == "piezas" && j["motor_id"] as? String == "sculta" && j["modelo"] == nil)
        #expect((j["entradas"] as? [[String: String]])?.map { $0["rol"] } == ["imagen", "imagen_2"])
        #expect((j["partida"] as? [String: Any])?["job_id"] as? String == "abcdef12")
        #expect(j["parametros"] as? [String: Int] == ["vueltas": 3, "minutos": 4])
    }

    @Test("Sin elegir, el más capaz de los que ven imágenes")
    func modeloPorDefecto() throws {
        let (a, _) = try almacen(Self.estado())
        #expect(a.modeloPiezas(Self.modelos)?.ident == "grande")
        a.piezas.modeloId = "ciego"
        #expect(a.modeloPiezas(Self.modelos)?.ident == "ciego")
        #expect(a.modeloPiezas([]) == nil)
    }

    @Test("Sin elegir, el que ya está encendido si es casi tan grande, y se pide el mismo que se ve")
    func modeloEncendido() async throws {
        func filas(_ gib: Int) throws -> [ModeloTextoLocal] {
            try JSONDecoder().decode([ModeloTextoLocal].self, from: Data("""
            [{"ident":"enorme","nombre":"Enorme","motor":"splash","vision":true,"pesos_gib":40},
             {"ident":"rapido","nombre":"Rápido","motor":"splash","vision":true,"cargado":true,"pesos_gib":\(gib)},
             {"ident":"ciego","nombre":"Ciego","motor":"splash","vision":false,"cargado":true,"pesos_gib":60}]
            """.utf8))
        }
        #expect(AlmacenEstudio3D.modeloPreferido(try filas(20))?.ident == "rapido")
        #expect(AlmacenEstudio3D.modeloPreferido(try filas(4))?.ident == "enorme")
        let (a, servicio) = try almacen(Self.estado("aaaaaa11", "ejecutando", elegida: nil, versiones: 0))
        a.piezas.texto = "una casa"
        await a.construirPiezas(modelos: try filas(20))
        a.detenerObservador()
        #expect(try #require(await servicio.recibido.first { $0.orden == .generar }?.cuerpo).contains(#""modelo":{"id":"rapido"}"#))
    }

    @Test("Una foto del iPhone llega derecha y en un formato que se entiende; las demás, tal cual")
    func fotoGirada() throws {
        let (a, _) = try almacen(Self.estado())
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        func foto(_ nombre: String, _ tipo: UTType, orientacion: Int) throws -> URL {
            let url = carpeta.appendingPathComponent(nombre)
            let lienzo = try #require(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let destino = try #require(CGImageDestinationCreateWithURL(url as CFURL, tipo.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destino, try #require(lienzo.makeImage()), [kCGImagePropertyOrientation: orientacion] as CFDictionary)
            try #require(CGImageDestinationFinalize(destino))
            return url
        }
        let giradas = [try foto("IMG_1.HEIC", .heic, orientacion: 1), try foto("IMG_2.JPG", .jpeg, orientacion: 6)]
        let recta = try foto("a.jpg", .jpeg, orientacion: 1)
        (giradas + [recta]).forEach { a.anadirImagenPiezas($0) }
        #expect(a.piezas.error == nil && a.piezas.imagenes.count == 3)
        let lados = a.piezas.imagenes.map { imagen -> [Int] in
            let ficha = CGImageSourceCreateWithURL(URL(fileURLWithPath: imagen.ruta) as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
            return [ficha?[kCGImagePropertyPixelWidth] as? Int ?? 0, ficha?[kCGImagePropertyPixelHeight] as? Int ?? 0, ficha?[kCGImagePropertyOrientation] as? Int ?? 1]
        }
        #expect(lados == [[40, 20, 1], [20, 40, 1], [40, 20, 1]])
        #expect(try Data(contentsOf: URL(fileURLWithPath: a.piezas.imagenes[2].ruta)) == Data(contentsOf: recta))
        #expect(giradas.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "la foto de la persona no se toca")
    }

    @Test("Un fallo al guardar, abrir o parar se cuenta junto al objeto, no con las imágenes")
    func falloDelObjeto() async throws {
        let (a, _) = try almacen(Self.estado(), #"{"version_contrato":1,"ruta":null,"error":null}"#)
        _ = await a.abrirPiezas(jobId: "abcdef12")
        #expect(await a.exportarPiezas(.stl) == nil)
        #expect(a.piezas.errorObjeto == TextosZona02c.t("3d.no-exportar") && a.piezas.error == nil)
    }

    @Test("Dice qué falta: el motor, el modelo, el encargo o uno que vea las imágenes")
    func motivos() throws {
        let (a, _) = try almacen(Self.estado())
        #expect(a.motivoBloqueoPiezas([]) == TextosZona02c.t("piezas.falta-modelo"))
        #expect(a.motivoBloqueoPiezas(Self.modelos) == TextosZona02c.t("piezas.escribe-encargo"))
        #expect(a.motivoBloqueoPiezas(Self.modelos, conTexto: true) == nil)
        a.piezas.imagenes = [EntradaImagenEstudio(id: "i", ruta: "/a.png", nombre: "a.png", bytes: 1, mime: "image/png", desdeGaleria: true)]
        #expect(a.motivoBloqueoPiezas(Self.modelos) == nil, "con una imagen no hace falta escribir")
        a.piezas.modeloId = "ciego"
        #expect(a.motivoBloqueoPiezas(Self.modelos) == TextosZona02c.t("piezas.modelo-no-ve", "Ciego"))
        a.recursos = nil
        #expect(a.motivoBloqueoPiezas(Self.modelos) == TextosZona02c.t("piezas.falta-motor"))
    }

    @Test("Un cambio parte de la versión que se ve, y el paso anterior sigue ahí")
    func cambio() async throws {
        let (a, servicio) = try almacen(Self.estado("aaaaaa11", "ejecutando", elegida: nil, versiones: 0), Self.estado("bbbbbb22", "ejecutando"))
        a.piezas.texto = " una casa "
        await a.construirPiezas(modelos: Self.modelos)
        a.detenerObservador()
        #expect(a.trabajo?.jobId == "aaaaaa11" && a.piezas.texto.isEmpty && !a.cambiaPiezas)
        #expect(a.motivoBloqueoPiezas(Self.modelos, conTexto: true) != nil, "no se pide otra cosa con una en marcha")
        a.aplicar(try JSONDecoder().decode(Estado3D.self, from: Data(Self.estado("aaaaaa11").utf8)))
        #expect(a.cambiaPiezas)
        a.piezas.versionVista = 0
        a.piezas.texto = "con chimenea"
        await a.construirPiezas(modelos: Self.modelos)
        a.detenerObservador()
        let cuerpo = try #require(await servicio.recibido.last { $0.orden == .generar }?.cuerpo)
        #expect(cuerpo.contains(#""version":0"#) && cuerpo.contains("aaaaaa11"))
        #expect(a.piezas.pasos.map(\.texto) == ["una casa", "con chimenea"])
        #expect(a.piezas.pasos[0].trabajo.construccion?.elegida == 1, "el paso anterior recuerda cómo quedó")
    }

    @Test("Con el objeto terminado, elegir una versión la deja como resultado; mientras se construye, solo se mira")
    func elegir() async throws {
        let (a, servicio) = try almacen(Self.estado(elegida: 0))
        var t = Trabajo3DState(jobId: "abcdef12", estado: "ejecutando", paso: nil, salidas: [], aplazado: nil, error: nil, metricas: nil)
        t.dePiezas = true
        t.construccion = try JSONDecoder().decode(Estado3D.self, from: Data(Self.estado().utf8)).construccion
        a.trabajo = t
        let primera = try #require(t.construccion?.versiones.first)
        await a.verVersion(primera)
        #expect(a.versionPiezas?.numero == 0)
        #expect(await servicio.recibido.isEmpty)
        a.trabajo?.estado = "completado"
        await a.verVersion(primera)
        #expect(await servicio.recibido.map(\.orden) == [.generarVersion])
        #expect(a.trabajo?.construccion?.elegida == 0)
    }

    @Test("Un objeto de la Galería se abre con sus versiones para seguir cambiándolo")
    func abrir() async throws {
        let (a, _) = try almacen(Self.estado())
        a.modo = .imagen
        #expect(await a.abrirPiezas(jobId: "abcdef12", texto: "una casa") == nil)
        #expect(a.modo == .piezas && a.cambiaPiezas && a.versionPiezas?.numero == 1)
    }

    @Test("Empezar otro deja el lienzo vacío")
    func otro() async throws {
        let (a, _) = try almacen(Self.estado())
        _ = await a.abrirPiezas(jobId: "abcdef12")
        a.empezarOtroPiezas()
        #expect(a.trabajo == nil && a.piezas.pasos.isEmpty && !a.cambiaPiezas)
    }

    @Test("Un fallo cuenta su causa y no deja el error de otra creación")
    func fallo() throws {
        let (a, _) = try almacen(Self.estado())
        var t = Trabajo3DState(jobId: "abcdef12", estado: "ejecutando", paso: nil, salidas: [], aplazado: nil, error: nil, metricas: nil)
        t.dePiezas = true
        a.trabajo = t
        let json = #"{"job_id":"abcdef12","estado":"fallido","error":{"codigo":"ejecucion","mensaje":"Grande no ha conseguido construir nada."}}"#
        a.aplicar(try JSONDecoder().decode(Estado3D.self, from: Data(json.utf8)))
        #expect(a.trabajo?.error == "Grande no ha conseguido construir nada.")
    }

    @Test("Un cambio que falla deja el objeto como estaba y devuelve lo escrito", arguments: ["fallido", "cancelado"])
    func cambioFallido(final: String) async throws {
        let (a, _) = try almacen(Self.estado("aaaaaa11", "ejecutando", elegida: nil, versiones: 0), Self.estado("bbbbbb22", "ejecutando"))
        a.piezas.texto = "una casa"
        await a.construirPiezas(modelos: Self.modelos)
        a.detenerObservador()
        a.aplicar(try JSONDecoder().decode(Estado3D.self, from: Data(Self.estado("aaaaaa11").utf8)))
        a.piezas.texto = "con chimenea"
        await a.construirPiezas(modelos: Self.modelos)
        a.detenerObservador()
        a.aplicar(try JSONDecoder().decode(Estado3D.self, from: Data(Self.estado("bbbbbb22", final, versiones: 1).utf8)))
        #expect(a.trabajo?.jobId == "aaaaaa11" && a.cambiaPiezas && a.piezas.pasos.count == 1)
        #expect(a.piezas.texto == "con chimenea")
        #expect((a.errorEnvio != nil) == (final == "fallido"))
    }

    @Test("Un trabajo cancelado o fallido se lee aunque el servicio salga con error, en 3D, Imagen y Voz", arguments: ["cancelado", "fallido"])
    func acabadoMal(final: String) async throws {
        let json = """
        {"version_contrato":1,"job_id":"abcdef12","tipo":"generar","estado":"\(final)","paso":"x","cancelable":false,"salidas":[],
         "error":{"codigo":"ejecucion","mensaje":"No pudo."}}
        """
        let cliente = BackendCliente(ejecutor: ServicioPiezas([json], salida: 1))
        #expect(try await cliente.estado3D(jobId: "abcdef12").estado == final)
        #expect(try await cliente.estado3D(jobId: "abcdef12").errorMensaje == "No pudo.")
        #expect(try await cliente.estadoGenerar(jobId: "abcdef12").estado.rawValue == final)
        #expect(try await cliente.estadoVoz(jobId: "abcdef12").estado == final)
        let perdido = BackendCliente(ejecutor: ServicioPiezas([#"{"version_contrato":1,"job_id":null,"estado":"error","error":{"codigo":"trabajo","mensaje":"No está."}}"#], salida: 1))
        await #expect(throws: (any Error).self) { try await perdido.estado3D(jobId: "abcdef12") }
    }

    @Test("La respuesta de «cancelar» que llega tarde no reabre un trabajo acabado")
    func cancelarTarde() throws {
        let (a, _) = try almacen(Self.estado())
        var t = Trabajo3DState(jobId: "abcdef12", estado: "cancelado", paso: nil, salidas: [], aplazado: nil, error: nil, metricas: nil)
        t.dePiezas = true
        a.trabajo = t
        a.aplicar(try JSONDecoder().decode(Estado3D.self, from: Data(#"{"job_id":"abcdef12","estado":"cancelando"}"#.utf8)))
        #expect(a.trabajo?.estado == "cancelado")
    }

    @Test("Solo se ofrecen los programas que están en este Mac")
    func programas() {
        let hay = ProgramaTresD.instalados { $0 == "org.blenderfoundation.blender" ? URL(fileURLWithPath: "/Applications/Blender.app") : nil }
        #expect(hay.map(\.nombre) == ["Blender"] && hay.first?.formato == .glb)
    }
}

//
//  PulidoMusicaVoz3DTests.swift — pulido de Música, Voz y 3D
//
//  Entrada desde la Galería y órdenes del visor, procedencia y revisión de
//  candidatos musicales, idiomas legibles y reglas sin duplicar. Sin red, sin
//  motor y sin generación.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Pulido de Música, Voz y 3D", .estadoDePruebaPropio)
struct PulidoMusicaVoz3DTests {
    private func recursosMusica() throws -> RespuestaRecursosGenerar {
        try Fixture.decodificar(RespuestaRecursosGenerar.self, "generar_recursos_musica_real")
    }


    @Test("Los idiomas se muestran legibles y el valor enviado sigue siendo el código crudo")
    func idiomasLegibles() {
        #expect(IdiomaLegible.nombre("es") == "Español")
        #expect(IdiomaLegible.nombre("e") == "Español")
        #expect(IdiomaLegible.nombre("p") == "Portugués")
        #expect(IdiomaLegible.nombre("i") == "Italiano")
        #expect(IdiomaLegible.nombre("h") == "Hindi")
        #expect(IdiomaLegible.nombre("f") == "Francés")
        #expect(IdiomaLegible.nombre("zh") == "Chino")
        #expect(IdiomaLegible.nombre("unknown") == "Sin determinar")
        #expect(IdiomaLegible.nombre("es-MX") == "Español")
        // Un código que el inventario no explica se muestra tal cual llega.
        #expect(IdiomaLegible.nombre("zz") == "zz")
        let opciones = IdiomaLegible.opciones(["es", "zh", "zz"])
        #expect(opciones.map(\.valor) == ["es", "zh", "zz"])
        #expect(opciones.map(\.titulo) == ["Español", "Chino", "zz"])
    }

    @Test("El recuento de generaciones usa el singular correcto")
    func singularGeneraciones() {
        #expect(TextoGeneraciones.conteo(1) == "1 generación")
        #expect(TextoGeneraciones.conteo(2) == "2 generaciones")
        #expect(TextoGeneraciones.conteo(0) == "0 generaciones")
    }


    @Test("La revisión publicada en la procedencia no cae en «sin dato»")
    func revisionDeProcedencia() throws {
        var objeto = try Fixture.objeto("generar_recursos_musica_real")
        var recursos = try #require(objeto["recursos"] as? [[String: Any]])
        let indice = try #require(recursos.firstIndex {
            ($0["familia"] as? String) == "yue2" && ($0["carpeta"] as? String) == "checkpoints"
        })
        var yue2 = recursos[indice]
        yue2["procedencia"] = ["fuente": "huggingface", "repo": "m-a-p/YuE2", "revision": "abc123"]
        recursos[indice] = yue2
        objeto["recursos"] = recursos
        let respuesta = try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Fixture.datos(objeto))
        let recurso = try #require(respuesta.recursos.first { $0.familia == "yue2" && $0.carpeta == "checkpoints" })
        let datos = PresentacionCandidatoMusical.datos(recurso)
        #expect(datos.revision == "abc123")
        #expect(datos.origen == "Hugging Face · m-a-p/YuE2")
        let ficha = try #require(PresentacionCandidatoMusical.fichas(respuesta.recursos).first { $0.familia == "yue2" })
        #expect(ficha.revision == "abc123")
        #expect(ficha.origen == "Hugging Face · m-a-p/YuE2")
    }

    @Test("Sin revisión publicada se sigue diciendo «sin dato», con el origen real si lo hay")
    func sinDatoHonesto() throws {
        let recursos = try recursosMusica().recursos
        let yue2 = try #require(recursos.first { $0.familia == "yue2" && $0.carpeta == "checkpoints" })
        let datos = PresentacionCandidatoMusical.datos(yue2)
        #expect(datos.revision == nil)
        #expect(datos.origen == "Hugging Face")
        #expect(PresentacionCandidatoMusical.etiquetaOrigen(fuente: nil, repo: nil) == nil)
        #expect(PresentacionCandidatoMusical.etiquetaOrigen(fuente: "civitai", repo: nil) == "Civitai")
        let ficha = try #require(PresentacionCandidatoMusical.fichas(recursos).first { $0.familia == "yue2" })
        #expect(ficha.revision == "sin dato")
    }


    @Test("La imagen de entrada de 3D se puede elegir desde la Galería y se copia confirmada")
    @MainActor
    func entradaDesdeGaleria() throws {
        let raiz = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("ue6-galeria-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let carpeta = raiz.appendingPathComponent("imagen/2026-12-06/job-ue6", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let imagen = carpeta.appendingPathComponent("salida.png")
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFAAH/q842iQAAAABJRU5ErkJggg==")
        try #require(png).write(to: imagen)
        let receta: [String: Any] = [
            "tipo": "imagen", "modo": "txt2img",
            "parametros": [:],
            "salidas": [["ruta": imagen.path, "mime": "image/png"]],
            "terminada": "2026-12-06 10:00:00",
        ]
        try JSONSerialization.data(withJSONObject: receta)
            .write(to: carpeta.appendingPathComponent("receta.json"))

        let almacen = AlmacenEstudio3D(raizGaleria: raiz)
        almacen.leerGaleriaImagenes()
        #expect(almacen.galeriaImagenes.count == 1)
        let entrada = try #require(almacen.galeriaImagenes.first)
        almacen.pedirImagenDeGaleria(entrada)
        #expect(almacen.archivoPorConfirmar == imagen)
        almacen.confirmarArchivo()
        #expect(almacen.errorEntrada == nil)
        let copiada = try #require(almacen.entrada)
        #expect(copiada.desdeGaleria)
        #expect(FileManager.default.fileExists(atPath: copiada.ruta))
    }

    @Test("Cada pulsación de un control del visor es una orden nueva")
    func ordenesDelVisor() {
        let primera = OrdenVisorSplat(tipo: .acercar)
        let segunda = OrdenVisorSplat(tipo: .acercar)
        #expect(primera != segunda)
        #expect(primera.tipo == .acercar)
        #expect(TipoOrdenVisorSplat.allCases.count == 4)
    }


    @Test("Sin bloque intermedio no quedan dos reglas seguidas")
    func reglasSinDuplicar() {
        // Música en txt2music: el bloque de cover no se dibuja.
        let musica = [true, false, true, true, true, true]
        #expect(ReglasBrida.reglas(visibles: musica) == [false, false, false, true, true, true])
        #expect(ReglasBrida.cantidad(visibles: musica) == 3)
        // Música en cover: el bloque sí se dibuja y recupera su regla.
        let cover = [true, true, true, true, true, true]
        #expect(ReglasBrida.cantidad(visibles: cover) == 5)
        // Voz con un modo sin bloque propio.
        let voz = [true, true, false, true]
        #expect(ReglasBrida.reglas(visibles: voz) == [false, true, false, false])
        #expect(ReglasBrida.cantidad(visibles: voz) == 1)
        // Dictado: la conversación no se dibuja y no queda regla delante de niveles.
        let dictado = [false, true, true]
        #expect(ReglasBrida.reglas(visibles: dictado) == [false, false, true])
        #expect(ReglasBrida.cantidad(visibles: dictado) == 1)
        // 3D sin plantilla publicada.
        let tresD = [true, true, true, true, false]
        #expect(ReglasBrida.cantidad(visibles: tresD) == 3)
        #expect(ReglasBrida.reglaInicial(filas: 0) == false)
        #expect(ReglasBrida.reglaInicial(filas: 3))
        #expect(ModosVoz.tieneContenido("tts", instrucciones: true))
        #expect(!ModosVoz.tieneContenido("tts"), "sin instrucciones no queda un bloque vacío entre dos reglas")
        #expect(ModosVoz.tieneContenido("stt"))
        #expect(ModosVoz.tieneContenido("dictado") == false)
    }
}

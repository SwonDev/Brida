//
//  EntradasRecetaTests.swift — «Usar en Estudio» recupera las entradas de la receta
//
//  Imagen, máscara, fotogramas y audio, comprobados por lo que se envía y por
//  píxel. Backend falso y carpetas temporales propias.
//

import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Testing
@testable import GestorModelos
import GestorModelosCore

@Suite("Entradas de una receta en el Estudio", .estadoDePruebaPropio)
@MainActor
struct EntradasRecetaTests {
    @Test("Usar en Estudio recupera la imagen y la máscara, y se vuelven a enviar las mismas")
    func imagenYMascara() async throws {
        let entorno = try EntornoFotogramas(modelos: ["modelo-inpaint"], plantillas: ["inpaint"])
        defer { entorno.limpiar() }
        let almacen = entorno.almacen
        let imagen = try entorno.fotograma("faro", ancho: 64, alto: 48)
        let mascara = try mascaraIzquierda(entorno)
        almacen.aplicar(elemento: try generacion(tipo: "imagen", modo: "inpaint", modelo: "modelo-inpaint",
                                                 entradas: [("imagen", imagen.ruta), ("mascara", mascara)]),
                        prompt: "reparar la farola", negativo: nil)

        #expect(almacen.entradaImagen?.ruta == imagen.ruta)
        #expect(almacen.mascara.base == mascara)
        #expect(almacen.avisoReceta?.contains("No se restauró") == false)
        #expect(almacen.motivoBloqueo == nil)

        await almacen.generar()
        let enviadas = try entradasEnviadas(entorno)
        #expect(enviadas.map { $0["rol"] as? String } == ["imagen", "mascara"])
        let ruta = try #require(enviadas.last?["ruta"] as? String)
        #expect(EntradaArchivoEstudio.sha256(de: URL(fileURLWithPath: ruta))
                == EntradaArchivoEstudio.sha256(de: URL(fileURLWithPath: mascara)))
    }

    @Test("Sobre una máscara recuperada se pinta y se borra; limpiar la quita del todo")
    func editarMascaraRecuperada() throws {
        let entorno = try EntornoFotogramas(modelos: ["modelo-inpaint"], plantillas: ["inpaint"])
        defer { entorno.limpiar() }
        var mascara = MascaraEstudio(base: try mascaraIzquierda(entorno))
        mascara.pintar(x: 0.8, y: 0.5)
        mascara.terminarTrazo()
        mascara.borrando = true
        mascara.pintar(x: 0.2, y: 0.5)
        mascara.terminarTrazo()
        let salida = entorno.raiz.appendingPathComponent("editada.png")
        try mascara.png(ancho: 64, alto: 48).write(to: salida)

        #expect(try gris(salida, x: 0.05, y: 0.1) > 250)   // blanco de partida
        #expect(try gris(salida, x: 0.2, y: 0.5) < 5)      // la goma lo devuelve a negro
        #expect(try gris(salida, x: 0.8, y: 0.5) > 250)    // trazo nuevo
        #expect(try gris(salida, x: 0.95, y: 0.1) < 5)     // negro de partida

        mascara.limpiar()
        #expect(mascara.estaVacia)
    }

    @Test("La máscara recuperada solo tiñe su zona blanca")
    func zonaPintadaDeLaMascara() throws {
        let entorno = try EntornoFotogramas(modelos: ["modelo-inpaint"], plantillas: ["inpaint"])
        defer { entorno.limpiar() }
        let mascara = MascaraEstudio(base: try mascaraIzquierda(entorno))
        let zona = try #require(VistaPreviaMascara().imagen(de: mascara, ancho: 64, alto: 48))
        #expect(try alfa(zona, x: 0.1, y: 0.5) > 250)
        #expect(try alfa(zona, x: 0.9, y: 0.5) < 5)
    }

    @Test("La máscara sobrevive al reabrir la app y, limpia, no reaparece")
    func mascaraEnElBorrador() async throws {
        let entorno = try EntornoFotogramas(modelos: ["modelo-inpaint"], plantillas: ["inpaint"])
        defer { entorno.limpiar() }
        let almacen = entorno.almacen
        almacen.cargarColaEstudio()
        almacen.modalidad = .imagen
        almacen.elegirModelo("modelo-inpaint")
        almacen.elegirModo(.inpaint)
        almacen.entradaImagen = try entorno.fotograma("faro", ancho: 64, alto: 48)
        almacen.mascara.pintar(x: 0.5, y: 0.5)
        try await almacen.persistirColaEstudioAhora()

        func reabrir() -> AlmacenEstudio {
            let otro = entorno.otroAlmacen()
            otro.recursos = entorno.recursos
            otro.modalidad = .imagen
            otro.cargarColaEstudio()
            return otro
        }
        let reabierto = reabrir()
        let base = try #require(reabierto.mascara.base)
        #expect(try gris(URL(fileURLWithPath: base), x: 0.5, y: 0.5) > 250)

        reabierto.mascara.limpiar()
        try await reabierto.persistirColaEstudioAhora()
        #expect(reabrir().mascara.estaVacia)
        reabierto.tareaGuardadoCola?.cancel()
    }

    @Test("Con una máscara pintada, quitar la imagen no impide guardar el borrador")
    func mascaraSinImagen() async throws {
        let entorno = try EntornoFotogramas(modelos: ["modelo-inpaint"], plantillas: ["inpaint"])
        defer { entorno.limpiar() }
        let almacen = entorno.almacen
        almacen.cargarColaEstudio()
        almacen.modalidad = .imagen
        almacen.elegirModelo("modelo-inpaint")
        almacen.elegirModo(.inpaint)
        almacen.prompt = "un faro"
        almacen.entradaImagen = try entorno.fotograma("faro", ancho: 64, alto: 48)
        almacen.mascara.pintar(x: 0.5, y: 0.5)
        try await almacen.persistirColaEstudioAhora()

        almacen.entradaImagen = nil
        almacen.prompt = "un faro al anochecer"
        try await almacen.persistirColaEstudioAhora()

        let reabierto = entorno.otroAlmacen()
        reabierto.recursos = entorno.recursos
        reabierto.modalidad = .imagen
        reabierto.cargarColaEstudio()
        #expect(reabierto.prompt == "un faro al anochecer")
        #expect(reabierto.entradaImagen == nil)
        #expect(reabierto.mascara.estaVacia)
        almacen.tareaGuardadoCola?.cancel()
        reabierto.tareaGuardadoCola?.cancel()
    }

    @Test("Lo que falta o ha cambiado se nombra y no deja puesta la entrada anterior")
    func entradaAusenteOCambiada() throws {
        let entorno = try EntornoFotogramas(modelos: ["modelo-inpaint"], plantillas: ["inpaint"])
        defer { entorno.limpiar() }
        let almacen = entorno.almacen
        almacen.cargarColaEstudio()
        almacen.entradaImagen = try entorno.fotograma("anterior", ancho: 64, alto: 48)
        almacen.mascara.pintar(x: 0.5, y: 0.5)
        let imagen = try entorno.fotograma("faro", ancho: 64, alto: 48)
        let elemento = try generacion(tipo: "imagen", modo: "inpaint", modelo: "modelo-inpaint", entradas: [
            ("imagen", imagen.ruta), ("mascara", entorno.raiz.path + "/entradas/borrada/mascara.png"),
        ])
        _ = try entorno.fotograma("faro", ancho: 32, alto: 32)   // mismo nombre, otro contenido
        almacen.aplicar(elemento: elemento, prompt: nil, negativo: nil)

        #expect(almacen.entradaImagen == nil)
        #expect(almacen.mascara.estaVacia)
        #expect(almacen.avisoReceta?.contains("imagen de partida (") == true)
        #expect(almacen.avisoReceta?.contains("máscara (") == true)
    }

    @Test("Un archivo fuera de los resultados no se recupera")
    func entradaFueraDeLaRaiz() throws {
        let entorno = try EntornoFotogramas(modelos: ["modelo-inpaint"], plantillas: ["inpaint"])
        defer { entorno.limpiar() }
        let ajeno = try EntornoFotogramas()
        defer { ajeno.limpiar() }
        let imagen = try ajeno.fotograma("ajena", ancho: 64, alto: 48)
        entorno.almacen.aplicar(elemento: try generacion(tipo: "imagen", modo: "inpaint", modelo: "modelo-inpaint",
                                                         entradas: [("imagen", imagen.ruta)]),
                                prompt: nil, negativo: nil)
        #expect(entorno.almacen.entradaImagen == nil)
        #expect(entorno.almacen.avisoReceta?.contains("imagen de partida (") == true)
    }

    @Test("Los dos fotogramas vuelven con el vídeo del que salieron y ese origen se reenvía")
    func fotogramasConSuOrigen() async throws {
        let entorno = try EntornoFotogramas()
        defer { entorno.limpiar() }
        let almacen = entorno.almacen
        let primero = try entorno.fotograma("primero", ancho: 64, alto: 48)
        let ultimo = try entorno.fotograma("ultimo", ancho: 64, alto: 48)
        almacen.aplicar(elemento: try generacion(tipo: "video", modo: "flf2vid", modelo: "con-fotogramas",
                                                 entradas: [("imagen", primero.ruta), ("imagen_final", ultimo.ruta)],
                                                 origenDelPrimero: "616a4c12"),
                        prompt: "un faro", negativo: nil)
        #expect(almacen.entradaVideo?.ruta == primero.ruta)
        #expect(almacen.entradaVideoFinal?.ruta == ultimo.ruta)
        #expect(almacen.entradaVideo?.origen == OrigenContinuacionVideo(jobId: "616a4c12"))
        #expect(almacen.entradaVideo?.origen?.texto == "Fotograma de un vídeo de la Galería")

        await almacen.generarVideo()
        let enviadas = try entradasEnviadas(entorno)
        #expect(enviadas.map { $0["origen_job_id"] as? String } == ["616a4c12", nil])
    }

    @Test("El origen solo cuenta como declarado si la ruta no lo dice ya")
    func origenDeclarado() throws {
        func entrada(_ ruta: String) throws -> EntradaRecetaGenerar {
            try JSONDecoder().decode(EntradaRecetaGenerar.self, from: JSONSerialization.data(withJSONObject: [
                "rol": "imagen", "ruta": ruta, "origen_job_id": "616a4c12",
            ]))
        }
        #expect(try entrada("/g/imagen/2026-12-08/616a4c12/salida.png").origenDeclarado == nil)
        #expect(try entrada("/g/entradas/continuacion/ultimo-fotograma.png").origenDeclarado == "616a4c12")
    }

    @Test("Con la raíz de resultados tras un enlace también se recupera y se encola")
    func raizTrasUnEnlace() async throws {
        let entorno = try EntornoFotogramas(modelos: ["modelo-inpaint"], plantillas: ["inpaint"], porEnlace: true)
        defer { entorno.limpiar() }
        let almacen = entorno.almacen
        let imagen = try entorno.fotograma("faro", ancho: 64, alto: 48)
        let mascara = try mascaraIzquierda(entorno)
        let real = { (ruta: String) in URL(fileURLWithPath: ruta).resolvingSymlinksInPath().path }
        #expect(real(imagen.ruta) != imagen.ruta)
        almacen.aplicar(elemento: try generacion(tipo: "imagen", modo: "inpaint", modelo: "modelo-inpaint",
                                                 entradas: [("imagen", real(imagen.ruta)), ("mascara", real(mascara))]),
                        prompt: "reparar la farola", negativo: nil)
        #expect(almacen.entradaImagen?.ruta == real(imagen.ruta))
        await almacen.generar()
        #expect(try entradasEnviadas(entorno).count == 2)
        #expect(almacen.errorColaEstudio == nil)
    }

    @Test("Voz recupera el audio de referencia y vuelve a pedir el permiso de uso")
    func audioDeReferencia() async throws {
        let entorno = try EntornoFotogramas()
        defer { entorno.limpiar() }
        let voz = AlmacenEstudioVoz(
            cliente: BackendCliente(ejecutor: EjecutorRecursosFijos(datos: try Fixture.datos("recursos_voz_real"))),
            raizGaleria: entorno.raiz)
        await voz.cargar()
        voz.elegir(modo: "clonacion")
        #expect(voz.plantilla?.entradasRequeridas == ["referencia"])
        voz.consentimiento = ConsentimientoVoz.propia
        let muestra = entorno.raiz.appendingPathComponent("muestra.wav")
        try FileManager.default.copyItem(
            at: try #require(Bundle.module.url(forResource: "voz_muestra", withExtension: "wav")), to: muestra)
        let receta = try #require(generacion(tipo: "audio_voz", modo: "clone", modelo: "voz",
                                             entradas: [("referencia", muestra.path)]).receta)

        #expect(entorno.almacen.restaurarAudios(receta, en: voz).isEmpty)
        #expect(voz.archivo?.ruta == muestra.path)
        #expect(voz.archivoReferencia == nil)
        #expect(voz.consentimiento == nil)

        try FileManager.default.removeItem(at: muestra)
        #expect(entorno.almacen.restaurarAudios(receta, en: voz).first?.hasPrefix("audio de referencia (") == true)
        #expect(voz.archivo == nil)
    }

    @Test("La ficha nombra el estado y el modo como el Estudio y el factor como aumento, sin identificadores")
    func modoYFactorVisibles() {
        typealias Ficha = GaleriaDetalle.RecetaDetalle
        for modo in [ModoGeneracion.txt2img, .inpaint, .img2vid, .flf2vid] {
            #expect(Ficha.modoVisible(modo.rawValue) == VistaEstudio.tituloModo(modo))
            #expect(Ficha.modoVisible(modo.rawValue) != modo.rawValue)
        }
        #expect(Ficha.modoVisible("modo-de-otra-version") == "modo-de-otra-version")
        #expect(Ficha.estadoVisible("completado") == EstadoTrabajo.completado.rotulo)
        #expect(Ficha.estadoVisible("completado") != "completado")
        #expect(Ficha.factorVisible(4) == "4×")
        #expect(Ficha.factorVisible(1.5) == 1.5.formatted(.number.locale(IdiomaApp.localeActiva)) + "×")
    }

    @Test("La ficha nombra cada entrada según lo que hizo, también en capturas y ensamblados")
    func titulosDeLaFicha() throws {
        func titulo(_ json: String, deVideo: Bool) throws -> String {
            EntradasReceta.titulo(try JSONDecoder().decode(EntradaRecetaGenerar.self, from: Data(json.utf8)),
                                  deVideo: deVideo)
        }
        #expect(try titulo(#"{"rol":"imagen","ruta":"/g/a.png"}"#, deVideo: false) == "Imagen de partida")
        #expect(try titulo(#"{"rol":"imagen","ruta":"/g/a.png"}"#, deVideo: true) == "Primer fotograma")
        #expect(try titulo(#"{"rol":"imagen_final","ruta":"/g/a.png"}"#, deVideo: true) == "Último fotograma")
        #expect(try titulo(#"{"rol":"mascara","ruta":"/g/a.png"}"#, deVideo: false) == "Máscara")
        #expect(try titulo(#"{"ruta":"/g/a.mp4","mime":"video/mp4"}"#, deVideo: false) == "Vídeo de origen")
    }

    // MARK: - Ayudas

    private func generacion(tipo: String, modo: String, modelo: String, entradas: [(rol: String, ruta: String)],
                            origenDelPrimero: String? = nil) throws -> ElementoGaleria {
        let lista = entradas.enumerated().map { indice, entrada -> [String: Any] in
            var json: [String: Any] = ["rol": entrada.rol, "ruta": entrada.ruta]
            json["sha256"] = EntradaArchivoEstudio.sha256(de: URL(fileURLWithPath: entrada.ruta))
                ?? String(repeating: "0", count: 64)
            if indice == 0 { json["origen_job_id"] = origenDelPrimero }
            return json
        }
        return try JSONDecoder().decode(ElementoGaleria.self, from: JSONSerialization.data(withJSONObject: [
            "job_id": "aa11bb22", "tipo": tipo, "modo": modo,
            "receta": ["tipo": tipo, "modo": modo, "modelo": ["id": modelo], "parametros": [String: Any](),
                       "entradas": lista],
        ]))
    }

    private func entradasEnviadas(_ entorno: EntornoFotogramas) throws -> [[String: Any]] {
        entorno.almacen.detenerObservador()
        entorno.almacen.tareaGuardadoCola?.cancel()
        let datos = try #require(entorno.ejecutor.generaciones.first)
        let json = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        return try #require(json["entradas"] as? [[String: Any]])
    }

    /// Máscara de 64×48 con la mitad izquierda en blanco.
    private func mascaraIzquierda(_ entorno: EntornoFotogramas) throws -> String {
        let contexto = try #require(CGContext(
            data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        contexto.setFillColor(gray: 1, alpha: 1)
        contexto.fill(CGRect(x: 0, y: 0, width: 32, height: 48))
        let carpeta = entorno.raiz.appendingPathComponent("entradas/mascara-previa", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let url = carpeta.appendingPathComponent("mascara.png")
        let destino = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destino, try #require(contexto.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destino))
        return url.path
    }

    /// Opacidad en coordenadas normalizadas, con el origen arriba a la izquierda.
    private func alfa(_ imagen: CGImage, x: Double, y: Double) throws -> UInt8 {
        var pixeles = [UInt8](repeating: 0, count: imagen.width * imagen.height * 4)
        let contexto = try #require(CGContext(
            data: &pixeles, width: imagen.width, height: imagen.height, bitsPerComponent: 8,
            bytesPerRow: imagen.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        contexto.draw(imagen, in: CGRect(x: 0, y: 0, width: imagen.width, height: imagen.height))
        return pixeles[(Int(y * Double(imagen.height)) * imagen.width + Int(x * Double(imagen.width))) * 4 + 3]
    }

    /// Nivel de gris en coordenadas normalizadas, con el origen arriba a la izquierda.
    private func gris(_ url: URL, x: Double, y: Double) throws -> UInt8 {
        let fuente = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let imagen = try #require(CGImageSourceCreateImageAtIndex(fuente, 0, nil))
        var pixeles = [UInt8](repeating: 0, count: imagen.width * imagen.height)
        let contexto = try #require(CGContext(
            data: &pixeles, width: imagen.width, height: imagen.height, bitsPerComponent: 8,
            bytesPerRow: imagen.width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        contexto.draw(imagen, in: CGRect(x: 0, y: 0, width: imagen.width, height: imagen.height))
        return pixeles[Int(y * Double(imagen.height)) * imagen.width + Int(x * Double(imagen.width))]
    }
}

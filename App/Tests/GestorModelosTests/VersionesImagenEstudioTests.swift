// portabilidad: fixture sintético — nombres de archivo de pesos publicados, para comprobar cómo se leen
//
//  VersionesImagenEstudioTests.swift — comparar y recuperar versiones de una imagen, y cómo se llaman los modelos
//

import AppKit
import Foundation
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Versiones de una imagen en el Estudio", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct VersionesImagenEstudioTests {
    private func entorno() throws -> ModeloOficialEstudioTests.Entorno {
        let e = try ModeloOficialEstudioTests.entorno(ModeloOficialEstudioTests.recursos(instalado: true, otro: true))
        return e
    }

    @Test("Son versiones las del mismo texto, las ediciones encadenadas y los retoques; otra imagen no entra")
    func familia() throws {
        let e = try entorno()
        defer { e.cerrar() }
        let a = try ModeloOficialEstudioTests.generacion("a", en: e.raiz, modo: "txt2img", hora: 1, prompt: "Un faro")
        _ = try ModeloOficialEstudioTests.generacion("b", en: e.raiz, modo: "txt2img", hora: 2, prompt: " Un faro\n")
        let c = try ModeloOficialEstudioTests.generacion("c", en: e.raiz, modo: "img2img", desde: a.imagen.path, hora: 3, prompt: "De noche")
        _ = try ModeloOficialEstudioTests.generacion("d", en: e.raiz, modo: "img2img", desde: c.imagen.path, hora: 4, prompt: "Con nieve")
        _ = try ModeloOficialEstudioTests.generacion("otra", en: e.raiz, modo: "txt2img", hora: 5, prompt: "Un gato")
        let retoque = c.carpeta.appendingPathComponent("retoque.png")
        try FileManager.default.copyItem(at: c.imagen, to: retoque)
        let galeria = GaleriaGeneraciones.leer(raiz: e.raiz)
        let version = VersionEditadaGaleria(id: "r", jobIdOriginal: "c", rutaOriginal: c.imagen.path, ruta: retoque.path,
                                            recetaRuta: "", receta: RecetaEdicionImagen(), fecha: Date())

        // Se llega a la misma familia desde cualquiera de ellas.
        for elegida in ["a", "b", "d"] {
            let entrada = try #require(galeria.first { $0.id == elegida })
            let versiones = VersionImagen.de(entrada, en: galeria, retoques: { $0 == "c" ? [version] : [] })
            #expect(versiones.map(\.id) == ["a", "b", "c", "r", "d"], "desde \(elegida)")
            #expect(versiones.map(\.numero) == [1, 2, 3, 4, 5])
            #expect(versiones[3].clase == .retocada)
        }
        let otra = try #require(galeria.first { $0.id == "otra" })
        #expect(VersionImagen.de(otra, en: galeria).map(\.id) == ["otra"])
    }

    @Test("Al comparar se propone la anterior; en la primera, la siguiente; con una sola no hay con qué")
    func pareja() throws {
        let e = try entorno()
        defer { e.cerrar() }
        for (id, hora) in [("a", 1), ("b", 2), ("c", 3)] {
            _ = try ModeloOficialEstudioTests.generacion(id, en: e.raiz, modo: "txt2img", hora: hora, prompt: "Un faro")
        }
        let galeria = GaleriaGeneraciones.leer(raiz: e.raiz)
        let versiones = VersionImagen.de(try #require(galeria.first), en: galeria)
        #expect(VersionImagen.pareja(de: "c", en: versiones)?.id == "b")
        #expect(VersionImagen.pareja(de: "a", en: versiones)?.id == "b")
        #expect(VersionImagen.pareja(de: "a", en: Array(versiones.prefix(1))) == nil)
    }

    @Test("Volver a una versión repone su modo, su imagen de partida, su texto y sus ajustes")
    func recuperar() throws {
        let e = try entorno()
        defer { e.cerrar() }
        let a = e.almacen
        let una = try ModeloOficialEstudioTests.generacion("a", en: e.raiz, modo: "txt2img", hora: 1, prompt: "Un faro")
        let dos = try ModeloOficialEstudioTests.generacion("b", en: e.raiz, modo: "img2img", desde: una.imagen.path, hora: 2, prompt: "De noche")
        a.leerGaleria()
        a.elegirModelo("checkpoints/base.safetensors")
        a.prompt = "Otra cosa"
        let versiones = VersionImagen.de(dos, en: a.galeria)

        a.recuperar(try #require(versiones.last))
        #expect(a.modoImagen == .img2img && a.prompt == "De noche" && a.modeloId == ModeloOficialEstudioTests.idModelo)
        #expect(a.entradaImagen?.ruta == una.imagen.path)
        #expect(a.seleccionGaleria == "b")
        a.recuperar(try #require(versiones.first))
        #expect(a.modoImagen == .txt2img && a.prompt == "Un faro" && a.parametros.pasos == 12 && a.entradaImagen == nil)
        #expect(a.seleccionGaleria == "a")
    }

    @Test("De una foto propia o un retoque se parte: queda como imagen de entrada y el texto escrito se conserva")
    func partir() throws {
        let e = try entorno()
        defer { e.cerrar() }
        let a = e.almacen
        a.elegirModelo(ModeloOficialEstudioTests.idModelo)
        a.prompt = "Más luz"
        let foto = VersionImagen(id: "foto", clase: .partida, ruta: e.raiz.appendingPathComponent("foto.png").path, numero: 0, entrada: nil)
        #expect(a.puedeRecuperar(foto))
        a.recuperar(foto)
        #expect(a.modoImagen == .img2img && a.entradaImagen?.ruta == foto.ruta && a.prompt == "Más luz")
        #expect(a.avisoReceta == TextosZona02c.t("estudio.partir-original-aviso"))
        let retoque = VersionImagen(id: "retoque", clase: .retocada, ruta: foto.ruta, numero: 2, entrada: nil)
        a.recuperar(retoque)
        #expect(a.avisoReceta == TextosZona02c.t("estudio.partir-retoque-aviso"))
    }

    /// Un borrador sin generar, con todo lo que una recuperación pisa.
    private func borrador(en e: ModeloOficialEstudioTests.Entorno) throws -> AlmacenEstudio {
        let a = e.almacen
        a.elegirModelo(ModeloOficialEstudioTests.idModelo)
        a.elegirModo(.img2img)
        a.usarImagen(id: "mia", ruta: e.raiz.appendingPathComponent("mia.png").path)
        a.prompt = "Media hora escribiendo esto"
        a.parametros.pasos = 33
        a.semillaFija = false
        return a
    }

    @Test("Recuperar una versión se deshace: vuelven el texto, los pasos, el modo y la imagen de entrada")
    func deshacer() throws {
        let e = try entorno()
        defer { e.cerrar() }
        let una = try ModeloOficialEstudioTests.generacion("a", en: e.raiz, modo: "txt2img", hora: 1, prompt: "Un faro")
        let dos = try ModeloOficialEstudioTests.generacion("b", en: e.raiz, modo: "txt2img", hora: 2, prompt: "Un faro")
        let a = try borrador(en: e)
        a.leerGaleria()
        a.seleccionGaleria = "b"
        let versiones = VersionImagen.de(dos, en: a.galeria)
        func intacto() -> Bool {
            a.prompt == "Media hora escribiendo esto" && a.parametros.pasos == 33 && a.modoImagen == .img2img
                && a.entradaImagen?.id == "mia" && !a.semillaFija && a.seleccionGaleria == "b"
        }

        a.recuperar(try #require(versiones.first))
        #expect(a.prompt == "Un faro" && a.parametros.pasos == 12 && a.modoImagen == .txt2img)
        a.deshacerVuelta()
        #expect(intacto())
        // Y lo deshecho también vuelve, por si se había escrito algo encima.
        a.deshacerVuelta()
        #expect(a.prompt == "Un faro" && a.modoImagen == .txt2img && a.seleccionGaleria == "a")
        a.deshacerVuelta()

        // Mirar varias seguidas no gasta la vuelta: se vuelve al borrador, no a la primera.
        a.recuperar(try #require(versiones.first))
        a.recuperar(try #require(versiones.last))
        a.deshacerVuelta()
        #expect(intacto())

        // Lo que se escribe después de recuperar es un borrador nuevo.
        a.recuperar(try #require(versiones.first))
        a.prompt = "Un faro con niebla"
        a.recuperar(try #require(versiones.last))
        a.deshacerVuelta()
        #expect(a.prompt == "Un faro con niebla")

        // «Usar esta receta» y «Seguir editando» pisan lo mismo.
        for pisar in [{ a.aplicar(entrada: una) }, { a.seguirEditando(una) }] {
            a.prompt = "Otro borrador"
            pisar()
            #expect(a.prompt != "Otro borrador")
            a.deshacerVuelta()
            #expect(a.prompt == "Otro borrador")
        }
        a.avisoReceta = nil
        #expect(a.vueltaFormulario == nil)
    }

    @Test("Con la receta de otra modalidad, deshacer devuelve los dos borradores")
    func deshacerEntreModalidades() throws {
        let e = try entorno()
        defer { e.cerrar() }
        let faro = try ModeloOficialEstudioTests.generacion("a", en: e.raiz, modo: "txt2img", hora: 1, prompt: "Un faro")
        let a = e.almacen
        a.elegirModelo(ModeloOficialEstudioTests.idModelo)
        a.prompt = "Borrador de imagen"
        a.parametros.pasos = 33
        a.modalidad = .video
        a.prompt = "Borrador de vídeo"

        a.aplicar(entrada: faro)
        #expect(a.modalidad == .imagen && a.prompt == "Un faro" && a.parametros.pasos == 12)
        a.deshacerVuelta()
        #expect(a.modalidad == .video && a.prompt == "Borrador de vídeo")
        a.modalidad = .imagen
        #expect(a.prompt == "Borrador de imagen" && a.parametros.pasos == 33)
    }

    @Test("Un estilo puesto después de recuperar no impide volver, y se quita con lo demás")
    func deshacerTrasEstilo() throws {
        let e = try entorno()
        defer { e.cerrar() }
        let faro = try ModeloOficialEstudioTests.generacion("a", en: e.raiz, modo: "txt2img", hora: 1, prompt: "Un faro")
        let a = try borrador(en: e)
        let estilo = try a.estilos.crearEstilo(EstiloEstudio(
            nombre: "Tinta", modalidad: .imagen, modificadorPrompt: "{prompt}, tinta", modoSemilla: .fija, semilla: 7)).get()
        a.aplicar(entrada: faro)
        a.prompt = "Un faro con niebla"
        a.aplicarEstilo(estilo.id, para: .imagen)
        #expect(a.estilos.estiloActivo(para: .imagen)?.id == estilo.id && a.semilla == 7)
        a.deshacerVuelta()
        #expect(a.prompt == "Media hora escribiendo esto" && a.parametros.pasos == 33)
        #expect(a.estilos.estiloActivo(para: .imagen) == nil)
        // Lo escrito entre medias tampoco se pierde.
        a.deshacerVuelta()
        #expect(a.prompt == "Un faro con niebla" && a.estilos.estiloActivo(para: .imagen)?.id == estilo.id)
    }

    @Test("Lo que se recupera del historial o de la Galería se puede deshacer en Música, Audio, Efectos y Voz")
    func deshacerEnTodas() async throws {
        let temporal = try prepararVentana()
        defer { limpiar(temporal) }
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: temporal)
        let reales = try Fixture.decodificar(RespuestaRecursosGenerar.self, "estudio_recursos_reales")
        for (modalidad, recursos) in [(ModalidadEstudio.musica, reales), (.audio, try SemillaCapturaAudioTexto.respuesta()),
                                      (.sfx, try SemillaCapturaSFX.respuesta())] {
            let a = EscenasEstudio.almacen(recursos, en: temporal)
            a.modalidad = modalidad
            a.elegirModeloMusica(a.modelosMusica.first?.id ?? "")
            a.elegirModeloAudio(a.modelosAudio.first?.id ?? "")
            a.elegirModeloSFX(a.modelosSFX.first?.id ?? "")
            a.prompt = "Mi borrador"
            a.recuperarDelHistorial(EntradaHistorialEstudio(modalidad: modalidad, prompt: "Otro texto", modeloId: a.modeloSFXId))
            #expect(a.prompt == "Otro texto")
            let arbol = ArbolAccesible(entorno.raiz { EscenasEstudio.seccion(VistaEstudio(almacen: a)) }, ancho: 1352, alto: 780)
            defer { arbol.cerrar() }
            ArbolAccesible.pulsar(try await arbol.nodo("Deshacer"))
            #expect(a.prompt == "Mi borrador", "\(modalidad)")
        }

        let estudio = EscenasEstudio.almacen(reales, en: temporal)
        let voz = AlmacenEstudioVoz(raizGaleria: temporal, estilos: AlmacenEstilosEstudio(soloMemoria: true))
        voz.recursos = try Fixture.decodificar(RespuestaRecursosVoz.self, "recursos_voz_real")
        voz.carga = .listo
        voz.elegir(modo: "tts")
        voz.prompt = "Mi borrador"
        estudio.recuperarDelHistorial(EntradaHistorialEstudio(modalidad: .voz, prompt: "Otro texto"), voz: voz)
        #expect(voz.prompt == "Otro texto")
        let arbol = ArbolAccesible(entorno.raiz { EstudioVoz(almacen: voz, estudio: estudio) }, ancho: 1352, alto: 780)
        defer { arbol.cerrar() }
        ArbolAccesible.pulsar(try await arbol.nodo("Deshacer"))
        #expect(voz.prompt == "Mi borrador")
    }

    @Test("Empezar otra generación se ve aunque se estuviera mirando la foto de partida o comparando")
    func generarManda() async throws {
        let temporal = try prepararVentana()
        defer { limpiar(temporal) }
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: temporal)
        for comparando in [false, true] {
            let a = try EscenasEstudio.conVersiones(en: temporal)
            a.trabajo = nil
            let arbol = ArbolAccesible(entorno.raiz { EscenasEstudio.seccion(VistaEstudio(almacen: a)) }, ancho: 1352, alto: 780)
            defer { arbol.cerrar() }
            let tapa: String
            if comparando {
                ArbolAccesible.pulsar(try await arbol.nodo("Comparar"))
                _ = try await arbol.nodo("Dejar de comparar")
                tapa = "A · Versión 2"
            } else {
                // Una foto propia no está en la galería: la tira la enseña suelta.
                let foto = a.galeria[0].carpeta.appendingPathComponent("foto.png")
                try FileManager.default.copyItem(at: a.galeria[0].imagen, to: foto)
                let raiz = a.galeria[0].carpeta.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                _ = try ModeloOficialEstudioTests.generacion("v9", en: raiz, modo: "img2img", desde: foto.path, hora: 9)
                a.leerGaleria()
                a.seleccionGaleria = "v9"
                ArbolAccesible.pulsar(try await arbol.nodo("Ver Original"))
                ArbolAccesible.pulsar(try await arbol.nodo("Partir de esta imagen"))
                tapa = "Original"
            }
            // Lo que dice el lienzo, se haya podido leer el archivo o no: «Ver …» son las miniaturas.
            func seVe(_ texto: String) -> Bool { arbol.textos.contains { $0.hasPrefix(texto) } }
            _ = await esperarConPlazo(cada: .milliseconds(20)) { seVe(tapa) }
            #expect(seVe(tapa), "la escena no enseña lo que tapaba")
            a.trabajo = TrabajoEstudio(jobId: "nuevo", estado: .ejecutando, paso: nil, hechos: 7, total: 20,
                                       vistaPrevia: a.galeria.first { $0.id == "v2" }?.imagen.path,
                                       salidas: [], semilla: 1, metricas: nil, error: nil, cancelable: true)
            _ = await esperarConPlazo(cada: .milliseconds(20)) { !seVe(tapa) }
            #expect(!seVe(tapa), "«\(tapa)» tapa lo que se genera")
            #expect(seVe("Imagen generada"))
        }
    }

    @Test("Con la semilla fija se dice sin desplegar «Avanzado», en todas las modalidades que la usan")
    func semillaFija() async throws {
        #expect(ResumenAvanzadoEstudio.texto(semillaFija: false) == nil)
        let temporal = try prepararVentana()
        defer { limpiar(temporal) }
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: temporal)
        let reales = try Fixture.decodificar(RespuestaRecursosGenerar.self, "estudio_recursos_reales")
        let casos: [(ModalidadEstudio, RespuestaRecursosGenerar, (AlmacenEstudio) -> Void)] = [
            (.imagen, reales, { $0.elegirModelo($0.modelos.first?.id ?? ""); $0.semillaFija = true }),
            (.video, reales, { $0.elegirModeloVideo($0.modelosVideo.first?.id ?? ""); $0.semillaFija = true }),
            (.musica, reales, { $0.elegirModeloMusica($0.modelosMusica.first?.id ?? ""); $0.semillaMusicaFija = true }),
            (.audio, try SemillaCapturaAudioTexto.respuesta(), { $0.elegirModeloAudio($0.modelosAudio.first?.id ?? ""); $0.semillaAudioFija = true }),
            (.sfx, try SemillaCapturaSFX.respuesta(), { $0.elegirModeloSFX($0.modelosSFX.first?.id ?? ""); $0.semillaSFXFija = true }),
        ]
        for (modalidad, recursos, fijar) in casos {
            let a = EscenasEstudio.almacen(recursos, en: temporal)
            a.modalidad = modalidad
            fijar(a)
            let arbol = ArbolAccesible(entorno.raiz { EscenasEstudio.seccion(VistaEstudio(almacen: a)) }, ancho: 852, alto: 760)
            defer { arbol.cerrar() }
            _ = try await arbol.nodo("Avanzado")
            #expect(arbol.textos.contains { $0.contains("Semilla fija") }, "\(modalidad)")
        }
    }

    private func prepararVentana() throws -> URL {
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("versiones-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporal, withIntermediateDirectories: true)
        return temporal
    }

    private func limpiar(_ temporal: URL) {
        RegistroIdiomaActivo.compartido.restablecer()
        try? FileManager.default.removeItem(at: temporal)
    }

    @Test("En pantalla, un clic compara y otro recupera")
    func clics() async throws {
        let temporal = try prepararVentana()
        defer { limpiar(temporal) }
        let a = try EscenasEstudio.conVersiones(en: temporal)
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: temporal)
        a.prompt = "Un borrador sin generar"
        let arbol = ArbolAccesible(entorno.raiz { EscenasEstudio.seccion(VistaEstudio(almacen: a)) }
            .environment(\.colorScheme, .light).background(Estilo.fondo), ancho: 1352, alto: 780)
        defer { arbol.cerrar() }

        ArbolAccesible.pulsar(try await arbol.nodo("Comparar"))
        _ = try await arbol.nodo("Dejar de comparar")
        #expect(arbol.textos.contains("A · Versión 2") && arbol.textos.contains("B · Versión 3"))
        if let carpeta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_ESTUDIO"] {
            try await Task.sleep(for: .milliseconds(400))
            try arbol.foto(en: URL(fileURLWithPath: carpeta).appendingPathComponent("comparando-1352-es-claro.png"))
        }
        // Mientras se compara, otra miniatura cambia con cuál.
        ArbolAccesible.pulsar(try await arbol.nodo("Ver Versión 1"))
        _ = await esperarConPlazo(cada: .milliseconds(20)) { arbol.textos.contains("A · Versión 1") }
        #expect(arbol.textos.contains("A · Versión 1") && arbol.textos.contains("B · Versión 3"))
        ArbolAccesible.pulsar(try await arbol.nodo("Dejar de comparar"))
        _ = try await arbol.nodo("Comparar")

        ArbolAccesible.pulsar(try await arbol.nodo("Volver a esta versión"))
        #expect(a.prompt == "Cielo más rojo" && a.modoImagen == .img2img)
        ArbolAccesible.pulsar(try await arbol.nodo("Deshacer"))
        #expect(a.prompt == "Un borrador sin generar" && a.modoImagen == .txt2img)
    }

    @Test("Al comparar, cada imagen se queda en su lado aunque tengan formas distintas")
    func comparador() async throws {
        let temporal = try prepararVentana()
        defer { limpiar(temporal) }
        func pintar(_ nombre: String, _ color: NSColor, _ ancho: Int, _ alto: Int) throws -> ImagenComparador {
            let imagen = NSImage(size: NSSize(width: ancho, height: alto), flipped: false) { m in color.setFill(); m.fill(); return true }
            let url = temporal.appendingPathComponent("\(nombre).png")
            let mapa = try #require(imagen.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            try #require(mapa.representation(using: .png, properties: [:])).write(to: url)
            return ImagenComparador(id: nombre, ruta: url.path, titulo: nombre, detalle: "", proporcion: CGFloat(ancho) / CGFloat(alto))
        }
        // A llena todo el ancho; B es vertical y deja márgenes a los lados.
        let a = try pintar("a", NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), 800, 400)
        let b = try pintar("b", NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), 200, 400)
        let foto = temporal.appendingPathComponent("comparador.png")
        try await CapturasInterfazTests.fotografiar(
            LienzoComparadorAB(a: a, b: b, fraccion: .constant(0.5), ajustaProporcion: false).background(Color.white),
            ancho: 400, alto: 200, oscuro: false, en: foto)
        let mapa = try #require(NSBitmapImageRep(data: Data(contentsOf: foto)))
        func color(_ x: Double) throws -> NSColor {
            try #require(mapa.colorAt(x: Int(x * Double(mapa.pixelsWide)), y: mapa.pixelsHigh / 5)?.usingColorSpace(.sRGB))
        }
        let izquierda = try color(0.1), derecha = try color(0.58), margen = try color(0.9)
        #expect(izquierda.redComponent > 0.8 && izquierda.greenComponent < 0.3, "A no está a la izquierda")
        #expect(derecha.blueComponent > 0.8 && derecha.redComponent < 0.3, "B no está a la derecha")
        #expect(margen.greenComponent > 0.8, "A asoma por el margen de B")
    }

    @Test("Cada modelo se lee con su nombre y dos variantes no se confunden")
    func nombres() throws {
        let a = EscenasEstudio.almacen(try Fixture.decodificar(RespuestaRecursosGenerar.self, "estudio_recursos_reales"),
                                       en: FileManager.default.temporaryDirectory.appendingPathComponent("nombres-\(UUID().uuidString)"))
        let recursos = try #require(a.recursos?.recursos.filter { !$0.esLoRA })
        let titulos = a.opciones(recursos).map(\.titulo)
        #expect(Set(titulos).count == titulos.count, "hay nombres repetidos: \(titulos.sorted())")
        #expect(titulos.allSatisfy { !$0.contains("_") && !$0.contains(".safetensors") && !$0.contains(".gguf") }, "\(titulos)")
        #expect(titulos.contains { $0.hasPrefix("Krea 2 Turbo") }, "\(titulos)")
        let e = try entorno()
        defer { e.cerrar() }
        #expect(e.almacen.nombreVisible(id: ModeloOficialEstudioTests.idModelo) == "Ideogram 4.6")
        #expect(NombresEstudio.archivoPropio("/x/maqueta de guitarra.wav") == "maqueta de guitarra")
    }

    @Test("Lo que no se sabe no ocupa sitio: ni «sin dato» ni «≈» doble")
    func estimaciones() {
        #expect(EstimacionEstudio.memoria(nil).texto == nil)
        #expect(EstimacionEstudio.cabe(nil, motivo: nil).texto == nil)
        for valor in ["≈ 11,7 GB", "约 11,7 GB"] {
            #expect(EstimacionEstudio.memoria(valor).texto == TextosZona02c.t("estudio.aprox-memoria", "11,7 GB"))
        }
        #expect(DatosEstudio([("Motor", "ComfyUI"), ("Cuantización", ""), ("Familia", nil)]).filas.map(\.clave) == ["Motor"])
        #expect(CifrasEstudio([("Duración", nil), ("Muestreo", "44.100 Hz")]).cifras.map(\.titulo) == ["Muestreo"])
    }
}

//
//  MascaraEstudioTests.swift — trazos, goma, inversión, historial y PNG de la máscara de repintado
//

import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import GestorModelos

@Suite("Máscara del Estudio", .estadoDePruebaPropio)
struct MascaraEstudioTests {
    private func trazo(_ mascara: inout MascaraEstudio, _ puntos: [(Double, Double)]) {
        for (x, y) in puntos { mascara.pintar(x: x, y: y) }
        mascara.terminarTrazo()
    }

    private func valor(_ mascara: MascaraEstudio, _ x: Double, _ y: Double, lado: Int = 100) -> Float {
        let lienzo = LienzoMascara(mascara: mascara, ancho: lado, alto: lado)
        return lienzo.valores[min(lado - 1, Int(y * Double(lado))) * lado + min(lado - 1, Int(x * Double(lado)))]
    }

    @Test("Un arrastre rápido pinta la línea entera, no círculos sueltos")
    func trazoContinuo() {
        var m = MascaraEstudio()
        m.radioPincel = 0.05
        trazo(&m, [(0.1, 0.5), (0.9, 0.5)])
        #expect(valor(m, 0.5, 0.5) == 1)
        #expect(valor(m, 0.5, 0.6) == 0)
        #expect(m.trazos == 1)
    }

    @Test("El radio y el difuminado de cada trazo son los que tenía el pincel al pintarlo")
    func radioYDifuminado() {
        var m = MascaraEstudio()
        m.radioPincel = 0.2
        trazo(&m, [(0.5, 0.5)])
        #expect(valor(m, 0.5, 0.65) == 1, "borde nítido: pleno hasta el radio")
        var suave = MascaraEstudio()
        suave.radioPincel = 0.2
        suave.difuminado = 1
        trazo(&suave, [(0.5, 0.5)])
        suave.radioPincel = 0.01
        let borde = valor(suave, 0.5, 0.62)
        #expect(borde > 0.05 && borde < 0.95, "el borde difuminado es gris")
        #expect(valor(suave, 0.5, 0.55) > borde, "y baja hacia fuera")
        #expect(valor(suave, 0.5, 0.75) == 0)
    }

    @Test("La goma quita solo lo que toca y es un trazo que se deshace entero")
    func goma() {
        var m = MascaraEstudio()
        m.radioPincel = 0.1
        trazo(&m, [(0.2, 0.5), (0.8, 0.5)])
        m.borrando = true
        trazo(&m, [(0.5, 0.3), (0.5, 0.7)])
        #expect(valor(m, 0.5, 0.5) == 0)
        #expect(valor(m, 0.25, 0.5) == 1)
        m.deshacer()
        #expect(valor(m, 0.5, 0.5) == 1)
        m.rehacer()
        #expect(valor(m, 0.5, 0.5) == 0)
    }

    @Test("Invertir cambia blanco por negro y lo pintado después se suma")
    func invertir() {
        var m = MascaraEstudio()
        trazo(&m, [(0.5, 0.5)])
        m.invertir()
        #expect(valor(m, 0.5, 0.5) == 0)
        #expect(valor(m, 0.1, 0.1) == 1)
        trazo(&m, [(0.5, 0.5)])
        #expect(valor(m, 0.5, 0.5) == 1)
    }

    @Test("Vacía significa sin blanco: invertir sin pintar no lo está y borrarlo todo sí")
    func vacia() {
        var m = MascaraEstudio()
        #expect(m.estaVacia)
        m.invertir()
        #expect(!m.estaVacia)
        m.deshacer()
        #expect(m.estaVacia)
        trazo(&m, [(0.5, 0.5)])
        m.borrando = true
        m.radioPincel = 0.3
        trazo(&m, [(0.5, 0.5)])
        #expect(m.estaVacia, "la goma quitó todo lo pintado")
    }

    @Test("El historial guarda los últimos pasos y ninguno más, y un cambio nuevo descarta lo rehecho")
    func historialAcotado() {
        var m = MascaraEstudio()
        for i in 0..<(MascaraEstudio.limiteHistorial + 20) { trazo(&m, [(Double(i % 10) / 10, 0.5)]) }
        var pasos = 0
        while m.puedeDeshacer { m.deshacer(); pasos += 1 }
        #expect(pasos == MascaraEstudio.limiteHistorial)
        #expect(m.trazos == 20, "lo que ya no se puede deshacer sigue dibujado")
        m.rehacer()
        #expect(m.puedeRehacer)
        trazo(&m, [(0.5, 0.5)])
        #expect(!m.puedeRehacer)
    }

    @Test("Limpiar se puede deshacer y no deja crecer la lista sin fin")
    func limpiar() {
        var m = MascaraEstudio()
        trazo(&m, [(0.5, 0.5)])
        m.limpiar()
        #expect(m.estaVacia && m.trazos == 0)
        m.deshacer()
        #expect(!m.estaVacia)
        for _ in 0..<100 { trazo(&m, [(0.5, 0.5)]); m.limpiar() }
        #expect(m.operaciones.count <= MascaraEstudio.limiteHistorial + 1)
    }

    @Test("Las mismas operaciones dan el mismo PNG, en gris y a la medida pedida; en pantalla se ve lo mismo")
    @MainActor
    func pngDeterminista() throws {
        func crear() -> MascaraEstudio {
            var m = MascaraEstudio()
            m.difuminado = 0.5
            trazo(&m, [(0.2, 0.3), (0.7, 0.6)])
            m.invertir()
            return m
        }
        let uno = try crear().png(ancho: 120, alto: 80)
        #expect(try crear().png(ancho: 120, alto: 80) == uno)
        let fuente = try #require(CGImageSourceCreateWithData(uno as CFData, nil))
        let imagen = try #require(CGImageSourceCreateImageAtIndex(fuente, 0, nil))
        #expect(imagen.width == 120 && imagen.height == 80)
        #expect(imagen.colorSpace?.model == .monochrome && imagen.bitsPerComponent == 8)

        // La vista previa dibuja por pasos; el PNG, de una vez.
        let previa = VistaPreviaMascara()
        var m = MascaraEstudio()
        m.difuminado = 0.5
        _ = previa.imagen(de: m, ancho: 120, alto: 80)
        m.pintar(x: 0.2, y: 0.3)
        _ = previa.imagen(de: m, ancho: 120, alto: 80)
        m.pintar(x: 0.7, y: 0.6)
        m.terminarTrazo()
        _ = previa.imagen(de: m, ancho: 120, alto: 80)
        m.invertir()
        let pantalla = try #require(previa.imagen(de: m, ancho: 120, alto: 80)?.dataProvider?.data as Data?)
        #expect(pantalla == LienzoMascara(mascara: crear(), ancho: 120, alto: 80)
            .imagen(transparente: true)?.dataProvider?.data as Data?)
        #expect(stride(from: 0, to: pantalla.count, by: 2).allSatisfy { pantalla[$0] == pantalla[$0 + 1] },
                "lo que no se repinta es transparente: el teñido solo cubre lo pintado")
    }

    @Test("Guardar dos veces la misma máscara deja un solo archivo, con la medida de la imagen girada")
    func guardarSinRepetir() async throws {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("mascara-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let foto = carpeta.appendingPathComponent("foto.jpg")
        let lienzo = try #require(LienzoMascara(ancho: 60, alto: 40).imagen())
        let destino = try #require(CGImageDestinationCreateWithURL(foto as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destino, lienzo, [kCGImagePropertyOrientation: 6] as CFDictionary)
        #expect(CGImageDestinationFinalize(destino))

        var m = MascaraEstudio()
        trazo(&m, [(0.5, 0.5)])
        let entradas = carpeta.appendingPathComponent("entradas")
        let archivo = ArchivoMascara()
        let primera = try await archivo.guardar(m, para: foto.path, en: entradas)
        #expect(try await archivo.guardar(m, para: foto.path, en: entradas) == primera)
        #expect(await archivo.dibujadas == 1, "lo que no cambia no se vuelve a dibujar")
        #expect(try await ArchivoMascara().guardar(m, para: foto.path, en: entradas) == primera)
        #expect(try FileManager.default.contentsOfDirectory(atPath: entradas.path).count == 1)
        #expect(MascaraEstudio.medidaVisible(primera.path) == CGSize(width: 40, height: 60))

        let otra = carpeta.appendingPathComponent("otra.png")
        try MascaraEstudio().png(ancho: 30, alto: 30).write(to: otra)
        #expect(try await archivo.guardar(m, para: otra.path, en: entradas) != primera, "otra imagen, otra medida")
        await #expect(throws: EntradaEstudioError.self, "sin poder leer la imagen no se inventa una medida") {
            try await archivo.guardar(m, para: carpeta.path + "/no-existe.png", en: entradas)
        }
        try FileManager.default.removeItem(at: primera)
        _ = try await archivo.guardar(m, para: foto.path, en: entradas)
        #expect(FileManager.default.fileExists(atPath: primera.path), "un archivo borrado se vuelve a escribir")
    }

    @Test("Partir de una máscara guardada conserva sus grises, se deshace hasta ella y Limpiar la quita")
    @MainActor
    func partirDeUnaGuardada() async throws {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("mascara-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        var original = MascaraEstudio()
        original.difuminado = 1
        original.radioPincel = 0.3
        trazo(&original, [(0.3, 0.5)])
        let foto = carpeta.appendingPathComponent("foto.png"), guardada = carpeta.appendingPathComponent("guardada.png")
        try MascaraEstudio().png(ancho: 120, alto: 80).write(to: foto)
        try original.png(ancho: 120, alto: 80).write(to: guardada)

        var m = MascaraEstudio(base: guardada.path)
        #expect(!m.estaVacia && !m.puedeDeshacer)
        #expect(MascaraVista.resumen(m) == TextosZona02c.t("estudio.mascara-recuperada"))
        #expect(try m.png(ancho: 120, alto: 80) == original.png(ancho: 120, alto: 80), "el borde difuminado no cambia")
        let archivo = ArchivoMascara()
        #expect(try await archivo.guardar(m, para: foto.path, en: carpeta) == guardada)
        #expect(await archivo.dibujadas == 0, "sin cambios se usa el mismo archivo")

        m.radioPincel = 0.1
        trazo(&m, [(0.9, 0.5)])
        original.difuminado = 0
        original.radioPincel = 0.1
        trazo(&original, [(0.9, 0.5)])
        #expect(try m.png(ancho: 120, alto: 80) == original.png(ancho: 120, alto: 80))
        let previa = VistaPreviaMascara()
        #expect(previa.imagen(de: m, ancho: 120, alto: 80)?.dataProvider?.data as Data?
                == LienzoMascara(mascara: original, ancho: 120, alto: 80).imagen(transparente: true)?.dataProvider?.data as Data?)

        m.borrando = true
        m.radioPincel = 0.5
        trazo(&m, [(0, 0.5), (1, 0.5)])
        #expect(m.estaVacia, "la goma también borra la de partida")
        m.deshacer()
        m.limpiar()
        #expect(m.estaVacia && valor(m, 0.3, 0.5) == 0)
        m.deshacer()
        m.deshacer()
        #expect(!m.puedeDeshacer && valor(m, 0.3, 0.5) > 0.9, "deshacer vuelve a la de partida")
    }

    @Test("Con toda la imagen en blanco y sin trazos, el pie no cuenta trazos")
    @MainActor
    func resumenSinTrazos() {
        var m = MascaraEstudio()
        #expect(MascaraVista.resumen(m) == TextosZona02c.t("estudio.pinta-zona"))
        m.invertir()
        #expect(MascaraVista.resumen(m) == TextosZona02c.t("estudio.mascara-entera"))
        trazo(&m, [(0.5, 0.5)])
        #expect(MascaraVista.resumen(m).contains("1"))
    }

    @Test("⌘Z va primero a la máscara abierta, y a la pila común cuando la máscara no tiene pasos")
    @MainActor
    func deshacerLocal() {
        let pila = PilaDeshacer()
        var hechos: [String] = []
        func publicar(_ id: UUID, puede: Bool) {
            pila.publicarLocal(DeshacerLocal(id: id, puedeDeshacer: puede, puedeRehacer: false,
                                             deshacer: { hechos.append("z") }, rehacer: { hechos.append("y") }))
        }
        let vieja = UUID(), nueva = UUID()
        publicar(vieja, puede: true)
        #expect(pila.ejecutarLocal(true) && hechos == ["z"])
        #expect(!pila.ejecutarLocal(false))
        publicar(nueva, puede: false)
        pila.retirarLocal(vieja)
        #expect(pila.local?.id == nueva, "la vista que se va no retira el historial de la que llega")
        #expect(!pila.ejecutarLocal(true))
        publicar(nueva, puede: true)
        pila.abrirDialogo()
        #expect(!pila.ejecutarLocal(true), "con un diálogo abierto no se deshace detrás")
    }
}

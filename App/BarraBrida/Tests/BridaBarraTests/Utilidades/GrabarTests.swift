import AVFoundation
import Foundation
import ScreenCaptureKit
import Testing
@testable import BarraBrida

@Suite("Grabar la pantalla", .estadoDePruebaPropio)
@MainActor
struct GrabarTests {
    final class GrabadorFalso: GrabadorPantalla {
        var alDetenerse: ((ErrorGrabacion) -> Void)?
        var fuente: Result<FuenteGrabacion, ErrorGrabacion> = .success(.init(clase: .pantalla, marco: CGRect(x: 0, y: 0, width: 1000, height: 500), escala: 2, filtro: nil))
        var fallo: ErrorGrabacion?
        var hay = true
        /// Lo que pasa mientras macOS pone en marcha la grabación.
        var alEmpezar: (() -> Void)?
        private(set) var viva = false
        private(set) var hecho: [String] = []
        private(set) var zona: CGRect?
        private(set) var opciones: OpcionesGrabacion?
        func elegir() async throws -> FuenteGrabacion { hecho.append("elegir"); return try fuente.get() }
        func empezar(_ fuente: FuenteGrabacion, zona: CGRect?, opciones: OpcionesGrabacion, en url: URL) async throws {
            hecho.append("empezar")
            (self.zona, self.opciones) = (zona, opciones)
            if let fallo { throw fallo }
            alEmpezar?()
            viva = true
            try Data(count: 500).write(to: url)
        }
        func parar() async -> Bool { hecho.append("parar"); viva = false; return hay }
        func soltar() { hecho.append("soltar"); viva = false }
    }
    final class ZonaFalsa: SelectorZona {
        var zona: CGRect?
        func elegir(instruccion: String, alTerminar: @escaping @MainActor (CGRect?) -> Void) { alTerminar(zona) }
        func cancelar() {}
    }
    final class AvisoFalso: AvisoGrabacion {
        var alPulsar: (() -> Void)?
        private(set) var puesto: String?
        func poner(_ tiempo: String?) { puesto = tiempo }
    }

    private let carpeta = CarpetaDePrueba(), grabador = GrabadorFalso(), zona = ZonaFalsa(), aviso = AvisoFalso()
    private final class Mac { var libre: Int64 = .max; var microfono = true; var cierres = 0 }
    private let mac = Mac()

    private func nueva() -> UtilidadGrabar {
        let mac = mac
        let utilidad = UtilidadGrabar(carpeta: carpeta.url.appendingPathComponent("u"), peliculas: carpeta.url.appendingPathComponent("Películas"), grabador: grabador,
                                      selector: zona, aviso: aviso, microfono: { mac.microfono }, libre: { _ in mac.libre }, cerrarPanel: { mac.cierres += 1 })
        utilidad.arrancar()
        return utilidad
    }

    @Test("Se elige, se graba con el aviso puesto y al parar queda el vídeo")
    func entera() async throws {
        let utilidad = nueva()
        utilidad.empezar(conZona: false)
        await utilidad.terminar()
        #expect(utilidad.grabando && aviso.puesto == "00:00" && mac.cierres == 1 && grabador.zona == nil)
        aviso.alPulsar?()
        await utilidad.terminar()
        let ultima = try #require(utilidad.ultima)
        #expect(utilidad.fase == .lista && aviso.puesto == nil && ultima.bytes == 500 && utilidad.nota == nil)
        #expect(ultima.url.path.contains("Películas/Brida/") && FileManager.default.fileExists(atPath: ultima.url.path))
        utilidad.parar()
        #expect(FileManager.default.fileExists(atPath: ultima.url.path), "apagarla no borra lo grabado")
    }

    @Test("Cancelar no deja nada ni se queja")
    func cancelar() async {
        let utilidad = nueva()
        grabador.fuente = .failure(.cancelada)
        utilidad.empezar(conZona: false)
        await utilidad.terminar()
        #expect(utilidad.fase == .lista && utilidad.nota == nil && aviso.puesto == nil && !grabador.hecho.contains("empezar"))
        grabador.fuente = .success(.init(clase: .pantalla, marco: CGRect(x: 0, y: 0, width: 100, height: 100), escala: 1, filtro: nil))
        for marcada in [nil, CGRect(x: 500, y: 500, width: 10, height: 10)] {
            zona.zona = marcada
            utilidad.empezar(conZona: true)
            await utilidad.terminar()
            #expect(utilidad.fase == .lista && !grabador.hecho.contains("empezar"), "ni una zona de otra pantalla")
        }
    }

    @Test("Si se para sola, lo grabado se guarda y se dice por qué")
    func seParaSola() async {
        let utilidad = nueva()
        utilidad.empezar(conZona: false)
        await utilidad.terminar()
        grabador.alDetenerse?(.detenida)
        await utilidad.terminar()
        #expect(utilidad.ultima != nil && utilidad.nota != nil && aviso.puesto == nil)
    }

    @Test("Apagarla mientras empieza no deja nada grabando sin aviso")
    func apagarAlEmpezar() async {
        let utilidad = nueva()
        grabador.alEmpezar = { utilidad.parar() }
        utilidad.empezar(conZona: false)
        while !grabador.hecho.contains("empezar") { await Task.yield() }
        for _ in 0..<50 { await Task.yield() }
        #expect(!grabador.viva && aviso.puesto == nil && utilidad.fase == .lista)
    }

    @Test("Si se para sola antes de terminar de empezar, no se queda contando")
    func paradaTemprana() async {
        let utilidad = nueva()
        grabador.alEmpezar = { [grabador] in grabador.alDetenerse?(.detenida) }
        utilidad.empezar(conZona: false)
        await utilidad.terminar()
        await utilidad.terminar()
        #expect(utilidad.fase == .lista && aviso.puesto == nil && utilidad.nota != nil && grabador.hecho.last == "parar")
    }

    @Test("Mientras graba queda dicho para que Brida no se reinicie, y no vale la marca de un proceso que ya no está")
    func enCurso() async {
        let utilidad = nueva(), marca = GrabacionEnCurso(carpeta: carpeta.url.appendingPathComponent("u"))
        #expect(!marca.hay)
        utilidad.empezar(conZona: false)
        await utilidad.terminar()
        #expect(marca.hay)
        utilidad.dejarDeGrabar()
        #expect(!marca.hay)
        await utilidad.terminar()
        let proceso = Process()
        proceso.executableURL = URL(fileURLWithPath: "/bin/sleep")
        proceso.arguments = ["30"]
        try? proceso.run()
        marca.apuntar(pid: proceso.processIdentifier)
        #expect(marca.hay)
        proceso.terminate()
        proceso.waitUntilExit()
        #expect(!marca.hay)
    }

    @Test("Sin sitio en el disco no empieza, y un fallo al empezar se cuenta")
    func fallos() async {
        let utilidad = nueva()
        mac.libre = 1_000_000
        utilidad.empezar(conZona: false)
        #expect(utilidad.fase == .lista && utilidad.nota != nil && grabador.hecho.isEmpty)
        mac.libre = .max
        grabador.fallo = .fallo("no se deja")
        utilidad.empezar(conZona: false)
        await utilidad.terminar()
        #expect(utilidad.fase == .lista && utilidad.nota?.contains("no se deja") == true && aviso.puesto == nil)
    }

    @Test("El micrófono se pide al encenderlo; si se niega, se apaga y se dice")
    func microfono() async throws {
        let utilidad = nueva()
        mac.microfono = false
        utilidad.ponerOpciones(OpcionesGrabacion(microfono: true))
        while !utilidad.microfonoNegado { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!utilidad.ajustes.opciones.microfono && nueva().ajustes.opciones == utilidad.ajustes.opciones)
    }

    @Test("La zona se recorta a la pantalla y sale con sus píxeles, siempre pares")
    func medidas() {
        let fuente = FuenteGrabacion(clase: .pantalla, marco: CGRect(x: 1000, y: 0, width: 1000, height: 500), escala: 2, filtro: nil)
        let ajustes = GrabadorSistema.ajustes(fuente, zona: CGRect(x: 1900, y: 10, width: 300.5, height: 50.7), opciones: OpcionesGrabacion())
        #expect(ajustes.sourceRect == CGRect(x: 900, y: 10, width: 100, height: 50.7) && ajustes.width == 200 && ajustes.height == 100)
        #expect(FormatoVideo(ancho: 5120, alto: 2880, conSonido: true).codec == .hevc && FormatoVideo(ancho: 3840, alto: 2160, conSonido: true).codec == .h264)
        #expect(UtilidadGrabar.tiempo(59) == "00:59" && UtilidadGrabar.tiempo(3725) == "1:02:05")
    }

    @Test("Dos grabaciones en el mismo segundo no se pisan")
    func nombres() throws {
        try FileManager.default.createDirectory(at: carpeta.url, withIntermediateDirectories: true)
        let ahora = Date(), una = UtilidadGrabar.nombreLibre(en: carpeta.url, ahora: ahora)
        try Data().write(to: una)
        #expect(UtilidadGrabar.nombreLibre(en: carpeta.url, ahora: ahora) != una)
    }
}

@Suite("Grabar: el vídeo y el sonido", .estadoDePruebaPropio)
struct VideoTests {
    private static func valores(_ muestras: [CMSampleBuffer]) -> [Float] {
        muestras.flatMap { muestra -> [Float] in
            guard let datos = try? CMSampleBufferGetDataBuffer(muestra)?.dataBytes() else { return [] }
            return datos.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
    }

    @Test("La voz y el sonido del Mac se suman en su sitio, aunque una llegue tarde")
    func mezcla() {
        let mezcla = MezclaVoz(origenes: [.mac, .voz])
        var salida = mezcla.meter([Float](repeating: 0.25, count: 9600), cuando: 1000, de: .mac)
        #expect(salida.isEmpty, "se espera a la voz")
        salida += mezcla.meter([Float](repeating: 0.5, count: 4800), cuando: 1000 + 2400, de: .voz)
        salida += mezcla.vaciar()
        let valores = Self.valores(salida)
        #expect(valores.count == 9600 && valores[0] == 0.25 && valores[4799] == 0.25 && valores[4800] == 0.75 && valores[9599] == 0.75)
        #expect(CMSampleBufferGetPresentationTimeStamp(salida[0]).value == 1000)
    }

    @Test("Si la voz deja de llegar, el sonido del Mac no se queda esperando")
    func sinVoz() {
        let mezcla = MezclaVoz(origenes: [.mac, .voz])
        let salida = (0..<10).flatMap { mezcla.meter([Float](repeating: 0.1, count: 9600), cuando: Int64($0) * 4800, de: .mac) }
        let muestras = Self.valores(salida).count / 2
        #expect(muestras > 48_000 - MezclaVoz.espera - MezclaVoz.trozo && muestras <= 48_000 - MezclaVoz.espera)
    }

    @Test("Dos sonidos al máximo no pasan del límite")
    func limite() {
        #expect(MezclaVoz.limitar(0.5) == 0.5 && MezclaVoz.limitar(2) <= 1 && MezclaVoz.limitar(-2) >= -1 && MezclaVoz.limitar(2) > 0.99)
    }

    @Test("Un vídeo de dos imágenes dura lo que duró la grabación, con su sonido")
    func escribir() async throws {
        let carpeta = CarpetaDePrueba()
        try FileManager.default.createDirectory(at: carpeta.url, withIntermediateDirectories: true)
        let url = carpeta.url.appendingPathComponent("v.mov"), escritor = try EscritorVideo(url: url, formato: FormatoVideo(ancho: 320, alto: 200, conSonido: true))
        var imagen: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 200, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &imagen)
        nonisolated(unsafe) let pintada = try #require(imagen)
        let cero = Int64(480_000)
        escritor.cola.sync {
            let mezcla = MezclaVoz(origenes: [.mac])
            for vez in 0..<2 { escritor.imagen(pintada, cuando: CMTime(value: cero + Int64(vez) * 4800, timescale: 48_000)) }
            for vez in 0..<30 { mezcla.meter([Float](repeating: 0.1, count: 9600), cuando: cero + Int64(vez) * 4800, de: .mac).forEach(escritor.sonido) }
        }
        #expect(await escritor.acabar(CMTime(value: cero + 144_000, timescale: 48_000)))
        let video = AVURLAsset(url: url)
        let dura = try await video.load(.duration).seconds, pistas = try await video.load(.tracks).map(\.mediaType)
        #expect(abs(dura - 3) < 0.1 && Set(pistas) == [.video, .audio])
    }

    @Test("Sin ninguna imagen no hay vídeo")
    func vacio() async throws {
        let carpeta = CarpetaDePrueba()
        try FileManager.default.createDirectory(at: carpeta.url, withIntermediateDirectories: true)
        let url = carpeta.url.appendingPathComponent("v.mov"), escritor = try EscritorVideo(url: url, formato: FormatoVideo(ancho: 320, alto: 200, conSonido: false))
        #expect(await escritor.acabar(CMTime(value: 1, timescale: 1)) == false && !FileManager.default.fileExists(atPath: url.path))
    }
}

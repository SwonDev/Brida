import AppKit
import CoreGraphics
import Darwin
import Foundation
import GestorModelosCore
import ImageIO
import MachO
import Metal
import simd
@testable import GestorModelos
import SwiftUI
import Testing
import UniformTypeIdentifiers

nonisolated private enum EntornoRender {
    static var splatsCompleto: Bool {
        tiene("BRIDA_O3_SPLAT_IDOL")
            && tiene("BRIDA_O3_CAPTURAS")
    }

    static var mallasCompleto: Bool {
        tiene("BRIDA_O3_MALLA_GLB")
            && tiene("BRIDA_O3_MALLA_OBJ")
            && tiene("BRIDA_O3_MALLA_USDZ")
            && tiene("BRIDA_O3_CAPTURAS")
    }

    static var benchmarkCompleto: Bool {
        valor("BRIDA_O3_BENCH") == "1"
            && tiene("BRIDA_O3_BENCH_FILE")
            && tiene("BRIDA_O3_CAPTURAS")
    }

    static var splatsGrandesCompleto: Bool {
        valor("BRIDA_O3_BENCH") == "1"
            && valor("BRIDA_O3_BENCH_LARGE_COUNT").flatMap(Int.init) != nil
            && tiene("BRIDA_O3_BENCH_FILE")
    }

    static var referenciaSuperSplatCompleta: Bool {
        tiene("BRIDA_O3_SPLAT_PUBLICO")
            && tiene("BRIDA_O3_SUPERSPLAT_REFERENCE")
            && tiene("BRIDA_O3_CAPTURAS")
    }

    static func valor(_ clave: String) -> String? {
        guard let texto = ProcessInfo.processInfo.environment[clave], !texto.isEmpty else { return nil }
        return texto
    }

    private static func tiene(_ clave: String) -> Bool { valor(clave) != nil }
}

@Suite("Render real fuera de pantalla", .estadoDePruebaPropio)
struct RenderOffscreenTests {
    @Test(.enabled(if: EntornoRender.splatsCompleto,
                   "Define BRIDA_O3_SPLAT_IDOL y BRIDA_O3_CAPTURAS para abrir la salida real de IDOL."))
    @MainActor
    func renderizaSplatMetal() async throws {
        let idol = try #require(EntornoRender.valor("BRIDA_O3_SPLAT_IDOL"))
        let carpeta = try carpetaCapturas()
        let camaraIDOL = try JSONDecoder().decode(
            Camara3D.self,
            from: Data(#"{"yaw":1.4238,"pitch":0.1381,"fov":59.7321}"#.utf8)
        )
        // SuperSplat aplica una rotación Z de 180° al objeto. En el PLY original,
        // el mismo punto de vista es yaw 45°, pitch 10° y roll 180°.
        let camaraPublica = try JSONDecoder().decode(
            Camara3D.self,
            from: Data(#"{"yaw":0.785398,"pitch":0.174533,"roll":3.141593,"fov":59.7321}"#.utf8)
        )

        var casos: [(String, String, Camara3D, Int)] = [("idol", idol, camaraIDOL, 65_536)]
        if let publico = EntornoRender.valor("BRIDA_O3_SPLAT_PUBLICO") {
            casos.append(("publico", publico, camaraPublica, 0))
        }
        for (nombre, ruta, camara, cantidadEsperada) in casos {
            let huellaAntesCarga = huellaFisicaProcesoMiB()
            let inicioCarga = DispatchTime.now().uptimeNanoseconds
            let nube = try LectorPLY.leerParaVisor(URL(fileURLWithPath: ruta))
            let cargaMs = Double(DispatchTime.now().uptimeNanoseconds - inicioCarga) / 1_000_000
            let huellaTrasCarga = huellaFisicaProcesoMiB()
            #expect(nube.cantidad > 0)
            if cantidadEsperada > 0 { #expect(nube.cantidad == cantidadEsperada) }
            let visor = VisorSplatMetal.Coordinator(error: .constant(nil))
            let inicioFrame = DispatchTime.now().uptimeNanoseconds
            let textura = try await visor.renderizarOffscreen(
                nube: nube, camara: camara, ancho: 1280, alto: 800, fondo: FondoVisor3D.neutro.color
            )
            let frameFrioMs = Double(DispatchTime.now().uptimeNanoseconds - inicioFrame) / 1_000_000
            let huellaTrasFrame = huellaFisicaProcesoMiB()
            let inicioFrameCaliente = DispatchTime.now().uptimeNanoseconds
            _ = try await visor.renderizarOffscreen(
                nube: nube, camara: camara, ancho: 1280, alto: 800, fondo: FondoVisor3D.neutro.color
            )
            let frameCalienteMs = Double(DispatchTime.now().uptimeNanoseconds - inicioFrameCaliente) / 1_000_000
            #expect(try pixelesDeContenido(textura) > 100)
            let metricas = try #require(visor.ultimaMetricas)
            #expect(!metricas.proyeccionEnHiloPrincipal)
            #expect(metricas.calidad == .completa)
            #expect(metricas.gaussianosProyectados == nube.cantidad)
            print("O3_METRICA modelo=\(nombre) gaussianos=\(metricas.gaussianos) visibles=\(metricas.visibles) gaussianos_>64px=\(metricas.mayoresDe64Px) visibles_>64px=\(metricas.visiblesMayoresDe64Px) proyeccion_hilo_principal=\(metricas.proyeccionEnHiloPrincipal) preparacion_ms=\(metricas.preparacionMilisegundos) proyeccion_ms=\(metricas.proyeccionMilisegundos) ordenacion_ms=\(metricas.ordenacionMilisegundos) gpu_ms=\(metricas.gpuMilisegundos ?? -1) buffers_creados=\(metricas.buffersCreados) frame_frio_ms=\(frameFrioMs) frame_caliente_ms=\(frameCalienteMs) carga_ms=\(cargaMs)")
            print("O3_MEMORIA modelo=\(nombre) proceso_huella_fisica_MiB antes_carga=\(huellaAntesCarga) tras_carga=\(huellaTrasCarga) tras_frame=\(huellaTrasFrame)")
            let destino = carpeta.appendingPathComponent("o3-splat-\(nombre)-metal-1280x800-\(marcaTiempo()).png")
            try guardarPNG(textura, en: destino)

            if nombre == "idol" {
                var tiemposInteraccion: [Double] = []
                var metricasFinales = metricas
                for paso in 1...8 {
                    let cameraJSON = "{\"yaw\":\(1.4238 + Double(paso) * 0.012),\"pitch\":0.1381,\"fov\":59.7321}"
                    let camaraMovimiento = try JSONDecoder().decode(Camara3D.self, from: Data(cameraJSON.utf8))
                    _ = try await visor.renderizarOffscreen(
                        nube: nube, camara: camaraMovimiento, ancho: 1280, alto: 800,
                        fondo: FondoVisor3D.neutro.color, calidad: .interactiva
                    )
                    metricasFinales = try #require(visor.ultimaMetricas)
                    #expect(metricasFinales.calidad == .interactiva)
                    #expect(metricasFinales.gaussianosProyectados == metricasFinales.gaussianos)
                    tiemposInteraccion.append(metricasFinales.preparacionMilisegundos
                        + (metricasFinales.gpuMilisegundos ?? 0))
                }
                let ordenados = tiemposInteraccion.sorted()
                let maximo = ordenados.last ?? .infinity
                #expect(maximo <= 33.3, "El máximo de ocho actualizaciones debe caber en 33,3 ms para el arrastre a 65.536 gaussianos.")
                #expect(metricasFinales.buffersCreados <= 7,
                        "El anillo de tres ranuras no debe crear buffers tras su calentamiento.")
                _ = try await visor.renderizarOffscreen(
                    nube: nube, camara: camara, ancho: 1280, alto: 800,
                    fondo: FondoVisor3D.neutro.color, calidad: .completa
                )
                let metricasRestauradas = try #require(visor.ultimaMetricas)
                #expect(metricasRestauradas.calidad == .completa)
                #expect(metricasRestauradas.gaussianosProyectados == nube.cantidad)
                print("O3_INTERACCION modelo=\(nombre) gaussianos=\(nube.cantidad) calidad=LOD muestras=\(tiemposInteraccion.count) maximo_8_muestras_preparacion_mas_gpu_ms=\(maximo) tras_soltar=\(metricasRestauradas.calidad) buffers_finales=\(metricasRestauradas.buffersCreados) huella_fisica_MiB=\(huellaFisicaProcesoMiB())")
            }
        }

        let muestra = try LectorPLY.leer(Data("""
        ply
        format ascii 1.0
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
        0 0 0 0 0 0 20 0 0 0 1 0 0 0
        """.utf8))
        let visorConocido = VisorSplatMetal.Coordinator(error: .constant(nil))
        let texturaConocida = try await visorConocido.renderizarOffscreen(
            nube: muestra, camara: nil, ancho: 128, alto: 128, fondo: .black
        )
        let rojo = try canalRojo(texturaConocida, x: 64, y: 64)
        let rojoEsperado = Int((0.5 * 0.99 * 255).rounded())
        #expect(abs(Int(rojo) - rojoEsperado) <= 2,
                "f_dc=0 representa sRGB 0,5; con alfa 0,99, el píxel debe quedar a tres niveles de 126/255, no cerca de 188/255.")
        let gris = try pixelRGB(texturaConocida, x: 64, y: 64)
        print("O3_PIXEL f_dc=0 esperado_rgb=\(rojoEsperado),\(rojoEsperado),\(rojoEsperado) medido_rgb=\(gris.red),\(gris.green),\(gris.blue) alfa=\(gris.alpha)/255")

        let colorObjetivo: [Float] = [0.78, 0.36, 0.18]
        let c0: Float = 0.282_094_791_773_878_1
        let coeficientes = colorObjetivo.map { String(($0 - 0.5) / c0) }.joined(separator: " ")
        let muestraCromatica = try LectorPLY.leer(Data("""
        ply
        format ascii 1.0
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
        0 0 0 \(coeficientes) 20 0 0 0 1 0 0 0
        """.utf8))
        let visorCromatico = VisorSplatMetal.Coordinator(error: .constant(nil))
        let texturaCromatica = try await visorCromatico.renderizarOffscreen(
            nube: muestraCromatica, camara: nil, ancho: 128, alto: 128, fondo: .black
        )
        let cromatico = try pixelRGB(texturaCromatica, x: 64, y: 64)
        let coberturaObservada = Double(gris.red) / (0.5 * 255)
        let cromaticoEsperado = colorObjetivo.map { Int((Double($0) * coberturaObservada * 255).rounded()) }
        #expect(abs(cromatico.red - cromaticoEsperado[0]) <= 3)
        #expect(abs(cromatico.green - cromaticoEsperado[1]) <= 3)
        #expect(abs(cromatico.blue - cromaticoEsperado[2]) <= 3)
        print("O3_PIXEL cromatico esperado_rgb=\(cromaticoEsperado[0]),\(cromaticoEsperado[1]),\(cromaticoEsperado[2]) medido_rgb=\(cromatico.red),\(cromatico.green),\(cromatico.blue)")

        let splatGrande = try LectorPLY.leer(Data("""
        ply
        format ascii 1.0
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
        0 0 0 0 0 0 20 0 0 0 1 0 0 0
        """.utf8))
        let visorGrande = VisorSplatMetal.Coordinator(error: .constant(nil))
        let texturaGrande = try await visorGrande.renderizarOffscreen(
            nube: splatGrande, camara: nil, ancho: 256, alto: 256, fondo: .black
        )
        let metricasGrandes = try #require(visorGrande.ultimaMetricas)
        #expect(metricasGrandes.mayoresDe64Px == 1)
        #expect(metricasGrandes.visiblesMayoresDe64Px == 1)
        #expect(!metricasGrandes.proyeccionEnHiloPrincipal)
        #expect(try canalRojo(texturaGrande, x: 168, y: 128) > 5,
                "Un gaussiano de más de 64 px debe conservar su cola en el borde, sin truncarse.")
    }

    @Test(.enabled(if: EntornoRender.mallasCompleto,
                   "Define BRIDA_O3_MALLA_GLB, BRIDA_O3_MALLA_OBJ, BRIDA_O3_MALLA_USDZ y BRIDA_O3_CAPTURAS."))
    @MainActor
    func renderizaMallasDeLaGaleria() async throws {
        let carpeta = try carpetaCapturas()
        let casos = [
            ("glb", try #require(EntornoRender.valor("BRIDA_O3_MALLA_GLB"))),
            ("obj", try #require(EntornoRender.valor("BRIDA_O3_MALLA_OBJ"))),
            ("usdz", try #require(EntornoRender.valor("BRIDA_O3_MALLA_USDZ"))),
        ]

        for (extensionEsperada, ruta) in casos {
            let url = URL(fileURLWithPath: ruta)
            #expect(url.pathExtension.lowercased() == extensionEsperada)
            let escena = try await CargadorMalla3D.cargar(url: url)
            #expect(!escena.rootNode.childNodes.isEmpty)
            let textura = try RenderizadorMallaGaleriaOffscreen.renderizar(
                escena: escena, ancho: 1280, alto: 800, fondo: FondoVisor3D.neutro.color
            )
            #expect(try pixelesDeContenido(textura) > 100)
            if extensionEsperada == "glb" {
                #expect(try pixelesSaturados(textura) > 100,
                        "BoxVertexColors debe conservar los colores RGB de su atributo COLOR_0.")
            }
            let destino = carpeta.appendingPathComponent(
                "o3-malla-\(extensionEsperada)-scenekit-1280x800-\(marcaTiempo()).png"
            )
            try guardarPNG(textura, en: destino)
        }
    }

    @Test(.enabled(if: EntornoRender.benchmarkCompleto,
                   "Define BRIDA_O3_BENCH=1, BRIDA_O3_BENCH_FILE bajo DiscoTrabajo/AI y BRIDA_O3_CAPTURAS."))
    @MainActor
    func mideCargaYFrameConUnMillonCienMilGaussianos() async throws {
        let ruta = try #require(EntornoRender.valor("BRIDA_O3_BENCH_FILE"))
        let archivo = URL(fileURLWithPath: ruta)
        #expect(archivo.resolvingSymlinksInPath().path.hasPrefix("/volumen-simulado/AI/"))
        try FileManager.default.createDirectory(at: archivo.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: archivo) }
        try escribirPLYGrande(en: archivo, cantidad: 1_100_000, escala: Float(log(0.5)))

        let huellaAntesCarga = huellaFisicaProcesoMiB()
        let inicioCarga = DispatchTime.now().uptimeNanoseconds
        let nube = try LectorPLY.leerParaVisor(archivo)
        let cargaMs = Double(DispatchTime.now().uptimeNanoseconds - inicioCarga) / 1_000_000
        let huellaTrasCarga = huellaFisicaProcesoMiB()
        #expect(nube.cantidad == 1_100_000)
        let visor = VisorSplatMetal.Coordinator(error: .constant(nil))
        let inicioReposo = DispatchTime.now().uptimeNanoseconds
        _ = try await visor.renderizarOffscreen(
            nube: nube, camara: nil, ancho: 1280, alto: 800,
            fondo: FondoVisor3D.neutro.color, calidad: .completa
        )
        let reposoMs = Double(DispatchTime.now().uptimeNanoseconds - inicioReposo) / 1_000_000
        let metricaReposo = try #require(visor.ultimaMetricas)
        let inicioReposoCaliente = DispatchTime.now().uptimeNanoseconds
        _ = try await visor.renderizarOffscreen(
            nube: nube, camara: nil, ancho: 1280, alto: 800,
            fondo: FondoVisor3D.neutro.color, calidad: .completa
        )
        let reposoCalienteMs = Double(DispatchTime.now().uptimeNanoseconds - inicioReposoCaliente) / 1_000_000
        #expect(metricaReposo.calidad == .completa)
        #expect(metricaReposo.gaussianosProyectados == nube.cantidad)
        #expect(metricaReposo.visibles > 0)
        #expect(!metricaReposo.proyeccionEnHiloPrincipal)

        var tiemposInteraccion: [Double] = []
        var huellas = [huellaAntesCarga, huellaTrasCarga, huellaFisicaProcesoMiB()]
        var metricaFinal = metricaReposo
        for paso in 1...8 {
            let camara = try JSONDecoder().decode(
                Camara3D.self,
                from: Data("{\"yaw\":\(Double(paso) * 0.006),\"pitch\":0.1,\"fov\":50}".utf8)
            )
            let inicio = DispatchTime.now().uptimeNanoseconds
            _ = try await visor.renderizarOffscreen(
                nube: nube, camara: camara, ancho: 1280, alto: 800,
                fondo: FondoVisor3D.neutro.color, calidad: .interactiva
            )
            let tiempoFrame = Double(DispatchTime.now().uptimeNanoseconds - inicio) / 1_000_000
            metricaFinal = try #require(visor.ultimaMetricas)
            #expect(metricaFinal.calidad == .interactiva)
            #expect(metricaFinal.gaussianosProyectados == metricaFinal.gaussianos)
            tiemposInteraccion.append(max(tiempoFrame,
                metricaFinal.preparacionMilisegundos + (metricaFinal.gpuMilisegundos ?? .infinity)))
            huellas.append(huellaFisicaProcesoMiB())
        }
        let maximoInteraccion = tiemposInteraccion.max() ?? .infinity
        let huellasCalientes = Array(huellas.suffix(4))
        let rangoMeseta = (huellasCalientes.max() ?? .infinity) - (huellasCalientes.min() ?? -.infinity)
        let registroHuellas = huellas.map { String(format: "%.2f", $0) }.joined(separator: ",")
        print("O3_AISLADO pid=\(getpid()) caso=1100000 gaussianos=\(nube.cantidad) idle_calidad=\(metricaReposo.calidad) idle_proyectados=\(metricaReposo.gaussianosProyectados) reposo_frame_frio_ms=\(reposoMs) reposo_frame_caliente_ms=\(reposoCalienteMs) carga_ms=\(cargaMs) maximo_8_muestras_interaccion_ms=\(maximoInteraccion) LOD_proyectados=\(metricaFinal.gaussianosProyectados) buffers_finales=\(metricaFinal.buffersCreados) huellas_proceso_MiB=\(registroHuellas) rango_ultimas_4_muestras_MiB=\(rangoMeseta)")
        #expect(maximoInteraccion <= 33.3,
                "El LOD interactivo debe mantener la nube de 1,1 M dentro de 33,3 ms.")
        #expect(rangoMeseta <= 16,
                "La huella física debe estabilizarse tras calentar el anillo de buffers.")
    }

    @Test(.enabled(if: EntornoRender.splatsGrandesCompleto,
                   "Define BRIDA_O3_BENCH=1, BRIDA_O3_BENCH_LARGE_COUNT y BRIDA_O3_BENCH_FILE para medir este caso en un proceso dedicado."))
    @MainActor
    func midePeorCasoConGaussianosGrandesEnProcesoAislado() async throws {
        let ruta = try #require(EntornoRender.valor("BRIDA_O3_BENCH_FILE"))
        let cantidad = try #require(EntornoRender.valor("BRIDA_O3_BENCH_LARGE_COUNT").flatMap(Int.init))
        let archivo = URL(fileURLWithPath: ruta)
        #expect(archivo.resolvingSymlinksInPath().path.hasPrefix("/volumen-simulado/AI/"))
        #expect(cantidad == 65_536,
                "El caso aislado debe reproducir el tamaño real que genera IDOL.")
        try FileManager.default.createDirectory(at: archivo.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: archivo) }
        try escribirPLYGrande(en: archivo, cantidad: cantidad, escala: Float(log(0.5)))

        let huellaInicial = huellaFisicaProcesoMiB()
        let inicioCarga = DispatchTime.now().uptimeNanoseconds
        let nube = try LectorPLY.leerParaVisor(archivo)
        let cargaMs = Double(DispatchTime.now().uptimeNanoseconds - inicioCarga) / 1_000_000
        let huellaTrasCarga = huellaFisicaProcesoMiB()
        #expect(nube.cantidad == cantidad)

        let visor = VisorSplatMetal.Coordinator(error: .constant(nil))
        let inicioFrame = DispatchTime.now().uptimeNanoseconds
        _ = try await visor.renderizarOffscreen(
            nube: nube, camara: nil, ancho: 1280, alto: 800,
            fondo: FondoVisor3D.neutro.color, calidad: .completa
        )
        let primeraSolicitudMs = Double(DispatchTime.now().uptimeNanoseconds - inicioFrame) / 1_000_000
        let metricaInicial = try #require(visor.ultimaMetricas)
        let huellaTrasPrimerFrame = huellaFisicaProcesoMiB()
        let inicioFrameCaliente = DispatchTime.now().uptimeNanoseconds
        _ = try await visor.renderizarOffscreen(
            nube: nube, camara: nil, ancho: 1280, alto: 800,
            fondo: FondoVisor3D.neutro.color, calidad: .completa
        )
        let frameCalienteMs = Double(DispatchTime.now().uptimeNanoseconds - inicioFrameCaliente) / 1_000_000
        let huellaTrasFrameCaliente = huellaFisicaProcesoMiB()
        #expect(metricaInicial.mayoresDe64Px == cantidad,
                "Este fixture debe poner todos los Gaussianos por encima de 64 px.")
        #expect(metricaInicial.visibles == cantidad)
        #expect(!metricaInicial.proyeccionEnHiloPrincipal)
        #expect(metricaInicial.calidad == .completa)
        #expect(metricaInicial.gaussianosProyectados == cantidad)

        let radio = visor.distanciaActual
        var tiempos: [Double] = []
        var huellas = [huellaInicial, huellaTrasCarga, huellaTrasPrimerFrame, huellaTrasFrameCaliente]
        var buffersPorPaso: [Int] = []
        var metricaFinal = metricaInicial
        for paso in 1...8 {
            let yaw = 0.785398 + Double(paso) * 0.006
            let datosCamara = Data("{\"yaw\":\(yaw),\"pitch\":0.174533,\"fov\":59.7321,\"radius\":\(radio)}".utf8)
            let camara = try JSONDecoder().decode(Camara3D.self, from: datosCamara)
            let inicioInteraccion = DispatchTime.now().uptimeNanoseconds
            _ = try await visor.renderizarOffscreen(
                nube: nube, camara: camara, ancho: 1280, alto: 800,
                fondo: FondoVisor3D.neutro.color, calidad: .interactiva
            )
            metricaFinal = try #require(visor.ultimaMetricas)
            #expect(metricaFinal.calidad == .interactiva)
            #expect(metricaFinal.gaussianosProyectados == metricaFinal.gaussianos)
            let tiempoFrame = Double(DispatchTime.now().uptimeNanoseconds - inicioInteraccion) / 1_000_000
            tiempos.append(max(tiempoFrame,
                metricaFinal.preparacionMilisegundos + (metricaFinal.gpuMilisegundos ?? .infinity)))
            buffersPorPaso.append(metricaFinal.buffersCreados)
            huellas.append(huellaFisicaProcesoMiB())
        }
        let maximo = tiempos.max() ?? .infinity
        let huellasCalientes = Array(huellas.suffix(4))
        let rangoMeseta = (huellasCalientes.max() ?? .infinity) - (huellasCalientes.min() ?? -.infinity)
        let registroHuellas = huellas.map { String(format: "%.2f", $0) }.joined(separator: ",")
        let buffersCalientes = Array(buffersPorPaso.suffix(4))
        print("O3_AISLADO pid=\(getpid()) caso=65536_grandes gaussianos=\(cantidad) >64px=\(metricaInicial.mayoresDe64Px) carga_ms=\(cargaMs) reposo_frame_frio_ms=\(primeraSolicitudMs) reposo_frame_caliente_ms=\(frameCalienteMs) maximo_8_muestras_interaccion_ms=\(maximo) LOD_proyectados=\(metricaFinal.gaussianosProyectados) buffers_finales=\(metricaFinal.buffersCreados) buffers_ultimas_4_muestras=\(buffersCalientes) huellas_proceso_MiB=\(registroHuellas) rango_ultimas_4_muestras_MiB=\(rangoMeseta)")
        #expect(maximo <= 33.3,
                "El máximo de ocho actualizaciones del peor caso debe caber en 33,3 ms para el límite visible.")
        #expect(metricaFinal.buffersCreados <= 8,
                "El anillo se limita a tres pares de buffers, más los dos buffers estáticos de calidad.")
        #expect(buffersCalientes.count == 4 && Set(buffersCalientes).count == 1,
                "Las últimas cuatro muestras deben reutilizar los mismos buffers del anillo.")
        #expect(rangoMeseta <= 16,
                "La huella física de las últimas cuatro actualizaciones debe alcanzar una meseta de 16 MB.")
    }

    @Test(.enabled(if: EntornoRender.referenciaSuperSplatCompleta,
                   "Define BRIDA_O3_SPLAT_PUBLICO, BRIDA_O3_SUPERSPLAT_REFERENCE y BRIDA_O3_CAPTURAS."))
    @MainActor
    func comparaEncuadreYColorConSuperSplat() async throws {
        let rutaPLY = try #require(EntornoRender.valor("BRIDA_O3_SPLAT_PUBLICO"))
        let rutaReferencia = try #require(EntornoRender.valor("BRIDA_O3_SUPERSPLAT_REFERENCE"))
        let carpeta = try carpetaCapturas()
        let nube = try LectorPLY.leerArchivo(URL(fileURLWithPath: rutaPLY))
        let camara = try JSONDecoder().decode(
            Camara3D.self,
            from: Data(#"{"yaw":0.785398,"pitch":0.174533,"roll":3.141593,"fov":59.7321}"#.utf8)
        )
        let visor = VisorSplatMetal.Coordinator(error: .constant(nil))
        _ = try await visor.renderizarOffscreen(
            nube: nube, camara: camara, ancho: 868, alto: 803, fondo: .black
        )
        let distanciaBase = visor.distanciaActual
        let centro = SIMD3<Float>(
            (nube.minimoPuntos[0] + nube.maximoPuntos[0]) * 0.5,
            (nube.minimoPuntos[1] + nube.maximoPuntos[1]) * 0.5,
            (nube.minimoPuntos[2] + nube.maximoPuntos[2]) * 0.5
        )
        let yaw = Float(0.785398)
        let pitch = Float(0.174533)
        let roll = Float(3.141593)
        let direccion = SIMD3<Float>(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw))
        let horizontalBase = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), direccion))
        let verticalBase = simd_cross(direccion, horizontalBase)
        let ejeX = horizontalBase * cos(roll) + verticalBase * sin(roll)
        let fov = Float(59.7321) * .pi / 180
        let focal = Float(803) / (2 * tan(fov * 0.5))
        let objetivo = centro + ejeX * (107 * distanciaBase / focal)
        let camaraCentrada = try JSONDecoder().decode(
            Camara3D.self,
            from: Data("{\"yaw\":0.785398,\"pitch\":0.174533,\"roll\":3.141593,\"fov\":59.7321,\"target\":[\(objetivo.x),\(objetivo.y),\(objetivo.z)]}".utf8)
        )
        _ = try await visor.renderizarOffscreen(
            nube: nube, camara: camaraCentrada, ancho: 868, alto: 803, fondo: .black
        )
        let distanciaCentrada = visor.distanciaActual
        let zoomReferencia: Float = 1.36
        let camaraReferencia = try JSONDecoder().decode(
            Camara3D.self,
            from: Data("{\"yaw\":0.785398,\"pitch\":0.174533,\"roll\":3.141593,\"fov\":59.7321,\"radius\":\(distanciaCentrada / zoomReferencia),\"target\":[\(objetivo.x),\(objetivo.y),\(objetivo.z)]}".utf8)
        )
        let textura = try await visor.renderizarOffscreen(
            nube: nube, camara: camaraReferencia, ancho: 868, alto: 803, fondo: .black
        )
        let fuente = try #require(CGImageSourceCreateWithURL(URL(fileURLWithPath: rutaReferencia) as CFURL, nil))
        let capturaReferencia = try #require(CGImageSourceCreateImageAtIndex(fuente, 0, nil))
        #expect(capturaReferencia.width == 1200 && capturaReferencia.height == 803)
        let canvas = try #require(capturaReferencia.cropping(to: CGRect(x: 332, y: 0, width: 868, height: 803)))
        let (diferenciaMedia, pixelesComparados) = try diferenciaMediaRGB(
            textura, referencia: canvas, region: CGRect(x: 0, y: 145, width: 790, height: 515)
        )
        try guardarPNG(textura, en: carpeta.appendingPathComponent("o3-splat-supersplat-misma-camara-868x803.png"))
        try guardarPNG(canvas, en: carpeta.appendingPathComponent("o3-supersplat-canvas-recortado-868x803.png"))
        print("O3_REFERENCIA tipo=SuperSplat archivo=\(URL(fileURLWithPath: rutaReferencia).lastPathComponent) encuadre=yaw45_pitch10_roll180_fov59.7321 viewport=868x803 zoom=\(zoomReferencia)x desplazamiento_horizontal_px=107 pixeles_comparados=\(pixelesComparados) diferencia_media_rgb_0_255=\(diferenciaMedia)")
        #expect(pixelesComparados > 20_000)
        #expect(diferenciaMedia <= 42,
                "La región de escena debe mantener una diferencia media RGB dentro de 42/255.")
    }

    private func carpetaCapturas() throws -> URL {
        guard let ruta = EntornoRender.valor("BRIDA_O3_CAPTURAS") else {
            throw ErrorRenderizado3DOffscreen.dimensiones
        }
        let carpeta = URL(fileURLWithPath: ruta, isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        return carpeta
    }

    private func huellaFisicaProcesoMiB() -> Double {
        var info = task_vm_info_data_t()
        var cantidad = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.stride)
        let capacidad = Int(cantidad)
        let resultado = withUnsafeMutablePointer(to: &info) { puntero in
            puntero.withMemoryRebound(to: integer_t.self, capacity: capacidad) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &cantidad)
            }
        }
        guard resultado == KERN_SUCCESS else { return -1 }
        return Double(info.phys_footprint) / 1_048_576
    }

    private func pixelesDeContenido(_ textura: MTLTexture) throws -> Int {
        let ancho = textura.width
        let alto = textura.height
        let bytesPorFila = ancho * 4
        var datos = Data(count: bytesPorFila * alto)
        try datos.withUnsafeMutableBytes { destino in
            guard let base = destino.baseAddress else { throw ErrorRenderizado3DOffscreen.textura }
            textura.getBytes(base, bytesPerRow: bytesPorFila,
                             from: MTLRegionMake2D(0, 0, ancho, alto), mipmapLevel: 0)
        }
        return datos.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            let fondo = [Int(base[0]), Int(base[1]), Int(base[2])]
            var diferentes = 0
            for y in 0..<alto {
                for x in 0..<ancho {
                    let indice = y * bytesPorFila + x * 4
                    let distancia = abs(Int(base[indice]) - fondo[0])
                        + abs(Int(base[indice + 1]) - fondo[1])
                        + abs(Int(base[indice + 2]) - fondo[2])
                    if distancia > 18 { diferentes += 1 }
                }
            }
            return diferentes
        }
    }

    private func canalRojo(_ textura: MTLTexture, x: Int, y: Int) throws -> UInt8 {
        guard x >= 0, y >= 0, x < textura.width, y < textura.height else {
            throw ErrorRenderizado3DOffscreen.dimensiones
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        try pixel.withUnsafeMutableBytes { destino in
            guard let base = destino.baseAddress else { throw ErrorRenderizado3DOffscreen.textura }
            textura.getBytes(base, bytesPerRow: 4,
                             from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
        }
        return pixel[2]
    }

    private func pixelRGB(_ textura: MTLTexture, x: Int, y: Int) throws ->
        (red: Int, green: Int, blue: Int, alpha: Int) {
        guard x >= 0, y >= 0, x < textura.width, y < textura.height else {
            throw ErrorRenderizado3DOffscreen.dimensiones
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        try pixel.withUnsafeMutableBytes { destino in
            guard let base = destino.baseAddress else { throw ErrorRenderizado3DOffscreen.textura }
            textura.getBytes(base, bytesPerRow: 4,
                             from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
        }
        return (Int(pixel[2]), Int(pixel[1]), Int(pixel[0]), Int(pixel[3]))
    }

    private func diferenciaMediaRGB(
        _ textura: MTLTexture,
        referencia: CGImage,
        region: CGRect
    ) throws -> (Double, Int) {
        guard textura.width == referencia.width, textura.height == referencia.height else {
            throw ErrorRenderizado3DOffscreen.dimensiones
        }
        let bytesPorFila = textura.width * 4
        var datosTextura = Data(count: bytesPorFila * textura.height)
        try datosTextura.withUnsafeMutableBytes { destino in
            guard let base = destino.baseAddress else { throw ErrorRenderizado3DOffscreen.textura }
            textura.getBytes(base, bytesPerRow: bytesPorFila,
                             from: MTLRegionMake2D(0, 0, textura.width, textura.height), mipmapLevel: 0)
        }
        var datosReferencia = [UInt8](repeating: 0, count: bytesPorFila * referencia.height)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let dibujado = datosReferencia.withUnsafeMutableBytes { destino -> Bool in
            guard let base = destino.baseAddress,
                  let dibujante = CGContext(data: base, width: referencia.width, height: referencia.height,
                                            bitsPerComponent: 8, bytesPerRow: bytesPorFila,
                                            space: colorSpace, bitmapInfo: bitmapInfo.rawValue) else { return false }
            dibujante.translateBy(x: 0, y: CGFloat(referencia.height))
            dibujante.scaleBy(x: 1, y: -1)
            dibujante.draw(referencia, in: CGRect(x: 0, y: 0, width: referencia.width,
                                                  height: referencia.height))
            return true
        }
        guard dibujado else { throw ErrorRenderizado3DOffscreen.textura }
        let inicioX = max(0, Int(region.minX))
        let finX = min(textura.width, Int(region.maxX))
        let inicioY = max(0, Int(region.minY))
        let finY = min(textura.height, Int(region.maxY))
        var acumulado = 0
        var cantidad = 0
        try datosTextura.withUnsafeBytes { texturaBytes in
            guard let texturaBase = texturaBytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                throw ErrorRenderizado3DOffscreen.textura
            }
            for y in inicioY..<finY {
                for x in inicioX..<finX {
                    let indice = y * bytesPorFila + x * 4
                    let azulReferencia = Int(datosReferencia[indice])
                    let verdeReferencia = Int(datosReferencia[indice + 1])
                    let rojoReferencia = Int(datosReferencia[indice + 2])
                    let rojoApp = Int(texturaBase[indice + 2])
                    let verdeApp = Int(texturaBase[indice + 1])
                    let azulApp = Int(texturaBase[indice])
                    let referenciaVisible = max(rojoReferencia, verdeReferencia, azulReferencia) > 5
                    let appVisible = max(rojoApp, verdeApp, azulApp) > 5
                    guard referenciaVisible || appVisible else { continue }
                    acumulado += abs(rojoReferencia - rojoApp)
                        + abs(verdeReferencia - verdeApp)
                        + abs(azulReferencia - azulApp)
                    cantidad += 3
                }
            }
        }
        return (cantidad == 0 ? 0 : Double(acumulado) / Double(cantidad), cantidad / 3)
    }

    private func pixelesSaturados(_ textura: MTLTexture) throws -> Int {
        let bytesPorFila = textura.width * 4
        var datos = Data(count: bytesPorFila * textura.height)
        try datos.withUnsafeMutableBytes { destino in
            guard let base = destino.baseAddress else { throw ErrorRenderizado3DOffscreen.textura }
            textura.getBytes(base, bytesPerRow: bytesPorFila,
                             from: MTLRegionMake2D(0, 0, textura.width, textura.height), mipmapLevel: 0)
        }
        return datos.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            var cantidad = 0
            for pixel in 0..<(textura.width * textura.height) {
                let indice = pixel * 4
                let azul = Int(base[indice])
                let verde = Int(base[indice + 1])
                let rojo = Int(base[indice + 2])
                let mayor = max(rojo, verde, azul)
                let menor = min(rojo, verde, azul)
                if mayor > 96, mayor - menor > 48 { cantidad += 1 }
            }
            return cantidad
        }
    }

    private func escribirPLYGrande(en url: URL, cantidad: Int, escala: Float) throws {
        let nombres = ["x", "y", "z", "f_dc_0", "f_dc_1", "f_dc_2", "opacity",
                       "scale_0", "scale_1", "scale_2", "rot_0", "rot_1", "rot_2", "rot_3"]
        let cabecera = (["ply", "format binary_little_endian 1.0", "element vertex \(cantidad)"]
            + nombres.map { "property float \($0)" } + ["end_header", ""] ).joined(separator: "\n")
        let total = cantidad.multipliedReportingOverflow(by: nombres.count)
        guard !total.overflow else { throw ErrorRenderizado3DOffscreen.dimensiones }
        var palabras = [UInt32](repeating: 0, count: total.partialValue)
        let escalaBinaria = escala.bitPattern.littleEndian
        for indice in 0..<cantidad {
            let inicio = indice * nombres.count
            palabras[inicio] = (Float(indice % 1000) / 1000 * 4 - 2).bitPattern.littleEndian
            palabras[inicio + 1] = (Float((indice / 1000) % 1000) / 1000 * 4 - 2).bitPattern.littleEndian
            palabras[inicio + 2] = (Float(indice / 1_000_000) * 0.5).bitPattern.littleEndian
            palabras[inicio + 6] = Float.zero.bitPattern.littleEndian
            palabras[inicio + 7] = escalaBinaria
            palabras[inicio + 8] = escalaBinaria
            palabras[inicio + 9] = escalaBinaria
            palabras[inicio + 10] = Float(1).bitPattern.littleEndian
        }
        var datos = Data(cabecera.utf8)
        datos.reserveCapacity(cabecera.utf8.count + palabras.count * MemoryLayout<UInt32>.size)
        palabras.withUnsafeBytes { datos.append(contentsOf: $0) }
        try datos.write(to: url, options: .atomic)
    }

    private func guardarPNG(_ textura: MTLTexture, en url: URL) throws {
        let ancho = textura.width
        let alto = textura.height
        let bytesPorFila = ancho * 4
        var datos = Data(count: bytesPorFila * alto)
        try datos.withUnsafeMutableBytes { destino in
            guard let base = destino.baseAddress else { throw ErrorRenderizado3DOffscreen.textura }
            textura.getBytes(base, bytesPerRow: bytesPorFila,
                             from: MTLRegionMake2D(0, 0, ancho, alto), mipmapLevel: 0)
        }
        guard let proveedor = CGDataProvider(data: datos as CFData),
              let imagen = CGImage(
                width: ancho,
                height: alto,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPorFila,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
                    .union(.byteOrder32Little),
                provider: proveedor,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ),
              let destino = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ErrorRenderizado3DOffscreen.textura
        }
        CGImageDestinationAddImage(destino, imagen, nil)
        guard CGImageDestinationFinalize(destino) else { throw ErrorRenderizado3DOffscreen.textura }
    }

    private func guardarPNG(_ imagen: CGImage, en url: URL) throws {
        guard let destino = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ErrorRenderizado3DOffscreen.textura
        }
        CGImageDestinationAddImage(destino, imagen, nil)
        guard CGImageDestinationFinalize(destino) else { throw ErrorRenderizado3DOffscreen.textura }
    }

    private func marcaTiempo() -> Int64 { Int64(Date.now.timeIntervalSince1970) }
}

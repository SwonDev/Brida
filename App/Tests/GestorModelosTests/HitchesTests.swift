//
//  HitchesTests — pruebas de comportamiento para iconos rasterizados y LRU
//
//  Verifica comportamiento real a través de las interfaces públicas:
//  - la precarga y la carga bajo demanda notifican el repintado vía Observation;
//  - cualquier `displayScale` se rasteriza bajo demanda sin bloquear el cuerpo;
//  - la caché LRU respeta su tope de memoria y expulsa el menos usado reciente;
//  - `IconoPixel.body` nunca hace E/S (verificado con un doble de carga).
//

import AppKit
import CoreGraphics
import Foundation
import Observation
import SwiftUI
import Synchronization
import Testing
@testable import GestorModelos

@Suite("Hitches de Galería y Civitai", .serialized, .estadoCompartidoEnSerie)
struct HitchesTests {
    private func svgDePrueba() throws -> Data {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos/Resources/Iconos/px-hash.svg")
        return try Data(contentsOf: raiz)
    }

    @Test("La precarga en segundo plano notifica el repintado y sirve el CGImage exacto")
    @MainActor
    func precargaNotificaRepintado() async throws {
        let datos = try svgDePrueba()
        let llamadas = Mutex<Int>(0)
        let almacen = AlmacenIconoRaster(
            cargador: { _, _ in
                llamadas.withLock { $0 += 1 }
                return datos
            }
        )
        let clave = IconoRaster.Clave(icono: .buscar, lado: 24)
        #expect(almacen.imagen(clave) == nil)
        let versionInicial = almacen.version

        let notificado = Mutex<Bool>(false)
        withObservationTracking {
            _ = almacen.version
        } onChange: {
            notificado.withLock { $0 = true }
        }

        await almacen.precargar(iconos: [.buscar], lados: [24])

        #expect(notificado.withLock { $0 } == true)
        #expect(almacen.version > versionInicial)
        let imagen = try #require(almacen.imagen(clave))
        #expect(imagen.width == 24)
        #expect(imagen.height == 24)
        #expect(llamadas.withLock { $0 } == 1)
    }

    @Test("Cubre cualquier displayScale bajo demanda, deduplica concurrencia y notifica repintado")
    @MainActor
    func cualquierEscalaBajoDemanda() async throws {
        let datos = try svgDePrueba()
        let llamadas = Mutex<Int>(0)
        let almacen = AlmacenIconoRaster(
            cargador: { _, _ in
                llamadas.withLock { $0 += 1 }
                return datos
            }
        )
        // 12 pt × 2.5x = 30 px (escala no incluida en ladosPrecargados)
        let claveExotica = IconoRaster.Clave(icono: .galeriaGeneraciones, lado: 30)
        #expect(almacen.imagen(claveExotica) == nil)

        let notificado = Mutex<Bool>(false)
        withObservationTracking {
            _ = almacen.version
        } onChange: {
            notificado.withLock { $0 = true }
        }

        let tareas = (0..<6).map { _ in
            Task { @MainActor in
                await almacen.asegurar(claveExotica)
            }
        }
        for tarea in tareas {
            await tarea.value
        }

        #expect(notificado.withLock { $0 } == true)
        let imagen = try #require(almacen.imagen(claveExotica))
        #expect(imagen.width == 30)
        #expect(imagen.height == 30)
        #expect(llamadas.withLock { $0 } == 1)
    }

    @Test("La caché LRU expulsa el menos usado recientemente al superar el tope de memoria")
    @MainActor
    func lruExpulsaAlLlegarAlTope() throws {
        let datos = try svgDePrueba()
        let imgA = try #require(IconoRaster.rasterizar(datos: datos, lado: 24))
        let imgB = try #require(IconoRaster.rasterizar(datos: datos, lado: 24))
        let imgC = try #require(IconoRaster.rasterizar(datos: datos, lado: 24))
        let costeUno = imgA.bytesPerRow * imgA.height
        #expect(costeUno > 0)

        let almacen = AlmacenIconoRaster(limiteBytes: costeUno * 2)
        let claveA = IconoRaster.Clave(icono: .buscar, lado: 24)
        let claveB = IconoRaster.Clave(icono: .favorito, lado: 24)
        let claveC = IconoRaster.Clave(icono: .ajustes, lado: 24)

        #expect(almacen.guardar(imgA, para: claveA))
        #expect(almacen.guardar(imgB, para: claveB))
        #expect(almacen.cantidad == 2)
        #expect(almacen.costeTotal == costeUno * 2)

        // Tocamos A para que B pase a ser la menos usada recientemente.
        let hitA = try #require(almacen.imagen(claveA))
        #expect(hitA === imgA)

        // Insertar C supera el tope y debe expulsar B (no A).
        #expect(almacen.guardar(imgC, para: claveC))
        #expect(almacen.cantidad == 2)
        #expect(almacen.costeTotal <= almacen.limiteBytes)
        #expect(almacen.imagen(claveB) == nil)
        #expect(almacen.imagen(claveA) === imgA)
        #expect(almacen.imagen(claveC) === imgC)

        // Una imagen que excede el tope por sí sola se descarta sin corromper la caché.
        let enorme = try #require(IconoRaster.rasterizar(datos: datos, lado: 128))
        let claveEnorme = IconoRaster.Clave(icono: .civitai, lado: 128)
        #expect(enorme.bytesPerRow * enorme.height > almacen.limiteBytes)
        #expect(!almacen.guardar(enorme, para: claveEnorme))
        #expect(almacen.imagen(claveEnorme) == nil)
        #expect(almacen.cantidad == 2)
        #expect(almacen.costeTotal == costeUno * 2)
    }

    @Test("El cuerpo de IconoPixel no realiza E/S ni al estar vacío ni con caché caliente")
    @MainActor
    func cuerpoDeVistaNoHaceES() async throws {
        let datos = try svgDePrueba()
        let llamadas = Mutex<Int>(0)
        let almacen = AlmacenIconoRaster(
            cargador: { _, _ in
                llamadas.withLock { $0 += 1 }
                return datos
            }
        )

        // 1. Con caché vacía, evaluar body y montar la vista no dispara E/S síncrona.
        let vistaVacia = IconoPixel(.buscar, tamano: .normal, almacen: almacen)
        _ = vistaVacia.body
        #expect(llamadas.withLock { $0 } == 0)

        // 2. Tras precargar en segundo plano, repintar el cuerpo tampoco vuelve a leer.
        await almacen.precargar(iconos: [.buscar], lados: [12, 24])
        let llamadasTrasPrecarga = llamadas.withLock { $0 }
        #expect(llamadasTrasPrecarga == 1)

        let hosting = NSHostingView(rootView: IconoPixel(.buscar, tamano: .normal, almacen: almacen))
        hosting.frame = NSRect(x: 0, y: 0, width: 24, height: 24)
        hosting.layoutSubtreeIfNeeded()
        _ = IconoPixel(.buscar, tamano: .normal, almacen: almacen).body
        #expect(llamadas.withLock { $0 } == llamadasTrasPrecarga)
    }
}

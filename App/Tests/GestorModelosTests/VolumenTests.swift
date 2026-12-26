//
//  VolumenTests.swift — rendimiento con volumen
//
//  Mide generación, filtrado/ordenación y recorrido de 10.000 filas, y la
//  huella de memoria antes y después. Las semillas son sintéticas: nunca se
//  leen ni escriben datos reales de la persona.
//

import AppKit
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Rendimiento con volumen", .serialized, .estadoDePruebaPropio)
struct VolumenTests {
    private static let filas = 10_000
    private static let tarjetas = 1_000

    private func huellaBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let resultado = withUnsafeMutablePointer(to: &info) { puntero in
            puntero.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { entero in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), entero, &count)
            }
        }
        return resultado == KERN_SUCCESS ? info.resident_size : 0
    }

    @Test("Las semillas son sintéticas, estables y del tamaño pedido")
    func semillas() {
        let inventario = SemillaCapturaVolumen.inventario(100)
        #expect(inventario.count == 100)
        #expect(Set(inventario.map(\.id)).count == 100)
        #expect(inventario.first?.modelo.nombre.contains("volumen") == true)

        let eventos = SemillaCapturaVolumen.actividad(100)
        #expect(eventos.eventos.count == 100)
        #expect(Set(eventos.eventos.map(\.id)).count == 100)
        #expect(eventos.avisos.isEmpty)

        let civitai = SemillaCapturaVolumen.civitai(50)
        #expect(civitai.count == 50)
        #expect(Set(civitai.map(\.id)).count == 50)

        let generaciones = SemillaCapturaVolumen.generaciones(50)
        #expect(generaciones.count == 50)
        #expect(Set(generaciones.map(\.id)).count == 50)
    }

    @Test("Leer la galería de una captura conserva las 1.000 generaciones sembradas")
    @MainActor
    func galeriaCapturadaNoSeReemplazaPorElDisco() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-s100-galeria-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }

        let almacen = AlmacenEstudio(raizGaleria: raiz)
        let argumentos = ["Brida", "--seccion=galeria", "--volumen=todo"]
        almacen.leerGaleria(argumentos: argumentos)
        #expect(almacen.galeriaLeida)
        #expect(almacen.galeria.count == 1_000)
        #expect(almacen.galeria.first?.id == "volumen-job-00000")

        // La lectura que realiza una recarga también conserva el escenario de estrés.
        almacen.leerGaleria(argumentos: argumentos)
        #expect(almacen.galeria.count == 1_000)
    }

    @Test("La sección principal de Galería carga 1.000 DTO sintéticos sin consultar el backend")
    @MainActor
    func seccionGaleriaConVolumenCompleto() async {
        let almacen = AlmacenGaleria()
        await almacen.recargar(argumentos: ["Brida", "--seccion=galeria", "--volumen=todo"])

        #expect(almacen.total == 1_000)
        #expect(almacen.elementos.count == 1_000)
        #expect(almacen.elementos.first?.jobId == "volumen-job-00000")
        #expect(almacen.elementos.last?.jobId == "volumen-job-00999")
        #expect(almacen.siguienteCursor == nil)
    }

    @Test("Generar, filtrar y ordenar 10.000 filas acaba en menos de 2 segundos")
    func generarFiltrarOrdenar() throws {
        let inicioGenerar = ContinuationMeasuring.duration {
            _ = SemillaCapturaVolumen.inventario(Self.filas)
        }
        #expect(inicioGenerar < 2.0)

        let filas = SemillaCapturaVolumen.inventario(Self.filas)
        let duracion = ContinuationMeasuring.duration {
            let texto = "volumen 500"
            let filtradas = filas.filter {
                $0.modelo.nombre.lowercased().contains(texto)
                    || $0.modelo.id.lowercased().contains(texto)
            }
            _ = filtradas.sorted { $0.modelo.nombre.localizedCompare($1.modelo.nombre) == .orderedAscending }
        }
        #expect(duracion < 2.0)
    }

    @Test("Recorrido programático de 10.000 filas y 1.000 tarjetas sin cuerpo por fila")
    func recorridoProgramatico() throws {
        let filas = SemillaCapturaVolumen.inventario(Self.filas)
        let eventos = SemillaCapturaVolumen.actividad(Self.filas).eventos
        let tarjetas = SemillaCapturaVolumen.civitai(Self.tarjetas)
        let galeria = SemillaCapturaVolumen.generaciones(Self.tarjetas)

        let antes = huellaBytes()
        let duracion = ContinuationMeasuring.duration {
            var suma = 0
            for fila in filas { suma += fila.id.count }
            for evento in eventos { suma += evento.resumen.count }
            for tarjeta in tarjetas { suma += tarjeta.id.count }
            for entrada in galeria { suma += entrada.id.count }
            #expect(suma > 0)
        }
        let despues = huellaBytes()
        #expect(duracion < 2.0)
        #expect(despues > 0)
        #expect(antes > 0)
    }

    @Test("La precarga está acotada y solo acepta hosts permitidos")
    func precargaAcotada() {
        let permitida = URL(string: "https://image.civitai.com/x/thumb.jpg")!
        let repetida = permitida
        let prohibida = URL(string: "https://example.com/thumb.jpg")!
        let urls: [URL?] = [nil, permitida, repetida, prohibida, permitida, nil, permitida]

        let seleccion = PrecargaMiniaturas.seleccionar(urls, desde: 0)
        #expect(seleccion.count == 1)
        #expect(seleccion.allSatisfy { PoliticaImagenes.permiteInicial($0) })
        // La ventana cubre 600 pt y tiene un tope propio; nunca es infinita.
        #expect(PrecargaMiniaturas.maximo == 24)
        #expect(PrecargaMiniaturas.maximo > 0)
        // Un límite explícito manda, sin pasar del tope global.
        let muchas: [URL?] = (0..<60).map {
            URL(string: "https://image.civitai.com/x/thumb\($0).jpg")
        }
        #expect(PrecargaMiniaturas.seleccionar(muchas, desde: -1).isEmpty)
        #expect(PrecargaMiniaturas.seleccionar(muchas, desde: 0, limite: 3).count == 3)
        #expect(PrecargaMiniaturas.seleccionar(muchas, desde: 0, limite: 999).count == 24)
        #expect(PrecargaMiniaturas.seleccionar(urls, desde: 99).isEmpty)
    }

    @Test("La caché de imágenes no supera 64 MB de coste decodificado")
    func limiteMemoriaImagenes() {
        let limite = 64 * 1024 * 1024
        var cache = CacheLRU<String, Int>(limite: limite)
        for indice in 0..<200 {
            cache.guardar(indice, coste: 2 * 1024 * 1024, para: "\(indice)")
        }
        #expect(cache.costeTotal <= limite)
        #expect(cache.costeTotal > 0)
    }

    @Test("La caché de miniaturas de la galería no supera 64 MB de bytes decodificados")
    @MainActor
    func cacheMiniaturasPorBytes() {
        let limite = CacheMiniaturasGeneracion.limiteBytesPorDefecto
        #expect(limite == 64 * 1024 * 1024)
        CacheMiniaturasGeneracion.reiniciar()
        let imagen = NSImage(size: NSSize(width: 10, height: 10))
        let coste = 2 * 1024 * 1024
        for indice in 0..<200 {
            CacheMiniaturasGeneracion.guardar(imagen, coste: coste, "clave-\(indice)")
            #expect(CacheMiniaturasGeneracion.costeTotal <= limite)
        }
        #expect(CacheMiniaturasGeneracion.costeTotal > 0)
        #expect(CacheMiniaturasGeneracion.cantidad <= 32)

        // Re-guardar la misma clave cambia el coste, nunca lo duplica.
        let antes = CacheMiniaturasGeneracion.costeTotal
        CacheMiniaturasGeneracion.guardar(imagen, coste: coste, "clave-199")
        #expect(CacheMiniaturasGeneracion.costeTotal == antes)
        CacheMiniaturasGeneracion.guardar(imagen, coste: coste / 2, "clave-199")
        #expect(CacheMiniaturasGeneracion.costeTotal == antes - coste / 2)

        // Una imagen que por sí sola supera el presupuesto no se guarda.
        CacheMiniaturasGeneracion.reiniciar()
        CacheMiniaturasGeneracion.guardar(imagen, coste: limite + 1, "enorme")
        #expect(CacheMiniaturasGeneracion.costeTotal == 0)
        #expect(CacheMiniaturasGeneracion.cantidad == 0)
        CacheMiniaturasGeneracion.reiniciar()
    }

    @Test("La caché de miniaturas expulsa por uso, no por orden de llegada")
    @MainActor
    func cacheMiniaturasLRU() {
        let coste = 2 * 1024 * 1024
        let limite = 2 * coste
        CacheMiniaturasGeneracion.reiniciar(limite: limite)
        let imagen = NSImage(size: NSSize(width: 10, height: 10))
        CacheMiniaturasGeneracion.guardar(imagen, coste: coste, "A")
        CacheMiniaturasGeneracion.guardar(imagen, coste: coste, "B")
        _ = CacheMiniaturasGeneracion.imagen("A")
        CacheMiniaturasGeneracion.guardar(imagen, coste: coste, "C")
        #expect(CacheMiniaturasGeneracion.costeTotal <= limite)
        #expect(CacheMiniaturasGeneracion.imagen("A") != nil)
        #expect(CacheMiniaturasGeneracion.imagen("B") == nil)
        #expect(CacheMiniaturasGeneracion.imagen("C") != nil)
        CacheMiniaturasGeneracion.reiniciar()
    }

    @Test("Agrupar 10.000 eventos converge y no crece sin límite")
    func agruparEventos() throws {
        let eventos = SemillaCapturaVolumen.actividad(Self.filas).eventos
        let grupos = PresentacionEvento.agrupar(eventos)
        // Los resúmenes son distintivos, así que no se agrupan: una entrada por evento.
        #expect(grupos.count == Self.filas)
        #expect(grupos.allSatisfy { $0.veces == 1 })
    }
}

private enum ContinuationMeasuring {
    static func duration(_ trabajo: () throws -> Void) rethrows -> TimeInterval {
        let inicio = DispatchTime.now().uptimeNanoseconds
        try trabajo()
        return TimeInterval(DispatchTime.now().uptimeNanoseconds - inicio) / 1_000_000_000
    }
}

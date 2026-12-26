import AppKit
import SwiftUI
import Testing
@testable import GestorModelos
import GestorModelosCore

@Suite("Foco visual Brida", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct FocoVisualBridaTests {

    @Test("El argumento de captura activa solo el foco visual de la primera fila")
    func argumentoDeFocoEnCaptura() {
        #expect(ArgumentosCaptura.enfocarPrimeraFila(en: ["--seccion=inventario", "--foco-fila=primera"]))
        #expect(!ArgumentosCaptura.enfocarPrimeraFila(en: ["--foco-fila=primera"]))
        #expect(!ArgumentosCaptura.enfocarPrimeraFila(en: ["--seccion=inventario", "--foco-fila=otra"]))
    }

    @Test("El aro de fila se pinta en el acento con el grosor de DESIGN.md (2 pt)")
    func aroFilaTeclado() throws {
        let vista = Text("Qwen3 8B")
            .font(Estilo.mono(13))
            .foregroundStyle(Estilo.texto)
            .frame(width: 120, height: 40)
            .background(Estilo.superficie)
            .anilloFocoFilaBrida(true)
        let imagen = try renderizar(vista, ancho: 120, alto: 40)
        let acento = try #require(NSColor(Estilo.acento).usingColorSpace(.deviceRGB))
        let pixeles = recuentoColor(imagen, parecidoA: acento)
        // Corona de 2 pt sobre 120×40: 120·40 − 116·36 = 624 px. A 1 pt serían ~316
        // y un halo exterior de 4 pt superaría los 1.200.
        #expect(pixeles > 520, "el aro debe medir 2 pt (DESIGN.md: «Foco visible: borde rectangular de 2 pt»)")
        #expect(pixeles < 760, "el aro es un borde de 2 pt, no un halo más grueso")
        #expect(ContornoFocoFilaBrida.grosor == 2)
    }

    @Test("La fila real de Descargas suprime el halo de sus acciones internas")
    func filaDescargasSinHaloInterno() throws {
        let descarga = Descarga(id: "prueba", resumen: "Qwen3 8B", estado: "descargando", pausable: true)
        let columnas = [
            ColumnaTabla<ColumnaDescarga>(.modelo, "Modelo", ancho: .flexible(minimo: 180)),
            ColumnaTabla<ColumnaDescarga>(.acciones, "Acciones", ancho: .fijo(ColumnasColaDescargas.anchoAcciones)),
        ]
        let fila = FilaDescargaTabla(descarga: descarga, columnas: columnas, compacta: false,
                                     seleccionada: true, progreso: ProgresoDescarga(),
                                     seleccionar: {}, pausar: {}, cancelar: {}, reintentar: {})
        let imagen = try renderizar(fila.frame(width: 440, height: 60), ancho: 440, alto: 60)
        let acento = try #require(NSColor(Estilo.acento).usingColorSpace(.deviceRGB))
        #expect(recuentoColor(imagen, parecidoA: acento) == 0,
                 "la fila seleccionada no dibuja el aro de foco heredado sobre Pausar/Cancelar")
    }

    @Test("La fila real de Inventario dibuja su aro de foco en el acento")
    func filaInventarioConAro() throws {
        let tabla = FilaTablaBrida(tabla: "inventario", columnas: [
            ColumnaTabla<String>("modelo", "Modelo", ancho: .flexible(minimo: 80)),
        ]) { _ in Text("Qwen3 8B").frame(maxWidth: .infinity, alignment: .leading) }
        let sinAro = FilaConAroFocoBrida(enfocada: false, accion: {}) {
            tabla
        }
        let conAro = FilaConAroFocoBrida(enfocada: true, accion: {}) {
            tabla
        }
        let imagenSinAro = try renderizar(sinAro.frame(width: 120, height: 40))
        let imagenConAro = try renderizar(conAro.frame(width: 120, height: 40))
        #expect(recuentoPixelesDistintos(imagenSinAro, imagenConAro) > 20,
                "la fila hospedada cambia visiblemente al activar su aro de foco")
    }

    @Test("El navegador real mantiene la primera fila bajo el borde superior")
    func barraLateralSinMargenSuperior() throws {
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        estado.seccion = try #require(Seccion.todasPorId["inicio"])
        // En «Brida» lo elegido es un bloque del color del texto, fácil de contar.
        let previo = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = previo }
        let defaults = DefaultsDePrueba.nuevo()
        defaults.set(TemaBrida.brida.rawValue, forKey: PreferenciasAspecto.claveTema)
        let vista = NavegadorBrida(estado: estado)
            .environment(PreferenciasApp(defaults: defaults))
            .environment(IdiomaApp(almacen: PreferenciasIdiomaEnMemoria()))
            .frame(width: 220, height: 180)
        let imagen = try renderizar(vista, ancho: 220, alto: 180)
        let colorSeleccion = try #require(NSColor(Estilo.texto).usingColorSpace(.deviceRGB))
        let bandasBorde = Array(10..<50) + Array(130..<170)
        let cuentaEnBandaSuperior = bandasBorde.reduce(0) { total, y in
            total + (0..<220).reduce(0) { subtotal, x in
                guard let pixel = imagen.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return subtotal }
                return subtotal + (distanciaRGB(pixel, colorSeleccion) < 0.02 ? 1 : 0)
            }
        }
        #expect(cuentaEnBandaSuperior > 100,
                "la fila seleccionada de Inicio debe aparecer en la banda superior, sin margen de 48 pt")
    }

    @Test("El título de cabecera conserva ancho aunque la propuesta sea estrecha")
    func cabeceraEnColumna() throws {
        let estrecha: CGFloat = 40
        let anchoTitulo = try MedidorBrida.medir(TituloSeccionBrida("Descargas"), ancho: estrecha, interior: true).width
        let anchoSinFijo = try MedidorBrida.medir(
            Text("Descargas").font(Estilo.tituloSeccion).lineLimit(1).truncationMode(.tail),
            ancho: estrecha, interior: true
        ).width
        #expect(anchoTitulo > estrecha, "el título completo no se trunca con la columna estrecha")
        #expect(anchoSinFijo <= estrecha, "el control demuestra que la propuesta sí recorta sin fixedSize")
    }

    private func renderizar<V: View>(_ vista: V, ancho: Int = 120, alto: Int = 40) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: vista)
        host.frame = NSRect(x: 0, y: 0, width: ancho, height: alto)
        host.layoutSubtreeIfNeeded()
        let imagen = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: ancho,
            pixelsHigh: alto,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        host.cacheDisplay(in: host.bounds, to: imagen)
        return imagen
    }

    private func distanciaRGB(_ lhs: NSColor, _ rhs: NSColor) -> CGFloat {
        abs(lhs.redComponent - rhs.redComponent)
            + abs(lhs.greenComponent - rhs.greenComponent)
            + abs(lhs.blueComponent - rhs.blueComponent)
    }

    private func recuentoColor(_ imagen: NSBitmapImageRep, parecidoA color: NSColor) -> Int {
        (0..<imagen.pixelsHigh).reduce(0) { total, y in
            total + (0..<imagen.pixelsWide).reduce(0) { subtotal, x in
                guard let pixel = imagen.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return subtotal }
                return subtotal + (distanciaRGB(pixel, color) < 0.08 ? 1 : 0)
            }
        }
    }

    private func recuentoPixelesDistintos(_ lhs: NSBitmapImageRep, _ rhs: NSBitmapImageRep) -> Int {
        guard lhs.pixelsWide == rhs.pixelsWide, lhs.pixelsHigh == rhs.pixelsHigh else { return 0 }
        return (0..<lhs.pixelsHigh).reduce(0) { total, y in
            total + (0..<lhs.pixelsWide).reduce(0) { subtotal, x in
                guard let primero = lhs.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      let segundo = rhs.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return subtotal }
                return subtotal + (distanciaRGB(primero, segundo) > 0.08 ? 1 : 0)
            }
        }
    }
}

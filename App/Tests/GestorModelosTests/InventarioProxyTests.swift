import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

/// Proxy de rendimiento del Inventario. NO es una medición de hitches de scroll: mide, en el
/// proceso de pruebas, cuánto tardan la construcción de las filas, el primer layout y la
/// actualización de la rejilla con ~300 modelos reales replicados. La medición real de hitches
/// (xctrace) queda pendiente.
///
/// Fuente: volcado real del backend (`--volcar-inventario`), replicado en JSON.
/// Las pruebas usan un directorio temporal inyectado en los favoritos; el almacén real no se toca.
@Suite("Proxy de rendimiento del Inventario", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct InventarioProxyTests {
    static let filasObjetivo = 300

    static func volcadoReal() throws -> Data {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Tests/Fixtures/inventario/inventario-real.json")
        return try Data(contentsOf: url)
    }

    /// Replica las listas de modelos del volcado hasta llegar al objetivo: cada copia
    /// lleva id y nombre distintos para que la rejilla no los fusione.
    static func replicar(_ datos: Data, copias: Int) throws -> VolcadoInventario {
        guard var raiz = try JSONSerialization.jsonObject(with: datos) as? [String: Any],
              var estado = raiz["estado"] as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let listas = ["modelos", "modelos_servicio"]
        let originales = listas.map { (estado[$0] as? [[String: Any]]) ?? [] }
        for (lista, filas) in zip(listas, originales) {
            var nuevas: [[String: Any]] = []
            for copia in 0..<copias {
                for var fila in filas {
                    if let id = fila["id"] as? String { fila["id"] = "\(id)#\(copia)" }
                    if let nombre = fila["nombre"] as? String, copia > 0 { fila["nombre"] = "\(nombre) (\(copia + 1))" }
                    nuevas.append(fila)
                }
            }
            estado[lista] = nuevas
        }
        raiz["estado"] = estado
        let json = try JSONSerialization.data(withJSONObject: raiz)
        return try JSONDecoder().decode(VolcadoInventario.self, from: json)
    }

    /// Ventana oculta fuera de pantalla con el contenido hospedado.
    static func hospedar<V: View>(_ vista: V, ancho: CGFloat, alto: CGFloat) -> NSWindow {
        let ventana = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: ancho, height: alto),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        ventana.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: vista)
        host.frame = NSRect(x: 0, y: 0, width: ancho, height: alto)
        ventana.contentView = host
        ventana.orderBack(nil)
        return ventana
    }

    @Test("Construir ~300 filas y montar el Inventario: construcción, primer layout y actualización")
    func proxyInventario() throws {
        let datos = try Self.volcadoReal()
        let reloj = ContinuousClock()

        // Copias hasta alcanzar el objetivo de filas que produce el constructor real.
        var copias = 1
        var volcado = try Self.replicar(datos, copias: copias)
        var filas = InventarioModelos.construir(volcado.fuentes)
        while filas.count < Self.filasObjetivo && copias < 40 {
            copias += 1
            volcado = try Self.replicar(datos, copias: copias)
            filas = InventarioModelos.construir(volcado.fuentes)
        }
        #expect(filas.count >= Self.filasObjetivo, "el proxy necesita al menos \(Self.filasObjetivo) filas")
        let construccion = reloj.measure { filas = InventarioModelos.construir(volcado.fuentes) }

        // Directorio temporal bajo la raíz de ranuras, inyectado en los favoritos de la vista.
        // No se fija ninguna variable del proceso: el almacén real no se toca.
        let temporal = URL(fileURLWithPath: AlmacenBrida.prefijoDeRanuras)
            .appendingPathComponent("s100-proxy-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporal) }
        let almacen = AlmacenApp()
        almacen.inventario.valor = filas
        almacen.inventario.fase = .listo

        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        if let inventario = Seccion.todasPorId["inventario"] { estado.seccion = inventario }
        let descargas = AlmacenDescargas(cliente: almacen.clienteDescargas, firmador: almacen.firmador)
        let raiz = RaizConEntorno(
            almacen: almacen, primeraEjecucion: EstadoPrimeraEjecucion(), descargas: descargas,
            estado: estado, preferencias: PreferenciasApp(defaults: DefaultsDePrueba.nuevo()), panel: PanelGlobal(),
            favoritos: AlmacenFavoritos(directorio: temporal), comparador: ComparadorModelosAlmacen(defaults: DefaultsDePrueba.nuevo()),
            gestorFichas: GestorVentanasFicha(), explorador: AlmacenExplorador(),
            superposiciones: SuperposicionesBrida(), idioma: IdiomaApp(almacen: PreferenciasIdiomaEnMemoria())
        ) {
            ShellView(estado: estado)
        }
        let ventana = Self.hospedar(raiz, ancho: 1440, alto: 900)
        let contenido = try #require(ventana.contentView)

        let primerLayout = reloj.measure { contenido.layoutSubtreeIfNeeded() }

        // Actualización: la rejilla recibe el mismo conjunto en orden inverso, cinco veces.
        var actualizaciones: [Duration] = []
        for ronda in 0..<5 {
            almacen.inventario.valor = ronda.isMultiple(of: 2) ? Array(filas.reversed()) : filas
            actualizaciones.append(reloj.measure { contenido.layoutSubtreeIfNeeded() })
        }
        let mediana = actualizaciones.sorted()[actualizaciones.count / 2]

        // Salida para el informe: tiempos del proxy, sin umbral de hitches.
        print("PROXY copias=\(copias) filas=\(filas.count) construccion=\(construccion)"
              + " primerLayout=\(primerLayout) actualizacionMediana=\(mediana)")
        // Se libera la vista antes de cerrar: la ventana no debe quedar viva tras la prueba.
        ventana.contentView = nil
        ventana.orderOut(nil)
        ventana.close()
    }
}

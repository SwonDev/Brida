//
//  ArrastreSalida.swift — la selección de la Galería y el menú Compartir
//
//  Cada generación se comparte o se arrastra con su archivo real, sin copiarlo
//  antes de tiempo. La selección vive en `RegistroArrastreGaleria`: el monitor
//  de arrastre necesita saber cuántos elementos van y cuáles, sin que la
//  rejilla tenga que pasar sus datos por parámetro.
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI

// MARK: - Registro de la selección de la Galería

/// Selección viva de la Galería para el contenedor de arrastre y el menú
/// Compartir. Lee del almacén real: no guarda una segunda copia de los datos.
@Observable
@MainActor
final class RegistroArrastreGaleria: SuperficieArrastreBrida {
    static let compartido = RegistroArrastreGaleria()

    /// Marcos de las tarjetas en coordenadas de ventana (origen arriba a la
    /// izquierda), para saber dónde empieza el gesto de arrastre.
    @ObservationIgnored private(set) var marcos: [String: () -> CGRect] = [:]
    private weak var almacen: AlmacenGaleria?

    func registrarMarco(_ id: String, _ marco: @escaping () -> CGRect) {
        marcos[id] = marco
    }

    /// Una tarjeta que sale de pantalla no puede quedarse con su marco viejo:
    /// un arrastre sobre otra tarjeta podría encontrar el marco caducado.
    func olvidarMarco(_ id: String) {
        marcos[id] = nil
    }

    /// Archivos de una sola tarjeta, para el monitor de arrastre.
    func archivos(para id: String) -> [URL] {
        archivos(para: [id])
    }

    func registrar(_ almacen: AlmacenGaleria) {
        self.almacen = almacen
    }

    /// Elementos visibles de la Galería (observable: el contenedor se repinta).
    var elementos: [ElementoGaleria] { almacen?.elementosVisibles ?? [] }

    /// Ids seleccionados, en el orden de la rejilla.
    var seleccion: [String] {
        guard let almacen else { return [] }
        let elegidos = almacen.seleccion
        guard !elegidos.isEmpty else { return [] }
        return almacen.elementosVisibles.map(\.jobId).filter { elegidos.contains($0) }
    }

    /// Archivos de los ids pedidos, en el orden recibido y con el tope.
    func archivos(para ids: [String], maximo: Int = ClasificadorSoltarBrida.maximoElementos) -> [URL] {
        let porId = Dictionary(uniqueKeysWithValues: elementos.map { ($0.jobId, $0) })
        let elegidos = ids.compactMap { porId[$0] }
        return GaleriaArrastre.archivos(para: elegidos, maximo: maximo)
    }

    /// Compartir: si el elemento abierto forma parte de la selección, se
    /// comparte la selección; si no, solo ese elemento.
    func archivosDeSeleccion(_ idActual: String) -> [URL] {
        let ids = seleccion
        if ids.count > 1, ids.contains(idActual) { return archivos(para: ids) }
        return archivos(para: [idActual])
    }
}

// MARK: - Archivos de una generación

extension GaleriaArrastre {
    /// Archivo real de la generación: la primera salida existente; si ya no
    /// está, la miniatura. Nunca una ruta fuera de la raíz de generaciones.
    nonisolated static func archivo(para elemento: ElementoGaleria,
                                    raiz: URL = GaleriaGeneraciones.raiz) -> URL? {
        let rutas = elemento.salidas.filter { $0.existe != false }.compactMap(\.ruta)
            + [elemento.miniatura?.ruta].compactMap { $0 }
        for ruta in rutas where !ruta.isEmpty {
            guard let url = GaleriaGeneraciones.dentro(ruta, raiz: raiz) else { continue }
            if esArchivo(url) { return url }
        }
        return nil
    }

    /// Archivos de varias generaciones, sin repetir y con el tope.
    nonisolated static func archivos(para elementos: [ElementoGaleria],
                                     maximo: Int = ClasificadorSoltarBrida.maximoElementos) -> [URL] {
        var vistos = Set<String>()
        var salida: [URL] = []
        for elemento in elementos {
            guard salida.count < maximo else { break }
            guard let url = archivo(para: elemento),
                  vistos.insert(url.path).inserted else { continue }
            salida.append(url)
        }
        return salida
    }

    private nonisolated static func esArchivo(_ url: URL) -> Bool {
        var esCarpeta: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &esCarpeta) else { return false }
        return !esCarpeta.boolValue
    }
}

// MARK: - Menú Compartir

/// Menú Compartir del sistema para los archivos elegidos. El panel lo dibuja
/// macOS (como los paneles de archivo): DESIGN.md lo deja fuera del estilo
/// propio porque no es un control de Brida.
@MainActor
enum CompartirBrida {
    /// Referencia viva mientras el menú está abierto; sin ella, el selector
    /// desaparece antes de elegir un servicio.
    private static var selector: NSSharingServicePicker?

    static func mostrar(_ urls: [URL], desde vista: NSView) {
        guard !urls.isEmpty, vista.window != nil else { return }
        let picker = NSSharingServicePicker(items: urls)
        selector = picker
        picker.show(relativeTo: vista.bounds, of: vista, preferredEdge: .minY)
    }
}

/// Captura la vista que sirve de ancla al menú Compartir.
struct AnclaCompartirBrida: NSViewRepresentable {
    let registrar: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let vista = NSView()
        vista.translatesAutoresizingMaskIntoConstraints = true
        vista.autoresizingMask = [.width, .height]
        let avisar = registrar
        DispatchQueue.main.async { avisar(vista) }
        return vista
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let avisar = registrar
        DispatchQueue.main.async { avisar(nsView) }
    }
}

/// Botón «Compartir» con el menú del sistema. Se deshabilita si no hay
/// archivo que compartir, nunca muestra un botón vacío.
struct BotonCompartirBrida: View {
    let urls: [URL]
    @State private var ancla: NSView?

    var body: some View {
        Button {
            guard let ancla else { return }
            CompartirBrida.mostrar(urls, desde: ancla)
        } label: {
            Text(urls.count > 1 ? TextosZona02a.t("compartir.con-cuenta", String(urls.count)) : TextosZona02a.t("compartir.compartir"))
        }
        .buttonStyle(.bridaSecundario)
        .disabled(urls.isEmpty)
        .tooltipBrida(urls.isEmpty
                      ? TextosZona02a.t("compartir.tooltip.sin-archivo")
                      : TextosZona02a.t("compartir.tooltip.abrir"))
        .background(AnclaCompartirBrida { ancla = $0 })
        .accessibilityLabel(TextosZona02a.t("compartir.compartir"))
        .accessibilityHint(TextosZona02a.t("compartir.accesible.abrir"))
    }
}

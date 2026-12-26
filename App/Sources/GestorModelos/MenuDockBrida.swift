//
//  MenuDockBrida.swift — menú del Dock: acciones rápidas desde el último estado leído
//
//  El menú se construye con la última lectura en caché y nunca espera a una
//  nueva: cada apertura dispara una lectura en segundo plano para la siguiente.
//  La lectura y las acciones son las de la barra (`LectorBarra`, `EjecutorBarra`),
//  y las secciones se abren por el mismo enlace `brida://` que usa el resto de
//  la app. No hay lógica propia de descargas ni de memoria aquí.
//

import AppKit
import BarraBrida
import GestorModelosCore

@MainActor
final class MenuDockBrida {
    static let compartido = MenuDockBrida()

    private var instantanea: InstantaneaBarra?
    private var leyendo = false
    /// NSMenuItem no retiene su destino: las acciones viven aquí mientras el menú exista.
    private var acciones: [AccionMenuDock] = []

    private let lector = LectorBarra()
    private let ejecutor = EjecutorBarra()

    /// Lectura en segundo plano; sin procesos externos (solo archivos y puertos locales).
    func refrescar() {
        guard !leyendo else { return }
        leyendo = true
        let lector = lector
        Task { [weak self] in
            let estado = await lector.leer()
            guard let self else { return }
            switch estado {
            case let .viva(nueva), let .obsoleta(nueva, _):
                self.instantanea = nueva
            case .cargando, .error:
                break
            }
            self.leyendo = false
        }
    }

    func construir() -> NSMenu {
        refrescar()
        acciones = []
        let menu = NSMenu()

        guard let estado = instantanea else {
            menu.addItem(textoDeshabilitado(TextosZona02b.texto("zona02b.menudockbridaswift.001")))
            return menu
        }
        let resumen = ResumenBarra(estado)

        menu.addItem(textoDeshabilitado(resumenTexto(resumen)))
        menu.addItem(.separator())

        let secciones = NSMenu()
        for (id, titulo) in [("inicio", TextosZona02b.texto("zona02b.menudockbridaswift.002")), ("inventario", TextosZona02b.texto("zona02b.menudockbridaswift.003")), ("descargas", TextosZona02b.texto("zona02b.menudockbridaswift.004")),
                             ("galeria", TextosZona02b.texto("zona02b.menudockbridaswift.005")), ("motores", TextosZona02b.texto("zona02b.menudockbridaswift.006"))] {
            secciones.addItem(accion(titulo) { Self.abrir("brida://seccion/\(id)") })
        }
        menu.addItem(submenu(TextosZona02b.texto("zona02b.menudockbridaswift.007"), secciones))

        if resumen.descargasEnCurso > 0 {
            menu.addItem(accion(TextosZona02b.texto("zona02b.menudockbridaswift.008", [String(describing: (resumen.descargasEnCurso))])) {
                self.ejecutarPorDescarga(estado.descargasEnCurso.map { .pausarDescarga($0.id) })
            })
        }
        if resumen.descargasPausadas > 0 {
            menu.addItem(accion(TextosZona02b.texto("zona02b.menudockbridaswift.009", [String(describing: (resumen.descargasPausadas))])) {
                self.ejecutarPorDescarga(estado.descargasPausadas.map { .reanudarDescarga($0.id) })
            })
        }
        if estado.hayMemoriaEnUso {
            // La parada con confirmación vive en Inventario; el Dock solo lleva allí.
            menu.addItem(accion(TextosZona02b.texto("zona02b.menudockbridaswift.010")) { Self.abrir("brida://seccion/inventario") })
        }

        menu.addItem(.separator())
        if let ultima = resumen.generaciones.ultima {
            let fecha = FormatoNumeros.fechaAbreviada(ultima.actualizado)
            let enlace = EnlaceGeneracionBrida.url(jobId: ultima.id)?.absoluteString
                ?? "brida://seccion/galeria"
            menu.addItem(accion(TextosZona02b.texto("zona02b.menudockbridaswift.011", [String(describing: (fecha))])) { Self.abrir(enlace) })
        } else {
            menu.addItem(textoDeshabilitado(TextosZona02b.texto("zona02b.menudockbridaswift.012")))
        }
        let cargados = estado.modelosCargados
        if !cargados.isEmpty {
            let lista = NSMenu()
            for modelo in cargados.prefix(8) {
                lista.addItem(accion(modelo.nombre) { Self.abrir("brida://modelo/\(modelo.id)") })
            }
            menu.addItem(submenu(TextosZona02b.texto("zona02b.menudockbridaswift.013"), lista))
        }

        menu.addItem(.separator())
        menu.addItem(accion(TextosZona02b.texto("zona02b.menudockbridaswift.014")) { Self.abrir("brida://seccion/inicio") })
        return menu
    }

    // MARK: Acciones

    private func ejecutarPorDescarga(_ acciones: [AccionBarra]) {
        Task { [ejecutor] in
            var fallos = 0
            for accion in acciones {
                do {
                    _ = try await ejecutor.ejecutar(accion)
                } catch {
                    fallos += 1
                }
            }
            await MainActor.run {
                if fallos > 0 { NSSound.beep() }
                self.refrescar()
            }
        }
    }

    private static func abrir(_ enlace: String) {
        guard let url = URL(string: enlace) else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Elementos

    private func accion(_ titulo: String, _ bloque: @escaping @MainActor () -> Void) -> NSMenuItem {
        let manejador = AccionMenuDock(bloque)
        acciones.append(manejador)
        let item = NSMenuItem(title: titulo, action: #selector(AccionMenuDock.ejecutar), keyEquivalent: "")
        item.target = manejador
        return item
    }

    private func submenu(_ titulo: String, _ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: titulo, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private func textoDeshabilitado(_ texto: String) -> NSMenuItem {
        let item = NSMenuItem(title: texto, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func resumenTexto(_ resumen: ResumenBarra) -> String {
        TextosZona02b.texto("zona02b.menudockbridaswift.015", [String(describing: (resumen.modelosCargados)), String(describing: (resumen.descargasEnCurso)), String(describing: (resumen.salud))])
    }
}

/// Puente entre un elemento del menú y su acción en el hilo principal.
@MainActor
private final class AccionMenuDock: NSObject {
    private let bloque: @MainActor () -> Void

    init(_ bloque: @escaping @MainActor () -> Void) {
        self.bloque = bloque
    }

    @objc func ejecutar() {
        bloque()
    }
}

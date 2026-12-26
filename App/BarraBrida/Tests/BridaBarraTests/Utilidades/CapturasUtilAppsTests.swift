import Darwin
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import BarraBrida

/// Actualizar apps, Puertos y Avisos del Mac en sus pantallas, con datos de ejemplo. Las fotos, solo con BRIDA_CAPTURAS_INTERFAZ=<carpeta>.
@Suite("Capturas de las utilidades nuevas", .estadoCompartidoEnSerie, .serialized)
@MainActor
struct CapturasUtilAppsTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_INTERFAZ"]

    final class RelojAvisos { var ahora = Date(timeIntervalSince1970: 1_800_000_000) }

    private static func appsDeEjemplo() -> [AppPendiente] {
        [
            AppPendiente(nombre: "git", clase: .formula, titulo: "git", versionInstalada: "2.97.0", versionNueva: "2.98.0",
                         descripcion: "Distributed revision control system", tamanoDescarga: 24_700_000),
            AppPendiente(nombre: "ana/cosas/convertidor", clase: .formula, titulo: "ana/cosas/convertidor", versionInstalada: "24.8.0", versionNueva: "24.9.1",
                         descripcion: "Convert images between formats", tamanoDescarga: nil),
            AppPendiente(nombre: "swiftbar", clase: .cask, titulo: "SwiftBar", versionInstalada: "2.0.0", versionNueva: "2.1.0",
                         descripcion: "Menu bar customisation tool", tamanoDescarga: 14_300_000),
            AppPendiente(nombre: "docker", clase: .cask, titulo: "Docker Desktop", versionInstalada: "4.40.0,187762", versionNueva: "4.41.0,190950",
                         descripcion: "App to build and share containerised applications", tamanoDescarga: 550_000_000, requiereAdministrador: true),
        ]
    }

    /// Lo que se enseña antes de aceptar, con lo que arrastra.
    private static let planDeEjemplo = PlanApps(cambios: [
        CambioApp(nombre: "git", version: "2.97.0 → 2.98.0", bytes: nil), CambioApp(nombre: "ana/cosas/convertidor", version: "24.8.0 → 24.9.1", bytes: nil),
        CambioApp(nombre: "swiftbar", version: "2.0.0 → 2.1.0", bytes: nil), CambioApp(nombre: "gettext", version: "0.25 → 0.26", bytes: 9_100_000),
        CambioApp(nombre: "pcre2", version: "10.45", bytes: 2_400_000),
    ])

    private static func escuchasDeEjemplo() -> [EscuchaPuerto] {
        [
            EscuchaPuerto(puerto: 5173, pid: 2001, nombre: "node", ruta: "/opt/homebrew/bin/node", direccion: "127.0.0.1", uid: getuid(), inicio: 101),
            EscuchaPuerto(puerto: 8000, pid: 2002, nombre: "python3", ruta: "/opt/homebrew/bin/python3", direccion: "*", uid: getuid(), inicio: 102),
            EscuchaPuerto(puerto: 8737, pid: 2003, nombre: "python3", ruta: "/opt/homebrew/bin/python3", direccion: "127.0.0.1", uid: getuid(), inicio: 103),
            EscuchaPuerto(puerto: 8879, pid: 2004, nombre: "Brida", ruta: "/Applications/Brida.app/Contents/MacOS/Brida", direccion: "127.0.0.1", uid: getuid(), inicio: 104),
            EscuchaPuerto(puerto: 5000, pid: 99, nombre: "ControlCenter", ruta: "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter", direccion: "127.0.0.1", uid: getuid(), inicio: 105),
        ]
    }

    struct Escena {
        let carpeta = CarpetaDePrueba()
        let almacen: AlmacenUtilidades
        let herramienta: ActualizarAppsTests.HerramientaFalsa
        let fuenteAvisos: AvisosMacTests.FuenteFalsa
        let reloj = RelojAvisos()
        let actualizar: UtilidadActualizarApps
        let puertos: UtilidadPuertos
        let avisos: UtilidadAvisosMac

        @MainActor
        init() async {
            let herramienta = ActualizarAppsTests.HerramientaFalsa(
                CapturasUtilAppsTests.appsDeEjemplo(), fijadas: ["node"], tomas: ["ana/cosas"], planes: [.success(CapturasUtilAppsTests.planDeEjemplo)],
                resultados: ["ana/cosas/convertidor": .fallo(detalle: TextosActualizarApps.t("apps.error.sin-red"))])
            let fuenteAvisos = AvisosMacTests.FuenteFalsa()
            fuenteAvisos.actual = MedidaAvisos(
                memoria: MemoriaAvisos(presion: 2, usadaGib: 108, totalGib: 128),
                termico: .serious,
                bateria: BateriaMonitor(nivel: 0.12, enchufada: false),
                disco: DiscoAvisos(libreBytes: 12_400_000_000, totalBytes: 994_660_000_000))
            let reloj = RelojAvisos()
            let fuentePuertos = PuertosTests.FuenteFalsa(CapturasUtilAppsTests.escuchasDeEjemplo())
            let controlPuertos = PuertosTests.ControlFalso()
            let guarda = GuardaPuertos(protegidos: ProtegidosBrida(), carpetas: [], pidPropio: 999_999)
            final class Caja {
                var actualizar: UtilidadActualizarApps?
                var puertos: UtilidadPuertos?
                var avisos: UtilidadAvisosMac?
            }
            let caja = Caja()
            let almacen = AlmacenUtilidades(carpeta: carpeta.url, archivo: AjustesEnMemoria(), permisos: PermisosFalsos(), atajos: AtajosFalsos()) { id, entorno in
                switch id {
                case .actualizarApps:
                    let utilidad = UtilidadActualizarApps(herramienta: herramienta, preguntar: entorno.preguntar)
                    caja.actualizar = utilidad
                    return utilidad
                case .puertos:
                    let utilidad = UtilidadPuertos(fuente: fuentePuertos, guarda: { guarda }, control: controlPuertos, preguntar: entorno.preguntar)
                    caja.puertos = utilidad
                    return utilidad
                case .avisosMac:
                    let utilidad = UtilidadAvisosMac(fuente: fuenteAvisos, enBarra: AvisosMacTests.BarraFalsa(), ahora: { reloj.ahora })
                    caja.avisos = utilidad
                    return utilidad
                default:
                    return nil
                }
            }
            self.almacen = almacen
            self.herramienta = herramienta
            self.fuenteAvisos = fuenteAvisos
            almacen.arrancar()
            almacen.enUtilidades = true
            for id in [IdUtilidadBarra.actualizarApps, .puertos, .avisosMac] { almacen.encender(id) }
            self.actualizar = caja.actualizar!
            self.puertos = caja.puertos!
            self.avisos = caja.avisos!
            await puertos.esperarEscaneo()
            // La memoria lleva cinco minutos con presión alta: así avisa.
            for _ in 0..<5 {
                reloj.ahora = reloj.ahora.addingTimeInterval(UmbralesAvisos.memoriaSostenida / 5)
                avisos.pasada()
            }
        }
    }

    @Test("Pantallas de actualizar apps, puertos y avisos", .enabled(if: Self.ruta != nil), arguments: ["es", "en", "zh-Hans"])
    func fotos(codigo: String) async throws {
        LetrasDePrueba.registrar()
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigo), activar: true)
        defer { idioma.seleccion = .sistema }
        let (vm, prueba) = try await CapturasPanelBarraTests.vistaDeUnVistazo()
        defer { prueba.limpiar() }
        let escena = await Escena()
        func foto(_ nombre: String) async throws {
            vm.subpanel = .utilidades
            for oscuro in [false, true] {
                try await CapturasPanelBarraTests().fotografiar(
                    PanelBarra(vm: vm, utilidades: escena.almacen).environment(idioma).environment(\.locale, idioma.locale), oscuro: oscuro,
                    en: salida.appendingPathComponent("util-apps-\(nombre)-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
        escena.almacen.ir(a: .lista)
        try await foto("lista")
        escena.almacen.ir(a: .utilidad(.actualizarApps))
        try await foto("actualizar-sin-buscar")
        escena.actualizar.buscar()
        await escena.actualizar.esperar()
        try await foto("actualizar-lista")
        escena.actualizar.pedirActualizar()
        await escena.actualizar.esperar()
        try await foto("actualizar-confirmar")
        escena.almacen.contestar(true)
        await escena.actualizar.esperar()
        try await foto("actualizar-hecho")
        escena.almacen.ir(a: .utilidad(.puertos))
        await escena.puertos.esperarEscaneo()
        try await foto("puertos")
        escena.almacen.ir(a: .utilidad(.avisosMac))
        try await foto("avisos")
    }
}

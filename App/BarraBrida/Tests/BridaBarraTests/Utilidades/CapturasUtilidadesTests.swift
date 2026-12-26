import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import BarraBrida

/// La pestaña «Utilidades» en cada estado, con datos de ejemplo. Las fotos, solo con BRIDA_CAPTURAS_INTERFAZ=<carpeta>.
@Suite("La pestaña de utilidades", .estadoCompartidoEnSerie, .serialized)
@MainActor
struct CapturasUtilidadesTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_INTERFAZ"]

    /// Un Mac con trabajo: una hora de subidas y bajadas y tres programas conocidos.
    private final class MacDeEjemplo: FuenteMonitor, FuenteProgramas {
        let paso = Mutex(0)
        /// Lo que pasa entre dos lecturas: la pasada de la barra.
        let segundos = 15.0
        func contadores() -> ContadoresMonitor {
            let n = paso.withLock { $0 += 1; return $0 }
            let onda = (sin(Double(n) / 5) + 1) / 2
            return ContadoresMonitor(
                instante: Double(n) * segundos, procesador: .init(programas: UInt64(n * 14 + Int(onda * 20)), sistema: UInt64(n * 5), libre: UInt64(n * 90)),
                grafica: 0.08 + onda * 0.6,
                memoria: MemoriaMonitor(apps: 48 << 30, fija: 14 << 30, comprimida: UInt64(9 + onda * 6) << 30, cache: 22 << 30, total: 128 << 30, swap: 1 << 30, presion: 1),
                red: .init(entra: (UInt64(n) * 1_200_000 + UInt64(onda * 4_000_000)) * UInt64(segundos), sale: UInt64(n) * 84_000 * UInt64(segundos)),
                disco: .init(entra: (UInt64(n) * 42_000_000 + UInt64(onda * 90_000_000)) * UInt64(segundos), sale: UInt64(n) * 3_100_000 * UInt64(segundos)))
        }
        func encendidoDesde() -> Date? { Date(timeIntervalSince1970: 1_798_000_000) }
        func foto() -> FotoProcesos { FotoProcesos(instante: Double(paso.withLock { $0 += 1; return $0 }), gastos: [1: .init(nanosegundos: 1, nanojulios: 1, bytes: 1, inicio: 1)]) }
        func mayores(_ pesos: [Int32: UInt64], cuantos: Int) -> [ProgramaRepartido] {
            [("Fotos", "Photos", 2_900_000_000), ("Notas", "Notes", 1_100_000_000), ("Mapas", "Maps", 640_000_000), ("Calendario", "Calendar", 210_000_000), ("Contactos", "Contacts", 90_000_000)]
                .map { ProgramaRepartido(nombre: $0.0, ruta: "/System/Applications/\($0.1).app", peso: UInt64($0.2)) }
        }
    }

    private struct Escena {
        let almacen: AlmacenUtilidades
        let carpeta = CarpetaDePrueba()
        let tabla: TablaFalsa
        let clave: ClaveFalsa
        let permisos: PermisosFalsos
        let portapapeles: UtilidadPortapapeles
        let monitor: UtilidadMonitor
        let activo: UtilidadMantenerActivo

        @MainActor
        init(_ encendidas: [IdUtilidadBarra] = []) async {
            let tabla = TablaFalsa(), clave = ClaveFalsa(), permisos = PermisosFalsos()
            let energia = MantenerActivoTests.EnergiaFalsa()
            energia.tieneBateria = true
            var hora = Date().addingTimeInterval(-3_600), app: (String?, String?) = ("com.apple.Notes", "Notas")
            let mac = MacDeEjemplo()
            let raiz = carpeta.url
            let portapapeles = UtilidadPortapapeles(carpeta: raiz.appendingPathComponent("portapapeles"), tabla: tabla, clave: clave, permisos: permisos,
                                                    delante: { app }, ahora: { hora }, espera: .zero)
            let monitor = UtilidadMonitor(fuente: mac, programas: mac, leerBateria: { BateriaMonitor(nivel: 0.82, enchufada: true) }, ahora: { hora })
            let activo = UtilidadMantenerActivo(carpeta: raiz.appendingPathComponent("mantener-activo"), energia: energia,
                                                abiertas: { [.init(id: "com.apple.Notes", nombre: "Notas")] })
            almacen = AlmacenUtilidades(carpeta: raiz, archivo: AjustesEnMemoria(), permisos: permisos, atajos: AtajosFalsos()) { id, _ in
                switch id {
                case .portapapeles: portapapeles
                case .monitor: monitor
                case .mantenerActivo: activo
                default: nil
                }
            }
            (self.tabla, self.clave, self.permisos, self.portapapeles, self.monitor, self.activo) = (tabla, clave, permisos, portapapeles, monitor, activo)
            almacen.arrancar()
            for id in encendidas { almacen.encender(id) }
            almacen.enUtilidades = true
            guard encendidas.contains(.portapapeles) else { return }
            await portapapeles.terminarPendiente()
            // Una hora de uso, de lo más antiguo a lo más nuevo.
            let copias: [(Double, String, String, () -> Void)] = [
                (50, "com.apple.mail", "Mail", { tabla.copiar("Quedamos el jueves a las diez en la oficina de siempre y repasamos el calendario con todo el equipo antes de la entrega.") }),
                (42, "com.apple.finder", "Finder", { tabla.copiar(""); tabla.contenido = [:]; tabla.archivos = ["/tmp/informe.pdf", "/tmp/datos.csv", "/tmp/portada.png"] }),
                (31, "com.figma.Desktop", "Figma", { tabla.copiar("#0B6E77") }),
                (20, "com.apple.Preview", "Vista Previa", { tabla.copiar(""); tabla.contenido = [UTType.png.identifier: Self.paisaje()] }),
                (9, "com.apple.Safari", "Safari", { tabla.copiar("https://developer.apple.com/documentation/screencapturekit") }),
                (2, "com.apple.Terminal", "Terminal", { tabla.copiar("brew install --cask godot") }),
            ]
            for (minutos, id, nombre, copiar) in copias {
                hora = Date().addingTimeInterval(-minutos * 60)
                app = (id, nombre)
                copiar()
                portapapeles.revisar()
                await portapapeles.terminarPendiente()
            }
            if let color = portapapeles.entradas.first(where: { $0.clase == .color }) { portapapeles.fijar(color.id) }
            for minuto in 0..<60 {
                hora = Date().addingTimeInterval(Double(minuto - 59) * 60)
                monitor.medir()
            }
        }

        private static func paisaje() -> Data {
            let mapa = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1_284, pixelsHigh: 820, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: mapa)
            NSColor(srgbRed: 0.6, green: 0.72, blue: 0.78, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: 1_284, height: 820).fill()
            NSColor(srgbRed: 0.42, green: 0.49, blue: 0.36, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: 1_284, height: 340).fill()
            NSGraphicsContext.restoreGraphicsState()
            return mapa.representation(using: .png, properties: [:])!
        }
    }

    private static let todas: [IdUtilidadBarra] = [.monitor, .portapapeles, .mantenerActivo]

    @Test("Con las pestañas en la cabecera, la vista de los modelos no crece ni un punto", arguments: ["es", "en", "zh-Hans"])
    func losModelosNoCrecen(codigo: String) async throws {
        LetrasDePrueba.registrar()
        let (vm, prueba) = try await CapturasPanelBarraTests.vistaDeUnVistazo()
        defer { prueba.limpiar() }
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigo), activar: true)
        defer { idioma.seleccion = .sistema }
        let escena = await Escena(Self.todas)
        func alto(_ utilidades: AlmacenUtilidades?) async throws -> CGFloat {
            let host = NSHostingView(rootView: PanelBarra(vm: vm, utilidades: utilidades).environment(idioma).environment(\.locale, idioma.locale))
            host.frame = NSRect(x: 0, y: 0, width: DisenoBarra.anchoPanel, height: DisenoBarra.altoMaximo)
            for _ in 0..<4 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            return host.fittingSize.height
        }
        let (sin, con) = (try await alto(nil), try await alto(escena.almacen))
        #expect(con <= sin && con <= DisenoBarra.altoMaximo, "\(sin) → \(con)")
    }

    @Test("Todos los estados", .enabled(if: Self.ruta != nil), arguments: ["es", "en", "zh-Hans"])
    func fotos(codigo: String) async throws {
        LetrasDePrueba.registrar()
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigo), activar: true)
        defer { idioma.seleccion = .sistema }
        let (vm, prueba) = try await CapturasPanelBarraTests.vistaDeUnVistazo()
        defer { prueba.limpiar() }
        func foto(_ nombre: String, _ almacen: AlmacenUtilidades, modelos: Bool = false) async throws {
            vm.subpanel = modelos ? .principal : .utilidades
            for oscuro in [false, true] {
                try await CapturasPanelBarraTests().fotografiar(
                    PanelBarra(vm: vm, utilidades: almacen).environment(idioma).environment(\.locale, idioma.locale), oscuro: oscuro,
                    en: salida.appendingPathComponent("utilidades-\(nombre)-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
        let apagadas = await Escena()
        try await foto("0-primera-vez", apagadas.almacen)
        apagadas.permisos.estados[.pegarDesdeOtras] = .sinPedir
        apagadas.almacen.pedirEncender(.portapapeles)
        try await foto("1-permiso", apagadas.almacen)

        let escena = await Escena(Self.todas)
        try await foto("2-modelos", escena.almacen, modelos: true)
        escena.activo.empezar(minutos: 120)
        try await foto("3-lista", escena.almacen)
        escena.almacen.ir(a: .utilidad(.portapapeles))
        escena.portapapeles.mirar(.pantalla)
        try await foto("4-portapapeles", escena.almacen)
        escena.portapapeles.enAjustes = true
        try await foto("5-portapapeles-ajustes", escena.almacen)
        escena.portapapeles.enAjustes = false
        escena.permisos.estados[.pegarDesdeOtras] = .falta
        escena.almacen.revisarPermisos()
        try await foto("6-portapapeles-sin-permiso", escena.almacen)
        escena.permisos.estados[.pegarDesdeOtras] = .concedido
        escena.almacen.pedirApagar(.portapapeles)
        try await foto("7-apagar", escena.almacen)
        escena.almacen.contestar(false)
        escena.almacen.ir(a: .utilidad(.monitor))
        escena.almacen.panel(abierto: true)
        escena.almacen.ir(a: .utilidad(.monitor))
        for _ in 0..<60 where escena.monitor.consumos == nil { try await Task.sleep(for: .milliseconds(100)) }
        try await foto("8-monitor", escena.almacen)
        escena.almacen.ir(a: .utilidad(.mantenerActivo))
        try await foto("9-mantener-activo", escena.almacen)
        escena.almacen.ir(a: .elegir)
        escena.almacen.ocultar(.mantenerActivo, true)
        escena.almacen.encender(.monitor)
        try await foto("10-elegir", escena.almacen)

        let vacia = await Escena()
        vacia.almacen.encender(.portapapeles)
        await vacia.portapapeles.terminarPendiente()
        vacia.almacen.ir(a: .utilidad(.portapapeles))
        try await foto("11-portapapeles-vacio", vacia.almacen)
        vacia.portapapeles.parar()
        vacia.clave.estado.withLock { $0.falla = true }
        vacia.portapapeles.arrancar()
        try await foto("12-portapapeles-sin-clave", vacia.almacen)
    }
}

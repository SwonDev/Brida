//
//  AjusteMovimientoTests — una sola respuesta a «¿cuánto se mueve Brida?» y efectos que arrancan
//

import AppKit
import Foundation
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Ajuste de movimiento", .estadoCompartidoEnSerie)
struct AjusteMovimientoTests {
    private nonisolated static let app = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test("Como en macOS sigue a macOS; Completo y Reducido mandan sobre él")
    func regla() {
        for sistema in [true, false] {
            #expect(AjusteMovimiento.sistema.reduce(sistema: sistema) == sistema)
            #expect(!AjusteMovimiento.completo.reduce(sistema: sistema))
            #expect(AjusteMovimiento.reducido.reduce(sistema: sistema))
        }
        #expect(AjusteMovimiento.guardado(en: DefaultsDePrueba.nuevo()) == .sistema)
    }

    @Test("Se guarda, se vuelve a leer y un valor desconocido no rompe nada")
    func guardado() {
        let defaults = DefaultsDePrueba.nuevo()
        PreferenciasApp(defaults: defaults).movimiento = .completo
        #expect(PreferenciasApp(defaults: defaults).movimiento == .completo)
        defaults.set("turbo", forKey: AjusteMovimiento.clavePreferencia)
        #expect(PreferenciasApp(defaults: defaults).movimiento == .sistema)
    }

    /// Cuarenta vistas preguntaban a macOS por su cuenta: con «Completo» elegido, ninguna se enteraría.
    @Test("Nadie más pregunta a macOS si hay que moverse menos")
    nonisolated func lecturaUnica() throws {
        let permitido = "Sources/GestorModelosCore/Movimiento/AjusteMovimiento.swift"
        for carpeta in ["Sources", "BarraBrida/Sources"] {
            let raiz = Self.app.appendingPathComponent(carpeta)
            let archivos = try #require(FileManager.default.enumerator(at: raiz, includingPropertiesForKeys: nil))
            for case let url as URL in archivos where url.pathExtension == "swift" {
                guard !url.path.hasSuffix(permitido) else { continue }
                let texto = try String(contentsOf: url, encoding: .utf8)
                for prohibida in ["accessibilityReduceMotion", "accessibilityDisplayShouldReduceMotion", "reduceMotionEnabled"] {
                    #expect(!texto.contains(prohibida), "\(url.lastPathComponent) lee \(prohibida); usa \\.reducirMovimientoBrida o MovimientoActivo.reducirAhora")
                }
            }
        }
    }

    /// SwiftUI sustituye por un fundido lo que declara moverse si macOS reduce el movimiento, y «Completo» no se cumpliría.
    @Test("Ninguna transición queda a merced del ajuste de macOS")
    nonisolated func transicionesPropias() throws {
        let nativa = try Regex(#"\.move\(edge:|\.scale\(scale:|\.push\(from:|AnyTransition\.slide|transition\(\.slide"#)
        let archivos = try #require(FileManager.default.enumerator(at: Self.app.appendingPathComponent("Sources"), includingPropertiesForKeys: nil))
        for case let url as URL in archivos where url.pathExtension == "swift" {
            let codigo = try String(contentsOf: url, encoding: .utf8)
            #expect(codigo.firstMatch(of: nativa) == nil, "\(url.lastPathComponent) usa una transición nativa con movimiento")
            let propias = codigo.components(separatedBy: ": Transition {").count - 1
            let declaradas = codigo.components(separatedBy: "TransitionProperties(hasMotion: false)").count - 1
            #expect(propias == declaradas, "\(url.lastPathComponent): cada transición propia declara hasMotion: false")
        }
    }

    @Test("Cada ventana y panel de Brida sigue el ajuste al momento")
    func raices() throws {
        for (archivo, veces) in [("Sources/GestorModelos/AppEntry.swift", 3), ("BarraBrida/Sources/BridaBarra/DelegadoBarra.swift", 2)] {
            let texto = try String(contentsOf: Self.app.appendingPathComponent(archivo), encoding: .utf8)
            #expect(texto.components(separatedBy: ".movimientoBrida()").count - 1 == veces, "\(archivo)")
        }
    }

    @Test("Ajustes avisa solo si es macOS quien frena a Brida")
    func aviso() {
        #expect(AjusteMovimiento.avisaDeMacOS(.sistema, sistemaReduce: true))
        #expect(!AjusteMovimiento.avisaDeMacOS(.sistema, sistemaReduce: false))
        #expect(!AjusteMovimiento.avisaDeMacOS(.completo, sistemaReduce: true))
        #expect(!AjusteMovimiento.avisaDeMacOS(.reducido, sistemaReduce: true))
    }

    @Test("El botón del aviso pasa a Completo y el aviso desaparece")
    func usarCompleto() async throws {
        let preferencias = PreferenciasApp(defaults: DefaultsDePrueba.nuevo())
        let vista = VistaPulsable(AjustesMovimientoVista(preferencias: preferencias, sistemaReduce: true)
            .environment(\.locale, Locale(identifier: "es")), ancho: 560, alto: 400)
        defer { vista.cerrar() }
        #expect(vista.textos.contains(TextosZona02d.t("movimiento.macos-reduce")))
        try await vista.pulsar(TextosZona02d.t("movimiento.usar-completo"))
        #expect(preferencias.movimiento == .completo)
        try await vista.esperar("el aviso retirado") { !vista.textos.contains(TextosZona02d.t("movimiento.macos-reduce")) }
    }

    @Test("La búsqueda de Ajustes lo encuentra como lo diría cualquiera",
          arguments: ["movimiento", "animaciones", "efectos", "reducir movimiento", "motion", "animations", "动画"])
    func busqueda(consulta: String) {
        let resultados = IndiceAjustes.buscar(consulta, en: [.movimiento, .fondo])
        #expect(resultados.first?.id == "movimiento.panel", "\(consulta): \(resultados.map(\.id))")
    }

    @Test("El Asistente lo ve y lo cambia")
    func asistente() throws {
        let orden = try #require(PreferenciaOrden.todas.first { $0.id == "movimiento" })
        #expect(orden.valores == ["sistema", "completo", "reducido"])
        let defaults = DefaultsDePrueba.nuevo()
        orden.escribir("reducido", defaults)
        #expect(orden.leer(PreferenciasGuardadas(defaults)) == "reducido")
    }
}

@Suite("Carácter del movimiento", .estadoCompartidoEnSerie)
struct CaracterMovimientoTests {
    @Test("Ningún tema se sale de los límites", arguments: CaracterMovimiento.allCases)
    func limites(caracter: CaracterMovimiento) {
        for base in [TiemposMovimiento.rapido, TiemposMovimiento.estandar, TiemposMovimiento.entrada, TiemposMovimiento.salida] {
            #expect(caracter.duracion(base) > 0.05 && caracter.duracion(base) < 0.3)
        }
        #expect(caracter.escalaPulsacion >= 0.97 && caracter.escalaPulsacion < 1)
        #expect(caracter.recorrido > 0 && caracter.recorrido <= 12)
        #expect(caracter.duracion(TiemposMovimiento.salida) < caracter.duracion(TiemposMovimiento.entrada))
    }

    @Test("Cada carácter se mueve distinto")
    func distintos() {
        let curvas = Set(CaracterMovimiento.allCases.map { "\($0.animacion(0.2))" })
        // Sereno y orgánico comparten el muelle y se distinguen por ritmo.
        #expect(curvas.count == CaracterMovimiento.allCases.count)
    }

    @Test("Por pasos avanza en saltos iguales, empieza al momento y acaba entero")
    func pasos() {
        let fracciones = stride(from: 0.0, through: 0.2, by: 0.005).map { PasosPixel.fraccion($0, duracion: 0.2, pasos: 5) }
        #expect(fracciones.first == 0.2 && fracciones.last == 1)
        #expect(zip(fracciones, fracciones.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(Set(fracciones.map { ($0 * 10).rounded() }).count == 5)
    }
}

@Suite("Efectos que arrancan solos", .estadoCompartidoEnSerie)
struct ArranqueEfectosTests {
    private func alojar(_ vista: some View) -> NSWindow {
        let ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 200, height: 120),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.contentView = NSHostingView(rootView: vista)
        ventana.orderBack(nil)
        ventana.contentView?.layoutSubtreeIfNeeded()
        return ventana
    }

    /// Los orbes nacen siempre activos. El ciclo solo escuchaba cambios, así que nunca se movieron.
    @Test("Una pieza que nace activa entrega su actividad al ciclo", arguments: [true, false])
    func actividadInicial(reducir: Bool) async throws {
        let ciclo = ControladorCicloEfecto(anfitrion: AnfitrionEfectos())
        let ventana = alojar(CicloEfectoBrida(actividad: true, controlador: ciclo, paso: {}) { _ in Color.clear }
            .environment(\.reducirMovimientoBrida, reducir))
        defer { ventana.close() }
        for _ in 0..<200 where !ciclo.actividad { try await Task.sleep(for: .milliseconds(10)) }
        #expect(ciclo.actividad)
        #expect(ciclo.reduceMovimiento == reducir)
    }

    @Test("Una imagen se revela una vez y no al volver a verla")
    func revelado() {
        let registro = RegistroRevelado()
        #expect(!registro.yaVista("a"))
        #expect(registro.estrenar("a"))
        #expect(!registro.estrenar("a"))
        #expect(registro.yaVista("a"))
        for n in 0...RegistroRevelado.maximo { _ = registro.estrenar("\(n)") }
        #expect(!registro.yaVista("a"), "el registro no crece sin fin")
    }

    @Test("Cada imagen que llega avisa y se destapa, también si es el mismo archivo otra vez")
    func reveladoAvisaSiempre() async throws {
        final class Cuenta { var avisos: [String] = [] }
        let cuenta = Cuenta(), registro = RegistroRevelado()
        func vista(_ clave: String) -> some View {
            ReveladoImagen(clave: clave, registro: registro) { alLeerse in
                Color.red.onAppear { cuenta.avisos.append(clave); alLeerse() }
            }
            .environment(\.reducirMovimientoBrida, false)
        }
        let anfitrion = NSHostingView(rootView: vista("a"))
        let ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 200, height: 120),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.contentView = anfitrion
        ventana.orderBack(nil)
        defer { ventana.close() }
        for clave in ["a", "b", "c"] {
            anfitrion.rootView = vista(clave)
            for _ in 0..<200 where !registro.yaVista(clave) { try await Task.sleep(for: .milliseconds(10)) }
            #expect(registro.yaVista(clave))
        }
        #expect(cuenta.avisos == ["a", "b", "c"])
    }

    @Test("Solo se celebra lo que se ha visto hacer: ni lo recuperado, ni lo elegido, ni un envío que falla")
    func soloLoReciente() {
        typealias Momento = MomentoCreacion
        #expect(Momento.seCelebra(.haciendo, .acabada))
        #expect(!Momento.seCelebra(.nada, .acabada))
        #expect(!Momento.seCelebra(.haciendo, .nada))
        #expect(!Momento.seCelebra(.acabada, .haciendo))
        #expect(Momento(enMarcha: true, acabada: true) == .haciendo)
        #expect(Momento(nil) == .nada)
    }

    @Test("La ficha vuelve a la tarjeta desde la que se abrió, y no a una que ya no está ahí")
    func origenDeLaFicha() {
        let origen = OrigenFicha(), a = CGRect(x: 0, y: 0, width: 10, height: 10), b = a.offsetBy(dx: 40, dy: 0)
        origen.registrar("a") { a }
        origen.registrar("b") { b }
        origen.fijar("a")
        #expect(origen.marco == a)
        origen.fijar("b")
        #expect(origen.marco == b)
        origen.olvidar()
        #expect(origen.marco == nil)
        origen.fijar("no-esta-a-la-vista")
        #expect(origen.marco == nil)
    }

    @Test("Una lista larga solo mueve sus filas si se pueden seguir; con otras a la vista, cambia en seco")
    func filasQueSeSiguen() {
        let antes = (0..<12).map(String.init)
        #expect(RecolocacionLista.seSigue(de: antes, a: ["11"] + antes.dropLast()), "Un modelo cargado sube al principio")
        #expect(RecolocacionLista.seSigue(de: ["a", "b", "c"], a: ["c", "b", "a"]), "Una lista corta al revés")
        #expect(!RecolocacionLista.seSigue(de: antes, a: (100..<112).map(String.init)))
        #expect(!RecolocacionLista.seSigue(de: [], a: antes), "Al llegar los datos no hay nada que mover")
    }

    @Test("Sin señal, la rejilla de voz nunca es un hueco; pensando, se mueve sin imitar una voz")
    func vozSinSenal() {
        let celdas = (0..<RejillaVoz.filas).flatMap { f in (0..<RejillaVoz.columnas).map { ($0, f) } }
        func tonos(_ fase: Double, _ pensando: Bool) -> [Int?] {
            celdas.map { VoicePixel.tono(columna: $0.0, fila: $0.1, intensidad: 0, fase: fase, pensando: pensando) }
        }
        #expect(tonos(0, false).contains { $0 != nil })
        #expect(tonos(0, false) == tonos(1, false))
        #expect(tonos(0, true) != tonos(1, true))
        // El nivel sube desde abajo.
        func encendidas(_ fila: Int) -> Int {
            (0..<RejillaVoz.columnas).filter { VoicePixel.tono(columna: $0, fila: fila, intensidad: 0.4, fase: 0, pensando: false) ?? 0 > 1 }.count
        }
        #expect(encendidas(RejillaVoz.filas - 1) > encendidas(0))
        // Con el micrófono abierto y en silencio, la fila de abajo se distingue: si no, no parece que esté escuchando.
        func reposo(_ atenta: Bool) -> Int? {
            VoicePixel.tono(columna: 0, fila: RejillaVoz.filas - 1, intensidad: 0, fase: 0, pensando: false, atenta: atenta)
        }
        #expect(reposo(true) == 3 && reposo(false) == 1)
        // El acento es solo del micrófono de verdad.
        #expect(!tonos(0.7, true).contains(5))
        #expect(AlmacenEstudioVoz.nivel(decibelios: -60) == 0)
        #expect(AlmacenEstudioVoz.nivel(decibelios: -5) == 1)
        #expect(AlmacenEstudioVoz.nivel(decibelios: -.infinity) == 0)
    }

    @Test("La primera tanda se escalona desde el primer dibujo; la siguiente página, solo lo añadido")
    func escalonado() {
        let lote = GaleriaCivitai.LoteGaleria(), ahora = Date(timeIntervalSince1970: 1_000)
        lote.recibir(.init(capturado: nil, primero: nil, cantidad: 0), ids: [], ultimaAnimada: nil, ahora: ahora)
        lote.recibir(.init(capturado: "1", primero: "a", cantidad: 20), ids: ["a", "b"], ultimaAnimada: nil, ahora: ahora)
        #expect(lote.inicio == 0 && lote.llegada == ahora && lote.ids == ["a", "b"])
        let luego = ahora.addingTimeInterval(60)
        lote.recibir(.init(capturado: "2", primero: "a", cantidad: 40), ids: [], ultimaAnimada: "1", ahora: luego)
        #expect(lote.inicio == 20 && lote.llegada == luego)
        // Volver a la sección con lo mismo no lo repite.
        let vuelta = GaleriaCivitai.LoteGaleria()
        vuelta.recibir(.init(capturado: "2", primero: "a", cantidad: 40), ids: [], ultimaAnimada: "2", ahora: luego)
        #expect(vuelta.llegada == .distantPast)
        // Otra búsqueda empieza de cero aunque traiga más.
        lote.recibir(.init(capturado: "3", primero: "z", cantidad: 60), ids: [], ultimaAnimada: "2", ahora: luego)
        #expect(lote.inicio == 0)
    }

    @Test("Un panel crece desde el borde que toca su botón")
    func origenDelPanel() {
        let boton = CGRect(x: 100, y: 500, width: 60, height: 28)
        #expect(AparicionPanelBrida.punto(panel: CGRect(x: 100, y: 300, width: 200, height: 196), ancla: boton) == CGPoint(x: 0.15, y: 1))
        #expect(AparicionPanelBrida.punto(panel: CGRect(x: 100, y: 532, width: 200, height: 196), ancla: boton) == CGPoint(x: 0.15, y: 0))
        // El punto elegido no se mueve al escalar.
        let t = AparicionPanelBrida.transformacion(escala: 0.96, punto: CGPoint(x: 0.15, y: 1), tamano: CGSize(width: 200, height: 100), anclaje: .zero)
        let p = CGPoint(x: 30, y: 100).applying(CATransform3DGetAffineTransform(t))
        #expect(abs(p.x - 30) < 0.001 && abs(p.y - 100) < 0.001)
    }

    @Test("La sección nueva entra desde el lado de su fila")
    func sentidoDeSeccion() throws {
        let filas = Seccion.gruposEnOrden.flatMap(\.secciones)
        let primera = try #require(filas.first), ultima = try #require(filas.last)
        #expect(Seccion.estaDebajo(ultima, de: primera))
        #expect(!Seccion.estaDebajo(primera, de: ultima))
    }
}

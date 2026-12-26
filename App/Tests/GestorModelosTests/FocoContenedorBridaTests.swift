//
//  FocoContenedorBridaTests.swift — el aro sale en el control enfocado, no en todos los de su contenedor
//
//  Monta las vistas en una ventana real, da el foco como al abrirlas y recorre los controles con el
//  teclado. El aro son los píxeles que cambian respecto a la misma vista sin foco: lo que ve quien la usa.
//

import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Foco de contenedores con botones", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct FocoContenedorBridaTests {

    @Test("Un contenedor enfocado no enciende el aro de sus botones; con Tab sale solo en uno")
    func contenedorConTresEstilos() async throws {
        let ventana = VentanaFoco(ContenedorDePrueba(), ancho: 420, alto: 90)
        defer { ventana.cerrar() }
        try await ventana.asentar()
        #expect(ventana.window.firstResponder !== ventana.window, "el contenedor recibe el foco al abrirse")
        let alAbrir = try ventana.foto()
        ventana.window.makeFirstResponder(nil)
        try await ventana.asentar()
        let sinFoco = try ventana.foto()
        #expect(alAbrir.columnasDistintas(de: sinFoco, en: 3).isEmpty,
                "con el foco en el contenedor ningún botón muestra aro")

        var recorridos: [Set<Int>] = []
        for _ in 0..<4 {
            ventana.pasarAlSiguiente()
            try await ventana.asentar()
            recorridos.append(try ventana.foto().columnasDistintas(de: sinFoco, en: 3))
        }
        #expect(recorridos.allSatisfy { $0.count <= 1 }, "nunca hay dos aros a la vez: \(recorridos)")
        #expect(recorridos.reduce(into: Set()) { $0.formUnion($1) } == [0, 1, 2],
                "Tab pasa por los tres botones y cada uno enseña su aro: \(recorridos)")
    }

    @Test("Con el foco en el contenedor, lo de dentro que mira `isFocused` no se cree enfocado", arguments: [true, false])
    func contenidoQueMiraElFoco(conReceptor: Bool) async throws {
        let ventana = VentanaFoco(ContenedorConTestigo(conReceptor: conReceptor), ancho: 120, alto: 60)
        defer { ventana.cerrar() }
        try await ventana.asentar()
        #expect(ventana.window.firstResponder !== ventana.window, "el contenedor recibe el foco al abrirse")
        let conFoco = try ventana.foto()
        ventana.window.makeFirstResponder(nil)
        try await ventana.asentar()
        let distintos = conFoco.distintos(de: try ventana.foto())
        #expect((distintos == 0) == conReceptor, "con `.focusable()` en el contenedor el testigo sí se enciende")
    }

    @Test("Una ventana se abre sin aro en su primer botón; el primer Tab entra en los controles")
    func ventanaSinFocoInicial() async throws {
        let botones = HStack(spacing: 0) {
            Button("Uno") {}.buttonStyle(.bridaSecundario).frame(width: 140)
            Button("Dos") {}.buttonStyle(.bridaSecundario).frame(width: 140)
        }
        .frame(width: 280, height: 90)
        .background(Estilo.fondo)

        func alAbrir<V: View>(_ vista: V, montadaAntes: Bool = false,
                              despues: (VentanaFoco, FotoVentana) async throws -> Void) async throws {
            let ventana = VentanaFoco(vista, ancho: 280, alto: 90, mostrar: !montadaAntes)
            if montadaAntes {
                try await ventana.asentar()
                ventana.window.orderBack(nil)
            }
            defer { ventana.cerrar() }
            try await ventana.asentar()
            let abierta = try ventana.foto()
            try await despues(ventana, abierta)
        }
        func sinFoco(_ ventana: VentanaFoco) async throws -> FotoVentana {
            ventana.window.makeFirstResponder(nil)
            try await ventana.asentar()
            return try ventana.foto()
        }

        try await alAbrir(botones) { ventana, abierta in
            let limpia = try await sinFoco(ventana)
            #expect(abierta.columnasDistintas(de: limpia, en: 2) == [0],
                    "sin el arreglo, macOS enciende el primer botón")
        }
        for montadaAntes in [false, true] {
            try await alAbrir(botones.sinFocoInicialEnControles(), montadaAntes: montadaAntes) { ventana, abierta in
                ventana.pasarAlSiguiente()
                try await ventana.asentar()
                let conTab = try ventana.foto()
                let limpia = try await sinFoco(ventana)
                #expect(abierta.distintos(de: limpia) == 0, "al abrir no hay ningún aro")
                #expect(conTab.columnasDistintas(de: limpia, en: 2) == [0], "el primer Tab enfoca el primer botón")
            }
        }
    }

    @Test("Al abrir el editor de vídeo ningún botón muestra aro")
    func editorDeVideo() async throws {
        let carpeta = FileManager.default.temporaryDirectory
        let video = VideoGaleriaEditable(id: "v", ruta: carpeta.appendingPathComponent("no-existe.mp4"),
                                         titulo: "Vídeo", carpeta: carpeta, fecha: "")
        let ventana = VentanaFoco(
            EditorVideoGaleria(video: video, alCerrar: {}, alRefrescarGaleria: {}), ancho: 1100, alto: 760)
        defer { ventana.cerrar() }
        try await ventana.asentar()
        let alAbrir = try ventana.foto()
        ventana.window.makeFirstResponder(nil)
        try await ventana.asentar()
        #expect(alAbrir.distintos(de: try ventana.foto()) == 0, "abrir con el foco en el editor no añade ningún aro")
    }

    @Test("En el detalle de la Galería el foco dibuja un solo marco, el de la ficha")
    func detalleDeGaleria() async throws {
        let elemento = ElementoGaleria(jobId: "prueba-foco", tipo: "imagen")
        let ficha = GaleriaDetalle(
            elemento: elemento, textos: nil, cargandoTextos: false, errorTextos: nil,
            onAbrirOrigen: { _ in nil }, onReutilizar: {}, onPrevisualizar: {}, onCopiarReceta: {}, onFinder: {},
            onExportar: {},
            onFavorito: {}, favorito: false, onBorrar: {}, onRestaurar: {}, onVolver: {})
        let ventana = VentanaFoco(ficha, ancho: 700, alto: 900)
        defer { ventana.cerrar() }
        ventana.window.makeFirstResponder(nil)
        try await ventana.asentar()
        let sinFoco = try ventana.foto()
        let marco = CGRect(x: 0, y: 0, width: 700, height: 2)
        let interior = CGRect(x: 6, y: 6, width: 688, height: 888)
        var enLaFicha: FotoVentana?
        let limite = ContinuousClock.now + .seconds(120)
        while enLaFicha == nil, ContinuousClock.now < limite {
            ventana.pasarAlSiguiente()
            try await ventana.asentar()
            let foto = try ventana.foto()
            if foto.distintos(de: sinFoco, en: marco) > 500 { enLaFicha = foto }
        }
        let foto = try #require(enLaFicha, "recorriendo la ficha con el teclado se llega a ella y dibuja su marco")
        #expect(foto.distintos(de: sinFoco, en: interior) == 0, "ningún botón de dentro añade su aro")
    }
}

struct ContenedorDePrueba: View {
    @FocusState private var conFoco: Bool

    var body: some View {
        HStack(spacing: 0) {
            Button("Uno") {}.buttonStyle(.bridaSecundario).frame(width: 140)
            Button("Dos") {}.buttonStyle(EstiloBotonPlanoBrida()).frame(width: 140)
            Button("Tres") {}.buttonStyle(EstiloPulsacionBrida()).frame(width: 140)
        }
        .frame(width: 420, height: 90)
        .receptorFocoBrida($conFoco)
        .background(Estilo.fondo)
        .onAppear { conFoco = true }
    }
}

private struct ContenedorConTestigo: View {
    let conReceptor: Bool
    @FocusState private var conFoco: Bool

    private struct Testigo: View {
        @Environment(\.isFocused) private var enfocado
        var body: some View { Rectangle().fill(enfocado ? Color.white : .black) }
    }

    var body: some View {
        Group {
            if conReceptor {
                HStack { Testigo() }.receptorFocoBrida($conFoco)
            } else {
                HStack { Testigo() }.focusable().focused($conFoco).focusEffectDisabled()
            }
        }
        .frame(width: 120, height: 60)
        .onAppear { conFoco = true }
    }
}

/// Ventana que se comporta como activa sin robar el foco de la sesión: el recorrido con Tab por botones
/// depende de una preferencia del sistema, que aquí se fija solo para este proceso.
@MainActor
final class VentanaFoco {
    private final class Activa: NSWindow {
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }

    let window: NSWindow
    private let host: NSView
    private let argumentosPrevios: [String: Any]

    init<V: View>(_ vista: V, ancho: CGFloat, alto: CGFloat, mostrar: Bool = true) {
        argumentosPrevios = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        var argumentos = argumentosPrevios
        argumentos["AppleKeyboardUIMode"] = 2
        UserDefaults.standard.setVolatileDomain(argumentos, forName: UserDefaults.argumentDomain)
        let marco = NSRect(x: 0, y: 0, width: ancho, height: alto)
        window = Activa(contentRect: marco, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        host = NSHostingView(rootView: vista
            .environment(SuperposicionesBrida())
            .environment(PreferenciasApp(defaults: DefaultsDePrueba.nuevo()))
            .environment(IdiomaApp(almacen: PreferenciasIdiomaEnMemoria()))
            .frame(width: ancho, height: alto))
        host.frame = marco
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        guard mostrar else { return }
        window.orderBack(nil)
        window.recalculateKeyViewLoop()
    }

    /// Lo que hace Tab: pasar al siguiente control de la ventana. La tecla como evento no sirve en una
    /// ventana que no es la activa de verdad.
    func pasarAlSiguiente() { window.selectNextKeyView(nil) }

    func asentar() async throws {
        for _ in 0..<6 {
            try await Task.sleep(for: .milliseconds(50))
            host.layoutSubtreeIfNeeded()
        }
    }

    func cerrar() {
        window.close()
        UserDefaults.standard.setVolatileDomain(argumentosPrevios, forName: UserDefaults.argumentDomain)
    }

    func foto() throws -> FotoVentana {
        let imagen = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: imagen)
        return FotoVentana(imagen: imagen, tamano: host.bounds.size)
    }

    func vestir(oscuro: Bool) { window.appearance = NSAppearance(named: oscuro ? .darkAqua : .aqua) }
}

/// Lo que se ve en la ventana en un momento; se compara con otra foto de la misma vista.
@MainActor
struct FotoVentana {
    let imagen: NSBitmapImageRep
    let tamano: CGSize

    func distintos(de otra: FotoVentana, en zona: CGRect? = nil) -> Int {
        puntosDistintos(de: otra).filter { zona?.contains($0) ?? true }.count
    }

    /// En cuáles de las columnas iguales en que se divide la ventana ha cambiado algo.
    func columnasDistintas(de otra: FotoVentana, en columnas: Int) -> Set<Int> {
        Set(puntosDistintos(de: otra).map { Int($0.x / (tamano.width / CGFloat(columnas))) })
    }

    private func puntosDistintos(de otra: FotoVentana) -> [CGPoint] {
        guard let a = imagen.bitmapData, let b = otra.imagen.bitmapData,
              imagen.bytesPerRow == otra.imagen.bytesPerRow, imagen.pixelsHigh == otra.imagen.pixelsHigh
        else { return [CGPoint.zero] }
        let bytes = imagen.bitsPerPixel / 8
        let escala = CGFloat(imagen.pixelsWide) / tamano.width
        var puntos: [CGPoint] = []
        for y in 0..<imagen.pixelsHigh {
            for x in 0..<imagen.pixelsWide {
                let i = y * imagen.bytesPerRow + x * bytes
                if (0..<bytes).contains(where: { abs(Int(a[i + $0]) - Int(b[i + $0])) > 24 }) {
                    puntos.append(CGPoint(x: CGFloat(x) / escala, y: CGFloat(y) / escala))
                }
            }
        }
        return puntos
    }
}

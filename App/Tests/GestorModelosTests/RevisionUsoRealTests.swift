//
//  RevisionUsoRealTests.swift — revisar cambios con las teclas de verdad y con archivos que no son de manual
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Revisar cambios: uso real", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct RevisionUsoRealTests {
    private let carpeta = FileManager.default.temporaryDirectory.appending(path: "revision-\(UUID().uuidString)")

    private static let binario = MuestraRevision.archivo("b.png", mas: 0).replacingOccurrences(of: "\"texto\"", with: "\"binario\"")

    /// Tres archivos: código, algo que no es texto y más código.
    private static func doble() -> EjecutorAgentesDoble {
        let lista = MuestraRevision.sobre(#""archivos":[\#(MuestraRevision.archivo("a.ts", mas: 3, trozos: MuestraRevision.trozo(["a", "b", "c"]))),"#
            + "\(binario),\(MuestraRevision.archivo("c.ts", mas: 1, trozos: MuestraRevision.trozo(["c"])))]")
        let uno = MuestraRevision.sobre(String(binario.dropFirst().dropLast()) + #","antes_tamano":10,"ahora_tamano":20"#)
        return EjecutorAgentesDoble { orden in if case .verCarpeta(_, .archivo) = orden { uno } else { lista } }
    }

    private func almacen(_ doble: EjecutorAgentesDoble) async -> AlmacenRevision {
        let almacen = AlmacenRevision(origen: .carpeta("/w"), cliente: AgentesCliente(ejecutor: doble),
                                      registro: RegistroComentarios(clave: "/w", directorio: carpeta, deshacer: PilaDeshacer()),
                                      defaults: DefaultsDePrueba.nuevo()).unoAUno()
        await almacen.cargar()
        return almacen
    }

    private func abrir(_ almacen: AlmacenRevision, alVolver: @escaping () -> Void = {}) async throws -> VentanaFoco {
        _ = FuentesBrida.registrar()
        let ventana = VentanaFoco(VistaRevision(almacen: almacen, volverA: "Web", alVolver: alVolver).sinFocoInicialEnControles(),
                                  ancho: 1_190, alto: 700)
        try await ventana.asentar()
        return ventana
    }

    /// Como la manda la ventana, no a la tabla directamente.
    private func teclear(_ letra: String, _ codigo: UInt16, en ventana: VentanaFoco, _ modificadores: NSEvent.ModifierFlags = []) async throws {
        ventana.window.sendEvent(try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modificadores, timestamp: 0, windowNumber: ventana.window.windowNumber, context: nil,
            characters: letra, charactersIgnoringModifiers: letra, isARepeat: false, keyCode: codigo)))
        try await ventana.asentar()
    }

    @Test("Con N se pasa por todos los archivos, también tras una imagen, y con P se vuelve")
    func recorrerlosTodos() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = await almacen(Self.doble())
        let ventana = try await abrir(almacen)
        defer { ventana.cerrar() }
        for esperado in ["b.png", "c.ts"] {
            try await teclear("n", 45, en: ventana)
            #expect(almacen.elegido == esperado)
        }
        for esperado in ["b.png", "a.ts"] {
            try await teclear("p", 35, en: ventana)
            #expect(almacen.elegido == esperado)
        }
        try await teclear("j", 38, en: ventana)
        #expect(!almacen.senaladas.isEmpty, "de vuelta en el código, sus teclas valen")
    }

    @Test("Escape suelta primero lo señalado y después sale")
    func escape() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = await almacen(Self.doble())
        var salidas = 0
        let ventana = try await abrir(almacen) { salidas += 1 }
        defer { ventana.cerrar() }
        try await teclear("j", 38, en: ventana)
        try #require(!almacen.senaladas.isEmpty)
        try await teclear("\u{1B}", 53, en: ventana)
        #expect(almacen.senaladas.isEmpty && salidas == 0)
        try await teclear("\u{1B}", 53, en: ventana)
        #expect(salidas == 1)
    }

    @Test("Un comentario a medio escribir sigue ahí al salir de la revisión y volver")
    func borradorSigue() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let registro = RegistroComentarios(clave: "/w", directorio: carpeta, deshacer: PilaDeshacer())
        func abierta() async -> AlmacenRevision {
            let nueva = AlmacenRevision(origen: .carpeta("/w"), cliente: AgentesCliente(ejecutor: Self.doble()), registro: registro,
                                        defaults: DefaultsDePrueba.nuevo()).unoAUno()
            await nueva.cargar()
            return nueva
        }
        var primera: AlmacenRevision? = await abierta()
        primera?.elegir("c.ts")
        primera?.senaladas = [SitioLinea(lado: .ahora, numero: 1)]
        primera?.comentar()
        primera?.escribir("A medias")
        primera = nil
        let segunda = await abierta()
        #expect(segunda.borrador?.comentario.texto == "A medias" && segunda.elegido == "c.ts")
        #expect(segunda.filas.contains(.redactando))
        // Se ve, pero no se queda con las letras: N sigue pasando de archivo.
        let ventana = try await abrir(segunda)
        defer { ventana.cerrar() }
        #expect(ventana.window.firstResponder is TablaRevision)
        try await teclear("p", 35, en: ventana)
        #expect(segunda.elegido == "b.png" && segunda.borrador?.comentario.texto == "A medias")
    }

    @Test("Con el teclado en la lista, pasar por una imagen no se lo lleva el código")
    func listaConTeclado() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = await almacen(Self.doble())
        let ventana = try await abrir(almacen)
        defer { ventana.cerrar() }
        ventana.window.makeFirstResponder(nil)
        almacen.mover(1)
        try await ventana.asentar()
        almacen.mover(1)
        try await ventana.asentar()
        #expect(almacen.elegido == "c.ts" && !(ventana.window.firstResponder is TablaRevision))
    }

    @Test("La letra grande se nota en el código con la revisión abierta")
    func cambiaLaLetra() async throws {
        defer {
            Estilo.tamanoActual = .estandar
            try? FileManager.default.removeItem(at: carpeta)
        }
        let almacen = await almacen(Self.doble())
        let ventana = try await abrir(almacen)
        defer { ventana.cerrar() }
        func tabla(_ vista: NSView) -> TablaRevision? { (vista as? TablaRevision) ?? vista.subviews.lazy.compactMap(tabla).first }
        let codigo = try #require(ventana.window.contentView.flatMap(tabla))
        let antes = codigo.rect(ofRow: 0).height
        Estilo.tamanoActual = .grande
        almacen.ponerSitioParaDos(!almacen.sitioParaDos)
        almacen.elegir("c.ts")
        try await ventana.asentar()
        #expect(codigo.rect(ofRow: 0).height > antes)
    }

    // MARK: Lo que sigue igual

    private static let lineas = (1...60).map { "línea \($0)" }

    /// Dos cambios lejos uno de otro, y el archivo entero si se pide.
    private static func conHuecos(huellaEntera: String = "x") -> EjecutorAgentesDoble {
        func linea(_ n: Int) -> String {
            let tipo = n == 20 || n == 50 ? "mas" : "igual"
            return #"{"tipo":"\#(tipo)","antes":\#(n),"despues":\#(n),"texto":"\#(lineas[n - 1])"}"#
        }
        func archivo(_ tramos: [ClosedRange<Int>], _ huella: String) -> String {
            let trozos = tramos.map { #"{"dentro_de":"","lineas":[\#($0.map(linea).joined(separator: ","))]}"# }.joined(separator: ",")
            return #"{"huella":"\#(huella)","ruta":"a.ts","antes":null,"tipo":"cambiado","clase":"texto","mas":2,"menos":0,"avisos":[],"trozos":[\#(trozos)],"recortado":false}"#
        }
        let lista = MuestraRevision.sobre(#""archivos":[\#(archivo([17...23, 47...53], "x"))]"#)
        let entero = MuestraRevision.sobre(String(archivo([1...60], huellaEntera).dropFirst().dropLast()))
        return EjecutorAgentesDoble { orden in if case .verCarpeta(_, .archivoEntero) = orden { entero } else { lista } }
    }

    private func esperar(_ que: String, _ condicion: () -> Bool) async throws {
        // Con la batería entera a la vez, el hilo principal puede tardar segundos en llegar.
        for _ in 0..<2_000 where !condicion() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condicion(), "\(que)")
    }

    @Test("Los huecos de líneas iguales se abren con el teclado, uno a uno, y se pide el archivo una sola vez")
    func huecos() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let doble = Self.conHuecos()
        let almacen = await almacen(doble)
        let ventana = try await abrir(almacen)
        defer { ventana.cerrar() }
        #expect(almacen.filas.filter { if case .salto = $0 { true } else { false } } == [
            .salto(lineas: 16, dentroDe: "", hueco: 17), .salto(lineas: 23, dentroDe: "", hueco: 47),
            .salto(lineas: nil, dentroDe: "", hueco: FilasRevision.huecoFinal),
        ])
        // El primer renglón es un hueco: el teclado se para en él, y Retorno lo abre.
        try await teclear("j", 38, en: ventana)
        #expect(almacen.senaladas.isEmpty && almacen.borrador == nil)
        try await teclear("\r", 36, en: ventana)
        try await esperar("se abre") { almacen.huecos[17] == .abierto }
        try await ventana.asentar()
        #expect(almacen.filas.first?.sitio == SitioLinea(lado: .ahora, numero: 1) && almacen.borrador == nil)
        #expect(almacen.senaladas == [SitioLinea(lado: .ahora, numero: 1)], "el teclado sigue donde estaba")
        almacen.abrirHueco(47)
        almacen.abrirHueco(FilasRevision.huecoFinal)
        #expect(almacen.filas.compactMap(\.sitio?.numero) == Array(1...60))
        #expect(await doble.ordenes.count { if case .verCarpeta(_, .archivoEntero) = $0 { true } else { false } } == 1)

        // Y lo que se ve se puede comentar, copiar y volver a encontrar.
        almacen.senaladas = [SitioLinea(lado: .ahora, numero: 30)]
        #expect(almacen.original(almacen.senaladas) == "línea 30")
        almacen.comentar()
        #expect(almacen.borrador?.comentario.ancla?.citado == ["línea 30"])
    }

    @Test("Ir a una línea que sigue igual abre su hueco y la señala")
    func irAUnaIgual() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = await almacen(Self.conHuecos())
        almacen.ir(a: "a.ts", SitioLinea(lado: .ahora, numero: 30))
        try await esperar("salta") { almacen.salto?.sitio?.numero == 30 }
        #expect(almacen.huecos == [47: .abierto])
        almacen.ir(a: "a.ts", SitioLinea(lado: .ahora, numero: 900))
        #expect(almacen.salto?.sitio?.numero == 30, "una que no existe no se queda buscando")
    }

    @Test("Si el archivo cambia entre medias, no se mezclan líneas de dos momentos")
    func huecoDeOtroMomento() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let doble = Self.conHuecos(huellaEntera: "otra")
        let almacen = await almacen(doble)
        almacen.abrirHueco(17)
        try await esperar("vuelve a leer") { almacen.huecos.isEmpty }
        #expect(almacen.filas.compactMap(\.sitio?.numero).first == 17)
    }

    // MARK: Volver a la app

    @Test("Al volver a la app, una imagen que ha cambiado se vuelve a leer; un archivo enorme que sigue igual, no")
    func contenidoNuevo() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let doble = EjecutorAgentesDoble { orden in Self.respuesta(orden, foto: "1", tamano: 10) }
        let almacen = await almacen(doble)
        almacen.elegir("b.png")
        try await esperar("la imagen") { if case .binario(let b) = almacen.detalle { b.ahoraTamano == 10 } else { false } }
        await doble.cambiar { orden in Self.respuesta(orden, foto: "2", tamano: 77) }
        await almacen.cargar()
        try await esperar("la imagen nueva") { if case .binario(let b) = almacen.detalle { b.ahoraTamano == 77 } else { false } }

        almacen.elegir("grande.txt")
        almacen.abrirEnorme()
        try await esperar("el enorme") { !almacen.filas.isEmpty }
        almacen.senaladas = [SitioLinea(lado: .ahora, numero: 2)]
        let version = almacen.version
        await doble.cambiar { orden in Self.respuesta(orden, foto: "3", tamano: 88) }
        await almacen.cargar()
        #expect(almacen.version == version && almacen.senaladas.count == 1, "ni parpadea ni pierde lo señalado")
        #expect(await doble.ordenes.count { $0 == .verCarpeta("/w", .archivo("grande.txt", todo: false)) } == 1)
    }

    nonisolated private static func respuesta(_ orden: OrdenAgentes, foto: String, tamano: Int) -> Data {
        switch orden {
        case .verCarpeta(_, .archivo("b.png", _)):
            MuestraRevision.sobre(#""huella":"\#(foto)","ruta":"b.png","antes":null,"tipo":"cambiado","clase":"binario","mas":0,"menos":0,"ahora_tamano":\#(tamano)"#)
        case .verCarpeta(_, .archivo):
            MuestraRevision.sobre(#""huella":"g","ruta":"grande.txt","antes":null,"tipo":"cambiado","clase":"texto","mas":9000,"menos":0,"trozos":\#(MuestraRevision.trozo(["a", "b"])),"recortado":true"#)
        default:
            MuestraRevision.sobre(#""archivos":[{"huella":"g","ruta":"grande.txt","antes":null,"tipo":"cambiado","clase":"texto","mas":9000,"menos":0,"avisos":[]},{"huella":"\#(foto)","ruta":"b.png","antes":null,"tipo":"cambiado","clase":"binario","mas":0,"menos":0,"avisos":[]}]"#)
        }
    }

    // MARK: Vistos y borradores

    @Test("Un archivo visto deja de estarlo si cambia por dentro, y sigue visto al volver")
    func vistos() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let doble = EjecutorAgentesDoble { orden in Self.respuesta(orden, foto: "1", tamano: 10) }
        let almacen = await almacen(doble)
        let ventana = try await abrir(almacen)
        defer { ventana.cerrar() }
        almacen.elegir("b.png")
        try await ventana.asentar()
        try await teclear("v", 9, en: ventana)
        #expect(almacen.vistos == 1 && almacen.archivoElegido.map(almacen.visto) == true)
        let otra = await self.almacen(doble)
        #expect(otra.vistos == 1, "se guarda")
        await doble.cambiar { orden in Self.respuesta(orden, foto: "2", tamano: 77) }
        await otra.cargar()
        try await esperar("deja de contar") { otra.vistos == 0 }
    }

    @Test("Con un comentario a medias en otro archivo, comentar lleva a él; si su archivo ya no cambia, se guarda")
    func borradorEnOtroArchivo() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let doble = Self.doble()
        let almacen = await almacen(doble)
        almacen.senaladas = [SitioLinea(lado: .ahora, numero: 2)]
        almacen.comentar()
        almacen.mover(2)
        almacen.comentar()
        #expect(almacen.borrador?.comentario.archivo == "c.ts", "uno vacío no estorba")
        almacen.escribir("Pendiente")
        almacen.mover(-2)
        almacen.comentar()
        #expect(almacen.elegido == "c.ts" && almacen.borrador?.comentario.texto == "Pendiente")
        await doble.cambiar { _ in
            MuestraRevision.sobre(#""archivos":[\#(MuestraRevision.archivo("a.ts", mas: 1, trozos: MuestraRevision.trozo(["a"])))]"#)
        }
        await almacen.cargar()
        almacen.comentar()
        #expect(almacen.registro.comentarios.map(\.texto) == ["Pendiente"] && almacen.borrador?.comentario.archivo == "a.ts")
    }

    @Test("El borrador se guarda solo en su archivo, y vale aunque Brida se cierre")
    func borradorEnDisco() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = await almacen(Self.doble())
        almacen.comentar()
        almacen.escribir("A medias")
        func leer() -> RegistroComentarios { RegistroComentarios(clave: "/w", directorio: carpeta, deshacer: PilaDeshacer()) }
        try await esperar("se guarda") { leer().borrador?.comentario.texto == "A medias" }
        almacen.dejarDeEscribir()
        try await esperar("se quita") { leer().borrador == nil }
    }

    @Test("La revisión de una carpeta tiene un solo registro: ⌘Z vale después de salir, y no pisa lo escrito luego")
    func unSoloRegistro() {
        let clave = "/prueba-\(UUID().uuidString)"
        func abrir() -> AlmacenRevision {
            AlmacenRevision(origen: .carpeta(clave), cliente: AgentesCliente(ejecutor: Self.doble()), defaults: DefaultsDePrueba.nuevo()).unoAUno()
        }
        weak let primera = abrir().registro
        #expect(primera != nil, "sigue vivo al salir: es quien deshace")
        #expect(abrir().registro === primera)
    }

    @Test("Tras guardar o cancelar un comentario, las teclas vuelven al código")
    func elTecladoVuelve() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = await almacen(Self.doble())
        let ventana = try await abrir(almacen)
        defer { ventana.cerrar() }
        for guarda in [true, false] {
            try await teclear("j", 38, en: ventana)
            let numero = almacen.senaladas.first?.numero
            try await teclear("c", 8, en: ventana)
            try await esperar("el campo") { ventana.window.firstResponder is NSTextView }
            if guarda {
                try await teclear("x", 7, en: ventana)
                try await teclear("\r", 36, en: ventana)
            } else {
                try await teclear("\u{1B}", 53, en: ventana)
            }
            try await esperar("el código") { almacen.borrador == nil && ventana.window.firstResponder is TablaRevision }
            #expect(almacen.senaladas.first?.numero == numero, "sigue en su línea")
        }
        // Con algo escrito, Escape lo deja como está y las teclas vuelven a ser del código.
        try await teclear("c", 8, en: ventana)
        try await esperar("el campo") { ventana.window.firstResponder is NSTextView }
        try await teclear("x", 7, en: ventana)
        try await teclear("\u{1B}", 53, en: ventana)
        try await esperar("el código") { ventana.window.firstResponder is TablaRevision }
        #expect(almacen.borrador?.comentario.texto == "x")
        try await teclear("n", 45, en: ventana)
        #expect(almacen.elegido == "b.png")
        try await teclear("c", 8, en: ventana)
        try await esperar("seguir escribiendo") { almacen.elegido == "a.ts" && ventana.window.firstResponder is NSTextView }
        try await teclear("\r", 36, en: ventana)
        try await esperar("el código") { ventana.window.firstResponder is TablaRevision }
        // En lo que no es texto el comentario va fuera de la tabla, y el teclado igual.
        try await teclear("n", 45, en: ventana)
        try await esperar("la imagen") { if case .binario = almacen.detalle { true } else { false } }
        try await teclear("c", 8, en: ventana)
        try await esperar("el campo") { ventana.window.firstResponder is NSTextView }
        try await teclear("y", 16, en: ventana)
        #expect(almacen.borrador?.comentario.texto == "y" && almacen.borrador?.comentario.archivo == "b.png")
        try await teclear("\r", 36, en: ventana)
        try await esperar("el código") { almacen.borrador == nil && ventana.window.firstResponder is TablaRevision }
    }

    @Test("Una imagen a la que le falta el final se dice, aunque se pueda dibujar")
    func imagenCortada() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let mapa = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 200, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for (tipo, nombre) in [(NSBitmapImageRep.FileType.png, "a.png"), (.jpeg, "a.jpg")] {
            let entera = try #require(mapa.representation(using: tipo, properties: [:]))
            let ruta = carpeta.appending(path: nombre)
            try entera.write(to: ruta)
            #expect(await ImagenReducida.leer(ruta.path, lado: 100)?.cortada == false, "\(nombre)")
            try entera.dropLast(20).write(to: ruta)
            #expect(await ImagenReducida.leer(ruta.path, lado: 100)?.cortada != false, "\(nombre)")
        }
    }

    // MARK: VoiceOver

    @Test("Cada línea se lee una vez y ofrece comentarla; un hueco es un botón")
    func voz() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = await almacen(Self.conHuecos())
        let ventana = try await abrir(almacen)
        defer { ventana.cerrar() }
        func celdas(_ vista: NSView) -> [CeldaCodigo] { ((vista as? CeldaCodigo).map { [$0] } ?? []) + vista.subviews.flatMap(celdas) }
        let todas = try #require(ventana.window.contentView.map(celdas))
        let linea = try #require(todas.first { $0.accessibilityRole() == .staticText })
        #expect(linea.accessibilityLabel() == nil && (linea.accessibilityValue() as? String)?.contains("línea") == true)
        let comentar = try #require(linea.accessibilityCustomActions()?.first { $0.name == TextosRevision.t("comentar") })
        #expect(comentar.handler?() == true && almacen.borrador?.comentario.ancla != nil)
        almacen.dejarDeEscribir()
        let hueco = try #require(todas.first { $0.accessibilityRole() == .button })
        #expect(hueco.accessibilityLabel()?.contains("16") == true)
        #expect(hueco.accessibilityPerformPress())
        try await esperar("se abre") { almacen.huecos.values.contains(.abierto) }
    }
}

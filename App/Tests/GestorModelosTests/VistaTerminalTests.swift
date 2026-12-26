// portabilidad: fixture sintético — un motor de mentira tras la misma frontera C que el de verdad.
//
//  VistaTerminalTests.swift — lo que el motor cuenta se atiende cuando su llamada ha vuelto, nunca a mitad de ella
//

import AppKit
import CBridaTerminal
@testable import GestorModelos
import GestorModelosCore
@testable import MotorTerminal
import SwiftUI
import Testing

/// Un motor que cuenta algo cuando se le pega un texto, y apunta si alguien lo llama o lo cierra mientras aún está dentro.
@MainActor
private enum MotorFalso {
    static var app: BridaTerminalApp?
    static var cuenta: [(Int32, String)] = []
    static var espera = BRIDA_TERMINAL_QUIETO
    static var dentro = false
    static var entradasAMitad = 0
    static var cierres = 0
    static var vistos: [Bool] = []
    static var aspectos: [String] = []
    static var reducidos: [Bool] = []
    static var escrito: [String] = []

    static func empezar(contando sucesos: [(Int32, String)] = [], espera pausa: Double = BRIDA_TERMINAL_QUIETO) {
        (app, cuenta, espera, dentro, entradasAMitad, cierres, vistos, aspectos, reducidos, escrito) =
            (nil, sucesos, pausa, false, 0, 0, [], [], [], [])
    }

    static func llamada() { if dentro { entradasAMitad += 1 } }

    static func pega() {
        llamada()
        guard let app else { return }
        dentro = true
        for (tipo, texto) in cuenta {
            var texto = texto
            texto.withUTF8 { app.suceso(app.contexto, tipo, $0.baseAddress, $0.count) }
        }
        dentro = false
    }

    static let biblioteca = Biblioteca(
        abrir: { _, _, _, _, app in
            // La vista abre el motor desde el hilo principal.
            nonisolated(unsafe) let app = app
            MainActor.assumeIsolated { MotorFalso.app = app }
            return OpaquePointer(bitPattern: 1)
        },
        idioma: { _ in },
        cerrar: { _ in MainActor.assumeIsolated { MotorFalso.llamada(); MotorFalso.cierres += 1 } },
        terminar: { _ in MainActor.assumeIsolated { MotorFalso.llamada() } },
        fotograma: { _ in MainActor.assumeIsolated { MotorFalso.llamada(); return MotorFalso.espera } },
        medir: { _, _, _, _, _, _ in MainActor.assumeIsolated { MotorFalso.llamada() } },
        apariencia: { _, reducir, _ in MainActor.assumeIsolated { MotorFalso.llamada(); MotorFalso.reducidos.append(reducir) } },
        aspecto: { _, json in
            let json = String(cString: json)
            return MainActor.assumeIsolated { MotorFalso.llamada(); MotorFalso.aspectos.append(json); return true }
        },
        foco: { _, _ in MainActor.assumeIsolated { MotorFalso.llamada() } },
        visible: { _, seVe in MainActor.assumeIsolated { MotorFalso.llamada(); MotorFalso.vistos.append(seVe) } },
        tecla: { _, codigo, _, _, _, _, _ in MainActor.assumeIsolated { MotorFalso.escrito.append("tecla \(codigo)"); return true } },
        texto: { _, texto in
            let texto = String(cString: texto)
            MainActor.assumeIsolated { MotorFalso.escrito.append("texto \(texto)") }
        },
        marcado: { _, texto, desde, hasta in
            let texto = String(cString: texto)
            MainActor.assumeIsolated { MotorFalso.escrito.append("marca \(texto) \(desde)-\(hasta)") }
        },
        pegar: { _, _ in MainActor.assumeIsolated { MotorFalso.pega() } },
        pegarComo: { _, _, _, _ in false }, buscar: { _, _, _ in BridaTerminalHallados() },
        copiar: { _ in false }, seleccionarTodo: { _ in }, limpiar: { _ in },
        raton: { _, _, _, _, _, _, _ in }, rueda: { _, _, _, _, _, _, _, _, _ in },
        cursor: { _, _ in false }, puntero: { _ in 0 }, accesibilidad: { _, _ in },
        medidas: { _, _ in BridaTerminalMedidas() })
}

@MainActor
private final class Pestana: TerminalDelegado {
    var visto: [String] = []
    func terminal(_: VistaTerminal, titulo: String) { visto.append("título \(titulo)") }
    func terminal(_: VistaTerminal, estado _: EstadoDelMotor?, novedad _: Bool) {}
    func terminalLista(_: VistaTerminal) { visto.append("lista") }
    func terminal(_ vista: VistaTerminal, terminoCon codigo: Int32) {
        visto.append("fin \(codigo)")
        vista.cerrar()
    }

    func terminalCortada(_: VistaTerminal, por motivo: CorteTerminal) { visto.append("cortada \(motivo)") }
    func terminal(_: VistaTerminal, programaQuiereCopiar _: String) {}
    func terminal(_: VistaTerminal, noAbre _: String) {}
}

@Suite("La vista del terminal y su motor", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct VistaTerminalTests {
    private func vista(_ delegado: Pestana) throws -> VistaTerminal {
        let vista = try VistaTerminal(
            sesion: SesionTerminal(nombre: "una", en: URL(filePath: "/no-existe")), biblioteca: MotorFalso.biblioteca, historial: 10,
            idioma: "es", textos: TextosTerminal(copiar: "", pegar: "", seleccionarTodo: ""), aspecto: AspectoMotor.brida,
            marco: NSRect(x: 0, y: 0, width: 200, height: 100), escala: 2)
        vista.delegado = delegado
        return vista
    }

    @Test("Cerrar el terminal al acabar el programa espera a que el motor vuelva, y lo que quedaba por contar se olvida")
    func cerrarAlAcabar() throws {
        MotorFalso.empezar(contando: [(Int32(BRIDA_SUCESO_LISTA), ""), (Int32(BRIDA_SUCESO_FIN), "5"), (Int32(BRIDA_SUCESO_TITULO), "tarde")])
        let pestana = Pestana()
        let vista = try vista(pestana)
        vista.pegar("x")
        #expect(pestana.visto == ["lista", "fin 5"])
        #expect(MotorFalso.cierres == 1)
        #expect(MotorFalso.entradasAMitad == 0)
    }

    @Test("Un terminal trabajando o esperando cuenta como uso de Brida; quieto, acabado, cortado o cerrado, no")
    func aMedias() throws {
        for (sucesos, cuenta) in [
            ([(BRIDA_SUCESO_ESTADO, "trabajando 1 - - ")], true),
            ([(BRIDA_SUCESO_ESTADO, "espera 1 permiso - ¿Editar?")], true),
            ([(BRIDA_SUCESO_ESTADO, "trabajando 1 - - "), (BRIDA_SUCESO_ESTADO, "terminado 1 - - ")], false),
            ([(BRIDA_SUCESO_ESTADO, "trabajando 1 - - "), (BRIDA_SUCESO_CORTADA, "abierta-en-otro")], false),
            ([], false),
        ] as [([(Int, String)], Bool)] {
            MotorFalso.empezar(contando: sucesos.map { (Int32($0.0), $0.1) })
            let vista = try vista(Pestana())
            vista.pegar("x")
            #expect(VistaTerminal.algunoAMedias == cuenta, "\(sucesos)")
            vista.cerrar()
            #expect(!VistaTerminal.algunoAMedias)
        }
    }

    @Test("Cambiar de claro a oscuro, o de tema, le llega al motor con los colores de Brida de ese momento")
    func aspecto() throws {
        MotorFalso.empezar()
        let vista = try vista(Pestana())
        defer { vista.cerrar() }
        for nombre in [NSAppearance.Name.aqua, .darkAqua] {
            vista.appearance = NSAppearance(named: nombre)
            vista.viewDidChangeEffectiveAppearance()
            let json = try #require(MotorFalso.aspectos.last)
            let dicho = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            let colores = try #require(dicho["colores"] as? [String: String])
            #expect(dicho["oscuro"] as? Bool == (nombre == .darkAqua))
            #expect(colores["superficie"] == (nombre == .darkAqua ? "#161616" : "#ffffff"))
            #expect((dicho["ansi"] as? [String])?.count == 16)
            for letra in ["mono", "lectura"] {
                let archivo = try #require(dicho[letra] as? String)
                #expect(FileManager.default.isReadableFile(atPath: archivo))
            }
        }
    }

    @Test("Al elegir otro estilo, el terminal cambia solo")
    func cambiaElEstilo() async throws {
        let activo = TemaActivo.compartido
        let antes = activo.aspecto
        defer { activo.aspecto = antes }
        activo.aspecto = AspectoBrida(tema: .brida)
        MotorFalso.empezar()
        let vista = try vista(Pestana())
        defer { vista.cerrar() }
        vista.appearance = NSAppearance(named: .aqua)
        for (base, dicho) in [(BaseEstilo(.brida, acento: .coral), "\"acento\":\"#a5342a\""), (BaseEstilo(.brida, acento: .violeta), "\"acento\":\"#6741a5\""),
                              (BaseEstilo(.vidrio), "\"radioPanel\":16"), (BaseEstilo(.fosforo), "BridaRedHatMono")] {
            activo.aspecto = AspectoBrida(base: base)
            let puesto = { MotorFalso.aspectos.last?.contains(dicho) == true }
            for _ in 0 ..< 200 where !puesto() { try await Task.sleep(for: .milliseconds(5)) }
            #expect(puesto(), "\(base.rawValue)")
        }
    }

    @Test("Por muchas veces que macOS cambie de claro a oscuro, un cambio de estilo le llega al motor una sola vez")
    func unSoloAviso() async throws {
        let activo = TemaActivo.compartido
        let antes = activo.aspecto
        defer { activo.aspecto = antes }
        activo.aspecto = AspectoBrida(tema: .brida)
        MotorFalso.empezar()
        let vista = try vista(Pestana())
        defer { vista.cerrar() }
        for _ in 0 ..< 6 { vista.viewDidChangeEffectiveAppearance() }
        let puestos = MotorFalso.aspectos.count
        activo.aspecto = AspectoBrida(base: BaseEstilo(.brida, acento: .coral))
        for _ in 0 ..< 200 where MotorFalso.aspectos.count == puestos { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(MotorFalso.aspectos.count == puestos + 1)
    }

    @Test("El terminal se mueve lo que la persona haya elegido en Brida, diga lo que diga macOS, y cambia al momento")
    func movimiento() async throws {
        let activo = MovimientoActivo.compartido
        let antes = activo.ajuste
        defer { activo.ajuste = antes }
        MotorFalso.empezar()
        activo.ajuste = .reducido
        let vista = try vista(Pestana())
        defer { vista.cerrar() }
        #expect(MotorFalso.reducidos.last == true)
        for (ajuste, reducir) in [(AjusteMovimiento.completo, false), (.reducido, true)] {
            activo.ajuste = ajuste
            for _ in 0 ..< 200 where MotorFalso.reducidos.last != reducir { try await Task.sleep(for: .milliseconds(5)) }
            #expect(MotorFalso.reducidos.last == reducir, "\(ajuste)")
        }
    }

    @Test("En todos los estilos, lo que dibuja el terminal se lee sobre su fondo, y sus letras existen", arguments: BaseEstilo.allCases, [NSAppearance.Name.aqua, .darkAqua])
    func contrasteDelTerminal(base: BaseEstilo, nombre: NSAppearance.Name) throws {
        let antes = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = antes }
        TemaActivo.compartido.aspecto = AspectoBrida(base: base)
        let aspecto = AspectoMotor.brida(try #require(NSAppearance(named: nombre)))
        let c = aspecto.colores
        for fondo in [c.superficie, c.fondo, c.relleno, c.rellenoHover] {
            for (que, color) in [("texto", c.texto), ("cuerpo", c.textoCuerpo), ("secundario", c.textoSecundario), ("acento", c.acento),
                                 ("activo", c.estadoActivo), ("trabajando", c.estadoTrabajando), ("error", c.estadoError)] {
                #expect(razon(color, fondo) >= 4.5, "\(que) sobre \(String(fondo.valor, radix: 16))")
            }
        }
        #expect(razon(c.sobreAcento, c.acento) >= 4.5)
        #expect(razon(c.texto, c.seleccion) >= 4.5)
        // El negro de la paleta en oscuro es un fondo: nadie escribe con él.
        for fondo in [c.superficie, c.fondo, c.relleno, c.rellenoHover] {
            for (indice, color) in aspecto.ansi.enumerated().dropFirst() {
                #expect(razon(color, fondo) >= 4.5, "color \(indice) sobre \(String(fondo.valor, radix: 16))")
            }
        }
        #expect(Set(aspecto.ansi[1...6]).count == 6, "los seis se distinguen")
        #expect(aspecto.letras.mono.lastPathComponent == (base.tema == .fosforo ? "BridaRedHatMono-Regular.ttf" : "OpenTUIMono-Regular.ttf"))
        #expect((aspecto.letras.negrita == nil) == (Estilo.ficha.letra == .brida), "donde hay negrita, es la del estilo")
        for letra in [aspecto.letras.mono, aspecto.letras.lectura, aspecto.letras.rotulo, aspecto.letras.negrita].compactMap(\.self) {
            #expect(["ttf", "otf"].contains(letra.pathExtension) && FileManager.default.isReadableFile(atPath: letra.path), "\(letra.lastPathComponent)")
        }
    }

    @Test("Lo translúcido se resuelve sobre su fondo; sin fondo, queda su tinta")
    func tonoTranslucido() throws {
        let clara = try #require(NSAppearance(named: .aqua)), medio = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.5)
        #expect(AspectoMotor.Tono(medio, con: clara, sobre: AspectoMotor.Tono(0xFFFFFF)) == AspectoMotor.Tono(0x808080))
        #expect(AspectoMotor.Tono(medio, con: clara) == AspectoMotor.Tono(0))
    }

    private func razon(_ a: AspectoMotor.Tono, _ b: AspectoMotor.Tono) -> Double {
        func luz(_ tono: AspectoMotor.Tono) -> Double {
            let c = tono.bytes.map { Double($0) / 255 }.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
        }
        let (x, y) = (luz(a), luz(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    @Test("Mientras se compone un acento o chino, las teclas son del método de entrada: Intro elige, no envía")
    func componer() throws {
        MotorFalso.empezar()
        let vista = try vista(Pestana())
        let intro = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true).flatMap(NSEvent.init(cgEvent:)))

        // Cada sinograma son tres bytes y una unidad; el emoji, cuatro y dos.
        vista.setMarkedText("你😀ni", selectedRange: NSRange(location: 3, length: 2), replacementRange: .init())
        #expect(vista.hasMarkedText() && vista.markedRange() == NSRange(location: 0, length: 5))
        vista.keyDown(with: intro)
        #expect(MotorFalso.escrito == ["marca 你😀ni 7-9"])

        vista.insertText("你好", replacementRange: .init())
        #expect(!vista.hasMarkedText())
        vista.keyDown(with: intro)
        #expect(MotorFalso.escrito.dropFirst() == ["marca  0-0", "texto 你好", "tecla 36"])

        // Al cambiar de teclado a medias, lo compuesto se queda.
        vista.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: .init())
        vista.unmarkText()
        #expect(MotorFalso.escrito.suffix(2) == ["marca  0-0", "texto ´"] && !vista.hasMarkedText())
    }

    @Test("Al ocultar lo que contiene el terminal, el motor se entera y suelta sus texturas")
    func ocultar() throws {
        MotorFalso.empezar()
        let vista = try vista(Pestana())
        let pestana = NSView()
        pestana.addSubview(vista)
        MotorFalso.vistos = []
        pestana.isHidden = true
        #expect(MotorFalso.vistos == [false])
        vista.cerrar()
    }

    private func portapapeles(_ llenar: (NSPasteboard) -> Void) -> NSPasteboard {
        let suyo = NSPasteboard.withUniqueName()
        suyo.clearContents()
        llenar(suyo)
        return suyo
    }

    @Test("Un archivo soltado escribe su ruta entera, con cada carácter especial protegido")
    func rutas() {
        let dos = portapapeles { $0.writeObjects([URL(filePath: "/tmp/Mi web (2)/año $1.txt") as NSURL, URL(filePath: "/tmp/b.png") as NSURL]) }
        #expect(VistaTerminal.archivos(en: dos) == .rutas(#"/tmp/Mi\ web\ \(2\)/año\ \$1.txt /tmp/b.png"#))
        dos.releaseGlobally()
    }

    @Test("Un carácter especial se protege aunque se junte con lo de al lado en una sola letra", arguments: [
        ("a \u{301}b", "a\\ \u{301}b"), ("a;\u{301}b", "a\\;\u{301}b"), ("a\u{D4E};b", "a\u{D4E}\\;b"), ("a$\u{200D}(b)", nil),
    ])
    func rutaConAcentos(nombre: String, escrito: String?) {
        let uno = portapapeles { $0.writeObjects([URL(filePath: "/tmp/" + nombre) as NSURL]) }
        let leido = VistaTerminal.archivos(en: uno)
        uno.releaseGlobally()
        guard let escrito else { #expect(leido == .rechazados); return }
        guard case let .rutas(ruta) = leido else { Issue.record("\(leido)"); return }
        #expect(Array(ruta.unicodeScalars) == Array(("/tmp/" + escrito).unicodeScalars))
    }

    @Test("Un nombre con un salto de línea no se escribe, tampoco como texto: el intérprete lo tomaría por una orden")
    func rutaConOrden() throws {
        let malo = portapapeles {
            $0.writeObjects([URL(filePath: "/tmp/a\nrm -rf b") as NSURL])
            $0.addTypes([.string], owner: nil)
            $0.setString("a\nrm -rf b", forType: .string)
        }
        #expect(VistaTerminal.archivos(en: malo) == .rechazados)
        MotorFalso.empezar(contando: [(Int32(BRIDA_SUCESO_TITULO), "pegado")])
        let pestana = Pestana()
        let vista = try vista(pestana)
        #expect(!vista.pegar(de: malo))
        #expect(pestana.visto.isEmpty, "no le ha llegado nada")
        malo.releaseGlobally()
        let texto = portapapeles { $0.setString("/tmp/no-es-un-archivo", forType: .string) }
        #expect(VistaTerminal.archivos(en: texto) == .ninguno)
        #expect(vista.pegar(de: texto))
        #expect(pestana.visto == ["título pegado"])
        texto.releaseGlobally()
        vista.cerrar()
    }

    @Test("Si el motor falla por dentro, el terminal se cierra y lo dice en vez de quedarse congelado")
    func motorRoto() throws {
        MotorFalso.empezar(espera: BRIDA_TERMINAL_ROTO)
        let pestana = Pestana()
        let vista = try vista(pestana)
        vista.pegar("x")
        let limite = Date(timeIntervalSinceNow: 5)
        while pestana.visto.isEmpty, Date() < limite { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
        #expect(pestana.visto == ["cortada conexion"])
        #expect(MotorFalso.cierres == 1)
    }
}

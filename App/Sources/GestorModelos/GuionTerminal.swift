#if BRIDA_TERMINAL_INTERNO
//
//  GuionTerminal.swift — maneja la ventana desde un archivo, sin tocar el teclado ni el portapapeles de la persona
//
//  Una orden por línea: espera MS · texto T · tecla CODIGO [MODS] · marca T · pega ARCHIVO · imagen PNG · busca TEXTO [PASO] · abre-buscar · letra N · raton DESDEX DESDEY HASTAX HASTAY · rueda DY ·
//  tamano AN AL · bambolea S · captura RUTA · memoria · cero · medidas · vigila · vigilado · latencia N · copia · segura · foco · todo · voz · candidatos · cierra · acaba · fin
//
//  Las teclas son `NSEvent` entregados a la ventana y la composición entra por `NSTextInputClient`, el mismo camino que usa macOS.
//

import AppKit
import GestorModelosCore
import Metal
import MotorTerminal

@MainActor
final class GuionTerminal {
    private let lineas: [String]
    private let nace = ProcessInfo.processInfo.systemUptime
    private unowned let app: TerminalInterno

    /// Lo que se nota como un tirón: el hilo principal parado y la espera entre dos fotogramas con salida nueva.
    private var vigia: Timer?
    private var paradoPeor = 0.0
    private var huecoPeor = 0.0

    init(_ archivo: URL, _ app: TerminalInterno) throws {
        lineas = try String(contentsOf: archivo, encoding: .utf8).split(separator: "\n").map(String.init)
        self.app = app
    }

    func anotar(_ texto: String) { FileHandle.standardOutput.write(Data((texto + "\n").utf8)) }

    func ejecutar() async {
        guard let ventana = app.ventana else { return }
        guard let terminal = app.terminal else {
            // Sin motor solo hay algo que ver.
            anotar("sin-terminal")
            await espera(500)
            for linea in lineas where linea.hasPrefix("captura ") { captura(String(linea.dropFirst("captura ".count)), ventana) }
            exit(0)
        }
        while !app.lista { await espera(10) }
        while terminal.medidas.fotogramas == 0 { await espera(5) }
        anotar("primer-fotograma-ms \(Int((ProcessInfo.processInfo.systemUptime - nace) * 1000))")
        for linea in lineas {
            let partes = linea.split(separator: " ", maxSplits: 1).map(String.init)
            let resto = partes.count > 1 ? partes[1] : ""
            let numeros = resto.split(separator: " ").compactMap { Double($0) }
            switch partes[0] {
            case "espera": await espera(numeros.first ?? 0)
            case "texto": for letra in resto { terminal.insertText(String(letra), replacementRange: .init()); await espera(4) }
            case "tecla": tecla(UInt16(numeros[0]), numeros.count > 1 ? UInt(numeros[1]) : 0, ventana)
            case "marca": terminal.setMarkedText(resto, selectedRange: NSRange(location: resto.utf16.count, length: 0), replacementRange: .init())
            case "pega":
                do { try terminal.pegar(String(contentsOfFile: resto, encoding: .utf8)) } catch { anotar("no-pega \(error)") }
            case "busca":
                let trozos = resto.split(separator: " ").map(String.init)
                let hallados = terminal.buscar(trozos.first ?? "", paso: trozos.dropFirst().first.flatMap { Int($0) } ?? 0)
                anotar("hallados \(hallados.actual) de \(hallados.total)")
            case "abre-buscar": terminal.pideBuscar?()
            case "letra": terminal.letra = numeros[0]
            case "oculta": terminal.isHidden = numeros[0] != 0
            case "tema": TemaActivo.compartido.aspecto = AspectoBrida(base: BaseEstilo(rawValue: resto) ?? .brida)
            case "imagen":
                do { anotar("imagen \(terminal.pegar(try Data(contentsOf: URL(filePath: resto)), tipo: "image/png"))") } catch { anotar("no-pega \(error)") }
            case "raton": await arrastra(numeros, ventana)
            case "rueda": rueda(numeros[0], ventana)
            case "tamano": ventana.setContentSize(NSSize(width: numeros[0], height: numeros[1]))
            case "bambolea": await bambolear(numeros[0], terminal, ventana)
            case "captura": captura(resto, ventana)
            case "memoria": memoria()
            case "cero": anotar("cpu-ms \(Int(cpu()))"); terminal.ponerMedidasACero()
            case "vigila": vigilar(terminal)
            case "vigilado":
                vigia?.invalidate()
                anotar(String(format: "hilo-principal-parado=%.0fms espera-entre-fotogramas=%.0fms", paradoPeor * 1000, huecoPeor * 1000))
            case "medidas":
                let m = terminal.medidas
                anotar("medidas fotogramas=\(m.fotogramas) peor=\(Self.decimas(m.ms_peor))ms superficies=\(m.superficies) "
                    + "celdas=\(m.columnas)x\(m.filas) cpu-ms=\(Int(cpu()))")
            case "latencia": await latencia(Int(numeros[0]), terminal, ventana)
            case "copia": terminal.alCopiar = { [weak self] in self?.anotar("copiado «\($0.prefix(400))»") }; terminal.copy(nil)
            case "segura": anotar("entrada-segura \(terminal.entradaSegura)")
            case "foco": terminal.fingeFoco = true
            case "todo":
                terminal.alCopiar = { [weak self] in self?.anotar("copiadas \($0.split(separator: "\n").count) líneas") }
                terminal.selectAll(nil)
                terminal.copy(nil)
            case "voz":
                voz(terminal, 0)
                anotar("foco:")
                terminal.accessibilityFocusedUIElement.map { voz($0, 13) }
            case "candidatos":
                let caja = terminal.convert(ventana.convertFromScreen(terminal.firstRect(forCharacterRange: terminal.markedRange(), actualRange: nil)), from: nil)
                anotar("candidatos en \(Int(caja.minX)),\(Int(caja.minY)) alto \(Int(caja.height))")
            case "cierra": ventana.contentView = nil; terminal.cerrar()
            case "acaba": terminal.terminarPrograma()
            case "fin":
                ventana.attachedSheet.map(ventana.endSheet)
                NSApp.terminate(nil)
            default: anotar("orden desconocida: \(linea)")
            }
        }
    }

    private func espera(_ ms: Double) async {
        await withCheckedContinuation { sigue in DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000) { sigue.resume() } }
    }

    private func tecla(_ codigo: UInt16, _ mods: UInt, _ ventana: NSWindow) {
        guard let evento = CGEvent(keyboardEventSource: nil, virtualKey: codigo, keyDown: true) else { return }
        evento.flags = CGEventFlags(rawValue: UInt64(mods))
        guard let ns = NSEvent(cgEvent: evento) else { return }
        ventana.firstResponder?.keyDown(with: ns)
    }

    private func evento(_ tipo: NSEvent.EventType, _ x: Double, _ y: Double, _ ventana: NSWindow) {
        let alto = ventana.contentView?.bounds.height ?? 0
        guard let e = NSEvent.mouseEvent(with: tipo, location: NSPoint(x: x, y: alto - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: ventana.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
        // Directo a la vista: con la app detrás, la ventana se quedaría el primer clic para activarse.
        guard let vista = ventana.contentView else { return }
        switch tipo {
        case .leftMouseDown: vista.mouseDown(with: e)
        case .leftMouseUp: vista.mouseUp(with: e)
        default: vista.mouseDragged(with: e)
        }
    }

    private func arrastra(_ n: [Double], _ ventana: NSWindow) async {
        evento(.leftMouseDown, n[0], n[1], ventana)
        for paso in 1 ... 10 {
            let t = Double(paso) / 10
            evento(.leftMouseDragged, n[0] + (n[2] - n[0]) * t, n[1] + (n[3] - n[1]) * t, ventana)
            await espera(16)
        }
        evento(.leftMouseUp, n[2], n[3], ventana)
    }

    private func rueda(_ dy: Double, _ ventana: NSWindow) {
        guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(dy), wheel2: 0, wheel3: 0),
              let pantalla = NSScreen.screens.first else { return }
        // Sobre el centro de la vista; Core Graphics cuenta desde arriba.
        e.location = CGPoint(x: ventana.frame.midX, y: pantalla.frame.height - ventana.frame.midY)
        guard let ns = NSEvent(cgEvent: e) else { return }
        app.terminal?.scrollWheel(with: ns)
    }

    /// Cambia el tamaño sin parar, a saltos: un segundo como quien arrastra el borde con prisa y otro como quien cambia de disposición.
    private func bambolear(_ segundos: Double, _ terminal: VistaTerminal, _ ventana: NSWindow) async {
        let fin = ProcessInfo.processInfo.systemUptime + segundos
        var cambios = 0
        defer { terminal.fingeArrastre = false }
        while case let quedan = fin - ProcessInfo.processInfo.systemUptime, quedan > 0 {
            let arrastra = Int(quedan) % 2 == 1
            if arrastra != terminal.fingeArrastre { terminal.fingeArrastre = arrastra }
            ventana.setContentSize(NSSize(width: .random(in: 420 ... 1400), height: .random(in: 260 ... 900)))
            cambios += 1
            await espera(.random(in: 4 ... 60))
        }
        anotar("cambios-de-tamano \(cambios)")
    }

    private func captura(_ ruta: String, _ ventana: NSWindow) {
        let proceso = Process()
        proceso.executableURL = URL(filePath: "/usr/sbin/screencapture")
        proceso.arguments = ["-x", "-o", "-l", String((ventana.attachedSheet ?? ventana).windowNumber), ruta]
        do { try proceso.run() } catch { return anotar("sin-captura \(error)") }
        proceso.waitUntilExit()
        anotar("captura \(ruta) \(proceso.terminationStatus)")
    }

    private func vigilar(_ terminal: VistaTerminal) {
        var ultimo = ProcessInfo.processInfo.systemUptime
        var vistos = terminal.medidas.con_salida
        var desde: TimeInterval?
        (paradoPeor, huecoPeor) = (0, 0)
        vigia = Timer.scheduledTimer(withTimeInterval: 0.002, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let ahora = ProcessInfo.processInfo.systemUptime
                self.paradoPeor = max(self.paradoPeor, ahora - ultimo)
                ultimo = ahora
                let van = terminal.medidas.con_salida
                guard van != vistos else { return }
                vistos = van
                if let desde { self.huecoPeor = max(self.huecoPeor, ahora - desde) }
                desde = ahora
            }
        }
    }

    /// Escribe letras de una en una y cuenta de la tecla al fotograma que la enseña ya presentado.
    private func latencia(_ veces: Int, _ terminal: VistaTerminal, _ ventana: NSWindow) async {
        var tiempos: [Double] = []
        for _ in 0 ..< veces {
            let antes = terminal.medidas.con_salida
            let desde = ProcessInfo.processInfo.systemUptime
            terminal.insertText("a", replacementRange: .init())
            while terminal.medidas.con_salida == antes, ProcessInfo.processInfo.systemUptime - desde < 0.5 { await espera(0.5) }
            tiempos.append((ProcessInfo.processInfo.systemUptime - desde) * 1000)
            await espera(60)
        }
        tiempos.sort()
        let (mediana, p95) = (tiempos[veces / 2], tiempos[Int(Double(veces) * 0.95)])
        anotar("latencia n=\(veces) mediana=\(Self.decimas(mediana))ms p95=\(Self.decimas(p95))ms")
    }

    private static func decimas(_ ms: Double) -> Double { (ms * 10).rounded() / 10 }

    /// Lo que VoiceOver encontraría dentro de la vista.
    private func voz(_ elemento: Any, _ nivel: Int) {
        guard nivel < 14, let e = elemento as? NSObject & NSAccessibilityProtocol else { return }
        let texto = [e.accessibilityLabel(), e.accessibilityTitle(), e.accessibilityValue() as? String]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " | ")
        if !texto.isEmpty { anotar("voz \(e.accessibilityRole()?.rawValue ?? "?"): \(texto.suffix(160).replacingOccurrences(of: "\n", with: "⏎"))") }
        (e.accessibilityChildren() ?? []).forEach { voz($0, nivel + 1) }
    }

    private func memoria() {
        var info = task_vm_info_data_t()
        var cuenta = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let bien = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(cuenta)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &cuenta)
            }
        }
        // Lo reservado en la tarjeta gráfica. Lo que Metal guarda un rato tras soltarlo sale solo en el total.
        let grafica = (MTLCreateSystemDefaultDevice()?.currentAllocatedSize ?? 0) / 1_048_576
        anotar("memoria-mb \(bien == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1) gráfica-mb \(grafica)")
    }

    private func cpu() -> Double {
        var uso = rusage()
        getrusage(RUSAGE_SELF, &uso)
        func ms(_ t: timeval) -> Double { Double(t.tv_sec) * 1000 + Double(t.tv_usec) / 1000 }
        return ms(uso.ru_utime) + ms(uso.ru_stime)
    }
}
#endif

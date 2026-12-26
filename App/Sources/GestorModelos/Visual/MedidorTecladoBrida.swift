//
//  MedidorTecladoBrida.swift — fotogramas durante flechas de XCTest
//
//  Solo se activa con `--medir-flechas=N`. XCUITest inicia el recorrido y la
//  app publica las flechas siguientes en su cola NSEvent, una por callback de
//  pantalla. Así los intervalos miden trabajo de UI, no la latencia IPC del runner.
//  No mide el arranque ni usa xctrace.
//

import AppKit
import QuartzCore

@MainActor
enum MedidorTecladoBrida {
    private static var enlace: CADisplayLink?
    private static let receptor = ReceptorFotogramas()
    private static var seccion = ""
    private static var filas = 0
    /// Cuenta las filas vigentes al terminar: una lista que cambia durante la medición
    /// (p. ej. la semilla sustituida por el catálogo real) invalida la muestra.
    private static var contadorFilas: (@MainActor () -> Int)?
    private static var objetivo = 0
    private static var eventos = 0
    private static var medicionIniciada = false
    private static var ultimoFotograma: CFTimeInterval?
    private static weak var ventanaMedida: NSWindow?
    private static var esperandoSiguienteFlecha = false
    private static var intervalosFotograma: [Double] = []
    /// Instantes (CACurrentMediaTime) de cada callback de pantalla durante la
    /// medición: junto con `intervalosFotograma` permite atribuir cada
    /// fotograma tardío al salto de lista que lo causó.
    private static var tiemposCallback: [CFTimeInterval] = []
    private static var refrescoNominalMS = 0.0
    private static var salida: URL?
    private static var preparando = false
    private static var inicioMedicion: CFTimeInterval = 0
    private static var esperaSegundos = 0.0
    private static var ultimaPublicacion: CFTimeInterval = 0
    /// Referencia de carga: sin teclado, una animación de capa trivial medida con el
    /// mismo displayLink y en la misma ejecución que la medición con flechas.
    private static var preparandoReferencia = false
    private static var modoReferencia = false
    private static let duracionReferencia: CFTimeInterval = 3
    private static var animacionReferencia: CALayer?
    /// Diagnóstico de la pulsación: evaluaciones de `body` por tipo de vista y
    /// duración del manejador de cada flecha, solo durante la medición.
    private static var evaluaciones: [String: Int] = [:]
    private static var duracionesManejadorMS: [Double] = []
    /// Coste por fila: filas construidas durante la medición y tiempo de construir la
    /// descripción de cada una (ms).
    private static var filasConstruidas = 0
    private static var duracionesFilaMS: [Double] = []

    /// Registra una construcción de fila que empezó en `inicio`.
    static func registrarFilaConstruida(inicio: CFTimeInterval) {
        guard medicionIniciada, enlace != nil else { return }
        filasConstruidas += 1
        duracionesFilaMS.append((CACurrentMediaTime() - inicio) * 1000)
    }

    /// Cuenta una evaluación de `body` si hay medición activa (barato fuera de ella).
    static func contarEvaluacion(_ nombre: String) {
        guard medicionIniciada, enlace != nil else { return }
        evaluaciones[nombre, default: 0] += 1
    }

    /// Registra cuánto tardó el manejador de una flecha (ms).
    static func registrarDuracionManejador(inicio: CFTimeInterval) {
        guard medicionIniciada, enlace != nil else { return }
        duracionesManejadorMS.append((CACurrentMediaTime() - inicio) * 1000)
    }
    /// Intervalo entre flechas publicadas (ms). 33 ms equivale a la repetición
    /// de teclado más rápida de macOS; `--medir-cadencia=0` publica una por fotograma.
    private static var cadenciaMS: Double { Double(ArgumentosCaptura.valor("medir-cadencia") ?? "") ?? 33 }

    private static var pedido: Int? {
        guard ArgumentosCaptura.esCaptura,
              let bruto = ArgumentosCaptura.valor("medir-flechas"),
              let numero = Int(bruto), numero > 0 else { return nil }
        return numero
    }

    /// Espera a que la semilla esté cargada y arma el enlace de la ventana real.
    static func prepararSiProcede(seccion: String, filas contarFilas: @escaping @MainActor () -> Int) {
        guard let numero = pedido, enlace == nil, !preparando else { return }
        preparando = true
        Task { @MainActor in
            defer { preparando = false }
            let objetivoFilas = Int(ArgumentosCaptura.valor("volumen-n") ?? "") ?? 1
            for _ in 0..<120 {
                if contarFilas() >= objetivoFilas { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard contarFilas() >= objetivoFilas, contarFilas() > 1, enlace == nil,
                  let ruta = ArgumentosCaptura.valor("medir-salida"),
                  let temporal = ProcessInfo.processInfo.environment["BRIDA_TMP"],
                  let ventana = NSApp.keyWindow
                    ?? NSApp.windows.first(where: { $0.isVisible }) else { return }
            let raiz = URL(fileURLWithPath: temporal, isDirectory: true).standardizedFileURL.path + "/"
            let destino = URL(fileURLWithPath: ruta).standardizedFileURL
            guard destino.path.hasPrefix(raiz) else { return }
            self.seccion = seccion
            self.filas = contarFilas()
            self.contadorFilas = contarFilas
            self.objetivo = numero
            self.salida = destino
            self.ventanaMedida = ventana
            let nuevo = ventana.displayLink(target: receptor,
                                             selector: #selector(ReceptorFotogramas.actualizar(_:)))
            nuevo.add(to: .main, forMode: .common)
            enlace = nuevo
            // Diagnóstico sin runner: la propia app publica la primera flecha
            // tras `--medir-espera` segundos.
            if ArgumentosCaptura.valor("medir-auto") != nil {
                let pausa = Double(ArgumentosCaptura.valor("medir-espera") ?? "") ?? 3
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(pausa))
                    publicarSiguienteFlechaSiHaceFalta()
                }
            }
        }
    }

    /// Referencia de carga sin teclado (`--medir-referencia=<ruta>`): con la lista ya
    /// cargada, una rotación de capa trivial corre `duracionReferencia` segundos y su
    /// displayLink se informa con el mismo formato que la medición de flechas. Así el
    /// criterio con teclado se juzga frente a la carga real de esa misma ejecución.
    static func prepararReferenciaSiProcede(filas contarFilas: @escaping @MainActor () -> Int) {
        guard let ruta = ArgumentosCaptura.valor("medir-referencia"), enlace == nil,
              !preparandoReferencia else { return }
        preparandoReferencia = true
        Task { @MainActor in
            defer { preparandoReferencia = false }
            let objetivoFilas = Int(ArgumentosCaptura.valor("volumen-n") ?? "") ?? 1
            for _ in 0..<120 {
                if contarFilas() >= objetivoFilas { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard contarFilas() >= objetivoFilas, enlace == nil,
                  let temporal = ProcessInfo.processInfo.environment["BRIDA_TMP"],
                  let ventana = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }),
                  let raizVista = ventana.contentView else { return }
            let raiz = URL(fileURLWithPath: temporal, isDirectory: true).standardizedFileURL.path + "/"
            let destino = URL(fileURLWithPath: ruta).standardizedFileURL
            guard destino.path.hasPrefix(raiz) else { return }
            self.seccion = "referencia-sin-teclado"
            self.filas = contarFilas()
            self.contadorFilas = contarFilas
            self.salida = destino
            self.modoReferencia = true
            self.ventanaMedida = ventana
            self.medicionIniciada = true
            self.inicioMedicion = CACurrentMediaTime()
            self.ultimoFotograma = nil
            self.intervalosFotograma.removeAll(keepingCapacity: true)
            self.tiemposCallback.removeAll(keepingCapacity: true)
            self.refrescoNominalMS = 0
            raizVista.wantsLayer = true
            let capa = CALayer()
            capa.frame = CGRect(x: 8, y: 8, width: 16, height: 16)
            capa.backgroundColor = NSColor.systemTeal.cgColor
            raizVista.layer?.addSublayer(capa)
            let giro = CABasicAnimation(keyPath: "transform.rotation.z")
            giro.fromValue = 0
            giro.toValue = 2 * Double.pi
            giro.duration = 1
            giro.repeatCount = .infinity
            capa.add(giro, forKey: "referencia")
            animacionReferencia = capa
            let nuevo = ventana.displayLink(target: receptor,
                                             selector: #selector(ReceptorFotogramas.actualizar(_:)))
            nuevo.add(to: .main, forMode: .common)
            enlace = nuevo
        }
    }

    /// Lo llama el modificador de cada fila al recibir una flecha real de XCTest
    /// o del teclado; cada evento se compara con su siguiente callback de pantalla.
    static func registrarFlechaDeTeclado() {
        guard enlace != nil, eventos < objetivo else { return }
        if !medicionIniciada {
            medicionIniciada = true
            // Pausa opcional tras la tecla de XCUITest: el runner espera al reposo
            // de la app y consulta su árbol de accesibilidad justo después de
            // teclear; esas consultas bloquean la hebra principal y no son coste
            // de la unidad. La medición empieza cuando el runner ya no interviene.
            esperaSegundos = ArgumentosCaptura.valor("medir-auto") != nil
                ? 0 : Double(ArgumentosCaptura.valor("medir-espera") ?? "") ?? 0
            inicioMedicion = CACurrentMediaTime() + esperaSegundos
            ultimoFotograma = nil
            intervalosFotograma.removeAll(keepingCapacity: true)
            tiemposCallback.removeAll(keepingCapacity: true)
            refrescoNominalMS = 0
        }
        esperandoSiguienteFlecha = false
        eventos += 1
        if eventos == 1 {
            evaluaciones.removeAll()
            duracionesManejadorMS.removeAll()
            filasConstruidas = 0
            duracionesFilaMS.removeAll()
        }
    }

    fileprivate static func registrarFotograma(_ enlace: CADisplayLink) {
        guard medicionIniciada else { return }
        let ahora = CACurrentMediaTime()
        guard ahora >= inicioMedicion else { return }
        let periodo = max(0, enlace.targetTimestamp - enlace.timestamp) * 1000
        if periodo > 0 { refrescoNominalMS = periodo }
        if let ultimoFotograma {
            intervalosFotograma.append(max(0, ahora - ultimoFotograma) * 1000)
        }
        ultimoFotograma = ahora
        tiemposCallback.append(ahora)
        if modoReferencia {
            guard ahora - inicioMedicion >= duracionReferencia else { return }
            enlace.invalidate()
            self.enlace = nil
            animacionReferencia?.removeAllAnimations()
            escribirInforme()
            return
        }
        guard eventos >= objetivo else {
            publicarSiguienteFlechaSiHaceFalta()
            return
        }
        enlace.invalidate()
        self.enlace = nil
        escribirInforme()
    }

    /// Inyecta solo dentro de la ventana que armó la medición. Cada tecla pasa
    /// por el mismo sistema de eventos y el mismo manejador que el teclado real.
    private static func publicarSiguienteFlechaSiHaceFalta() {
        guard eventos < objetivo, !esperandoSiguienteFlecha,
              (CACurrentMediaTime() - ultimaPublicacion) * 1000 >= cadenciaMS,
              let ventanaMedida,
              let tecla = NSEvent.keyEvent(with: .keyDown,
                                           location: .zero,
                                           modifierFlags: [],
                                           timestamp: CACurrentMediaTime(),
                                           windowNumber: ventanaMedida.windowNumber,
                                           context: nil,
                                           characters: "\u{F701}",
                                           charactersIgnoringModifiers: "\u{F701}",
                                           isARepeat: true,
                                           keyCode: 125) else { return }
        esperandoSiguienteFlecha = true
        ultimaPublicacion = CACurrentMediaTime()
        NSApp.postEvent(tecla, atStart: false)
    }

    private static func escribirInforme() {
        func percentil(_ muestras: [Double], _ fraccion: Double) -> Double {
            let ordenadas = muestras.sorted()
            guard !ordenadas.isEmpty else { return 0 }
            let indice = min(ordenadas.count - 1,
                             Int((Double(ordenadas.count - 1) * fraccion).rounded(.up)))
            return ordenadas[indice]
        }
        let sobre16 = intervalosFotograma.filter { $0 > 16.7 }
        let sobre33 = intervalosFotograma.filter { $0 > 33.0 }
        // Atribución por salto: cada fotograma >33 ms se atribuye al último
        // salto pedido en o antes del final de su ventana (t_salto ≤ T_k+1): el
        // trabajo del salto retrasa el primer callback posterior al pedido. La
        // marca del salto cae en el borde de la ventana (±1 ms), así que la
        // contención estricta «t dentro de [T_k, T_k+1]» fallaba en el límite.
        // Δ = inicio de la ventana − pedido del salto; Δ≈0 ms confirma que el
        // salto causó el fotograma lento.
        var atribucionPorSalto = ""
        if !modoReferencia {
            let saltos = DesplazadorFocoFilasBrida.tiemposSaltos.filter { $0 >= inicioMedicion }
            var sobre33PorSalto = [Int](repeating: 0, count: saltos.count)
            var maximoPorSalto = [Double](repeating: 0, count: saltos.count)
            var deltaMinPorSalto = [Double](repeating: .greatestFiniteMagnitude, count: saltos.count)
            var deltaGlobalMin: Double?
            var deltaGlobalMax: Double?
            var sobre33SinSalto = 0
            for k in intervalosFotograma.indices where intervalosFotograma[k] > 33.0 {
                let finVentana = tiemposCallback[k + 1]
                guard let numero = saltos.lastIndex(where: { $0 <= finVentana }) else {
                    sobre33SinSalto += 1
                    continue
                }
                sobre33PorSalto[numero] += 1
                maximoPorSalto[numero] = max(maximoPorSalto[numero], intervalosFotograma[k])
                let delta = (tiemposCallback[k] - saltos[numero]) * 1000
                deltaMinPorSalto[numero] = min(deltaMinPorSalto[numero], delta)
                deltaGlobalMin = deltaGlobalMin.map { min($0, delta) } ?? delta
                deltaGlobalMax = deltaGlobalMax.map { max($0, delta) } ?? delta
            }
            var lineasAtribucion = ["atribución por salto (marca temporal por salto de lista): \(saltos.count) saltos pedidos dentro de la medición"]
            var saltosQueCumplen = 0
            for (numero, tSalto) in saltos.enumerated() {
                if sobre33PorSalto[numero] <= 1 && maximoPorSalto[numero] <= 180.0 { saltosQueCumplen += 1 }
                let deltaTexto = sobre33PorSalto[numero] > 0
                    ? String(format: "; Δ mínimo a su fotograma: %.1f ms", deltaMinPorSalto[numero])
                    : ""
                lineasAtribucion.append("salto \(numero + 1): pedido en t=+\(String(format: "%.3f", tSalto - inicioMedicion)) s; fotogramas >33 ms atribuidos: \(sobre33PorSalto[numero]); máximo atribuido: \(String(format: "%.2f", maximoPorSalto[numero])) ms\(deltaTexto)")
            }
            lineasAtribucion.append("fotogramas >33 ms sin ningún salto pedido en o antes de su ventana: \(sobre33SinSalto)")
            if let dMin = deltaGlobalMin, let dMax = deltaGlobalMax {
                lineasAtribucion.append(String(format: "Δ pedido→ventana de los fotogramas lentos atribuidos (ms): mínimo %.1f, máximo %.1f", dMin, dMax))
            }
            lineasAtribucion.append("saltos que cumplen el criterio del usuario (≤1 fotograma >33 ms y máximo ≤180 ms): \(saltosQueCumplen) de \(saltos.count)")
            atribucionPorSalto = lineasAtribucion.joined(separator: "\n")
        }
        let texto = """
        sección: \(seccion)
        filas: \(filas)
        filas al terminar: \(contadorFilas?() ?? -1)
        desplazamientos pedidos a la lista: \(DesplazadorFocoFilasBrida.totalDesplazamientos)
        espera previa tras la tecla de XCUITest (s): \(String(format: "%.1f", esperaSegundos))
        cadencia entre flechas (ms): \(String(format: "%.0f", cadenciaMS))
        flechas de teclado recibidas: \(eventos)
        fotogramas de refresco observados durante los movimientos: \(intervalosFotograma.count + 1)
        intervalo real entre callbacks displayLink (ms): p50=\(String(format: "%.2f", percentil(intervalosFotograma, 0.50))) p95=\(String(format: "%.2f", percentil(intervalosFotograma, 0.95))) p99=\(String(format: "%.2f", percentil(intervalosFotograma, 0.99))) máximo=\(String(format: "%.2f", intervalosFotograma.max() ?? 0))
        fotogramas tardíos >16,7 ms: \(sobre16.count)
        fotogramas tardíos >33 ms: \(sobre33.count)
        distribución de intervalos (ms): \(intervalosFotograma.map { String(format: "%.2f", $0) }.joined(separator: ","))
        refresco nominal observado (ms): \(String(format: "%.2f", refrescoNominalMS))
        evaluaciones de body durante la medición: \(evaluaciones.values.reduce(0, +)) (\(evaluaciones.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")))
        filas construidas durante la medición: \(filasConstruidas) (por flecha: \(String(format: "%.1f", Double(filasConstruidas) / Double(max(1, eventos)))))
        construcción de fila (ms): p50=\(String(format: "%.2f", percentil(duracionesFilaMS, 0.50))) máximo=\(String(format: "%.2f", duracionesFilaMS.max() ?? 0)) muestras=\(duracionesFilaMS.count)
        manejador de flecha (ms): p50=\(String(format: "%.2f", percentil(duracionesManejadorMS, 0.50))) máximo=\(String(format: "%.2f", duracionesManejadorMS.max() ?? 0)) muestras=\(duracionesManejadorMS.count)
        \(atribucionPorSalto)
        método: \(modoReferencia ? "referencia de carga: rotación de capa trivial sin teclado durante \(Int(duracionReferencia)) s, con el mismo NSWindow.displayLink que la medición de flechas" : "NSWindow.displayLink en la hebra principal; XCUITest inicia una secuencia continua de NSEvent de flecha abajo en la ventana de Brida; medición limitada al movimiento por foco, sin xctrace ni arranque de ayudante")
        """
        guard let salida else { return }
        do {
            try FileManager.default.createDirectory(at: salida.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try texto.write(to: salida, atomically: true, encoding: .utf8)
        } catch {
            FileHandle.standardError.write(("No se pudo escribir la medición: \(error)\n" + texto + "\n")
                .data(using: .utf8) ?? Data())
        }
    }
}

@MainActor
private final class ReceptorFotogramas: NSObject {
    @objc func actualizar(_ enlace: CADisplayLink) {
        MedidorTecladoBrida.registrarFotograma(enlace)
    }
}

//
//  MovimientoBridaTests — lenguaje de movimiento, botón de plegar animado y
//  presupuesto de movimiento.
//

import AppKit
import Foundation
import Testing
@testable import GestorModelos

@Suite("Movimiento de Brida", .estadoCompartidoEnSerie)
struct MovimientoBridaTests {
    private nonisolated static let raizApp = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let raiz = raizApp.appendingPathComponent("Sources/GestorModelos")
    private nonisolated static let raizSources = raizApp.appendingPathComponent("Sources")

    private func fuente(_ relativa: String) throws -> String {
        try String(contentsOf: Self.raiz.appendingPathComponent(relativa), encoding: .utf8)
    }

    /// Código sin comentarios de línea, para no confundir prosa con curvas.
    private func codigo(_ relativa: String) throws -> String {
        try fuente(relativa).split(separator: "\n", omittingEmptySubsequences: false).map { linea in
            guard let comentario = linea.range(of: "//") else { return String(linea) }
            return String(linea[..<comentario.lowerBound])
        }.joined(separator: "\n")
    }

    private nonisolated func codigoSource(_ relativa: String) throws -> String {
        let url = Self.raizSources.appendingPathComponent(relativa)
        return try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false).map { linea in
                guard let comentario = linea.range(of: "//") else { return String(linea) }
                return String(linea[..<comentario.lowerBound])
            }.joined(separator: "\n")
    }

    private nonisolated func fuentesSwift() throws -> [String] {
        let enumerador = try #require(FileManager.default.enumerator(
            at: Self.raizSources, includingPropertiesForKeys: nil
        ))
        return enumerador.compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
            .map { String($0.path.dropFirst(Self.raizSources.path.count + 1)) }
            .sorted()
    }

    @Test("Tokens: rápido 0,12, estándar 0,20, entrada 0,28, salida 0,16 y pulsación 0,98")
    func tokens() {
        #expect(MovimientoBrida.rapido == 0.12)
        #expect(MovimientoBrida.estandar == 0.20)
        #expect(MovimientoBrida.entrada == 0.28)
        #expect(MovimientoBrida.salida == 0.16)
        #expect(MovimientoBrida.salida < MovimientoBrida.entrada)
        #expect(MovimientoBrida.escalaPulsacion == 0.98)
        // Todo por debajo de 300 ms.
        #expect(MovimientoBrida.Token.allCases.allSatisfy { $0.duracion < 0.3 })
    }

    @Test("Reducir movimiento: el movimiento desaparece y el fundido se conserva")
    func reducirMovimiento() {
        for token in MovimientoBrida.Token.allCases {
            #expect(MovimientoBrida.movimiento(token, reducir: true) == nil)
            #expect(MovimientoBrida.movimiento(token, reducir: false) == MovimientoBrida.muelle(token))
            #expect(MovimientoBrida.fundido(token, reducir: false) == MovimientoBrida.muelle(token))
            #expect(MovimientoBrida.fundido(token, reducir: true) != MovimientoBrida.muelle(token))
        }
    }

    @Test("Los muelles de MovimientoBrida no tienen rebote")
    func sinRebote() throws {
        let texto = try codigo("Visual/MovimientoBrida.swift")
        #expect(texto.contains("caracter.animacion(token.base)"))
        for prohibida in [".bouncy", ".snappy", "interactiveSpring", "interpolatingSpring", "bounce: 0."] {
            #expect(!texto.contains(prohibida), "MovimientoBrida usa \(prohibida)")
        }
    }

    /// Recorre las dos fuentes SwiftPM. Los efectos nuevos usan
    /// MovimientoBrida; las implementaciones especializadas, el token legado de
    /// Estilo y el filtro de magnificación mantienen sus APIs explícitas.
    @Test("Sin curvas sueltas en todo Sources")
    nonisolated func sinCurvasSueltas() throws {
        let patronCurva = try Regex(
            #"\.(easeIn|easeOut|easeInOut|linear|spring|snappy|smooth|bouncy|interactiveSpring|interpolatingSpring)\b|duration:|(?:^|[^A-Za-z])Animation\("#
        )
        let patronUso = try Regex(#"\bwithAnimation\(|\.animation\("#)
        for archivo in try fuentesSwift() {
            let texto = try codigoSource(archivo)
            for linea in texto.split(separator: "\n", omittingEmptySubsequences: false) {
                let fuente = String(linea)
                let usaToken = fuente.contains("MovimientoBrida.") || fuente.contains("TransicionTarjetaFicha.animacion(")
                    || fuente.contains(".animation(animacion, value: superposiciones") || fuente.contains("animacionFicha")
                let hallazgosCurva = fuente.matches(of: patronCurva).map { String(fuente[$0.range]) }
                let curvaNativa = archivo == "GestorModelos/Visual/MovimientoBrida.swift"
                    || archivo.hasPrefix("GestorModelosCore/Movimiento/")
                    || (archivo == "GestorModelos/Visual/EsqueletosBrida.swift"
                        && fuente.contains("PulsoEsqueleto.semiciclo"))
                    || (archivo == "GestorModelos/Visual/BarrasDesplazamientoBrida.swift"
                        && fuente.contains(#"CABasicAnimation(keyPath: "opacity")"#))
                    || (archivo == "GestorModelos/Visual/FondoBrida.swift"
                        && (fuente.contains("magnificationFilter = .linear")
                            || fuente.contains("CAMediaTimingFunction(name: .linear)")))
                #expect(curvaNativa || hallazgosCurva.isEmpty,
                        "\(archivo) tiene curvas sin centralizar: \(hallazgosCurva)")

                let hallazgosUso = fuente.matches(of: patronUso).map { String(fuente[$0.range]) }
                #expect(hallazgosUso.isEmpty || usaToken || archivo == "GestorModelos/Visual/MovimientoBrida.swift",
                        "\(archivo) anima fuera de MovimientoBrida: \(hallazgosUso)")
            }
        }
    }

    @Test("La mira se dibuja debajo de las filas y nunca sale del margen", arguments: [CGFloat(4), 8])
    func miraEnElMargen(margen: CGFloat) throws {
        let texto = try codigo("Visual/MiraNavegador.swift")
        #expect(texto.contains(".backgroundPreferenceValue(") && !texto.contains(".overlay"))

        let alto: CGFloat = 600
        for puntero in stride(from: CGFloat(-20), through: 620, by: 7) {
            for fila in [nil, 40...68, -10...18, 590...618] as [ClosedRange<CGFloat>?] {
                let marco = CursorNavegador.marco(puntero: puntero, fila: fila, margen: margen, alto: alto)
                #expect(marco.minX >= 0 && marco.maxX <= margen)
                #expect(marco.minY >= 0 && marco.maxY <= alto)
            }
        }
        // Sobre una fila ocupa su alto; entre filas, una marca corta a la altura del puntero.
        let enFila = CursorNavegador.marco(puntero: 50, fila: 40...68, margen: margen, alto: alto)
        #expect(enFila.minY == 40 && enFila.height == 28)
        let suelta = CursorNavegador.marco(puntero: 100, fila: nil, margen: margen, alto: alto)
        #expect(suelta.midY == 100 && suelta.height == CursorNavegador.altoSuelto)
    }

    @Test("La mira no repinta con los movimientos menores que su salto")
    func miraAEscalones() {
        #expect(Set(stride(from: CGFloat(98.5), to: 101.5, by: 0.5).map(CursorNavegador.escalon)) == [100])
    }

    @Test("La barra se pliega con un ancho fijo por dentro y sin existir para el teclado")
    func plegadoSinRecolocar() throws {
        let texto = try codigo("ShellView.swift")
        #expect(texto.contains(".modifier(PlegadoNavegador(progreso: progresoBarra))"))
        #expect(texto.contains("? Estilo.anchoNavegadorCompacto : Estilo.anchoNavegador)"))
        #expect(texto.contains(".fixedSize(horizontal: true, vertical: false)"))
        #expect(texto.contains(".disabled(barraPlegada)"))
        #expect(texto.contains(".accessibilityHidden(barraPlegada)"))
        #expect(texto.contains("matchedGeometryEffect(id: \"seleccionNavegacion\""))
    }

    // MARK: - Icono de plegar

    @Test("El icono recorre sus fotogramas en orden y abierto es px-layout.svg")
    func fotogramasIcono() throws {
        let ultimo = IconoPlegarNavegacion.columnasDivisor.count - 1
        #expect(IconoPlegarNavegacion.fotograma(0) == 0)
        #expect(IconoPlegarNavegacion.fotograma(1) == ultimo)
        #expect(IconoPlegarNavegacion.fotograma(-0.2) == 0)
        #expect(IconoPlegarNavegacion.fotograma(1.2) == ultimo)
        var previo = 0
        for paso in 0...100 {
            let f = IconoPlegarNavegacion.fotograma(CGFloat(paso) / 100)
            #expect(f >= previo && f - previo <= 1, "salto de fotograma en \(paso)")
            previo = f
        }
        // Todos los fotogramas son distintos.
        let formas = (0...ultimo).map { Set(Self.mapa(IconoPlegarNavegacion.pixeles(fotograma: $0))) }
        #expect(Set(formas).count == formas.count)

        // Abierto coincide píxel a píxel con el pixelarticon `layout`.
        #expect(IconoBrida.plegarNavegacion.archivo == "layout")
        let url = try #require(RecursosBrida.url("px-layout.svg") ?? RecursosBrida.url("Iconos/px-layout.svg"))
        let imagen = try #require(NSImage(contentsOf: url))
        #expect(Set(Self.rasterizar(imagen)) == formas[ultimo])
    }

    private static func mapa(_ rects: [(x: Int, y: Int, ancho: Int, alto: Int)]) -> [Int] {
        rects.flatMap { r in
            (r.y..<(r.y + r.alto)).flatMap { y in (r.x..<(r.x + r.ancho)).map { y * 24 + $0 } }
        }
    }

    /// Píxeles encendidos del SVG en la rejilla de 24 px (origen arriba a la izquierda).
    private static func rasterizar(_ imagen: NSImage) -> [Int] {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 24, pixelsHigh: 24, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return [] }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        imagen.draw(in: NSRect(x: 0, y: 0, width: 24, height: 24))
        NSGraphicsContext.restoreGraphicsState()
        var encendidos: [Int] = []
        for y in 0..<24 {
            for x in 0..<24 where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 {
                encendidos.append(y * 24 + x)
            }
        }
        return encendidos
    }

    // MARK: - Presupuesto

    @Test("El contador vuelve a cero y nunca baja de cero")
    @MainActor
    func contador() {
        let contador = ContadorMovimiento()
        contador.empieza()
        contador.empieza()
        #expect(contador.activas == 2)
        contador.termina()
        contador.termina()
        contador.termina()
        #expect(contador.activas == 0)
        #expect(contador.total == 2)
        // Sin animación (Reducir movimiento) el cambio es instantáneo y no cuenta.
        let antes = ContadorMovimiento.compartido.total
        var valor = 0
        MovimientoBrida.animar(nil) { valor = 1 }
        #expect(valor == 1)
        #expect(ContadorMovimiento.compartido.total == antes)
    }
}

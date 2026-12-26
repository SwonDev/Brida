//
//  Mudanza.swift — las rutas que cambian cuando una carpeta de Brida pasa de un disco a otro
//
//  Copiar los archivos no basta: hay enlaces simbólicos, entornos de Python y catálogos que nombran la biblioteca
//  por su ruta absoluta. Aquí se decide a qué ruta nueva equivale cada una. Sin efectos: solo texto y `realpath`.
//

import Darwin
import Foundation

/// Una carpeta que cambia de sitio.
public struct Mudanza: Codable, Equatable, Sendable {
    public let de: String
    public let a: String
    /// Rutas relativas que se quedan donde están: lo que apunte a ellas no cambia.
    public let seQuedan: [String]

    public init(de: String, a: String, seQuedan: [String] = []) {
        self.de = de
        self.a = a
        self.seQuedan = seQuedan
    }
}

/// Las carpetas que se mueven en un mismo cambio de disco.
struct Mudanzas: Sendable {
    private struct Origen: Sendable {
        let mudanza: Mudanza
        /// La carpeta escrita como la nombra la configuración y como la ve el sistema (`/var` y `/private/var`).
        let formas: [[String]]
        let real: [String]
    }

    private let origenes: [Origen]

    init(_ mudanzas: [Mudanza]) {
        origenes = mudanzas.map { mudanza in
            let texto = Self.tramos(mudanza.de), real = Self.tramos(Self.rutaReal(mudanza.de) ?? mudanza.de)
            return Origen(mudanza: mudanza, formas: texto == real ? [texto] : [texto, real], real: real)
        }
    }

    // MARK: Rutas

    /// Dónde queda `ruta`, si está dentro de una carpeta que se mueve y no es de lo que se queda.
    func nueva(_ ruta: String) -> String? {
        localizar(ruta).map { ($0.relativa.isEmpty ? [$0.mudanza.a] : [$0.mudanza.a, $0.relativa]).joined(separator: "/") }
    }

    /// Lo que debe decir en la copia un enlace que está en `carpeta` (absoluta, en el origen). `nil`: no cambia.
    ///
    /// Dentro de la misma carpeta queda relativo, y así aguanta la mudanza siguiente; hacia otra que también se
    /// mueve, absoluto. Un relativo que sale de su carpeta deja de valer en el otro disco: pasa a absoluto.
    func enlace(_ apunta: String, en carpeta: String) -> String? {
        let esAbsoluto = apunta.hasPrefix("/")
        let absoluta = esAbsoluto ? apunta : carpeta + "/" + apunta
        guard let propia = localizar(carpeta) else { return nil }
        guard let destino = localizar(absoluta) else {
            return esAbsoluto ? nil : "/" + Self.tramos(absoluta).joined(separator: "/")
        }
        guard destino.mudanza == propia.mudanza else { return nueva(absoluta) }
        if !esAbsoluto, !Self.sale(apunta, desde: propia.relativa) { return nil }
        return Self.relativa(de: propia.relativa, a: destino.relativa)
    }

    /// `pyvenv.cfg` guarda por ruta absoluta el Python del entorno (`home = …`): sin cambiarla, el motor no arranca
    /// en cuanto se borra el origen. `nil`: el texto no nombra nada que se mueva.
    func entornoPython(_ texto: String) -> String? {
        var cambia = false
        let lineas = texto.components(separatedBy: "\n").map { linea -> String in
            guard let igual = linea.firstIndex(of: "=") else { return linea }
            let valor = linea[linea.index(after: igual)...].trimmingCharacters(in: .whitespaces)
            guard valor.hasPrefix("/"), let nuevo = nueva(valor) else { return linea }
            cambia = true
            return "\(linea[..<igual])= \(nuevo)"
        }
        return cambia ? lineas.joined(separator: "\n") : nil
    }

    /// Cambia en un JSON las cadenas que son una ruta de lo que se mueve (o `--opción=ruta`), sin tocar nada más del
    /// texto: el orden y el formato los puso el backend. `nil`: no había ninguna.
    func json(_ texto: String, carpetaPersonal: String) -> String? {
        guard let cadenas = try? NSRegularExpression(pattern: #"(?<=["=])(?:~|\$HOME|\$\{HOME\})?/[^"\\]*(?=")"#) else { return nil }
        var salida = "", final = texto.startIndex, cambia = false
        for hallada in cadenas.matches(in: texto, range: NSRange(texto.startIndex..., in: texto)) {
            guard let rango = Range(hallada.range, in: texto) else { continue }
            var ruta = String(texto[rango])
            for prefijo in ["~/", "$HOME/", "${HOME}/"] where ruta.hasPrefix(prefijo) {
                ruta = carpetaPersonal + "/" + ruta.dropFirst(prefijo.count)
            }
            guard let nueva = nueva(ruta), !nueva.contains(where: { $0 == "\"" || $0 == "\\" }) else { continue }
            salida += texto[final..<rango.lowerBound] + nueva
            final = rango.upperBound
            cambia = true
        }
        return cambia ? salida + texto[final...] : nil
    }

    private func localizar(_ ruta: String) -> (mudanza: Mudanza, relativa: String)? {
        let tramos = Self.tramos(ruta)
        if let hallada = localizar(tramos, por: \.formas) { return hallada }
        // Por un atajo de otra carpeta también se llega: se resuelve todo menos el último tramo, que puede ser un enlace.
        guard let ultimo = tramos.last,
              let carpeta = Self.rutaReal("/" + tramos.dropLast().joined(separator: "/")) else { return nil }
        return localizar(Self.tramos(carpeta) + [ultimo]) { [$0.real] }
    }

    private func localizar(_ tramos: [String], por formas: (Origen) -> [[String]]) -> (mudanza: Mudanza, relativa: String)? {
        let halladas = origenes.flatMap { origen in formas(origen).map { (origen.mudanza, $0) } }
            .filter { Self.empieza(tramos, por: $0.1) }
        guard let (mudanza, base) = halladas.max(by: { $0.1.count < $1.1.count }) else { return nil }
        let dentro = Array(tramos.dropFirst(base.count))
        guard !mudanza.seQuedan.contains(where: { Self.empieza(dentro, por: Self.tramos($0)) }) else { return nil }
        return (mudanza, dentro.joined(separator: "/"))
    }

    // MARK: Texto de las rutas

    /// Los tramos de una ruta, con `.` y `..` resueltos por texto.
    static func tramos(_ ruta: String) -> [String] {
        ruta.split(separator: "/").reduce(into: []) { tramos, tramo in
            switch tramo {
            case ".": break
            case "..": _ = tramos.popLast()
            default: tramos.append(String(tramo))
            }
        }
    }

    /// macOS no distingue mayúsculas en estas rutas.
    private static func empieza(_ tramos: [String], por base: [String]) -> Bool {
        tramos.count >= base.count && zip(tramos, base).allSatisfy { $0.caseInsensitiveCompare($1) == .orderedSame }
    }

    private static func sale(_ apunta: String, desde relativa: String) -> Bool {
        var nivel = tramos(relativa).count
        for tramo in apunta.split(separator: "/") where tramo != "." {
            nivel += tramo == ".." ? -1 : 1
            if nivel < 0 { return true }
        }
        return false
    }

    private static func relativa(de carpeta: String, a destino: String) -> String {
        let desde = tramos(carpeta), hasta = tramos(destino)
        let comunes = zip(desde, hasta).prefix { $0 == $1 }.count
        let salida = Array(repeating: "..", count: desde.count - comunes) + hasta.dropFirst(comunes)
        return salida.isEmpty ? "." : salida.joined(separator: "/")
    }

    private static func rutaReal(_ ruta: String) -> String? {
        guard let real = realpath(ruta, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }
}

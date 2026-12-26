//
//  FormulaChatVLM.swift — las fórmulas de una respuesta, leídas de LaTeX
//
//  Lee el LaTeX que escriben los modelos: fracciones, raíces, índices, sumatorios, letras griegas, matrices y casos. Lo
//  que no conoce no se adivina: la fórmula se enseña tal como vino. Dentro de una frase va en línea; sola, a su tamaño.
//

import Foundation

nonisolated indirect enum PiezaFormula: Equatable, Sendable {
    /// Una variable, en cursiva.
    case variable(String)
    /// Cifras, letras griegas mayúsculas, nombres de función.
    case recta(String)
    /// Con aire a los lados: `=`, `+`, `→`.
    case signo(String)
    case grupo([PiezaFormula])
    case indices(PiezaFormula, sub: PiezaFormula?, sup: PiezaFormula?)
    /// Un sumatorio o un límite: sus índices van debajo y encima.
    case grande(String, sub: PiezaFormula?, sup: PiezaFormula?)
    case fraccion(PiezaFormula, PiezaFormula)
    case raiz(PiezaFormula, indice: PiezaFormula?)
    case acento(PiezaFormula, String)
    case delimitado(String, PiezaFormula, String)
    case matriz([[PiezaFormula]], abre: String, cierra: String, alineada: Bool)
    case hueco(Double)
}

nonisolated enum LectorFormula {
    /// `nil` si lleva algo que no se sabe dibujar.
    static func leer(_ latex: String) -> PiezaFormula? {
        guard latex.utf8.count <= 4_000 else { return nil }
        var lector = Lector(latex)
        guard let piezas = lector.piezas(hasta: []), lector.acabado, !piezas.isEmpty else { return nil }
        return .grupo(piezas)
    }

    private struct Lector {
        let c: [Character]
        var i = 0
        /// Cuántas órdenes hay abiertas. Las escribe un modelo: sin tope, una fila de `\hat` agotaría la pila.
        var nivel = 0
        static let topeNiveles = 80

        init(_ texto: String) { c = Array(texto) }

        var acabado: Bool { i >= c.count }

        mutating func saltarHuecos() { while i < c.count, c[i].isWhitespace { i += 1 } }

        func empieza(_ texto: String) -> Bool {
            let suyo = Array(texto)
            guard i + suyo.count <= c.count, c[i..<i + suyo.count].elementsEqual(suyo) else { return false }
            // `\in` no es el principio de `\int`.
            guard texto.hasPrefix("\\"), suyo.count > 1, suyo[1].isLetter, i + suyo.count < c.count else { return true }
            return !c[i + suyo.count].isLetter
        }

        /// Lee hasta uno de los cierres, sin consumirlo.
        mutating func piezas(hasta cierres: [String]) -> [PiezaFormula]? {
            nivel += 1
            defer { nivel -= 1 }
            guard nivel < Self.topeNiveles else { return nil }
            var hechas: [PiezaFormula] = []
            while true {
                saltarHuecos()
                if acabado { return cierres.isEmpty ? hechas : nil }
                if cierres.contains(where: empieza) { return hechas }
                guard let pieza = conIndices() else { return nil }
                hechas.append(pieza)
            }
        }

        mutating func conIndices() -> PiezaFormula? {
            guard let base = atomo() else { return nil }
            var sub: PiezaFormula?, sup: PiezaFormula?
            while true {
                saltarHuecos()
                guard i < c.count else { break }
                if c[i] == "_", sub == nil {
                    i += 1
                    guard let suyo = argumento() else { return nil }
                    sub = suyo
                } else if c[i] == "^", sup == nil {
                    i += 1
                    guard let suyo = argumento() else { return nil }
                    sup = suyo
                } else if c[i] == "'" {
                    let desde = i
                    while i < c.count, c[i] == "'" { i += 1 }
                    let primas = PiezaFormula.recta(String(repeating: "′", count: i - desde))
                    sup = sup.map { .grupo([primas, $0]) } ?? primas
                } else {
                    break
                }
            }
            if case .grande(let nombre, _, _) = base { return .grande(nombre, sub: sub, sup: sup) }
            return sub == nil && sup == nil ? base : .indices(base, sub: sub, sup: sup)
        }

        /// `{…}`, o lo siguiente si no lleva llaves.
        mutating func argumento() -> PiezaFormula? {
            saltarHuecos()
            guard i < c.count else { return nil }
            if c[i] == "{" {
                i += 1
                guard let dentro = piezas(hasta: ["}"]) else { return nil }
                i += 1
                return dentro.count == 1 ? dentro[0] : .grupo(dentro)
            }
            return atomo()
        }

        /// El texto de `{…}` tal cual.
        mutating func literal() -> String? {
            saltarHuecos()
            guard i < c.count, c[i] == "{" else { return nil }
            var (hondo, texto) = (0, "")
            while i < c.count {
                if c[i] == "{" { hondo += 1; if hondo > 1 { texto.append("{") } } else if c[i] == "}" {
                    hondo -= 1
                    if hondo == 0 { i += 1; return texto }
                    texto.append("}")
                } else if c[i] != "\\" { texto.append(c[i]) }
                i += 1
            }
            return nil
        }

        mutating func orden() -> String {
            i += 1
            guard i < c.count else { return "" }
            guard c[i].isLetter else { i += 1; return String(c[i - 1]) }
            let desde = i
            while i < c.count, c[i].isLetter, c[i].isASCII { i += 1 }
            return String(c[desde..<i])
        }

        mutating func delimitador() -> String? {
            saltarHuecos()
            guard i < c.count else { return nil }
            if c[i] == "\\" { return Tablas.delimitadores[orden()] }
            i += 1
            return c[i - 1] == "." ? "" : "()[]|/<>".contains(c[i - 1]) ? String(c[i - 1]) : nil
        }

        mutating func atomo() -> PiezaFormula? {
            // También sin llaves: `\hat\hat\hat…` no pasa por `piezas`.
            nivel += 1
            defer { nivel -= 1 }
            guard nivel < Self.topeNiveles else { return nil }
            saltarHuecos()
            guard i < c.count else { return nil }
            let letra = c[i]
            switch letra {
            case "{": return argumento()
            case "}", "&", "^", "_", "#", "$", "%": return nil
            case "\\": return deOrden(orden())
            case "~":
                i += 1
                return .hueco(0.3)
            case "+", "=", "<", ">", "≤", "≥", "≈", "≠", "±", "×", "·", "÷", "→", "∈":
                i += 1
                return .signo(String(letra))
            case "-", "−":
                i += 1
                return .signo("−")
            case "*":
                i += 1
                return .signo("∗")
            default: break
            }
            if letra.isNumber {
                let desde = i
                while i < c.count, c[i].isNumber || ((c[i] == "." || c[i] == ",") && i + 1 < c.count && c[i + 1].isNumber) { i += 1 }
                return .recta(String(c[desde..<i]))
            }
            i += 1
            return letra.isLetter && letra.isASCII ? .variable(String(letra)) : .recta(String(letra))
        }

        mutating func deOrden(_ nombre: String) -> PiezaFormula? {
            if let signo = Tablas.signos[nombre] { return .signo(signo) }
            if let griega = Tablas.griegas[nombre] { return .variable(griega) }
            if let letra = Tablas.rectas[nombre] { return .recta(letra) }
            if let grande = Tablas.grandes[nombre] { return .grande(grande, sub: nil, sup: nil) }
            if let acento = Tablas.acentos[nombre] { return argumento().map { .acento($0, acento) } }
            if let ancho = Tablas.huecos[nombre] { return .hueco(ancho) }
            if Tablas.funciones.contains(nombre) { return .recta(nombre) }
            switch nombre {
            case "frac", "dfrac", "tfrac", "cfrac":
                guard let arriba = argumento(), let abajo = argumento() else { return nil }
                return .fraccion(arriba, abajo)
            case "binom":
                guard let arriba = argumento(), let abajo = argumento() else { return nil }
                return .matriz([[arriba], [abajo]], abre: "(", cierra: ")", alineada: false)
            case "sqrt":
                saltarHuecos()
                var indice: PiezaFormula?
                if i < c.count, c[i] == "[" {
                    i += 1
                    guard let dentro = piezas(hasta: ["]"]) else { return nil }
                    i += 1
                    indice = .grupo(dentro)
                }
                return argumento().map { .raiz($0, indice: indice) }
            case "text", "textbf", "textit", "textrm", "mathrm", "operatorname", "mbox":
                return literal().map { .recta($0) }
            case "mathbf", "boldsymbol", "bm", "mathit", "mathsf", "mathcal", "displaystyle", "textstyle", "limits", "nolimits":
                if ["displaystyle", "textstyle", "limits", "nolimits"].contains(nombre) { return .hueco(0) }
                return argumento()
            case "mathbb":
                return literal().map { .recta(String($0.map { Tablas.pizarra[$0] ?? $0 })) }
            case "boxed": return argumento()
            case "left":
                guard let abre = delimitador(), let dentro = piezas(hasta: ["\\right"]) else { return nil }
                i += "\\right".count
                guard let cierra = delimitador() else { return nil }
                return .delimitado(abre, .grupo(dentro), cierra)
            case "big", "Big", "bigg", "Bigg", "bigl", "bigr", "Bigl", "Bigr": return delimitador().map { .recta($0) }
            case "begin": return entorno()
            case "|": return .recta("‖")
            case "{", "}", "%", "$", "&", "#", "_": return .recta(nombre)
            default: return nil
            }
        }

        mutating func entorno() -> PiezaFormula? {
            guard let nombre = literal() else { return nil }
            let marcos = ["matrix": ("", ""), "pmatrix": ("(", ")"), "bmatrix": ("[", "]"), "vmatrix": ("|", "|"), "cases": ("{", ""),
                          "aligned": ("", ""), "align": ("", ""), "align*": ("", ""), "equation": ("", ""), "equation*": ("", ""),
                          "gathered": ("", ""), "array": ("", ""), "split": ("", "")]
            guard let marco = marcos[nombre] else { return nil }
            if nombre == "array" { guard literal() != nil else { return nil } }
            let fin = "\\end"
            var filas: [[PiezaFormula]] = [[]]
            while true {
                guard let celda = piezas(hasta: ["&", "\\\\", fin]) else { return nil }
                filas[filas.count - 1].append(.grupo(celda))
                if c[i] == "&" {
                    i += 1
                } else if empieza(fin) {
                    i += fin.count
                    guard literal() == nombre else { return nil }
                    if filas.last == [.grupo([])], filas.count > 1 { filas.removeLast() }
                    let alineada = ["aligned", "align", "align*", "split"].contains(nombre)
                    return .matriz(filas, abre: marco.0, cierra: marco.1, alineada: alineada)
                } else {
                    i += 2
                    filas.append([])
                }
            }
        }
    }

    enum Tablas {
        static let griegas: [String: String] = [
            "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ϵ", "varepsilon": "ε", "zeta": "ζ", "eta": "η",
            "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π",
            "rho": "ρ", "sigma": "σ", "tau": "τ", "upsilon": "υ", "phi": "ϕ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
            "ell": "ℓ",
        ]
        static let rectas: [String: String] = [
            "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ",
            "Psi": "Ψ", "Omega": "Ω", "infty": "∞", "partial": "∂", "nabla": "∇", "emptyset": "∅", "varnothing": "∅", "forall": "∀",
            "exists": "∃", "nexists": "∄", "neg": "¬", "ldots": "…", "dots": "…", "cdots": "⋯", "vdots": "⋮", "ddots": "⋱", "hbar": "ℏ", "Re": "ℜ",
            "Im": "ℑ", "aleph": "ℵ", "angle": "∠", "degree": "°", "circ": "∘", "prime": "′", "langle": "⟨", "rangle": "⟩", "lfloor": "⌊",
            "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉", "lvert": "|", "rvert": "|", "vert": "|", "mid": "|", "Vert": "‖", "star": "⋆", "dagger": "†",
            "int": "∫", "iint": "∬", "oint": "∮", "triangle": "△", "checkmark": "✓", "colon": ":",
        ]
        static let signos: [String: String] = [
            "times": "×", "cdot": "·", "div": "÷", "pm": "±", "mp": "∓", "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥", "neq": "≠", "ne": "≠",
            "approx": "≈", "sim": "∼", "simeq": "≃", "cong": "≅", "equiv": "≡", "propto": "∝", "ll": "≪", "gg": "≫", "to": "→",
            "rightarrow": "→", "leftarrow": "←", "leftrightarrow": "↔", "Rightarrow": "⇒", "Leftarrow": "⇐", "Leftrightarrow": "⇔",
            "implies": "⟹", "iff": "⟺", "mapsto": "↦", "longrightarrow": "⟶", "uparrow": "↑", "downarrow": "↓", "in": "∈", "notin": "∉", "ni": "∋",
            "subset": "⊂", "subseteq": "⊆", "supset": "⊃", "supseteq": "⊇", "cup": "∪", "cap": "∩", "setminus": "∖", "land": "∧", "wedge": "∧",
            "lor": "∨", "vee": "∨", "oplus": "⊕", "otimes": "⊗", "perp": "⊥", "parallel": "∥", "ast": "∗", "bullet": "•", "vdash": "⊢", "models": "⊨",
            "lt": "<", "gt": ">",
        ]
        static let grandes: [String: String] = [
            "sum": "∑", "prod": "∏", "coprod": "∐", "bigcup": "⋃", "bigcap": "⋂", "lim": "lim", "max": "max", "min": "min", "sup": "sup",
            "inf": "inf", "limsup": "lim sup", "liminf": "lim inf", "argmax": "arg max", "argmin": "arg min",
        ]
        static let funciones: Set<String> = [
            "sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh", "log", "ln", "exp", "det",
            "dim", "ker", "gcd", "deg", "arg", "Pr", "mod", "bmod",
        ]
        static let acentos: [String: String] = [
            "hat": "ˆ", "widehat": "ˆ", "bar": "‾", "overline": "‾", "tilde": "˜", "widetilde": "˜", "vec": "→", "dot": "˙", "ddot": "¨",
        ]
        static let huecos: [String: Double] = [",": 0.17, ":": 0.22, ";": 0.28, "!": 0, " ": 0.25, "quad": 1, "qquad": 2]
        static let delimitadores: [String: String] = [
            "{": "{", "}": "}", "|": "‖", "langle": "⟨", "rangle": "⟩", "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉",
            "lvert": "|", "rvert": "|", "vert": "|", "Vert": "‖", "lbrace": "{", "rbrace": "}",
        ]
        static let pizarra: [Character: Character] = ["R": "ℝ", "N": "ℕ", "Z": "ℤ", "Q": "ℚ", "C": "ℂ", "P": "ℙ", "E": "𝔼", "1": "𝟙"]
    }
}

/// Dónde hay fórmulas dentro de una frase.
nonisolated enum FormulasEnLinea {
    /// Los tramos entre `\(…\)` y `$…$`, sin tocar el código. «Cuesta $5 o $10» no lleva ninguna.
    static func separar(_ texto: String) -> [(texto: String, esFormula: Bool)] {
        guard texto.contains("$") || texto.contains("\\(") else { return [(texto, false)] }
        let c = Array(texto)
        var (tramos, actual, i) = ([(texto: String, esFormula: Bool)](), "", 0)
        func anadir(_ formula: String) {
            if !actual.isEmpty { tramos.append((actual, false)) }
            actual = ""
            tramos.append((formula, true))
        }
        while i < c.count {
            if c[i] == "`" {
                // Un tramo de código, entero.
                let veces = c[i...].prefix { $0 == "`" }.count
                var j = i + veces
                while j < c.count, c[j...].prefix(while: { $0 == "`" }).count != veces { j += max(1, c[j...].prefix { $0 == "`" }.count) }
                let fin = j < c.count ? j + veces : c.count
                actual += String(c[i..<fin])
                i = fin
            } else if c[i] == "\\", i + 1 < c.count, c[i + 1] == "(" {
                guard let fin = (i + 2..<c.count).first(where: { c[$0] == "\\" && $0 + 1 < c.count && c[$0 + 1] == ")" }) else {
                    actual.append(c[i])
                    i += 1
                    continue
                }
                anadir(String(c[i + 2..<fin]).trimmingCharacters(in: .whitespaces))
                i = fin + 2
            } else if c[i] == "\\", i + 1 < c.count {
                actual += String(c[i...i + 1])
                i += 2
            } else if c[i] == "$", let (dentro, fin) = conDolar(c, i) {
                anadir(dentro)
                i = fin
            } else {
                actual.append(c[i])
                i += 1
            }
        }
        if !actual.isEmpty { tramos.append((actual, false)) }
        return tramos
    }

    private static func conDolar(_ c: [Character], _ i: Int) -> (String, Int)? {
        let doble = i + 1 < c.count && c[i + 1] == "$"
        let desde = i + (doble ? 2 : 1)
        guard desde < c.count, !c[desde].isWhitespace || doble else { return nil }
        var j = desde
        while j < c.count, c[j] != "$" || c[j - 1] == "\\" {
            if c[j] == "\n" || j - desde > 600 { return nil }
            j += 1
        }
        guard j < c.count, j > desde else { return nil }
        let dentro = String(c[desde..<j])
        if doble {
            guard j + 1 < c.count, c[j + 1] == "$" else { return nil }
            return (dentro.trimmingCharacters(in: .whitespaces), j + 2)
        }
        // Un importe: lo que cierra va pegado a una cifra, o dentro no hay nada de una fórmula.
        guard !c[j - 1].isWhitespace, j + 1 >= c.count || !c[j + 1].isNumber else { return nil }
        let esFormula = dentro.contains { "\\^_={}<>+*/".contains($0) } || (dentro.count <= 3 && dentro.allSatisfy(\.isLetter))
            || dentro.wholeMatch(of: /[A-Za-z]\([A-Za-z, ]+\)/) != nil
        guard esFormula, !(dentro.first?.isNumber == true && dentro.contains(" ") && !dentro.contains { "\\^_=".contains($0) }) else { return nil }
        return (dentro, j + 1)
    }
}

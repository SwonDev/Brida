//
//  AnalizadorCodigo+Datos.swift — los lenguajes de datos y de texto: JSON, CSS, SQL, YAML, TOML y Markdown
//

import Foundation

nonisolated extension AnalizadorCodigo {
    // MARK: JSON

    mutating func json() {
        let esta = c[i]
        if va("//", en: i) {
            anotar(i, n, .comentario)
            i = n
        } else if va("/*", en: i) {
            abrirComentario(.bloque, largo: 2)
        } else if esta == "\"" {
            let desde = i
            i = finDeComillas(i, escapes: true)
            anotar(desde, i, siguiente(i) == ":" ? .tipo : .cadena)
        } else if esta.esCifra || (esta == "-" && letra(i + 1)?.esCifra == true) {
            let fin = finDeNumero(esta == "-" ? i + 1 : i)
            anotar(i, fin, .numero)
            i = fin
        } else if esta.abrePalabra {
            let fin = finDePalabra(i)
            if ["true", "false", "null"].contains(palabra(i, fin)) { anotar(i, fin, .palabraClave) }
            i = fin
        } else {
            i += 1
        }
    }

    /// Detrás de la comilla que cierra la de `k`, o el final de la línea.
    private func finDeComillas(_ k: Int, escapes: Bool) -> Int {
        var j = k + 1
        while j < n {
            if escapes, c[j] == "\\" { j += 2; continue }
            if c[j] == c[k] { return j + 1 }
            j += 1
        }
        return n
    }

    // MARK: CSS

    mutating func css(conBarras: Bool) {
        let esta = c[i]
        if va("/*", en: i) { return abrirComentario(.bloque, largo: 2) }
        // En CSS a secas dos barras no comentan nada; en una dirección, en ninguno.
        if conBarras, va("//", en: i), letra(i - 1) != ":" {
            anotar(i, n, .comentario)
            i = n
            return
        }
        if esta == "\"" || esta == "'" { return abrirCadena(.init(comilla: esta), comilla: i) }
        let nombra = letra(i + 1)?.abrePalabra == true || letra(i + 1) == "-"
        if esta == "@" || esta == "!" || esta == "$", nombra {
            let fin = finDePalabra(i + 1, guiones: true)
            anotar(i, fin, esta == "$" ? .tipo : .palabraClave)
            i = fin
        } else if esta == "#", letra(i + 1)?.dePalabra == true {
            let fin = finDePalabra(i + 1, guiones: true), largo = fin - i - 1
            let color = [3, 4, 6, 8].contains(largo) && c[i + 1..<fin].allSatisfy(\.esHex)
            anotar(i, fin, color ? .numero : .tipo)
            i = fin
        } else if esta == ".", nombra {
            let fin = finDePalabra(i + 1, guiones: true)
            anotar(i, fin, .tipo)
            i = fin
        } else if esta.esCifra || (esta == "." && letra(i + 1)?.esCifra == true) {
            let fin = finDeNumero(i, unidades: true)
            anotar(i, fin, .numero)
            i = fin
        } else if esta.abrePalabra || (esta == "-" && nombra) {
            let desde = i
            i = finDePalabra(i, guiones: true)
            if va("url(", en: desde), let comilla = siguiente(i + 1), comilla != "\"", comilla != "'" {
                anotar(desde, i, .funcion)
                let cierre = (i..<n).first { c[$0] == ")" } ?? n
                anotar(i + 1, cierre, .cadena)
                i = cierre
            } else if letra(i) == "(" {
                anotar(desde, i, .funcion)
            } else if va("--", en: desde) || siguiente(i) == ":" {
                anotar(desde, i, .tipo)
            }
        } else {
            i += 1
        }
    }

    // MARK: SQL

    mutating func sql() {
        let esta = c[i]
        if va("--", en: i) {
            anotar(i, n, .comentario)
            i = n
        } else if va("/*", en: i) {
            abrirComentario(.bloque, largo: 2)
        } else if esta == "'" {
            // En PostgreSQL la barra solo cuenta en `E'…'`.
            let conBarras = (letra(i - 1) == "E" || letra(i - 1) == "e") && letra(i - 2)?.dePalabra != true
            abrirCadena(.init(comilla: "'", escapes: conBarras, doble: true, sigue: true), comilla: i)
        } else if esta == "\"" || esta == "`" {
            let fin = finDeComillas(i, escapes: false)
            anotar(i, fin, .tipo)
            i = fin
        } else if esta.esCifra {
            let fin = finDeNumero(i)
            anotar(i, fin, .numero)
            i = fin
        } else if let fin = finEntreDolares() {
            anotar(i, fin, .cadena)
            i = fin
        } else if esta == "@" || esta == ":" || esta == "$" {
            let fin = finDePalabra(i + 1)
            anotar(i, fin > i + 1 ? fin : i, .tipo)
            i = fin
        } else if esta.abrePalabra {
            let desde = i
            i = finDePalabra(i)
            guard anota else { return }
            let nombre = palabra(desde, i).lowercased()
            if ReglasLenguaje.tiposSQL.contains(nombre) {
                anotar(desde, i, .tipo)
            } else if ReglasLenguaje.sql.contains(nombre) {
                anotar(desde, i, .palabraClave)
            } else if letra(i) == "(" {
                anotar(desde, i, .funcion)
            }
        } else {
            i += 1
        }
    }

    /// `$$texto$$` o `$x$texto$x$`, si se cierra en la línea. El que ocupa varias es el cuerpo de una función: código.
    private mutating func finEntreDolares() -> Int? {
        guard c[i] == "$" else { return nil }
        let nombre = finDePalabra(i + 1)
        guard letra(nombre) == "$" else { return nil }
        let marca = palabra(i, nombre + 1), yo = self
        return buscarCierre("$", desde: nombre + 1) { $0.first { yo.va(marca, en: $0) } }.map { $0 + marca.utf8.count }
    }

    // MARK: YAML

    /// Un valor suelto: un número, un sí o un no, o una frase.
    private mutating func escalar(_ desde: Int, _ hasta: Int) {
        var hasta = hasta
        while hasta > desde, c[hasta - 1].esEspacio { hasta -= 1 }
        guard hasta > desde else { return }
        let clave = ["true", "false", "null", "yes", "no", "on", "off", "~"].contains(palabra(desde, hasta).lowercased())
        anotar(desde, hasta, clave ? .palabraClave : esNumero(desde, hasta) ? .numero : .cadena)
    }

    mutating func yaml() {
        // Lo que va detrás de una cadena de varias líneas que se acaba aquí.
        guard i <= primera else { return valorYAML(sangria: primera) }
        i = primera
        guard i < n else { return }
        if va("---", en: i) || va("...", en: i), i == 0, letra(3)?.esEspacio != false {
            anotar(0, 3, .palabraClave)
            i = 3
            return
        }
        var sangria = i
        while c[i] == "-", letra(i + 1)?.esEspacio != false {
            i += 1
            while i < n, c[i].esEspacio { i += 1 }
            guard i < n else { return }
            if c[i] != "|", c[i] != ">" { sangria = i }
        }
        claveYAML(enFlujo: false)
        valorYAML(sangria: sangria)
    }

    /// `nombre:`, si es lo que viene.
    private mutating func claveYAML(enFlujo: Bool) {
        while i < n, c[i].esEspacio { i += 1 }
        guard i < n else { return }
        let entreComillas = c[i] == "\"" || c[i] == "'"
        var fin = entreComillas ? finDeComillas(i, escapes: c[i] == "\"") : i
        if entreComillas {
            guard siguiente(fin) == ":" else { return }
        } else {
            while fin < n {
                if c[fin] == ":", enFlujo || letra(fin + 1)?.esEspacio != false { break }
                if c[fin] == "#", fin == 0 || c[fin - 1].esEspacio { return }
                if c[fin] == "{" || c[fin] == "[" || (enFlujo && (c[fin] == "," || c[fin] == "}" || c[fin] == "]")) { return }
                fin += 1
            }
            guard fin < n else { return }
        }
        anotar(i, fin, .tipo)
        i = ((fin..<n).first { c[$0] == ":" } ?? fin) + 1
    }

    private mutating func valorYAML(sangria: Int) {
        var nivel = 0
        while i < n {
            let esta = c[i]
            if esta.esEspacio { i += 1; continue }
            if esta == "#", i == 0 || c[i - 1].esEspacio {
                anotar(i, n, .comentario)
                i = n
                return
            }
            if esta == "|" || esta == ">", nivel == 0, c[(i + 1)...].prefix(while: { !$0.esEspacio }).allSatisfy({ $0.esCifra || $0 == "-" || $0 == "+" }) {
                anotar(i, i + 1, .palabraClave)
                i += 1
                while i < n, !c[i].esEspacio { i += 1 }
                abrir(.bloqueYAML(sangria: sangria))
                // Detrás solo puede ir un comentario.
                if siguiente(i) == "#" { anotar(i + 1, n, .comentario) }
                i = n
                return
            }
            if esta == "\"" || esta == "'" {
                let cierre = finDeComillas(i, escapes: esta == "\"")
                guard cierre < n || (n - i > 1 && c[n - 1] == esta) else {
                    return abrirCadena(.init(comilla: esta, escapes: esta == "\"", doble: esta == "'", sigue: true), comilla: i)
                }
                anotar(i, cierre, .cadena)
                i = cierre
                continue
            }
            if esta == "{" || esta == "[" || (esta == "," && nivel > 0) {
                if esta != "," { nivel += 1 }
                i += 1
                if esta != "[" { claveYAML(enFlujo: true) }
                continue
            }
            if esta == "}" || esta == "]" || esta == "," || esta == ":" {
                nivel = max(0, nivel - (esta == "}" || esta == "]" ? 1 : 0))
                i += 1
                continue
            }
            let desde = i
            if esta == "&" || esta == "*" || esta == "!" {
                while i < n, !c[i].esEspacio { i += 1 }
                anotar(desde, i, .funcion)
                continue
            }
            while i < n, !(c[i] == "#" && c[i - 1].esEspacio), !(nivel > 0 && (c[i] == "," || c[i] == "}" || c[i] == "]")) { i += 1 }
            escalar(desde, i)
        }
    }

    // MARK: TOML

    mutating func toml() {
        let esta = c[i]
        if esta.esEspacio { i += 1; return }
        if esta == "#" {
            anotar(i, n, .comentario)
            i = n
            return
        }
        // Una lista puede ocupar varias líneas, y las que lleva dentro se parecen a una tabla.
        let enLista = if case .codigo(.toml, _, _) = estado.pila.last { true } else { false }
        if enLista, esta == "]" {
            cerrarUltimo()
            i += 1
            return
        }
        if !enLista, i == primera, esta == "[", let cierre = (i..<n).first(where: { c[$0] == "]" }),
           siguiente(cierre + (letra(cierre + 1) == "]" ? 2 : 1)).map({ $0 == "#" }) ?? true,
           letra(i + 1) == "[" || letra(i + 1)?.abrePalabra == true || letra(i + 1) == "\"" {
            i = letra(cierre + 1) == "]" ? cierre + 2 : cierre + 1
            anotar(primera, i, .palabraClave)
            return
        }
        if esta == "[" {
            abrir(.codigo(.toml, cierra: "]", nivel: 0))
            i += 1
            return
        }
        if let fin = finDeClaveTOML() {
            anotar(i, fin, .tipo)
            i = fin
            return
        }
        if esta == "\"" || esta == "'" {
            let triple = letra(i + 1) == esta && letra(i + 2) == esta
            return abrirCadena(.init(comilla: esta, veces: triple ? 3 : 1, escapes: esta == "\"", sigue: triple), comilla: i)
        }
        if esta.dePalabra || esta == "-" || esta == "+" {
            let desde = i
            while i < n, c[i].dePalabra || c[i] == "-" || c[i] == "+" || c[i] == "." || c[i] == ":" { i += 1 }
            let nombre = palabra(desde, i)
            if ["true", "false", "inf", "nan"].contains(nombre) {
                anotar(desde, i, .palabraClave)
            } else if c[desde].esCifra || letra(desde + 1)?.esCifra == true {
                // También una fecha, que aquí es un valor.
                anotar(desde, i, .numero)
            }
            return
        }
        i += 1
    }

    /// Si aquí empieza una clave, dónde acaba: `a."b c".d =`.
    private func finDeClaveTOML() -> Int? {
        guard i == primera || letra(i - 1).map({ $0.esEspacio || $0 == "{" || $0 == "," }) == true else { return nil }
        var j = i, fin = i
        while j < min(n, i + Self.cerca) {
            if c[j] == "\"" || c[j] == "'" {
                j = finDeComillas(j, escapes: c[j] == "\"")
                fin = j
            } else if c[j].dePalabra || c[j] == "-" || c[j] == "." {
                j += 1
                fin = j
            } else if c[j] == "=" {
                return fin > i ? fin : nil
            } else if c[j].esEspacio {
                j += 1
            } else {
                return nil
            }
        }
        return nil
    }

    // MARK: Markdown

    mutating func markdown() {
        if i <= primera, empiezaMarkdown() { return }
        if va("<!--", en: i) { return abrirComentario(.html, largo: 4) }
        if c[i] == "\\" { i = min(n, i + 2); return }
        if c[i] == "`" {
            // Se cierra con las mismas que abren: ``a ` b``.
            var veces = 0
            while letra(i + veces) == "`" { veces += 1 }
            var j = i + veces
            while j < n {
                var seguidas = 0
                while letra(j + seguidas) == "`" { seguidas += 1 }
                if seguidas == veces {
                    anotar(i, j + veces, .cadena)
                    i = j + veces
                    return
                }
                j += max(1, seguidas)
            }
            i += veces
            return
        }
        let c = c
        if c[i] == "]", letra(i + 1) == "(", let cierre = buscarCierre(")", desde: i, { $0.first { c[$0] == ")" } }) {
            anotar(i + 2, cierre, .cadena)
            i = cierre + 1
            return
        }
        i += 1
    }

    /// Lo que solo cuenta al principio de una línea: títulos, vallas, listas y citas.
    private mutating func empiezaMarkdown() -> Bool {
        i = primera
        guard i < n else { return true }
        if abreValla() { return true }
        let marca = c[i]
        var j = i
        while j < n, c[j] == marca { j += 1 }
        if marca == "#", j - i <= 6, letra(j)?.esEspacio != false {
            anotar(i, n, .palabraClave)
            i = n
            return true
        }
        j = i
        while letra(j)?.esCifra == true { j += 1 }
        let numerada = j > i && (letra(j) == "." || letra(j) == ")")
        guard numerada || marca == "-" || marca == "*" || marca == "+" || marca == ">", letra(j + 1)?.esEspacio == true else { return false }
        anotar(i, j + 1, .palabraClave)
        i = j + 1
        // En una lista, la valla puede abrirse detrás de la marca; en una cita, cada línea lleva la suya.
        while marca != ">", i < n, c[i].esEspacio { i += 1 }
        if marca != ">", i < n { _ = abreValla() }
        return true
    }

    private mutating func abreValla() -> Bool {
        let marca = c[i]
        guard marca == "`" || marca == "~" else { return false }
        var j = i
        while j < n, c[j] == marca { j += 1 }
        guard j - i >= 3, !(marca == "`" && c[j...].contains("`")) else { return false }
        var fin = j
        while fin < n, !c[fin].esEspacio, c[fin] != "{", c[fin] != "," { fin += 1 }
        abrir(.valla(marca, veces: j - i, .de(valla: palabra(j, fin))))
        anotar(i, n, .comentario)
        i = n
        return true
    }
}

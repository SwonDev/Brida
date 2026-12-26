//
//  ResaltadoRevision.swift — colores de sintaxis de «Revisar cambios»
//
//  Un analizador propio que va línea a línea y se acuerda de lo que queda abierto al acabar cada una: un comentario, una
//  cadena de varias líneas, una etiqueta. Devuelve tramos en caracteres del texto que ya se enseña, así que no cambia ni
//  una letra ni los avisos de lo que engaña.
//

import Foundation

/// Qué es cada tramo de una línea. De qué color se pinta lo decide el estilo elegido.
nonisolated enum CategoriaSintaxis: String, Sendable, Hashable, CaseIterable {
    case palabraClave, funcion, tipo, cadena, numero, comentario
}

/// Un tramo de la línea, en caracteres de su texto visible.
nonisolated struct TramoColor: Sendable, Equatable, Hashable {
    let rango: Range<Int>
    let categoria: CategoriaSintaxis
}

/// Lo que queda abierto al acabar una línea. Vacío casi siempre.
nonisolated struct EstadoCodigo: Hashable, Sendable {
    /// Lo de dentro, al final.
    fileprivate(set) var pila: [ContextoCodigo] = []
    /// Los textos que se han anunciado con `<<` y empiezan en la línea siguiente.
    fileprivate(set) var anunciados: [TextoDeShell] = []

    static let inicio = EstadoCodigo()
    static func enComentario(_ anidado: Bool) -> EstadoCodigo { EstadoCodigo(pila: [.comentario(anidado ? .anidado : .bloque, nivel: 1)]) }
    static func enTexto(_ comilla: LetraCodigo) -> EstadoCodigo {
        EstadoCodigo(pila: [.cadena(.init(comilla: comilla, veces: 3, sigue: true))])
    }
    static let enComentarioHTML = EstadoCodigo(pila: [.comentario(.html, nivel: 1)])
}

nonisolated struct TextoDeShell: Hashable, Sendable {
    let fin: String
    let quitaTabuladores: Bool
    /// Con el nombre entre comillas, `$x` no se sustituye.
    let sustituye: Bool
}

nonisolated enum ContextoCodigo: Hashable, Sendable {
    /// `linea` es el de C que acaba en una barra y sigue debajo.
    enum Comentario: Hashable, Sendable { case bloque, anidado, html, linea }

    struct Cadena: Hashable, Sendable {
        enum Dentro: Hashable, Sendable { case nada, swift, dolar, llaves, shell }
        let comilla: LetraCodigo
        /// Tres en `"""`.
        var veces = 1
        /// Las de `#"…"#` en Swift.
        var almohadillas = 0
        var escapes = true
        /// `''` dentro de una cadena de SQL es una comilla.
        var doble = false
        var dentro = Dentro.nada
        /// Puede seguir en la línea siguiente.
        var sigue = false
    }

    /// Código dentro de otra cosa, hasta que se cierre lo que lo abrió.
    case codigo(LenguajeRevision, cierra: LetraCodigo, nivel: Int)
    case comentario(Comentario, nivel: Int)
    case cadena(Cadena)
    /// Hasta un cierre exacto: `r#"…"#` en Rust, `R"x(…)x"` en C++.
    case cruda(fin: String)
    /// Una etiqueta abierta, entre `<` y `>`. `cuerpo` es el lenguaje de lo que lleva dentro: `<script>`.
    case etiqueta(jsx: Bool, cierra: Bool, cuerpo: LenguajeRevision?)
    /// Lo que hay entre `<p>` y `</p>` en JSX.
    case hijos
    case incrustado(LenguajeRevision, hasta: String)
    case valla(LetraCodigo, veces: Int, LenguajeRevision)
    case textoDeShell(TextoDeShell)
    /// `nombres=(uno dos)` en shell: lo de dentro no son órdenes.
    case lista
    case bloqueYAML(sangria: Int)
}

/// Un carácter, para el analizador: el suyo si es ASCII, y si no, solo si es una letra.
nonisolated struct LetraCodigo: Hashable, Sendable, ExpressibleByUnicodeScalarLiteral {
    let valor: UInt8
    init(_ valor: UInt8) { self.valor = valor }
    init(unicodeScalarLiteral escalar: Unicode.Scalar) { valor = UInt8(ascii: escalar) }

    static let otraLetra = LetraCodigo(0x80 as UInt8), otroSigno = LetraCodigo(0x81 as UInt8)

    static func de(_ texto: String) -> [LetraCodigo] {
        if texto.utf8.allSatisfy({ $0 < 0x80 }) { return texto.utf8.map(LetraCodigo.init) }
        return texto.map { letra in
            letra.asciiValue.map(LetraCodigo.init) ?? (letra.isWhitespace ? " " : letra.isLetter || letra.isNumber ? otraLetra : otroSigno)
        }
    }

    var esCifra: Bool { valor >= 0x30 && valor <= 0x39 }
    var esHex: Bool { esCifra || (valor | 0x20 >= 0x61 && valor | 0x20 <= 0x66) }
    var esMayuscula: Bool { valor >= 0x41 && valor <= 0x5A }
    var esMinuscula: Bool { valor >= 0x61 && valor <= 0x7A }
    var abrePalabra: Bool { valor == 0x5F || valor == 0x80 || (valor | 0x20 >= 0x61 && valor | 0x20 <= 0x7A) }
    var dePalabra: Bool { abrePalabra || esCifra }
    var esEspacio: Bool { valor == 0x20 || (valor >= 0x09 && valor <= 0x0D) }
}

nonisolated enum ResaltadoRevision {
    /// Por encima de esto una línea se enseña sin colores. Lo que queda abierto en ella sí se sigue.
    static let topeCaracteres = 8_000

    /// Los tramos de una línea que empieza con `estado`, en orden y sin solaparse.
    static func tramos(_ texto: String, lenguaje: LenguajeRevision, estado: EstadoCodigo = .inicio) -> [TramoColor] {
        guard lenguaje != .desconocido, !texto.isEmpty, texto.utf8.count <= topeCaracteres * 4, texto.count <= topeCaracteres else { return [] }
        var analizador = AnalizadorCodigo(texto, lenguaje: lenguaje, estado: estado, anota: true)
        analizador.recorrer()
        return analizador.tramos
    }

    /// Cómo queda `estado` después de la línea.
    static func seguir(_ estado: inout EstadoCodigo, tras texto: String, lenguaje: LenguajeRevision) {
        guard lenguaje != .desconocido else { return }
        // Una línea en blanco solo cuenta para lo que se ha anunciado.
        if texto.isEmpty, estado.anunciados.isEmpty { return }
        var analizador = AnalizadorCodigo(texto, lenguaje: lenguaje, estado: estado, anota: false)
        analizador.recorrer()
        // El de antes, si es igual: así miles de líneas de un mismo comentario comparten uno.
        if analizador.estado != estado { estado = analizador.estado }
    }

    /// Con qué empiezan unas líneas de las que no se sabe lo que hay encima: si lo primero que hacen es cerrar un
    /// comentario o un texto, es que estaba abierto.
    static func suponer(_ lineas: some Sequence<String>, lenguaje: LenguajeRevision) -> EstadoCodigo {
        for texto in lineas.prefix(200) {
            switch lenguaje {
            case .desconocido, .shell, .yaml, .toml, .markdown: return .inicio
            case .python:
                for comilla in ["\"", "'"] {
                    let partes = texto.components(separatedBy: String(repeating: comilla, count: 3))
                    guard partes.count > 1 else { continue }
                    // Con texto delante y nada detrás, cierra. Detrás de un igual o de un paréntesis, abre.
                    let delante = partes[0].trimmingCharacters(in: .whitespaces)
                    guard partes.count == 2, let ultima = delante.last, !"=([{,:+%".contains(ultima), !delante.hasSuffix("return"),
                          partes[1].allSatisfy({ " \t),.;]".contains($0) }) else { return .inicio }
                    return .enTexto(comilla == "'" ? "'" : "\"")
                }
            case .html: if let hay = enComentario(texto, "<!--", "-->") { return hay ? .enComentarioHTML : .inicio }
            default:
                if let hay = enComentario(texto, "/*", "*/") {
                    return hay ? .enComentario(ReglasLenguaje.de(lenguaje)?.bloquesAnidados == true) : .inicio
                }
            }
        }
        return .inicio
    }

    /// Si lo primero que hay es un cierre; `nil` si no hay ni eso ni una apertura.
    private static func enComentario(_ texto: String, _ abre: String, _ cierra: String) -> Bool? {
        let apertura = texto.range(of: abre)?.lowerBound, cierre = texto.range(of: cierra)?.lowerBound
        guard let cierre else { return apertura == nil ? nil : false }
        return apertura.map { cierre < $0 } ?? true
    }
}

/// Recorre una línea. Cada paso mira qué hay abierto y avanza al menos una letra, o abre o cierra algo.
nonisolated struct AnalizadorCodigo {
    /// Más cosas abiertas que estas no son código.
    private static let topeAbiertos = 64

    let c: [LetraCodigo]
    let lenguaje: LenguajeRevision
    let anota: Bool
    /// Hasta dónde llega lo que se está analizando: el final, o un `</script>` antes.
    var n: Int
    var i = 0
    var estado: EstadoCodigo
    var tramos: [TramoColor] = []
    /// Lo de antes es un valor: `a / b` divide, y `= /b/` es una expresión regular.
    var trasValor = false
    var esperaFuncion = false, esperaTipo = false
    /// En shell, si aquí empieza una orden.
    var empiezaOrden = true
    /// Dónde está la primera letra que no es un espacio.
    let primera: Int
    /// Lo que se ha buscado hasta el final de la línea sin encontrarlo.
    private var sinCierre: Set<LetraCodigo> = []
    /// Cuánto se mira alrededor para decidir. Una línea puede ocupar megas y estar hecha para que buscar en ella no acabe.
    static let cerca = 1_000

    init(_ texto: String, lenguaje: LenguajeRevision, estado: EstadoCodigo, anota: Bool) {
        c = LetraCodigo.de(texto)
        n = c.count
        self.lenguaje = lenguaje
        self.estado = estado
        self.anota = anota
        primera = c.firstIndex { !$0.esEspacio } ?? c.count
    }

    // MARK: Recorrer

    mutating func recorrer() {
        empezarLinea()
        while i < n || n < c.count {
            if i >= n { acabarIncrustado() }
            paso()
        }
        acabarLinea()
    }

    /// Lo que solo se decide al principio de una línea.
    private mutating func empezarLinea() {
        if let k = estado.pila.firstIndex(where: { if case .valla = $0 { true } else { false } }),
           case .valla(let marca, let veces, _) = estado.pila[k] {
            var j = primera
            while j < n, c[j] == marca { j += 1 }
            if j - primera >= veces, siguiente(j) == nil {
                estado.pila.removeSubrange(k...)
                anotar(primera, n, .comentario)
                i = n
            }
        }
        if case .bloqueYAML(let sangria) = estado.pila.last, primera < n {
            if primera > sangria {
                anotar(primera, n, .cadena)
                i = n
            } else {
                estado.pila.removeLast()
            }
        }
        if case .textoDeShell(let texto) = estado.pila.last {
            // Los tabuladores ya son espacios en lo que se enseña.
            let desde = texto.quitaTabuladores ? primera : 0
            if n - desde == texto.fin.utf8.count, va(texto.fin, en: desde) {
                estado.pila.removeLast()
                anotar(desde, n, .tipo)
                i = n
            }
        }
        limitar()
    }

    private mutating func acabarLinea() {
        // Una cadena que no puede seguir se acaba con la línea, salvo que la corte una barra.
        let cortada = c.reversed().prefix { $0 == "\\" }.count % 2 == 1
        if let k = estado.pila.indices.first(where: { k in
            guard case .cadena(let cadena) = estado.pila[k], !cadena.sigue, !(cortada && cadena.escapes) else { return false }
            // Lo que se sustituye dentro sí puede seguir debajo: `f"{uno` y `}"`.
            if cadena.dentro == .llaves || cadena.dentro == .dolar, k + 1 < estado.pila.count, case .codigo = estado.pila[k + 1] { return false }
            return true
        }) { estado.pila.removeSubrange(k...) }
        // El primero que se anuncia es el primero que viene: se queda encima.
        while let texto = estado.anunciados.popLast() { abrir(.textoDeShell(texto)) }
    }

    /// Si se está dentro de un `<script>`, en esta línea solo se analiza hasta que se cierra.
    private mutating func limitar() {
        n = c.count
        guard let hasta = incrustado?.hasta else { return }
        if let cierre = (i..<max(i, n)).first(where: { c[$0] == "<" && va(hasta, en: $0, sinMayusculas: true) }) { n = cierre }
    }

    private var incrustado: (posicion: Int, hasta: String)? {
        for (k, contexto) in estado.pila.enumerated() {
            if case .incrustado(_, let hasta) = contexto { return (k, hasta) }
        }
        return nil
    }

    private mutating func acabarIncrustado() {
        if let incrustado { estado.pila.removeSubrange(incrustado.posicion...) }
        n = c.count
        sinCierre = []
    }

    private mutating func paso() {
        switch estado.pila.last {
        case nil: codigo(lenguaje)
        case .codigo(let suyo, _, _), .incrustado(let suyo, _), .valla(_, _, let suyo): codigo(suyo)
        case .comentario(let clase, let nivel): comentario(clase, nivel, desde: i)
        case .cadena(let cadena): self.cadena(cadena, desde: i)
        case .cruda(let fin): cruda(fin, desde: i)
        case .etiqueta(let jsx, let cierra, let cuerpo): etiqueta(jsx: jsx, cierra: cierra, cuerpo: cuerpo)
        case .hijos: hijos()
        case .textoDeShell(let texto): textoDeShell(texto)
        case .lista: lista()
        case .bloqueYAML: i = n
        }
    }

    private mutating func codigo(_ suyo: LenguajeRevision) {
        switch suyo {
        case .json: json()
        case .css, .scss: css(conBarras: suyo == .scss)
        case .html: html()
        case .markdown: markdown()
        case .yaml: yaml()
        case .toml: toml()
        case .sql: sql()
        case .shell: shell()
        case .desconocido: i = n
        default:
            if let reglas = ReglasLenguaje.de(suyo) { comun(suyo, reglas) } else { i = n }
        }
    }

    /// El lenguaje del código que rodea a lo que se está mirando.
    private var alrededor: LenguajeRevision {
        for contexto in estado.pila.reversed() {
            switch contexto {
            case .codigo(let suyo, _, _), .incrustado(let suyo, _), .valla(_, _, let suyo): return suyo
            default: continue
            }
        }
        return lenguaje
    }

    // MARK: Piezas

    mutating func anotar(_ desde: Int, _ hasta: Int, _ categoria: CategoriaSintaxis) {
        guard anota, hasta > desde else { return }
        if let ultimo = tramos.last, ultimo.categoria == categoria, ultimo.rango.upperBound == desde {
            tramos[tramos.count - 1] = TramoColor(rango: ultimo.rango.lowerBound..<hasta, categoria: categoria)
        } else {
            tramos.append(TramoColor(rango: desde..<hasta, categoria: categoria))
        }
    }

    mutating func abrir(_ contexto: ContextoCodigo) {
        if estado.pila.count < Self.topeAbiertos { estado.pila.append(contexto) }
    }

    func va(_ texto: String, en k: Int, sinMayusculas: Bool = false) -> Bool {
        guard k >= 0 else { return false }
        var j = k
        for letra in texto.utf8 {
            guard j < n else { return false }
            let suya = c[j].valor
            guard suya == letra || (sinMayusculas && c[j].esMayuscula && suya | 0x20 == letra) else { return false }
            j += 1
        }
        return true
    }

    func letra(_ k: Int) -> LetraCodigo? { k >= 0 && k < n ? c[k] : nil }

    /// La primera letra desde `k` que no es un espacio.
    func siguiente(_ k: Int) -> LetraCodigo? {
        var j = k
        while j < n, c[j].esEspacio { j += 1 }
        return letra(j)
    }

    func finDePalabra(_ k: Int, guiones: Bool = false) -> Int {
        var j = k
        while j < n, c[j].dePalabra || (guiones && c[j] == "-") { j += 1 }
        return j
    }

    func palabra(_ desde: Int, _ hasta: Int) -> String {
        String(decoding: c[desde..<hasta].lazy.map(\.valor), as: UTF8.self)
    }

    /// Busca un cierre desde `k`: la primera vez, en toda la línea; si no estaba, las demás solo cerca.
    mutating func buscarCierre(_ cual: LetraCodigo, desde k: Int, _ buscar: (Range<Int>) -> Int?) -> Int? {
        let fin = sinCierre.contains(cual) ? min(n, k + Self.cerca) : n
        guard k < fin else { return nil }
        let hallado = buscar(k..<fin)
        if hallado == nil { sinCierre.insert(cual) }
        return hallado
    }

    /// Si esa letra vuelve a salir en la línea, sin contar las que llevan una barra delante.
    private mutating func vuelve(_ letra: LetraCodigo, tras k: Int) -> Bool {
        let c = c
        return buscarCierre(letra, desde: k) { donde in
            var j = donde.lowerBound
            while j < donde.upperBound {
                if c[j] == "\\" { j += 2; continue }
                if c[j] == letra { return j }
                j += 1
            }
            return nil
        } != nil
    }

    /// Si se queda una llave sin cerrar en la línea.
    private func llaveAbierta(tras k: Int) -> Bool {
        var nivel = 0
        for letra in c[min(k, n)..<n] {
            if letra == "{" { nivel += 1 } else if letra == "}" { nivel = max(0, nivel - 1) }
        }
        return nivel > 0
    }

    func finDeNumero(_ k: Int, unidades: Bool = false, comillas: Bool = false) -> Int {
        var j = k
        func esCifra(_ letra: LetraCodigo) -> Bool { letra.esCifra || letra == "_" }
        if c[j] == "0", let base = letra(j + 1), base == "x" || base == "X" || base == "b" || base == "B" || base == "o" || base == "O" {
            j += 2
            while j < n, c[j].esHex || c[j] == "_" || (comillas && c[j] == "'") { j += 1 }
        } else {
            while j < n, esCifra(c[j]) || (comillas && c[j] == "'" && letra(j + 1)?.esCifra == true) { j += 1 }
            if letra(j) == ".", letra(j + 1)?.esCifra == true {
                j += 1
                while j < n, esCifra(c[j]) { j += 1 }
            }
            if letra(j) == "e" || letra(j) == "E" {
                let signo = letra(j + 1) == "+" || letra(j + 1) == "-" ? j + 2 : j + 1
                if letra(signo)?.esCifra == true { j = signo }
            }
        }
        // Lo que lo acompaña: 10u32, 1.0f, 16px, 100%.
        while j < n, c[j].dePalabra { j += 1 }
        return unidades && letra(j) == "%" ? j + 1 : j
    }

    /// Un número suelto: ni parte de una fecha ni de una versión.
    func esNumero(_ desde: Int, _ hasta: Int) -> Bool {
        let inicio = c[desde] == "-" || c[desde] == "+" ? desde + 1 : desde
        return inicio < hasta && (c[inicio].esCifra || (c[inicio] == "." && letra(inicio + 1)?.esCifra == true))
            && c[inicio..<hasta].allSatisfy { $0.esHex || $0 == "." || $0 == "_" || $0 == "x" || $0 == "o" || $0 == "+" || $0 == "-" }
            && !c[inicio..<hasta].dropFirst().contains { $0 == "-" } && c[inicio..<hasta].count { $0 == "." } < 2
    }

    // MARK: Comentarios y cadenas

    mutating func abrirComentario(_ clase: ContextoCodigo.Comentario, largo: Int) {
        abrir(.comentario(clase, nivel: 1))
        let desde = i
        i += largo
        comentario(clase, 1, desde: desde)
    }

    private mutating func comentario(_ clase: ContextoCodigo.Comentario, _ nivel: Int, desde: Int) {
        var nivel = nivel
        while i < n {
            if clase == .html {
                if va("-->", en: i) { nivel = 0; i += 3; break }
            } else if clase == .linea {
                nivel = c.last == "\\" ? 1 : 0
                i = n
                break
            } else if c[i] == "*", letra(i + 1) == "/" {
                i += 2
                nivel -= 1
                if nivel == 0 { break }
                continue
            } else if clase == .anidado, c[i] == "/", letra(i + 1) == "*" {
                nivel += 1
                i += 2
                continue
            }
            i += 1
        }
        i = min(i, n)
        anotar(desde, i, .comentario)
        // Con demasiadas cosas abiertas puede no haberse guardado.
        guard case .comentario = estado.pila.last else { return }
        if nivel == 0 { estado.pila.removeLast() } else { estado.pila[estado.pila.count - 1] = .comentario(clase, nivel: nivel) }
    }

    /// Abre una cadena cuya comilla está en `comilla`; lo que lleve delante es suyo. Una comilla suelta, que no se cierra
    /// en la línea ni puede seguir en otra, no abre nada: es un apóstrofo.
    mutating func abrirCadena(_ cadena: ContextoCodigo.Cadena, comilla: Int) {
        let dentro = comilla + cadena.veces
        if !cadena.sigue, !vuelve(cadena.comilla, tras: dentro), !(cadena.escapes && c.last == "\\"),
           !((cadena.dentro == .llaves || cadena.dentro == .dolar) && llaveAbierta(tras: dentro)) {
            i = dentro
            trasValor = false
            return
        }
        let desde = i
        abrir(.cadena(cadena))
        i = dentro
        self.cadena(cadena, desde: desde)
    }

    private mutating func cadena(_ cadena: ContextoCodigo.Cadena, desde: Int) {
        var desde = desde
        func cierra(_ k: Int) -> Bool {
            for j in 0..<cadena.veces where letra(k + j) != cadena.comilla { return false }
            for j in 0..<cadena.almohadillas where letra(k + cadena.veces + j) != "#" { return false }
            return true
        }
        while i < n {
            let esta = c[i]
            if esta == "\\", cadena.escapes || cadena.almohadillas > 0 {
                // En `#"…"#` la barra solo cuenta con sus almohadillas detrás.
                var j = i + 1
                while j - i - 1 < cadena.almohadillas, letra(j) == "#" { j += 1 }
                guard j - i - 1 == cadena.almohadillas else { i += 1; continue }
                if cadena.dentro == .swift, letra(j) == "(" {
                    anotar(desde, i, .cadena)
                    i = j + 1
                    return sustituir(cierra: ")")
                }
                // En Python la barra no quita su sentido a una llave.
                i = cadena.dentro == .llaves && letra(j) == "{" ? j : j + 1
                continue
            }
            if esta == cadena.comilla, cierra(i) {
                if cadena.doble, letra(i + 1) == cadena.comilla { i += 2; continue }
                i += cadena.veces + cadena.almohadillas
                // `""""` acaba en la última comilla.
                while cadena.veces == 3, cadena.almohadillas == 0, letra(i) == cadena.comilla { i += 1 }
                anotar(desde, i, .cadena)
                cerrarUltimo()
                trasValor = true
                return
            }
            switch cadena.dentro {
            case .dolar where esta == "$" && letra(i + 1) == "{":
                anotar(desde, i, .cadena)
                i += 2
                return sustituir(cierra: "}")
            case .llaves where esta == "{":
                if letra(i + 1) == "{" { i += 2; continue }
                anotar(desde, i, .cadena)
                i += 1
                return sustituir(cierra: "}")
            case .shell where esta == "$" || esta == "`":
                let inicio = i
                if dolar() {
                    // Lo que se ha anotado detrás ya está puesto: la cadena de antes va delante.
                    anotarDelante(desde, inicio, .cadena)
                    if case .cadena = estado.pila.last { desde = i; continue }
                    return
                }
            default: break
            }
            i += 1
        }
        i = min(i, n)
        anotar(desde, i, .cadena)
    }

    private mutating func sustituir(cierra: LetraCodigo) {
        abrir(.codigo(alrededor, cierra: cierra, nivel: 0))
        trasValor = false
    }

    mutating func cerrarUltimo() { if !estado.pila.isEmpty { estado.pila.removeLast() } }

    private mutating func anotarDelante(_ desde: Int, _ hasta: Int, _ categoria: CategoriaSintaxis) {
        guard anota, hasta > desde else { return }
        let donde = tramos.firstIndex { $0.rango.lowerBound >= hasta } ?? tramos.count
        tramos.insert(TramoColor(rango: desde..<hasta, categoria: categoria), at: donde)
    }

    private mutating func abrirCruda(_ fin: String, dentro: Int) {
        let desde = i
        abrir(.cruda(fin: fin))
        i = dentro
        cruda(fin, desde: desde)
    }

    private mutating func cruda(_ fin: String, desde: Int) {
        while i < n, !va(fin, en: i) { i += 1 }
        if i < n {
            i += fin.utf8.count
            cerrarUltimo()
            trasValor = true
        }
        anotar(desde, i, .cadena)
    }

    /// Las llaves y los paréntesis de lo que se sustituye dentro de una cadena. `true` si esta letra la ha cerrado.
    private mutating func cerrarSustitucion() -> Bool {
        guard case .codigo(let suyo, let cierra, let nivel) = estado.pila.last else { return false }
        if c[i] == cierra, nivel == 0 {
            estado.pila.removeLast()
            i += 1
            trasValor = true
            return true
        }
        // En Python cuentan todos: los dos puntos de `{x:>8}` no son los de `{x[1:]}`.
        let todos = suyo == .python, abre: LetraCodigo = cierra == ")" ? "(" : cierra == "}" ? "{" : cierra
        if c[i] == cierra || (todos && (c[i] == ")" || c[i] == "]")) {
            estado.pila[estado.pila.count - 1] = .codigo(suyo, cierra: cierra, nivel: max(0, nivel - 1))
        } else if c[i] == abre || (todos && (c[i] == "(" || c[i] == "[")) {
            estado.pila[estado.pila.count - 1] = .codigo(suyo, cierra: cierra, nivel: nivel + 1)
        }
        return false
    }

    /// `{x:#06x}`: detrás de los dos puntos va cómo se escribe el valor, que es texto y no código.
    private mutating func empezarFormato() -> Bool {
        guard c[i] == ":", case .codigo(.python, _, 0) = estado.pila.last,
              case .cadena(let cadena) = estado.pila.dropLast().last, cadena.dentro == .llaves else { return false }
        estado.pila.removeLast()
        return true
    }

    // MARK: Los que se parecen: C, Swift, Rust, Python, JavaScript…

    private mutating func comun(_ suyo: LenguajeRevision, _ r: ReglasLenguaje) {
        let esta = c[i]
        if esta.esEspacio { i += 1; return }
        if va(r.comentario, en: i) {
            anotar(i, n, .comentario)
            if suyo == .c || suyo == .cpp, c.last == "\\" { abrir(.comentario(.linea, nivel: 1)) }
            i = n
            return
        }
        if r.bloques, esta == "/", letra(i + 1) == "*" { return abrirComentario(r.bloquesAnidados ? .anidado : .bloque, largo: 2) }
        if esta.abrePalabra {
            if !conPrefijo(suyo, r) { identificador(suyo, r) }
            return
        }
        if esta.esCifra || (esta == "." && letra(i + 1)?.esCifra == true && !trasValor) {
            let fin = finDeNumero(i, comillas: suyo == .cpp || suyo == .c)
            anotar(i, fin, .numero)
            i = fin
            return valor()
        }
        if empezarFormato() || cerrarSustitucion() { return }
        // Detrás de `x++` y de `x!` sigue habiendo un valor.
        if trasValor, esta == "+" || esta == "-", letra(i + 1) == esta { i += 2; return }
        if trasValor, esta == "!", letra(i + 1) != "=" { i += 1; return }
        if comillas(suyo, r) || signos(suyo, r) { return }
        // Un generador lleva un asterisco entre la palabra y su nombre.
        if !(esta == "*" && esperaFuncion) { (esperaFuncion, esperaTipo) = (false, false) }
        trasValor = esta == ")" || esta == "]" || (esta == "}" && siguiente(i + 1) == "/")
        i += 1
    }

    private mutating func valor() { (trasValor, esperaFuncion, esperaTipo) = (true, false, false) }

    /// Las cadenas que empiezan por letras: `f"…"`, `r#"…"#`, `R"x(…)x"`.
    private mutating func conPrefijo(_ suyo: LenguajeRevision, _ r: ReglasLenguaje) -> Bool {
        guard suyo == .python || suyo == .rust || suyo == .cpp else { return false }
        let fin = finDePalabra(i)
        guard fin - i <= 3, let sigue = letra(fin), sigue == "\"" || sigue == "'" || sigue == "#" else { return false }
        let prefijo = palabra(i, fin)
        switch suyo {
        case .python:
            let bajo = prefijo.lowercased()
            guard sigue != "#", ["r", "u", "b", "f", "t", "br", "rb", "fr", "rf", "tr", "rt"].contains(bajo) else { return false }
            comillaDePython(fin, conFormato: bajo.contains("f") || bajo.contains("t"))
        case .rust:
            if sigue == "'", prefijo == "b" {
                abrirCadena(.init(comilla: "'"), comilla: fin)
            } else if sigue == "\"", prefijo == "b" || prefijo == "c" {
                abrirCadena(.init(comilla: "\"", sigue: true), comilla: fin)
            } else if ["r", "br", "cr"].contains(prefijo) {
                var k = fin
                while letra(k) == "#" { k += 1 }
                guard letra(k) == "\"" else { return false }
                abrirCruda("\"" + String(repeating: "#", count: k - fin), dentro: k + 1)
            } else {
                return false
            }
        default:
            guard sigue == "\"", ["R", "LR", "uR", "UR", "u8R"].contains(prefijo),
                  let parentesis = (fin + 1..<min(n, fin + 18)).first(where: { c[$0] == "(" }) else { return false }
            abrirCruda(")" + palabra(fin + 1, parentesis) + "\"", dentro: parentesis + 1)
        }
        (esperaFuncion, esperaTipo) = (false, false)
        return true
    }

    private mutating func comillaDePython(_ k: Int, conFormato: Bool) {
        let triple = letra(k + 1) == c[k] && letra(k + 2) == c[k]
        abrirCadena(.init(comilla: c[k], veces: triple ? 3 : 1, dentro: conFormato ? .llaves : .nada, sigue: triple), comilla: k)
    }

    private mutating func comillas(_ suyo: LenguajeRevision, _ r: ReglasLenguaje) -> Bool {
        let esta = c[i]
        if suyo == .swift, esta == "#" {
            var k = i
            while letra(k) == "#" { k += 1 }
            if letra(k) == "/" {
                abrirCruda("/" + String(repeating: "#", count: k - i), dentro: k + 1)
                return true
            }
            guard letra(k) == "\"" else { return false }
            let triple = letra(k + 1) == "\"" && letra(k + 2) == "\""
            abrirCadena(.init(comilla: "\"", veces: triple ? 3 : 1, almohadillas: k - i, dentro: .swift, sigue: triple), comilla: k)
            return true
        }
        if suyo == .gml, esta == "@" || esta == "$", let comilla = letra(i + 1), comilla == "\"" || comilla == "'" {
            abrirCadena(esta == "@" ? .init(comilla: comilla, escapes: false, sigue: true) : .init(comilla: comilla, dentro: .llaves), comilla: i + 1)
            return true
        }
        if esta == "`" {
            switch suyo {
            case .go: abrirCadena(.init(comilla: "`", escapes: false, sigue: true), comilla: i)
            case .javascript, .typescript, .tsx: abrirCadena(.init(comilla: "`", dentro: .dolar, sigue: true), comilla: i)
            case .swift, .kotlin:
                // `default` entre comillas invertidas es un nombre cualquiera.
                let fin = finDePalabra(i + 1)
                i = letra(fin) == "`" ? fin + 1 : i + 1
                valor()
            default: return false
            }
            return true
        }
        if suyo == .rust, esta == "'" {
            if letra(i + 1) == "\\" {
                let cierre = (i + 3..<max(i + 3, min(n, i + 14))).first { c[$0] == "'" }
                anotar(i, cierre.map { $0 + 1 } ?? i, .cadena)
                i = cierre.map { $0 + 1 } ?? i + 1
            } else if letra(i + 2) == "'" {
                anotar(i, i + 3, .cadena)
                i += 3
            } else {
                // Un tiempo de vida.
                let fin = finDePalabra(i + 1)
                anotar(i, fin > i + 1 ? fin : i, .tipo)
                i = max(fin, i + 1)
            }
            valor()
            return true
        }
        guard esta == "\"" || (esta == "'" && r.comillaSimple) else { return false }
        if suyo == .python {
            comillaDePython(i, conFormato: false)
            return true
        }
        let triple = r.triples && esta == "\"" && letra(i + 1) == "\"" && letra(i + 2) == "\""
        let dentro: ContextoCodigo.Cadena.Dentro = suyo == .swift ? .swift : suyo == .kotlin && esta == "\"" ? .dolar : .nada
        abrirCadena(.init(comilla: esta, veces: triple ? 3 : 1, escapes: !(triple && suyo == .kotlin), dentro: dentro,
                          sigue: triple || suyo == .rust), comilla: i)
        return true
    }

    /// Directivas, anotaciones, expresiones regulares y etiquetas de JSX.
    private mutating func signos(_ suyo: LenguajeRevision, _ r: ReglasLenguaje) -> Bool {
        let esta = c[i]
        if esta == "#", r.directivas { return directiva(suyo) }
        if esta == "@", let categoria = r.arrobas, letra(i + 1)?.abrePalabra == true {
            var fin = i + 1
            while fin < n, c[fin].dePalabra || (c[fin] == "." && letra(fin + 1)?.abrePalabra == true) { fin += 1 }
            anotar(i, fin, categoria)
            i = fin
            valor()
            trasValor = false
            return true
        }
        guard suyo == .javascript || suyo == .typescript || suyo == .tsx || suyo == .swift, !trasValor else { return false }
        if esta == "/", let fin = suyo == .swift ? finDeExpresionDeSwift() : finDeExpresionRegular() {
            anotar(i, fin, .cadena)
            i = fin
            valor()
            return true
        }
        guard esta == "<", suyo != .typescript, suyo != .swift, let sigue = letra(i + 1) else { return false }
        if sigue == ">" {
            abrir(.hijos)
            i += 2
            return true
        }
        guard sigue.abrePalabra else { return false }
        // `<T,>(x)` y `<T extends U>(x)` son funciones con un tipo por concretar.
        let fin = finDePalabra(i + 1)
        if siguiente(fin) == "," || va(" extends ", en: fin) { return false }
        abrirEtiqueta(jsx: true, cierra: false, nombre: i + 1)
        return true
    }

    private mutating func finDeExpresionRegular() -> Int? {
        guard let sigue = letra(i + 1), sigue != "/", sigue != "*" else { return nil }
        let c = c
        return buscarCierre("/", desde: i + 1) { donde in
            var j = donde.lowerBound, enClase = false
            while j < donde.upperBound {
                switch c[j] {
                case "\\": j += 1
                case "[": enClase = true
                case "]": enClase = false
                case "/" where !enClase: return j
                default: break
                }
                j += 1
            }
            return nil
        }.map { finDePalabra($0 + 1) }
    }

    /// Una barra suelta también es un operador, `reduce(1, /)`: solo abre si no lleva un espacio a los lados y lo de dentro
    /// tiene sus paréntesis en pareja. `func /(a: A, b: B)` lo declara.
    private func finDeExpresionDeSwift() -> Int? {
        var j = i + 1, nivel = 0
        guard j < n, c[j] != "/", c[j] != "*", !c[j].esEspacio, !va("func /", en: i - 5) else { return nil }
        let fin = min(n, j + Self.cerca)
        while j < fin {
            switch c[j] {
            case "\\": j += 1
            case "(": nivel += 1
            case ")": nivel -= 1
            case "/": return nivel == 0 && !c[j - 1].esEspacio ? j + 1 : nil
            default: break
            }
            if nivel < 0 { return nil }
            j += 1
        }
        return nil
    }

    private mutating func directiva(_ suyo: LenguajeRevision) -> Bool {
        var desde = i + 1
        while desde < n, c[desde] == " " { desde += 1 }
        let fin = finDePalabra(desde)
        if suyo == .gml, fin - desde == 6, c[desde..<fin].allSatisfy(\.esHex) {
            anotar(i, fin, .numero)
            i = fin
            return true
        }
        guard fin > desde, i == primera || suyo == .swift else { return false }
        let nombre = palabra(desde, fin)
        anotar(i, fin, .palabraClave)
        i = fin
        switch nombre {
        case "include", "import":
            while i < n, c[i].esEspacio { i += 1 }
            if letra(i) == "<", let cierre = (i..<min(n, i + Self.cerca)).first(where: { c[$0] == ">" }) {
                anotar(i, cierre + 1, .cadena)
                i = cierre + 1
            }
        // Lo que sigue es una frase.
        case "error", "warning", "region", "endregion", "pragma":
            if suyo == .c || suyo == .cpp { i = (i..<n).first { va("/*", en: $0) || va("//", en: $0) } ?? n } else if suyo != .swift { i = n }
        default: break
        }
        trasValor = false
        return true
    }

    private mutating func identificador(_ suyo: LenguajeRevision, _ r: ReglasLenguaje) {
        let desde = i
        i = finDePalabra(i)
        // Para saber qué queda abierto solo hace falta distinguir un valor de una palabra clave, y solo donde una barra puede abrir algo.
        guard anota || suyo == .swift || suyo == .javascript || suyo == .tsx || suyo == .typescript else { return valor() }
        let nombre = palabra(desde, i), sigue = siguiente(i)
        let trasPunto = letra(desde - 1) == "." && letra(desde - 2) != "."
        if !trasPunto, esClave(nombre, suyo, r, sigue) {
            anotar(desde, i, .palabraClave)
            let nombra = sigue?.abrePalabra == true
            esperaFuncion = r.deFuncion.contains(nombre) && (nombra || sigue == "*" || sigue == "`")
            esperaTipo = r.deTipo.contains(nombre) && nombra
            trasValor = ["this", "self", "super", "null", "nil", "true", "false", "undefined"].contains(nombre)
            return
        }
        if esperaFuncion {
            // Kotlin nombra antes el tipo al que se le añade: `fun String.vacia()`.
            if sigue == ".", letra(i) == "." { anotar(desde, i, .tipo); return }
            anotar(desde, i, .funcion)
        } else if esperaTipo || r.tipos.contains(nombre) || esNombreDeTipo(desde, i) {
            anotar(desde, i, .tipo)
        } else if letra(i) == "(" || (suyo == .rust && letra(i) == "!" && letra(i + 1) != "=") {
            anotar(desde, i, .funcion)
        }
        valor()
    }

    private func esClave(_ nombre: String, _ suyo: LenguajeRevision, _ r: ReglasLenguaje, _ sigue: LetraCodigo?) -> Bool {
        if r.claves.contains(nombre) {
            // Las etiquetas de los parámetros de Swift: `tramos(for: x)`.
            return !(suyo == .swift && letra(i) == ":" && !["default", "true", "false", "nil", "self"].contains(nombre))
        }
        guard r.blandas.contains(nombre), let sigue, letra(i)?.esEspacio == true else { return false }
        return sigue.abrePalabra || sigue == "{" || sigue == "\"" || sigue == "'" || sigue == "*" || sigue == "["
    }

    /// `VistaRevision`, y no `MAXIMO` ni `maximo`.
    private func esNombreDeTipo(_ desde: Int, _ hasta: Int) -> Bool {
        c[desde].esMayuscula && c[desde..<hasta].contains(where: \.esMinuscula)
    }

    // MARK: Etiquetas

    mutating func abrirEtiqueta(jsx: Bool, cierra: Bool, nombre: Int) {
        var fin = nombre
        while fin < n, c[fin].dePalabra || c[fin] == "-" || c[fin] == ":" || c[fin] == "." { fin += 1 }
        let suNombre = palabra(nombre, fin).lowercased()
        anotar(nombre, fin, jsx && letra(nombre)?.esMayuscula == true ? .tipo : .palabraClave)
        let cuerpo: LenguajeRevision? = jsx || cierra ? nil : suNombre == "script" ? .javascript : suNombre == "style" ? .css : nil
        abrir(.etiqueta(jsx: jsx, cierra: cierra, cuerpo: cuerpo))
        i = jsx ? finDeTipos(fin) : fin
    }

    /// Detrás de `<Lista<Fila>`: los tipos no cierran la etiqueta.
    private func finDeTipos(_ k: Int) -> Int {
        guard letra(k) == "<" else { return k }
        var j = k, nivel = 0
        while j < min(n, k + Self.cerca) {
            if c[j] == "<" { nivel += 1 } else if c[j] == ">", c[j - 1] != "=" { nivel -= 1 }
            if nivel == 0 { return j + 1 }
            j += 1
        }
        return k
    }

    private mutating func etiqueta(jsx: Bool, cierra: Bool, cuerpo: LenguajeRevision?) {
        let esta = c[i]
        if esta == ">" || (esta == "/" && letra(i + 1) == ">") {
            let sola = esta == "/"
            i += sola ? 2 : 1
            cerrarUltimo()
            trasValor = true
            if jsx {
                if cierra, case .hijos = estado.pila.last { estado.pila.removeLast() } else if !cierra, !sola { abrir(.hijos) }
            } else if !sola, let cuerpo {
                abrir(.incrustado(cuerpo, hasta: cuerpo == .css ? "</style" : "</script"))
                trasValor = false
                limitar()
            }
            return
        }
        if jsx, esta == "{" {
            i += 1
            return sustituir(cierra: "}")
        }
        if esta == "\"" || esta == "'" {
            return abrirCadena(.init(comilla: esta, escapes: false, sigue: true), comilla: i)
        }
        let desde = i
        while i < n, c[i].dePalabra || c[i] == "-" || c[i] == ":" || c[i] == "@" || c[i] == "." { i += 1 }
        // Un valor sin comillas: `<input type=text>`.
        anotar(desde, i, letra(desde - 1) == "=" ? .cadena : .tipo)
        if i == desde { i += 1 }
    }

    private mutating func hijos() {
        while i < n, c[i] != "<", c[i] != "{" { i += 1 }
        guard i < n else { return }
        if c[i] == "{" {
            i += 1
            return sustituir(cierra: "}")
        }
        if letra(i + 1) == "/" {
            abrirEtiqueta(jsx: true, cierra: true, nombre: i + 2)
        } else if letra(i + 1) == ">" {
            i += 2
            abrir(.hijos)
        } else if letra(i + 1)?.abrePalabra == true {
            abrirEtiqueta(jsx: true, cierra: false, nombre: i + 1)
        } else {
            i += 1
        }
    }

    mutating func html() {
        while i < n, c[i] != "<", c[i] != "&" { i += 1 }
        guard i < n else { return }
        if va("<!--", en: i) { return abrirComentario(.html, largo: 4) }
        if va("<![CDATA[", en: i) { return abrirCruda("]]>", dentro: i + 9) }
        if c[i] == "&" {
            let fin = finDePalabra(letra(i + 1) == "#" ? i + 2 : i + 1)
            if letra(fin) == ";", fin > i + 1 { anotar(i, fin + 1, .numero) }
            i = max(fin, i + 1)
        } else if letra(i + 1) == "!" || letra(i + 1) == "?" {
            abrirEtiqueta(jsx: false, cierra: true, nombre: i + 2)
        } else if letra(i + 1) == "/", letra(i + 2)?.abrePalabra == true {
            abrirEtiqueta(jsx: false, cierra: true, nombre: i + 2)
        } else if letra(i + 1)?.abrePalabra == true {
            abrirEtiqueta(jsx: false, cierra: false, nombre: i + 1)
        } else {
            i += 1
        }
    }

    // MARK: Shell

    private mutating func lista() {
        if c[i] == ")" {
            cerrarUltimo()
            i += 1
        } else {
            empiezaOrden = false
            shell()
        }
    }

    mutating func shell() {
        let esta = c[i]
        if esta.esEspacio { i += 1; return }
        if esta == "#", i == 0 || c[i - 1].esEspacio || c[i - 1] == ";" || c[i - 1] == "(" {
            anotar(i, n, .comentario)
            i = n
            return
        }
        if cerrarSustitucion() { empiezaOrden = false; return }
        switch esta {
        case "'", "\"":
            empiezaOrden = false
            return abrirCadena(.init(comilla: esta, escapes: esta == "\"", dentro: esta == "\"" ? .shell : .nada, sigue: true), comilla: i)
        case "\\":
            i = min(n, i + 2)
            return
        case "$", "`":
            if letra(i + 1) == "'" {
                abrirCadena(.init(comilla: "'", sigue: true), comilla: i + 1)
            } else if dolar() {
                // `$(` empieza otra orden.
                if case .codigo(.shell, _, 0) = estado.pila.last, letra(i - 1) == "(" || letra(i - 1) == "`" { empiezaOrden = true; return }
            } else {
                i += 1
            }
            empiezaOrden = false
            return
        case "<":
            let doble = letra(i + 1) == "<"
            if doble, letra(i + 2) != "<", !enCuentas { return anunciar() }
            i += !doble ? 1 : letra(i + 2) == "<" ? 3 : 2
            empiezaOrden = false
            return
        case "(" where letra(i - 1) == "=":
            i += 1
            return abrir(.lista)
        case ";", "|", "&", "(", "{", "!":
            // `2>&1` no acaba la orden.
            empiezaOrden = esta != "&" || letra(i - 1) != ">"
            i += 1
            return
        case "=" where letra(i + 1) == "~":
            i += 2
            empiezaOrden = false
            return expresionDeShell()
        case ">", ")", "}", "=", "[", "]", "*", "?", "~", ",":
            i += 1
            empiezaOrden = esta == ")"
            return
        default: break
        }
        palabraDeShell()
    }

    private mutating func palabraDeShell() {
        let desde = i
        while i < n, !c[i].esEspacio, !Self.cortanShell.contains(c[i]) { i += 1 }
        if i == desde { i += 1; return }
        if letra(i) == "=" || (letra(i) == "+" && letra(i + 1) == "="), c[desde].abrePalabra, c[desde..<i].allSatisfy(\.dePalabra) {
            // Una asignación no es una orden: puede venir detrás.
            anotar(desde, i, .tipo)
            i += 1
            while i < n, !c[i].esEspacio, !Self.cortanShell.contains(c[i]) {
                let valor = i
                while i < n, !c[i].esEspacio, !Self.cortanShell.contains(c[i]) { i += 1 }
                if esNumero(valor, i) { anotar(valor, i, .numero) }
            }
            return
        }
        let nombre = palabra(desde, i)
        if empiezaOrden, c[desde] != "-", !esCasoDeShell(desde) {
            let clave = ReglasLenguaje.shell.contains(nombre)
            anotar(desde, i, clave ? .palabraClave : .funcion)
            empiezaOrden = ReglasLenguaje.shellSigueOrden.contains(nombre)
        } else if nombre == "in" || nombre == "do" {
            anotar(desde, i, .palabraClave)
        } else if esNumero(desde, i) {
            anotar(desde, i, .numero)
        }
    }

    /// Dentro de `((…))`, `<<` no anuncia un texto: desplaza bits.
    private var enCuentas: Bool {
        var nivel = 0
        for k in stride(from: i - 1, through: max(1, i - Self.cerca), by: -1) {
            if c[k] == ")" { nivel += 1 } else if c[k] == "(" {
                if nivel == 0, c[k - 1] == "(" { return true }
                nivel = max(0, nivel - 1)
            }
        }
        return false
    }

    /// `inicio|fin)`, en un `case`: no son órdenes.
    private func esCasoDeShell(_ desde: Int) -> Bool {
        if case .codigo = estado.pila.last { return false }
        let fin = (i..<min(n, i + Self.cerca)).first { !c[$0].dePalabra && !Self.enCasoDeShell.contains(c[$0]) }
        return fin.map { c[$0] == ")" } == true && !c[max(primera, desde - Self.cerca)..<desde].contains("(")
    }

    private static let enCasoDeShell = Set<LetraCodigo>(["|", "-", ".", "*", "?", "[", "]", "+"])

    /// Lo que va detrás de `=~`, hasta el primer espacio que no esté entre paréntesis ni corchetes. Lo que se sustituye, no.
    private mutating func expresionDeShell() {
        while i < n, c[i].esEspacio { i += 1 }
        let desde = i
        var nivel = 0, enClase = false
        while i < n, !c[i].esEspacio || nivel > 0 || enClase {
            if c[i] == "\"" || c[i] == "'" || (c[i] == "$" && (letra(i + 1)?.abrePalabra == true || letra(i + 1) == "{")) { break }
            switch c[i] {
            case "\\": i += 1
            case "[": enClase = true
            case "]": enClase = false
            case "(" where !enClase: nivel += 1
            case ")" where !enClase: nivel -= 1
            default: break
            }
            i += 1
        }
        i = min(i, n)
        anotar(desde, i, .cadena)
    }

    private static let cortanShell = Set<LetraCodigo>(["'", "\"", "$", "`", ";", "|", "&", "(", ")", "<", ">", "=", "{", "}", "\\"])

    /// `$x`, `${x:-y}`, `$(orden)` o `` `orden` ``. `false` si es una letra suelta.
    private mutating func dolar() -> Bool {
        if c[i] == "`" {
            i += 1
            abrir(.codigo(.shell, cierra: "`", nivel: 0))
            empiezaOrden = true
            return true
        }
        guard let sigue = letra(i + 1) else { return false }
        if sigue == "(" {
            i += 2
            abrir(.codigo(.shell, cierra: ")", nivel: 0))
            empiezaOrden = true
            return true
        }
        let desde = i
        if sigue == "{" {
            var nivel = 0
            i += 1
            while i < n {
                if c[i] == "\\" { i += 1 } else if c[i] == "{" { nivel += 1 } else if c[i] == "}" { nivel -= 1 }
                i += 1
                if nivel == 0 { break }
            }
            i = min(i, n)
        } else if sigue.abrePalabra {
            i = finDePalabra(i + 1)
        } else if sigue.esCifra || ["?", "!", "#", "@", "*", "-", "$"].contains(sigue) {
            i += 2
        } else {
            return false
        }
        anotar(desde, i, .tipo)
        return true
    }

    /// `<<FIN`: el texto empieza en la línea siguiente.
    private mutating func anunciar() {
        i += 2
        let quita = letra(i) == "-"
        if quita || letra(i) == "~" { i += 1 }
        while letra(i) == " " { i += 1 }
        let desde = i
        var comilla: LetraCodigo?
        if let esta = letra(i), esta == "'" || esta == "\"" || esta == "\\" {
            comilla = esta
            i += 1
        }
        let nombre = i
        while i < n, c[i].dePalabra || c[i] == "-" || c[i] == "." { i += 1 }
        guard i > nombre, !c[nombre].esCifra else { return }
        estado.anunciados.append(TextoDeShell(fin: palabra(nombre, i), quitaTabuladores: quita, sustituye: comilla == nil))
        if let comilla, comilla != "\\", letra(i) == comilla { i += 1 }
        anotar(desde, i, .tipo)
    }

    private mutating func textoDeShell(_ texto: TextoDeShell) {
        var desde = i
        while i < n {
            if texto.sustituye, c[i] == "\\" { i += 2; continue }
            let inicio = i
            if texto.sustituye, c[i] == "$" || c[i] == "`", dolar() {
                anotarDelante(desde, inicio, .cadena)
                guard case .textoDeShell = estado.pila.last else { return }
                desde = i
                continue
            }
            i += 1
        }
        i = min(i, n)
        anotar(desde, i, .cadena)
    }
}

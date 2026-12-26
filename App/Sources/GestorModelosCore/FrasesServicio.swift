//
//  FrasesServicio.swift — lo que el servicio dejó escrito en español, en el idioma de la persona
//
//  Las órdenes ya contestan en el idioma de la app. Los estados que Brida y su barra leen de un archivo
//  siguen en español, que es como los guarda el servicio: aquí se traducen al pintarlos, con los mismos
//  catálogos y las mismas reglas que `gestor_modelos/idioma_frases.py` (`frases_casos.json` los compara).
//

import Foundation
import Synchronization

public final class FrasesServicio: Sendable {
    /// Las del servicio que viaja en la app. Una prueba pone las del repositorio con `$compartidas`.
    @TaskLocal public static var compartidas = de(control: ResolvedorEjecutables.ordenPropia("modelos-control"))
    private static let abiertas = Mutex<[URL: FrasesServicio]>([:])

    /// Las del servicio al que pertenece esa orden: la barra usa el de la app que la contiene.
    public static func de(control: URL) -> FrasesServicio {
        let carpeta = control.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("gestor_modelos/frases", isDirectory: true)
        return abiertas.withLock { conocidas in
            if let conocida = conocidas[carpeta] { return conocida }
            let nueva = FrasesServicio(carpeta: carpeta)
            conocidas[carpeta] = nueva
            return nueva
        }
    }

    private struct Catalogo: Sendable {
        var fijas: [String: Frase] = [:]
        /// Primero las que más texto fijan.
        var conHuecos: [Frase] = []
        /// Cuáles de `conHuecos` llevan cada palabra; las que no llevan ninguna entera, en la vacía.
        var porPalabra: [String: [Int]] = [:]

        /// Las frases con huecos de las que puede salir `texto`, en su orden.
        func candidatas(_ texto: String) -> [Frase] {
            let palabras = Set(texto.lowercased().matches(of: #/\w+/#).map { String($0.output) } + [""])
            return palabras.flatMap { porPalabra[$0] ?? [] }.sorted().map { conHuecos[$0] }
        }
    }

    /// En un hueco, esto dice que el texto son varias frases.
    private static let deVarias = [". ", "; ", ", y", "\n", " · "]
    /// Más trozos no son una frase del servicio, sino un registro pegado.
    private static let trozosMaximos = 24
    /// Lo que tiene que fijar una frase con huecos: una más corta («en {1}») solo se busca dentro de un hueco.
    private static let peso = 5
    /// Una frase más corta («{1} vacío») también encaja dentro de otra: no vale si deja español en un hueco.
    private static let pesoCorto = 12
    /// «en {1}», «de {1}» y «a {1}» dicen dónde está algo: no valen si lo que sigue es una palabra española («en uso»).
    private static let pesoNombre = 4

    private let carpeta: URL
    private let catalogo = Mutex<Catalogo?>(nil)
    private let dichas = Mutex<[String: String]>([:])

    public init(carpeta: URL) { self.carpeta = carpeta }

    /// `texto` en el idioma activo; lo que no es una frase del servicio se queda como está.
    public func t(_ texto: String, locale: Locale = IdiomaApp.localeActiva) -> String {
        let codigo = IdiomaApp.codigoCatalogo(for: locale)
        guard codigo != "es" else { return texto }
        let clave = codigo + "\u{0}" + texto
        if let dicha = dichas.withLock({ $0[clave] }) { return dicha }
        let dicha = traducir(texto, codigo)
        dichas.withLock {
            if $0.count > 2_000 { $0.removeAll() }
            $0[clave] = dicha
        }
        return dicha
    }

    /// Los valores de `frase` («el motor salió con {1}: {2}») si `texto` la contiene, esté en el idioma que esté.
    public func valores(de frase: String, en texto: String) -> [String]? {
        let conocida = leido().fijas[frase] ?? leido().conHuecos.first { $0.espanol == frase }
        let formas = [frase, conocida?.ingles, conocida?.chino].compactMap(\.self)
        return formas.lazy.compactMap { Frase(espanol: $0, ingles: "", chino: "").contenida(en: texto) }.first
    }

    /// Si `texto` sale de una frase que en español empieza por `inicio` («bloqueado…»), esté en el idioma que esté.
    public func empieza(_ texto: String, por inicio: String) -> Bool {
        let formas = [texto, Self.inicial(texto, mayuscula: false)]
        guard !texto.lowercased().hasPrefix(inicio) else { return true }
        return leido().fijas.values.contains { frase in
            frase.espanol.hasPrefix(inicio) && [frase.ingles, frase.chino].contains { dicho in formas.contains { $0.hasPrefix(dicho) } }
        } || leido().conHuecos.contains { frase in
            frase.espanol.hasPrefix(inicio) && [frase.ingles, frase.chino].contains { dicho in
                let dicha = Frase(espanol: dicho, ingles: "", chino: "")
                return formas.contains { dicha.valores(en: $0) != nil }
            }
        }
    }

    // MARK: - Traducir

    private func traducir(_ texto: String, _ codigo: String, peso: Int = FrasesServicio.peso) -> String {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        // Una palabra suelta es un código que compara el programa; dentro de un hueco, no.
        guard !limpio.isEmpty, peso == 0 || limpio.contains(" ") else { return texto }
        var dicho = frase(limpio, codigo, peso: peso)
        if dicho == nil {
            let porTrozos = porTrozos(limpio, codigo)
            dicho = porTrozos?.completo == true
                ? porTrozos?.dicho : conHuecos(limpio, codigo, estricta: false) ?? porTrozos?.dicho
            // Entero o nada: media frase en cada idioma se entiende peor que una en español.
            if porTrozos?.completo != true, dicho.map(Self.quedaEspanol) == true { return texto }
        }
        guard let dicho, let rango = texto.range(of: limpio) else { return texto }
        return texto.replacingCharacters(in: rango, with: dicho)
    }

    private func frase(_ texto: String, _ codigo: String, peso: Int = FrasesServicio.peso) -> String? {
        let fija = { (t: String) in self.leido().fijas[t]?.en(codigo) }
        let abierta = { (t: String) in self.conHuecos(t, codigo, estricta: true, peso: peso) }
        return fija(texto) ?? otrasFormas(texto, codigo, fija) ?? abierta(texto) ?? otrasFormas(texto, codigo, abierta)
    }

    private func conHuecos(_ texto: String, _ codigo: String, estricta: Bool,
                           peso: Int = FrasesServicio.peso) -> String? {
        for frase in leido().candidatas(texto) where frase.peso >= peso {
            guard let valores = frase.valores(en: texto) else { continue }
            if estricta, valores.values.contains(where: { valor in Self.deVarias.contains { valor.contains($0) } }) { continue }
            if frase.empiezaPorHueco, let principio = frase.huecos.first.flatMap({ valores[$0] }), llevaOtra(principio, codigo) { continue }
            // Lo que va «entre comillas» es un nombre: se copia.
            let dichos = valores.map { hueco, valor in
                (hueco, frase.citados.contains(hueco) ? valor : self.valor(valor, codigo))
            }
            let intactos = dichos.filter { valores[$0] == $1 }.map(\.1)
            if frase.peso < Self.pesoNombre, intactos.contains(where: { $0.wholeMatch(of: #/[a-záéíóúñü]+(?: \d+)?\.?/#) != nil }) { continue }
            if frase.peso < Self.pesoCorto, intactos.contains(where: Self.llevaEspanol) { continue }
            let porHueco = Dictionary(dichos) { $1 }
            return Frase.rellena(frase.en(codigo)) { porHueco[$0] ?? "" }
        }
        return nil
    }

    /// «aplazado: el registro», delante de «está dañado», no es un nombre: es otra frase y el comienzo de esta.
    private func llevaOtra(_ principio: String, _ codigo: String) -> Bool {
        let fija = { (t: String) in self.leido().fijas[t]?.en(codigo) }
        return principio.components(separatedBy: ": ").dropLast().contains { (fija($0) ?? otrasFormas($0, codigo, fija)) != nil }
    }

    /// Palabras que en inglés y chino solo salen si algo se quedó en español; lo que va entre comillas es un nombre.
    private static func quedaEspanol(_ dicho: String) -> Bool {
        dicho.replacing(#/“[^”]*”/#, with: "").contains(#/\b(?:el|los|las|del|que|una|está|para|con|pero)\b/#)
    }

    private static func llevaEspanol(_ texto: String) -> Bool {
        texto.contains(#/\b(?:el|la|los|las|un|una|de|del|que|no|se|en|con|por|para|es|está)\b/#)
    }

    private func valor(_ valor: String, _ codigo: String) -> String {
        guard valor.range(of: #"^[-~≈]?\d+,\d+( ?[\w/%]+)?$"#, options: .regularExpression) != nil,
              let coma = valor.firstIndex(of: ",") else { return traducir(valor, codigo, peso: 0) }
        return valor.replacingCharacters(in: coma...coma, with: ".")
    }

    /// La frase con la inicial o el punto final cambiados, como la deja quien la une a otra.
    private func otrasFormas(_ texto: String, _ codigo: String, _ buscar: (String) -> String?) -> String? {
        let conPunto = texto.hasSuffix(".") && !texto.hasSuffix("..")
        let otroPunto = conPunto ? String(texto.dropLast()) : texto + "."
        let mayuscula = texto.first?.isUppercase == true
        for (forma, cambiaInicial, cambiaPunto) in [
            (Self.inicial(texto, mayuscula: !mayuscula), true, false),
            (otroPunto, false, true),
            (Self.inicial(otroPunto, mayuscula: !mayuscula), true, true),
        ] {
            guard forma.count > 1, var dicho = buscar(forma) else { continue }
            if cambiaInicial { dicho = Self.inicial(dicho, mayuscula: mayuscula) }
            if cambiaPunto {
                while let ultimo = dicho.last, ".。".contains(ultimo) { dicho.removeLast() }
                if conPunto { dicho += codigo == "en" ? "." : "。" }
            }
            return dicho
        }
        return nil
    }

    private static func inicial(_ texto: String, mayuscula: Bool) -> String {
        guard let primera = texto.first else { return texto }
        return (mayuscula ? primera.uppercased() : primera.lowercased()) + texto.dropFirst()
    }

    /// Las frases de un texto que son varias, una a una, y si se conocen todas.
    private func porTrozos(_ texto: String, _ codigo: String) -> (dicho: String, completo: Bool)? {
        let cortes = texto.ranges(of: #/\. |; |: |\n+| · | — |, y /#)
        guard !cortes.isEmpty, cortes.count < Self.trozosMaximos else { return nil }
        let inicios = [texto.startIndex] + cortes.map(\.upperBound)
        let finales = cortes.map(\.lowerBound) + [texto.endIndex]
        var (dicho, desde, hallada, completo) = ("", 0, false, true)
        while desde < inicios.count {
            var hasta = desde
            var parte = String(texto[inicios[desde]..<finales[desde]])
            // Cada vez, el tramo más largo que sea una frase.
            let tramo = (desde..<inicios.count).reversed().lazy
                .filter { $0 - desde + 1 < inicios.count }
                .compactMap { fin in self.frase(String(texto[inicios[desde]..<finales[fin]]), codigo).map { (fin, $0) } }
                .first
            if let tramo {
                (hasta, parte, hallada) = (tramo.0, tramo.1, true)
            } else if parte.wholeMatch(of: #/[-~≈]?\d[\d.,]*(?: ?(?:[KMGT]?B|K|M|m?s|tok\/s|%))?/#) != nil {
                // «25,2 GB» entre dos frases no es de nadie: se dice con el decimal de cada idioma.
                parte = parte.replacing(",", with: ".")
            } else {
                completo = false
            }
            dicho += parte
            if hasta + 1 < inicios.count {
                dicho += Self.separador(String(texto[finales[hasta]..<inicios[hasta + 1]]), codigo)
            }
            desde = hasta + 1
        }
        return hallada ? (dicho, completo) : nil
    }

    private static func separador(_ texto: String, _ codigo: String) -> String {
        guard codigo == "zh-Hans" else { return texto == ", y " ? ", and " : texto }
        return [". ": "。", "; ": "；", ": ": "：", " — ": "——", ", y ": "，"][texto] ?? texto
    }

    // MARK: - Catálogo

    private func leido() -> Catalogo {
        catalogo.withLock { guardado in
            if let guardado { return guardado }
            var nuevo = Catalogo()
            for (espanol, dichos) in frasesDeLaCarpeta() where dichos.count == 2 {
                let frase = Frase(espanol: espanol, ingles: dichos[0], chino: dichos[1])
                if frase.huecos.isEmpty { nuevo.fijas[espanol] = frase } else { nuevo.conHuecos.append(frase) }
            }
            nuevo.conHuecos.sort { ($1.peso, $0.espanol) < ($0.peso, $1.espanol) }
            for (i, frase) in nuevo.conHuecos.enumerated() { nuevo.porPalabra[frase.clave, default: []].append(i) }
            guardado = nuevo
            return nuevo
        }
    }

    /// Sin los catálogos, los textos se enseñan como los guardó el servicio.
    private func frasesDeLaCarpeta() -> [String: [String]] {
        do {
            return try FileManager.default
                .contentsOfDirectory(at: carpeta.resolvingSymlinksInPath(), includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }
                .reduce(into: [:]) { todas, archivo in
                    let frases = try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: archivo))
                    todas.merge(frases) { primera, _ in primera }
                }
        } catch {
            return [:]
        }
    }
}

/// Una frase del servicio y sus traducciones: «Falta {1} en {2}».
private final class Frase: Sendable {
    let espanol: String
    let ingles: String
    let chino: String
    let huecos: [String]
    /// Los huecos que van «entre comillas».
    let citados: Set<String>
    /// Los caracteres que fija.
    let peso: Int
    /// La palabra más larga que la frase lleva siempre entera; vacía si no lleva ninguna.
    let clave: String
    private let trozos: [String]
    private let patron = Mutex<NSRegularExpression?>(nil)

    init(espanol: String, ingles: String, chino: String) {
        self.espanol = espanol
        self.ingles = ingles
        self.chino = chino
        var (trozos, huecos, desde) = ([String](), [String](), espanol.startIndex)
        for hueco in espanol.matches(of: /\{(\d+)\}/) {
            trozos.append(String(espanol[desde..<hueco.range.lowerBound]))
            huecos.append(String(hueco.output.1))
            desde = hueco.range.upperBound
        }
        trozos.append(String(espanol[desde...]))
        self.trozos = trozos
        self.huecos = huecos
        citados = Set(huecos.enumerated().filter { trozos[$0.offset].hasSuffix("«") && trozos[$0.offset + 1].hasPrefix("»") }
            .map(\.element))
        clave = Self.clave(trozos)
        peso = trozos.reduce(0) { $0 + $1.unicodeScalars.count }
    }

    private static func clave(_ trozos: [String]) -> String {
        var clave: Substring = ""
        for (i, trozo) in trozos.enumerated() {
            for palabra in trozo.matches(of: #/\w+/#) {
                let pegada = palabra.range.lowerBound == trozo.startIndex && i > 0
                    || palabra.range.upperBound == trozo.endIndex && i + 1 < trozos.count
                if !pegada, palabra.output.count > clave.count { clave = palabra.output }
            }
        }
        return clave.lowercased()
    }

    func en(_ codigo: String) -> String { codigo == "en" ? ingles : chino }

    /// Lo que hay en cada hueco si `texto` sale entero de esta frase.
    func valores(en texto: String) -> [String: String]? {
        guard texto.unicodeScalars.count > peso, trozos.allSatisfy({ $0.isEmpty || texto.contains($0) }) else { return nil }
        let patron = patron.withLock { guardado in
            if guardado == nil { guardado = Self.expresion("^" + fijos.joined(separator: "(.+?)") + "$") }
            return guardado
        }
        guard let grupos = Self.grupos(patron, texto) else { return nil }
        return Dictionary(zip(huecos, grupos)) { $1 }
    }

    /// Los valores si `texto` contiene la frase, sola o entre otras.
    func contenida(en texto: String) -> [String]? {
        let final = trozos.last?.isEmpty == true ? "(.+)" : nil
        var piezas = fijos.dropLast().map { $0 + "(.+?)" }.joined()
        if let final { piezas = String(piezas.dropLast("(.+?)".count)) + final }
        return Self.grupos(Self.expresion(piezas + (fijos.last ?? "")), texto)
    }

    static func rellena(_ plantilla: String, _ valor: (String) -> String) -> String {
        plantilla.replacing(/\{(\d+)\}/) { valor(String($0.output.1)) }
    }

    var empiezaPorHueco: Bool { trozos.first?.isEmpty == true }

    private var fijos: [String] { trozos.map { NSRegularExpression.escapedPattern(for: $0) } }

    private static func expresion(_ patron: String) -> NSRegularExpression? {
        do {
            return try NSRegularExpression(pattern: patron, options: [.dotMatchesLineSeparators])
        } catch {
            return nil
        }
    }

    private static func grupos(_ patron: NSRegularExpression?, _ texto: String) -> [String]? {
        guard let hallado = patron?.firstMatch(in: texto, range: NSRange(texto.startIndex..., in: texto)) else { return nil }
        return (1..<hallado.numberOfRanges).compactMap { Range(hallado.range(at: $0), in: texto).map { String(texto[$0]) } }
    }
}

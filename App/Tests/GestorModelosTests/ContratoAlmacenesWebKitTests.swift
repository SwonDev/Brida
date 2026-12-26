import Foundation
import Testing

@Suite("Contrato de aislamiento de almacenes WebKit", .estadoDePruebaPropio)
struct ContratoAlmacenesWebKitTests {
    private static let nombreHelper = "AlmacenesWebKitPruebas.swift"
    private static let nombrePruebaOptIn = "XDosProcesosWebKitTests.swift"

    /// Retira comentarios `//` y `/* ... */` (incluso anidados) fuera de literales de cadena,
    /// de modo que `https://` dentro de una cadena no oculte código posterior y el código embebido
    /// en cadenas de sonda siga siendo inspeccionable.
    private static func sinComentarios(_ fuente: String) -> String {
        let caracteres = Array(fuente)
        var resultado = ""
        resultado.reserveCapacity(fuente.count)
        var i = 0
        while i < caracteres.count {
            let c = caracteres[i]
            // Cadena de varias líneas `"""..."""` (con o sin `#` externos).
            if c == "\"" && i + 2 < caracteres.count && caracteres[i + 1] == "\""
                && caracteres[i + 2] == "\""
            {
                var hashes = 0
                var k = i - 1
                while k >= 0 && caracteres[k] == "#" {
                    hashes += 1
                    k -= 1
                }
                resultado.append("\"\"\"")
                i += 3
                while i < caracteres.count {
                    if caracteres[i] == "\"" && i + 2 < caracteres.count
                        && caracteres[i + 1] == "\"" && caracteres[i + 2] == "\""
                    {
                        var cierre = true
                        if hashes > 0 {
                            if i + 2 + hashes >= caracteres.count {
                                cierre = false
                            } else {
                                for h in 1...hashes where caracteres[i + 2 + h] != "#" {
                                    cierre = false
                                    break
                                }
                            }
                        }
                        resultado.append("\"\"\"")
                        i += 3
                        if cierre {
                            for _ in 0..<hashes {
                                resultado.append("#")
                                i += 1
                            }
                            break
                        }
                    } else {
                        resultado.append(caracteres[i])
                        i += 1
                    }
                }
                continue
            }
            // Cadena de una línea `"..."` (con o sin `#` externos).
            if c == "\"" {
                var hashes = 0
                var k = i - 1
                while k >= 0 && caracteres[k] == "#" {
                    hashes += 1
                    k -= 1
                }
                resultado.append(c)
                i += 1
                while i < caracteres.count {
                    let ch = caracteres[i]
                    if hashes == 0 && ch == "\\" && i + 1 < caracteres.count {
                        resultado.append(ch)
                        resultado.append(caracteres[i + 1])
                        i += 2
                        continue
                    }
                    resultado.append(ch)
                    i += 1
                    if ch == "\"" {
                        var cierre = true
                        if hashes > 0 {
                            if i + hashes > caracteres.count {
                                cierre = false
                            } else {
                                for h in 0..<hashes where caracteres[i + h] != "#" {
                                    cierre = false
                                    break
                                }
                            }
                        }
                        if cierre {
                            for _ in 0..<hashes {
                                resultado.append("#")
                                i += 1
                            }
                            break
                        }
                    } else if ch == "\n" {
                        break
                    }
                }
                continue
            }
            // Comentario de línea `// ...`
            if c == "/" && i + 1 < caracteres.count && caracteres[i + 1] == "/" {
                resultado.append(" ")
                i += 2
                while i < caracteres.count && caracteres[i] != "\n" {
                    i += 1
                }
                continue
            }
            // Comentario de bloque `/* ... */` con soporte de anidación de Swift.
            if c == "/" && i + 1 < caracteres.count && caracteres[i + 1] == "*" {
                resultado.append(" ")
                i += 2
                var nivel = 1
                while i < caracteres.count && nivel > 0 {
                    if caracteres[i] == "/" && i + 1 < caracteres.count && caracteres[i + 1] == "*"
                    {
                        nivel += 1
                        i += 2
                    } else if caracteres[i] == "*" && i + 1 < caracteres.count
                        && caracteres[i + 1] == "/"
                    {
                        nivel -= 1
                        i += 2
                    } else {
                        if caracteres[i] == "\n" { resultado.append("\n") }
                        i += 1
                    }
                }
                continue
            }
            resultado.append(c)
            i += 1
        }
        return resultado
    }

    /// Extrae el cuerpo de argumentos balanceado de cada llamada cuyo prefijo termina en `(`.
    private static func argumentosDeLlamadas(en codigo: String, patron: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: patron) else { return [] }
        let ns = codigo as NSString
        let coincidencias = regex.matches(in: codigo, range: NSRange(location: 0, length: ns.length))
        var resultados: [String] = []
        for coincidencia in coincidencias {
            guard let rangoSwift = Range(coincidencia.range, in: codigo) else { continue }
            var indice = rangoSwift.upperBound
            var profundidad = 1
            var dentroCadena = false
            var escape = false
            let inicio = indice
            while indice < codigo.endIndex && profundidad > 0 {
                let ch = codigo[indice]
                if dentroCadena {
                    if escape {
                        escape = false
                    } else if ch == "\\" {
                        escape = true
                    } else if ch == "\"" {
                        dentroCadena = false
                    }
                } else {
                    if ch == "\"" {
                        dentroCadena = true
                    } else if ch == "(" {
                        profundidad += 1
                    } else if ch == ")" {
                        profundidad -= 1
                        if profundidad == 0 { break }
                    }
                }
                indice = codigo.index(after: indice)
            }
            if profundidad == 0 {
                resultados.append(String(codigo[inicio..<indice]))
            }
        }
        return resultados
    }

    /// Extrae pares `(etiqueta, valor)` de los argumentos de nivel superior (profundidad 0).
    private static func argumentosNivelSuperior(_ argumentos: String) -> [(
        etiqueta: String?, valor: String
    )] {
        var segmentos: [String] = []
        var actual = ""
        var pParen = 0
        var pLlave = 0
        var pCorchete = 0
        var dentroCadena = false
        var escape = false

        for ch in argumentos {
            if dentroCadena {
                actual.append(ch)
                if escape {
                    escape = false
                } else if ch == "\\" {
                    escape = true
                } else if ch == "\"" {
                    dentroCadena = false
                }
                continue
            }
            if ch == "\"" {
                dentroCadena = true
                actual.append(ch)
                continue
            }
            switch ch {
            case "(": pParen += 1
            case ")": pParen -= 1
            case "{": pLlave += 1
            case "}": pLlave -= 1
            case "[": pCorchete += 1
            case "]": pCorchete -= 1
            case "," where pParen == 0 && pLlave == 0 && pCorchete == 0:
                segmentos.append(actual)
                actual = ""
                continue
            default: break
            }
            actual.append(ch)
        }
        if !actual.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            segmentos.append(actual)
        }

        return segmentos.map { segmento in
            let limpio = segmento.trimmingCharacters(in: .whitespacesAndNewlines)
            if let dosPuntos = limpio.firstIndex(of: ":") {
                let posibleEtiqueta = limpio[..<dosPuntos].trimmingCharacters(
                    in: .whitespacesAndNewlines)
                if posibleEtiqueta.range(of: #"^[A-Za-z_]\w*$"#, options: .regularExpression) != nil {
                    let valor = limpio[limpio.index(after: dosPuntos)...].trimmingCharacters(
                        in: .whitespacesAndNewlines)
                    return (posibleEtiqueta, valor)
                }
            }
            return (nil, limpio)
        }
    }

    private static func tieneEtiquetaNoNula(
        _ nombre: String, en argumentos: [(etiqueta: String?, valor: String)]
    ) -> Bool {
        argumentos.contains {
            $0.etiqueta == nombre && !$0.valor.isEmpty && $0.valor != "nil"
        }
    }

    private static func incumplimientos(_ fuente: String, archivo: String) -> [String] {
        var errores: [String] = []
        if fuente.contains("identificadorAlmacen") {
            errores.append("usa el identificador de producción")
        }
        let codigo = sinComentarios(fuente)
        if codigo.range(of: #"\bSesionWebX\s*\.\s*compartida\b"#, options: .regularExpression) != nil
        {
            errores.append("usa la sesión compartida de producción")
        }
        if codigo.range(
            of: #"\bWKWebsiteDataStore\s*\.\s*default\s*\(\s*\)"#, options: .regularExpression)
            != nil
        {
            errores.append("usa el almacén persistente por omisión de WebKit")
        }

        for args in argumentosDeLlamadas(
            en: codigo, patron: #"\bSesionWebX\s*(?:\.\s*(?:init|configuracion)\s*)?\("#)
        {
            let pares = argumentosNivelSuperior(args)
            if !tieneEtiquetaNoNula("identificador", en: pares)
                || !tieneEtiquetaNoNula("almacenWebKit", en: pares)
            {
                errores.append("crea una sesión o configuración sin almacén no persistente inyectado")
                break
            }
        }

        for args in argumentosDeLlamadas(
            en: codigo, patron: #"\bPuertaBorradoAlmacenX\s*(?:\.\s*init\s*)?\("#)
        {
            let pares = argumentosNivelSuperior(args)
            if !tieneEtiquetaNoNula("operaciones", en: pares)
                && !tieneEtiquetaNoNula("almacenWebKit", en: pares)
            {
                errores.append(
                    "crea una puerta de borrado sin operaciones espía ni almacén no persistente inyectado"
                )
                break
            }
        }

        if archivo == nombreHelper {
            let patronRetirar =
                #"retirar\s*:\s*\{\s*(?:try\s+await\s+WKWebsiteDataStore\.remove\s*\(\s*forIdentifier\s*:\s*\$0\s*\)|([A-Za-z_]\w*)\s+in\s+try\s+await\s+WKWebsiteDataStore\.remove\s*\(\s*forIdentifier\s*:\s*\1\s*\))\s*\}"#
            if codigo.range(of: patronRetirar, options: .regularExpression) == nil {
                errores.append("el helper no ejecuta directamente la retirada de almacenes")
            }
            let patronIdentificadores =
                #"identificadores\s*:\s*\{\s*await\s+WKWebsiteDataStore\.allDataStoreIdentifiers\s*\}"#
            if codigo.range(of: patronIdentificadores, options: .regularExpression) == nil {
                errores.append("el helper no verifica directamente la retirada efectiva")
            }
            let patronWebKit =
                #"static\s+let\s+webKit\s*=\s*Operaciones\s*\(\s*retirar\s*:\s*\{\s*(?:try\s+await\s+WKWebsiteDataStore\.remove\s*\(\s*forIdentifier\s*:\s*\$0\s*\)|([A-Za-z_]\w*)\s+in\s+try\s+await\s+WKWebsiteDataStore\.remove\s*\(\s*forIdentifier\s*:\s*\1\s*\))\s*\}\s*,\s*identificadores\s*:\s*\{\s*await\s+WKWebsiteDataStore\.allDataStoreIdentifiers\s*\}\s*\)"#
            if codigo.range(of: patronWebKit, options: .regularExpression) == nil
                || codigo.range(
                    of: #"operaciones\s*:\s*Operaciones\s*=\s*\.webKit\b"#,
                    options: .regularExpression) == nil
            {
                errores.append("el helper no conecta Operaciones.webKit como implementación por omisión")
            }
            if !codigo.contains("B71DA001-") {
                errores.append("el helper no asigna el prefijo propio de la suite")
            }
        } else if archivo == nombrePruebaOptIn {
            let patronOptIn =
                #"\.enabled\s*\(\s*if\s*:\s*ProcessInfo\.processInfo\.environment\["BRIDA_PRUEBAS_WEBKIT_REAL"\]\s*==\s*"1""#
            let pruebasConAtributo = argumentosDeLlamadas(en: codigo, patron: #"@Test\s*\("#)
            let totalPruebas =
                (try? NSRegularExpression(pattern: #"@Test\b"#).numberOfMatches(
                    in: codigo, range: NSRange(location: 0, length: (codigo as NSString).length)))
                ?? 0
            if totalPruebas == 0 || pruebasConAtributo.count != totalPruebas
                || !pruebasConAtributo.allSatisfy({
                    $0.range(of: patronOptIn, options: .regularExpression) != nil
                })
            {
                errores.append("la prueba opt-in no exige BRIDA_PRUEBAS_WEBKIT_REAL=1")
            }
            if !codigo.contains("AlmacenesWebKitPruebas.conAlmacenes") {
                errores.append("la prueba opt-in no limpia sus almacenes con el helper")
            }
        } else if codigo.range(
            of: #"WKWebsiteDataStore\s*\(\s*forIdentifier\s*:"#, options: .regularExpression) != nil
        {
            errores.append("crea un almacén persistente fuera del helper y de la prueba opt-in")
        }
        return errores
    }

    @Test("Ningún test por defecto usa almacenes persistentes ni el almacén de producción")
    func almacenesPersistentesSiempreSeRetiran() throws {
        let carpeta = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let enumerador = FileManager.default.enumerator(
            at: carpeta.deletingLastPathComponent(),
            includingPropertiesForKeys: [.isRegularFileKey]
        )
        let archivos = try #require(enumerador?.allObjects as? [URL]).filter {
            $0.pathExtension == "swift"
        }
        let propio = URL(fileURLWithPath: #filePath).lastPathComponent

        try #require(archivos.contains { $0.lastPathComponent == Self.nombreHelper })
        try #require(archivos.contains { $0.lastPathComponent == Self.nombrePruebaOptIn })
        for archivo in archivos where archivo.lastPathComponent != propio {
            let fuente = try String(contentsOf: archivo, encoding: .utf8)
            let errores = Self.incumplimientos(fuente, archivo: archivo.lastPathComponent)
            #expect(errores.isEmpty, "\(archivo.lastPathComponent): \(errores)")
        }
    }

    @Test("El helper asigna identificadores con prefijo propio")
    @MainActor
    func identificadoresTienenPrefijoDeSuite() {
        let identificador = AlmacenesWebKitPruebas.nuevoIdentificador()
        #expect(identificador.uuidString.hasPrefix(AlmacenesWebKitPruebas.prefijoIdentificadores))
    }

    @Test("Las mutaciones del contrato (almacén fuera del helper, remove sin ejecutar y defaults) se detectan")
    func mutacionesDelContratoSeDetectan() {
        let helperValido = """
            static let webKit = Operaciones(
                retirar: { try await WKWebsiteDataStore.remove(forIdentifier: $0) },
                identificadores: { await WKWebsiteDataStore.allDataStoreIdentifiers }
            )
            static let prefijo = "B71DA001-"
            static func conAlmacenes(operaciones: Operaciones = .webKit) {}
            """
        #expect(Self.incumplimientos(helperValido, archivo: Self.nombreHelper).isEmpty)

        // Cadena partida en dos trozos para que `rg` sobre App/Tests solo liste puntos reales.
        let llamadaPersistente = "WKWebsiteDataStore" + "(forIdentifier: UUID())"
        let pruebaOptInValida = """
            @Test("Dos procesos", .enabled(if: ProcessInfo.processInfo.environment["BRIDA_PRUEBAS_WEBKIT_REAL"] == "1"))
            func dos() {
                AlmacenesWebKitPruebas.conAlmacenes { _ in _ = \(llamadaPersistente) }
            }
            """
        #expect(Self.incumplimientos(pruebaOptInValida, archivo: Self.nombrePruebaOptIn).isEmpty)

        // Mutación B: almacén persistente fuera del helper y de la prueba opt-in, incluso mencionando conAlmacenes.
        let mutacionB = """
            func prueba() {
                AlmacenesWebKitPruebas.conAlmacenes { _ in
                    _ = \(llamadaPersistente)
                }
            }
            """
        #expect(
            Self.incumplimientos(mutacionB, archivo: "XDetectorFixturesTests.swift").contains(
                "crea un almacén persistente fuera del helper y de la prueba opt-in"
            ))

        // Mutación C: el helper conserva el texto de remove pero no lo ejecuta (`if false`, `return`, `try?`).
        for retirarMutado in [
            "retirar: { if false { try await WKWebsiteDataStore.remove(forIdentifier: $0) } }",
            "retirar: { id in if false { try await WKWebsiteDataStore.remove(forIdentifier: id) } }",
            "retirar: { _ in return; try await WKWebsiteDataStore.remove(forIdentifier: UUID()) }",
            "retirar: { try? await WKWebsiteDataStore.remove(forIdentifier: $0) }",
            "retirar: { _ in }",
        ] {
            let helperMutado = helperValido.replacingOccurrences(
                of: "retirar: { try await WKWebsiteDataStore.remove(forIdentifier: $0) }",
                with: retirarMutado
            )
            #expect(
                Self.incumplimientos(helperMutado, archivo: Self.nombreHelper).contains(
                    "el helper no ejecuta directamente la retirada de almacenes"
                ), "Debe rechazar: \(retirarMutado)")
        }

        // Verificación de `allDataStoreIdentifiers` evadida o prefijo perdido.
        let helperSinVerificacion = helperValido.replacingOccurrences(
            of: "identificadores: { await WKWebsiteDataStore.allDataStoreIdentifiers }",
            with: "identificadores: { _ = await WKWebsiteDataStore.allDataStoreIdentifiers; return [] }"
        )
        #expect(
            Self.incumplimientos(helperSinVerificacion, archivo: Self.nombreHelper).contains(
                "el helper no verifica directamente la retirada efectiva"
            ))
        let helperSinPrefijo = helperValido.replacingOccurrences(of: "B71DA001-", with: "prueba-")
        #expect(
            Self.incumplimientos(helperSinPrefijo, archivo: Self.nombreHelper).contains(
                "el helper no asigna el prefijo propio de la suite"
            ))

        // Prueba opt-in sin `.enabled(if: ... BRIDA_PRUEBAS_WEBKIT_REAL == "1")` o sin helper.
        let optInSinGuarda = """
            @Test("Dos procesos")
            func dos() { AlmacenesWebKitPruebas.conAlmacenes { _ in _ = \(llamadaPersistente) } }
            """
        #expect(
            Self.incumplimientos(optInSinGuarda, archivo: Self.nombrePruebaOptIn).contains(
                "la prueba opt-in no exige BRIDA_PRUEBAS_WEBKIT_REAL=1"
            ))
        let optInSinHelper = pruebaOptInValida.replacingOccurrences(
            of: "AlmacenesWebKitPruebas.conAlmacenes", with: "sinHelper")
        #expect(
            Self.incumplimientos(optInSinHelper, archivo: Self.nombrePruebaOptIn).contains(
                "la prueba opt-in no limpia sus almacenes con el helper"
            ))

        // Defaults de producción, omisión de `almacenWebKit:`, `nil`, `.default()` y código tras `https://`.
        for fuente in [
            "let sesion = SesionWebX()",
            "let sesion = SesionWebX(identificador: UUID())",
            "let sesion = SesionWebX(identificador: UUID(), almacenWebKit: nil)",
            "SesionWebX.init(/* identificador: falso */ pista: pista)",
            "SesionWebX(duracionAviso: .seconds(2))",
            "SesionWebX.configuracion()",
            "SesionWebX.configuracion(identificador: UUID())",
            "let s = SesionWebX.compartida",
            "_ = PuertaBorradoAlmacenX(identificador: UUID())",
            "_ = PuertaBorradoAlmacenX.init(identificador: UUID())",
            "_ = PuertaBorradoAlmacenX(identificador: UUID(), operaciones: nil, almacenWebKit: nil)",
            "SesionWebX.identificadorAlmacen",
            "let defecto = WKWebsiteDataStore.default()",
            "let url = \"https://x.com\"; let s = \(llamadaPersistente)",
            "WKWebsiteDataStore(\n forIdentifier: id)",
        ] {
            #expect(
                !Self.incumplimientos(fuente, archivo: "Prueba.swift").isEmpty,
                "Debe rechazar: \(fuente)")
        }

        for fuenteValida in [
            "_ = PuertaBorradoAlmacenX(identificador: UUID(), operaciones: espia)",
            "_ = PuertaBorradoAlmacenX(identificador: UUID(), almacenWebKit: .nonPersistent())",
        ] {
            #expect(
                Self.incumplimientos(fuenteValida, archivo: "Prueba.swift").isEmpty,
                "Debe aceptar: \(fuenteValida)")
        }
    }

    @Test("La limpieza retira cada identificador generado y verifica que no quede ninguno")
    @MainActor
    func retiradaExitosaLlamaARetirarYVerificaAusencia() async throws {
        var presentes: [UUID] = []
        var retirados: [UUID] = []
        let operaciones = AlmacenesWebKitPruebas.Operaciones(
            retirar: { identificador in
                retirados.append(identificador)
                presentes.removeAll { $0 == identificador }
            },
            identificadores: { presentes }
        )

        try await AlmacenesWebKitPruebas.conAlmacenes(cantidad: 2, operaciones: operaciones) {
            presentes = $0
        }

        #expect(retirados.count == 2)
        #expect(presentes.isEmpty)
    }

    @Test("La limpieza intenta ambos borrados aunque fallen el cuerpo y el primero")
    @MainActor
    func falloDoble() async {
        var pendientes: [UUID] = []
        let operaciones = AlmacenesWebKitPruebas.Operaciones(
            retirar: { identificador in
                pendientes.removeAll { $0 == identificador }
                throw NSError(domain: "retirada", code: 1)
            }, identificadores: { pendientes })
        do {
            try await AlmacenesWebKitPruebas.conAlmacenes(cantidad: 2, operaciones: operaciones) {
                pendientes = $0
                throw NSError(domain: "cuerpo", code: 2)
            }
            Issue.record("Se omitieron los errores de prueba y retirada")
        } catch {
            #expect(error.localizedDescription.contains("Falló la prueba"))
            #expect(error.localizedDescription.contains("Falló WKWebsiteDataStore.remove"))
            #expect(pendientes.isEmpty)
        }
    }

    @Test("La mutación que omite ejecutar remove falla por el almacén que queda registrado")
    @MainActor
    func retiradaOmitidaFallaEnEjecucion() async throws {
        var presentes: [UUID] = []
        var llamadasARetirada = 0
        let operacionesMutadas = AlmacenesWebKitPruebas.Operaciones(
            retirar: { _ in llamadasARetirada += 1 },
            identificadores: { presentes }
        )

        await #expect(throws: (any Error).self) {
            try await AlmacenesWebKitPruebas.conAlmacenes(operaciones: operacionesMutadas) {
                presentes = $0
            }
        }

        #expect(llamadasARetirada > 0)
        #expect(presentes.count == 1, "La mutación debe dejar el identificador registrado")
    }
}

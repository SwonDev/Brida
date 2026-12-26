//
//  TextosVisiblesTests.swift — auditoría de texto visible en App/Sources
//
//  Comprueba dos reglas que se incumplen sin querer al editar una vista:
//  las palabras comunes llevan tilde o ñ, y «1» nunca va seguido de un plural.
//  Solo se miran los literales de texto: se descartan comentarios, cadenas
//  multilínea (fixtures), interpolaciones y claves o identificadores técnicos.
//

import Foundation
import Testing

@Suite("Textos visibles · español correcto", .estadoDePruebaPropio)
nonisolated struct TextosVisiblesTests {
    /// Forma incorrecta → forma correcta. Lista explícita: solo palabras que
    /// deben llevar tilde o ñ en español. Se omiten los plurales de `-ión`
    /// (`versiones`, `peticiones`, `secciones`…), que van sin tilde.
    private static let sinTilde: [String: String] = [
        "tambien": "también", "aqui": "aquí", "asi": "así", "despues": "después",
        "ademas": "además", "todavia": "todavía",
        "informacion": "información", "version": "versión", "configuracion": "configuración",
        "ejecucion": "ejecución", "sesion": "sesión", "seccion": "sección",
        "numero": "número", "boton": "botón", "atras": "atrás", "menu": "menú",
        "ultimo": "último", "ultima": "última", "ultimos": "últimos", "ultimas": "últimas",
        "proximo": "próximo", "proxima": "próxima", "proximos": "próximos",
        "rapido": "rápido", "rapida": "rápida", "rapidos": "rápidos",
        "grafico": "gráfico", "grafica": "gráfica", "graficos": "gráficos",
        "analisis": "análisis", "metodo": "método", "logica": "lógica",
        "tecnico": "técnico", "tecnica": "técnica", "tecnicos": "técnicos",
        "practico": "práctico", "practica": "práctica", "critico": "crítico",
        "critica": "crítica", "criticos": "críticos", "unico": "único", "unica": "única",
        "unicos": "únicos", "estetica": "estética",
        "automatico": "automático", "automatica": "automática", "automaticos": "automáticos",
        "aplicacion": "aplicación", "cancion": "canción", "descripcion": "descripción",
        "opcion": "opción", "razon": "razón", "direccion": "dirección",
        "duracion": "duración", "creacion": "creación", "conexion": "conexión",
        "exito": "éxito", "tamano": "tamaño", "imagenes": "imágenes", "pagina": "página",
        "paginas": "páginas", "senal": "señal", "senales": "señales", "videos": "vídeos",
        "metricas": "métricas", "categoria": "categoría", "categorias": "categorías",
        "clasificacion": "clasificación", "comparacion": "comparación",
        "conversion": "conversión", "definicion": "definición", "depuracion": "depuración",
        "deteccion": "detección", "evaluacion": "evaluación", "explicacion": "explicación",
        "extension": "extensión", "generacion": "generación", "gestion": "gestión",
        "identificacion": "identificación", "indicacion": "indicación",
        "instalacion": "instalación", "integracion": "integración",
        "introduccion": "introducción", "investigacion": "investigación",
        "medicion": "medición", "notificacion": "notificación", "operacion": "operación",
        "peticion": "petición", "preparacion": "preparación", "presentacion": "presentación",
        "produccion": "producción", "proteccion": "protección", "revision": "revisión",
        "seleccion": "selección", "solucion": "solución", "transcripcion": "transcripción",
        "verificacion": "verificación", "migracion": "migración",
        "autenticacion": "autenticación", "maquina": "máquina", "arbol": "árbol",
        "dialogo": "diálogo", "limite": "límite", "limites": "límites",
        "minimo": "mínimo", "minima": "mínima", "minimos": "mínimos",
        "maximo": "máximo", "maxima": "máxima", "maximos": "máximos",
        "titulo": "título", "titulos": "títulos", "capitulo": "capítulo",
        "capitulos": "capítulos", "simbolo": "símbolo", "simbolos": "símbolos",
        "especifico": "específico", "especifica": "específica", "especificos": "específicos",
        "estandar": "estándar", "estandares": "estándares", "estadistica": "estadística",
        "estadisticas": "estadísticas", "basico": "básico", "basica": "básica",
        "basicos": "básicos", "fisico": "físico", "fisica": "física", "fisicos": "físicos",
        "nitido": "nítido", "nitida": "nítida", "satelite": "satélite",
        "indice": "índice", "indices": "índices", "cronometro": "cronómetro",
        "parametro": "parámetro", "parametros": "parámetros", "historico": "histórico",
        "historica": "histórica", "historicos": "históricos", "logicos": "lógicos",
        "logicas": "lógicas",
    ]

    /// Sustantivos que delatan un plural cuando los precede «1».
    private static let plurales = [
        "modelos", "archivos", "filas", "elementos", "resultados", "entradas", "motores",
        "descargas", "revisiones", "capas", "pasadas", "casos", "medidas", "ranuras",
        "tokens", "peticiones", "bloques", "favoritos", "candidatos", "instancias",
        "cuantizaciones", "imágenes", "canales", "eventos", "usuarios", "puntos", "pasos",
        "capítulos", "tareas", "pruebas", "errores", "avisos", "nodos", "series", "muestras",
        "grabaciones", "voces", "conexiones", "cuentas", "opciones", "secciones",
    ]

    private static let raizFuentes: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { url = url.deletingLastPathComponent() }
        return url.appendingPathComponent("Sources")
    }()

    @Test("Ningún texto visible usa una palabra común sin tilde")
    func palabrasComunesConTilde() throws {
        let hallazgos = try Self.examinar { _, numero, texto in
            let malas: [String] = Self.palabrasEn(texto).compactMap { palabra in
                guard let correccion = Self.sinTilde[palabra] else { return nil }
                return "«\(palabra)» debe ser «\(correccion)»"
            }
            return malas.map { "línea \(numero): \($0) — \(texto)" }
        }
        #expect(hallazgos.isEmpty, "Textos sin tilde:\n\(hallazgos.prefix(20).joined(separator: "\n"))")
    }

    @Test("Ningún texto visible pone «1» delante de un plural")
    func pluralesConUno() throws {
        let hallazgos = try Self.examinar { _, numero, texto in
            Self.plurales.contains { plural in
                texto.range(of: #"\b1\s+"# + plural + #"\b"#,
                            options: [.regularExpression, .caseInsensitive]) != nil
            } ? ["línea \(numero): \(texto)"] : []
        }
        #expect(hallazgos.isEmpty, "Plurales con 1:\n\(hallazgos.prefix(20).joined(separator: "\n"))")
    }

    // MARK: - Lectura de fuentes

    private static func examinar(_ revisar: (String, Int, String) -> [String]) throws -> [String] {
        let todos = try FileManager.default.subpathsOfDirectory(atPath: raizFuentes.path)
        var hallazgos: [String] = []
        for ruta in todos where ruta.hasSuffix(".swift") {
            let texto = try String(contentsOf: raizFuentes.appendingPathComponent(ruta), encoding: .utf8)
            var enMultilinea = false
            for (indice, linea) in texto.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                // Las cadenas multilínea son datos o fixtures, no texto de interfaz.
                let comillas = linea.components(separatedBy: "\"\"\"").count - 1
                if comillas % 2 == 1 { enMultilinea.toggle(); continue }
                if enMultilinea { continue }
                let cadena = String(linea)
                if cadena.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
                for literal in literales(en: cadena)
                where !esTecnico(literal) && !esMetadatoTecnico(literal, ruta: ruta) {
                    hallazgos.append(contentsOf: revisar(ruta, indice + 1, literal).map { "\(ruta): \($0)" })
                }
            }
        }
        return hallazgos
    }

    /// Extrae los literales entre comillas de una línea, sin comentarios ni interpolaciones.
    private static func literales(en linea: String) -> [String] {
        var salida: [String] = []
        var actual: [Character] = []
        var dentro = false
        let caracteres = Array(linea)
        var i = 0
        while i < caracteres.count {
            if !dentro {
                if caracteres[i] == "/" && i + 1 < caracteres.count && caracteres[i + 1] == "/" { break }
                if caracteres[i] == "\"" { dentro = true; actual = [] }
                i += 1
                continue
            }
            if caracteres[i] == "\\" && i + 1 < caracteres.count {
                let siguiente = caracteres[i + 1]
                if siguiente == "\"" || siguiente == "\\" {
                    actual.append(siguiente); i += 2; continue
                }
                if siguiente == "(" {
                    // La interpolación puede contener comillas y paréntesis anidados.
                    var nivel = 1
                    var j = i + 2
                    var enComilla = false
                    while j < caracteres.count && nivel > 0 {
                        let c = caracteres[j]
                        if c == "\\" && j + 1 < caracteres.count { j += 2; continue }
                        if c == "\"" { enComilla.toggle() }
                        else if !enComilla {
                            if c == "(" { nivel += 1 }
                            else if c == ")" { nivel -= 1 }
                        }
                        j += 1
                    }
                    actual.append(" ")
                    i = j
                    continue
                }
                actual.append(siguiente)
                i += 2
                continue
            }
            if caracteres[i] == "\"" {
                salida.append(String(actual))
                dentro = false
            } else {
                actual.append(caracteres[i])
            }
            i += 1
        }
        return salida
    }

    /// Descarta claves, rutas, regulares, comandos y cualquier literal de una sola palabra.
    private static func esTecnico(_ texto: String) -> Bool {
        let recortado = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        if recortado.contains("_") || recortado.contains("{") || recortado.contains("}") || recortado.contains("\\") {
            return true
        }
        // Banderas de comando, marcadores de ejemplo y huecos de interpolación.
        if recortado.contains("--") || recortado.contains("<PID>") || recortado.contains("( )") {
            return true
        }
        if !recortado.contains(" ") { return true }
        // Clave punteada («ver.seccion.») o llamada a código («limite()»).
        if recortado.range(of: #"^[A-Za-zÁÉÍÓÚÜÑáéíóúüñ]+(\.[A-Za-zÁÉÍÓÚÜÑáéíóúüñ]+)*\.?$"#,
                           options: .regularExpression) != nil { return true }
        if recortado.range(of: #"[A-Za-zÁÉÍÓÚÜÑáéíóúüñ]+\([^)]*\)$"#,
                           options: .regularExpression) != nil { return true }
        return false
    }

    /// Continue exige la clave literal `version` en su YAML de modelo; no es
    /// texto que aparezca en la interfaz de Brida.
    /// Las palabras de cada lenguaje de programación (`extension` en Swift) y el
    /// sinónimo inglés «menu bar» del índice de búsqueda de Ajustes tampoco.
    private static func esMetadatoTecnico(_ texto: String, ruta: String) -> Bool {
        ruta == "GestorModelosCore/Harnesses/PerfilConfiguracionHarness.swift" && texto == "version: 0.0.1"
            || ruta == "GestorModelos/Revision/ReglasLenguaje.swift"
            || ruta == "GestorModelos/VistaAjustes+Tareas.swift" && texto == "menu bar"
    }

    private static func palabrasEn(_ texto: String) -> [String] {
        var salida: [String] = []
        var actual = ""
        for caracter in texto {
            if caracter.isLetter {
                actual.append(caracter)
            } else if !actual.isEmpty {
                salida.append(actual.lowercased())
                actual = ""
            }
        }
        if !actual.isEmpty { salida.append(actual.lowercased()) }
        return salida
    }
}

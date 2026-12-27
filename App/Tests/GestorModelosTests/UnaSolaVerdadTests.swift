//
//  UnaSolaVerdadTests.swift — ninguna pantalla decide por su cuenta qué modelo está cargado
//
//  Lo dice `AlmacenApp.enMarcha`. Esta guardia mira el código: falla si aparece otra lectura de una respuesta que
//  dice qué está cargado, o una respuesta nueva que lo diga y que nadie haya clasificado.
//

import Foundation
import Testing

@Suite("Una sola verdad sobre qué está cargado", .estadoDePruebaPropio)
struct UnaSolaVerdadTests {
    private static let app = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Quién puede pedir una respuesta que dice qué está cargado. Todos la pasan por `aplicarEstado` o le ponen
    /// encima `enMarcha`, menos los dos últimos: uno solo mira si alguien está trabajando antes de lanzar algo y el
    /// otro solo toma los nombres de los modelos, sin ventana donde enseñar si están cargados.
    private static let lectores: Set<String> = [
        "AlmacenApp+Carga.swift", "AlmacenApp+EnMarcha.swift", "AlmacenApp+Harnesses.swift",
        "AlmacenTextoEstudio.swift", "AlmacenAutoaprovision.swift", "OrdenesApp.swift",
    ]

    /// Lo guardado de la sesión anterior, que se enseña marcado como tal hasta la primera lectura.
    private static let guardados: Set<String> = ["InstantaneaLayout.swift"]

    /// Campos de las respuestas que dicen «cargado» o «activo» de algo. Uno nuevo tiene que entrar aquí con su motivo.
    private static let clasificados: [String: String] = [
        "EstadoApp.swift: activo": "es la lectura de la que sale `enMarcha`",
        "Servicios.swift: activoAlLeer": "las vistas no pueden leerlo: miran `enMarcha`",
        "Capacidad.swift: cargadoAlLeer": "las vistas no pueden leerlo: miran `enMarcha`",
        "TextoEstudioContratos.swift: cargado": "`AlmacenTextoEstudio` le pone encima `enMarcha`",
        "GestionModelosDTO.swift: cargado": "quién impide borrar o mover un modelo; no se enseña",
        "SondasMemoria.swift: cargado": "de la previsión de memoria; no se enseña",
    ]
    /// Los que hablan de otra cosa: una versión, un ajuste, un perfil o un término elegidos.
    private static let deOtraCosa: Set<String> = [
        "AjustesMotorContratos.swift", "ServidorMotorContratos.swift", "PerfilesInferencia.swift",
        "BusquedaWebContratos.swift", "RespaldoCompletoBrida.swift",
        "GlosarioPromptNucleo.swift", "ContratosServiciosVoz.swift", "ManosLibresVoz.swift",
        "BackendCliente+DocumentosVigilancia.swift", "BackendCliente+DescubrirX.swift", "AgentesBridaContratos.swift", "BusquedaWebContratos.swift",
    ]

    private static func fuentes(_ carpeta: String) throws -> [(archivo: String, texto: String)] {
        let raiz = app.appendingPathComponent(carpeta)
        let archivos = FileManager.default.enumerator(at: raiz, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return try archivos.filter { $0.pathExtension == "swift" }
            .map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
    }

    static func decidePorSuCuenta(_ archivo: String, _ texto: String) -> [String] {
        var motivos: [String] = []
        if texto.contains(/(?:cargado|activo)AlLeer/) {
            motivos.append("\(archivo): lee «cargado» o «activo» de una respuesta suelta; usa `AlmacenApp.enMarcha`")
        }
        let pide = /\.(?:estadoApp|harnesses|estadoTextoEstudio)\(\)|ejecutar\(\s*\.(?:estadoApp|harnesses|textoEstudio)[,)]|RespuestaEstadoApp\.self/
        if texto.contains(pide), !lectores.union(guardados).contains(archivo) {
            motivos.append("\(archivo): pide por su cuenta qué está cargado; usa `AlmacenApp.estadoDeAhora()` o `enMarcha`")
        }
        return motivos
    }

    @Test("Ninguna vista ni almacén lee qué está cargado fuera de la lectura común")
    func nadieDecidePorSuCuenta() throws {
        let archivos = try Self.fuentes("Sources/GestorModelos") + Self.fuentes("BarraBrida/Sources")
        #expect(archivos.count > 300, "la guardia no está mirando el código de la app")
        let motivos = archivos.flatMap { Self.decidePorSuCuenta($0.archivo, $0.texto) }
        #expect(motivos.isEmpty, "\(motivos.joined(separator: "\n"))")
        // Quien deja de leer sale de la lista: si no, la lista acabaría permitiendo lo que nadie revisó.
        let presentes = archivos.filter { Self.lectores.contains($0.archivo) && $0.texto.contains(/estadoApp\(\)|harnesses\(\)|estadoTextoEstudio\(\)/) }
        #expect(Set(presentes.map(\.archivo)) == Self.lectores)
    }

    @Test("Una respuesta nueva que diga qué está cargado se clasifica antes de usarla")
    func respuestasClasificadas() throws {
        let campo = /(?:let|var) ((?:cargad[oa]s?|activ[oa]s?|encendid[oa]s?|enMarcha)(?:AlLeer)?): Bool/
        var vistos: Set<String> = []
        for fuente in try Self.fuentes("Sources/GestorModelosCore") where !Self.deOtraCosa.contains(fuente.archivo) {
            for linea in fuente.texto.split(separator: "\n") where linea.hasPrefix("    public ") || linea.hasPrefix("    @Requerido ") {
                if let nombre = linea.firstMatch(of: campo)?.1, !linea.contains("{") { vistos.insert("\(fuente.archivo): \(nombre)") }
            }
        }
        #expect(vistos == Set(Self.clasificados.keys))
    }

    @Test("La guardia ve una vista nueva que decide por su cuenta", arguments: [
        "let cargados = respuesta.modelos.filter(\\.cargadoAlLeer)",
        "if servicio.activoAlLeer == true { InsigniaBrida(\"Cargado\") }",
        "let estado = try await cliente.estadoApp()",
        "let datos = try await ejecutor.ejecutar(.estadoApp, jsonStdin: nil)",
        "let estado = try JSONDecoder().decode(RespuestaEstadoApp.self, from: datos)",
    ])
    func laGuardiaMuerde(_ codigo: String) {
        #expect(!Self.decidePorSuCuenta("VistaNueva.swift", codigo).isEmpty)
        #expect(Self.decidePorSuCuenta("VistaNueva.swift", "app.enMarcha?.modelo(fila.id) != nil").isEmpty)
    }
}

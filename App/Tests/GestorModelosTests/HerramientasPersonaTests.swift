//
//  HerramientasPersonaTests.swift — pruebas de comportamiento
//
//  Cubre: la lista de herramientas de la persona (normalización y límites), la
//  persistencia compatible hacia atrás (documentos sin el campo), el entorno del
//  servidor MCP (BRIDA_HERRAMIENTAS_PERSONA), el mcp.json que escribe
//  AgenteOmpAislado, la resolución por conversación y el catálogo canónico fijado
//  en ambos lados (espejo de test_herramientas_persona.py).
//

import Foundation
@testable import GestorModelos
@testable import GestorModelosCore
import Testing

@MainActor
@Suite("Herramientas de la persona", .estadoDePruebaPropio)
struct HerramientasPersonaTests {

    /// Directorio temporal propio de cada prueba. Nunca apunta a datos reales.
    /// Cada prueba lo borra al salir con `defer { try? FileManager.default.removeItem(at: dir) }`:
    /// el `try?` es limpieza de un temporal y un fallo ahí no debe tumbar la prueba.
    private func directorioTemporal() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("persona-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func almacen(en directorio: URL) -> AlmacenMemoriaPersonas {
        AlmacenMemoriaPersonas(repositorio: DirectorioMemoriaPersonasAsistente(directorio: directorio))
    }

    /// El `env` que el mcp.json deja para el servidor «brida» de una carpeta de agente.
    private func envDelMcpJson(_ carpetaAgente: URL) throws -> [String: String] {
        let datos = try Data(contentsOf: carpetaAgente.appendingPathComponent("mcp.json"))
        let mcp = try JSONSerialization.jsonObject(with: datos) as? [String: Any]
        let servidores = mcp?["mcpServers"] as? [String: Any]
        let brida = servidores?["brida"] as? [String: Any]
        return brida?["env"] as? [String: String] ?? [:]
    }

    // MARK: - Modelo

    @Test("Las herramientas se normalizan al crearse: sin espacios, sin vacíos, sin duplicados")
    func normalizacionDeHerramientas() {
        let persona = PersonaAsistente(nombre: "Ana", instrucciones: "Hola",
                                       herramientas: [" ui_filtrar ", "estado", "", "estado", "  "])
        #expect(persona.herramientas == ["ui_filtrar", "estado"])
        #expect(persona.esValida)
    }

    @Test("Una persona sin herramientas es válida y su lista queda vacía")
    func personaSinHerramientas() {
        let persona = PersonaAsistente(nombre: "Ana", instrucciones: "Hola")
        #expect(persona.herramientas.isEmpty)
        #expect(persona.esValida)
    }

    @Test("Límites: hasta 32 herramientas, nombres de hasta 64 caracteres y sin controles")
    func limitesDeHerramientas() {
        var demasiadas = PersonaAsistente(nombre: "Ana", instrucciones: "Hola",
                                          herramientas: (1...33).map { "h\($0)" })
        #expect(!demasiadas.esValida)
        demasiadas = PersonaAsistente(nombre: "Ana", instrucciones: "Hola",
                                      herramientas: (1...32).map { "h\($0)" })
        #expect(demasiadas.esValida)

        let nombreLargo = PersonaAsistente(nombre: "Ana", instrucciones: "Hola",
                                           herramientas: [String(repeating: "x", count: 65)])
        #expect(!nombreLargo.esValida)

        let conControl = PersonaAsistente(nombre: "Ana", instrucciones: "Hola",
                                          herramientas: ["estado\u{007f}"])
        #expect(!conControl.esValida)

        var mutada = PersonaAsistente(nombre: "Ana", instrucciones: "Hola")
        mutada.herramientas = [""]
        #expect(!mutada.esValida)
    }

    // MARK: - Persistencia

    @Test("Las herramientas sobreviven a un reinicio junto con la persona")
    func persistenciaDeHerramientas() throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let primero = almacen(en: dir)
        #expect(primero.guardarPersona(id: nil, nombre: "Ana", instrucciones: "Hola",
                                       modelo: nil, herramientas: ["estado", "ui_navegar"]))

        let despues = almacen(en: dir)
        let persona = try #require(despues.personas.first)
        #expect(persona.herramientas == ["estado", "ui_navegar"])
    }

    @Test("Los documentos anteriores, sin el campo, se decodifican con lista vacía")
    func documentoAnteriorSinCampo() throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID()
        let anterior = """
        {"version":1,"hechos":[],"personas":[{"id":"\(id.uuidString.lowercased())","nombre":"Ana","instrucciones":"Hola"}]}
        """
        try anterior.write(to: dir.appendingPathComponent("memoria-personas.json"),
                          atomically: true, encoding: .utf8)
        let documento = try DirectorioMemoriaPersonasAsistente(directorio: dir).cargar()
        #expect(documento.esValido)
        #expect(documento.personas.first?.herramientas == [])
    }

    // MARK: - Entorno del servidor MCP

    @Test("conHerramientasPersona fija la variable; la lista vacía es valor vacío; nil la quita")
    func entornoDelServidorMCP() {
        let base = ServidorMCPBrida(python: "/p", carpetaPaquete: "/c",
                                    entorno: ["BRIDA_CLAVE_PUBLICA_APP": "abc"])
        let conLista = base.conHerramientasPersona(["estado", "ui_navegar"])
        #expect(conLista.entorno["BRIDA_HERRAMIENTAS_PERSONA"] == "estado,ui_navegar")
        #expect(conLista.entorno["BRIDA_CLAVE_PUBLICA_APP"] == "abc")

        let sinHerramientas = base.conHerramientasPersona([])
        #expect(sinHerramientas.entorno["BRIDA_HERRAMIENTAS_PERSONA"] == "")

        let sinPersona = conLista.conHerramientasPersona(nil)
        #expect(sinPersona.entorno["BRIDA_HERRAMIENTAS_PERSONA"] == nil)
        #expect(sinPersona.entorno["BRIDA_CLAVE_PUBLICA_APP"] == "abc")

        // Composición con la clave pública: ambas variables conviven.
        let conAmbas = base.conHerramientasPersona(["estado"]).conClavePublica(hex: "def")
        #expect(conAmbas.entorno["BRIDA_HERRAMIENTAS_PERSONA"] == "estado")
        #expect(conAmbas.entorno["BRIDA_CLAVE_PUBLICA_APP"] == "def")
    }

    @Test("El servidor recibe el idioma de la app, para que la aprobación se lea en él")
    func idiomaDelServidorMCP() throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paquete = dir.appendingPathComponent("brida_mcp")
        try FileManager.default.createDirectory(at: paquete, withIntermediateDirectories: true)
        try Data().write(to: paquete.appendingPathComponent("__main__.py"))
        let servidor = try #require(CatalogoHarnessChat.servidorMCPBrida(carpeta: dir.path, python: "/p"))
        #expect(servidor.entorno[EntornoProceso.claveIdiomaOrden] == IdiomaApp.codigoActivoEnProceso)
    }

    @Test("preparar escribe BRIDA_HERRAMIENTAS_PERSONA en el mcp.json solo si hay lista")
    func mcpJsonLlevaLaLista() throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let servidor = ServidorMCPBrida(python: "/p", carpetaPaquete: "/c", entorno: [:])
            .conHerramientasPersona(["estado", "ui_filtrar"])
        let carpeta = dir.appendingPathComponent("agente")
        try AgenteOmpAislado.preparar(en: carpeta, servidor: servidor, urlModelo: "http://127.0.0.1:9/v1",
                                      modelos: [ModeloSesionOmp(id: "brida-sim")])
        #expect(try envDelMcpJson(carpeta)["BRIDA_HERRAMIENTAS_PERSONA"] == "estado,ui_filtrar")

        let dirSinLista = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dirSinLista) }
        let sinLista = ServidorMCPBrida(python: "/p", carpetaPaquete: "/c", entorno: [:])
            .conHerramientasPersona(nil)
        let carpeta2 = dirSinLista.appendingPathComponent("agente")
        try AgenteOmpAislado.preparar(en: carpeta2, servidor: sinLista, urlModelo: "http://127.0.0.1:9/v1",
                                      modelos: [ModeloSesionOmp(id: "brida-sim")])
        #expect(try envDelMcpJson(carpeta2)["BRIDA_HERRAMIENTAS_PERSONA"] == nil)
    }

    // MARK: - Resolución por conversación

    @Test("Las herramientas de la persona llegan en orden de catálogo; sin persona, nil")
    func resolucionPorConversacion() throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let memoria = almacen(en: dir)
        #expect(memoria.guardarPersona(id: nil, nombre: "Ana", instrucciones: "Hola",
                                       modelo: nil,
                                       herramientas: ["ui_filtrar", "estado", "herramienta_futura"]))
        let ana = try #require(memoria.personas.first)

        let almacenChat = AlmacenChatVLM(memoriaPersonas: memoria)
        let conPersona = ConversacionVLM(modelo: "m", personaID: ana.id)
        let sinPersona = ConversacionVLM(modelo: "m")
        almacenChat.aplicarConversacionesCapturaProyectos([conPersona, sinPersona], modeloActivo: "m")

        // Orden de catálogo y fuera los nombres que no existen en el catálogo.
        #expect(almacenChat.herramientasPersonaParaSesion(conPersona.id) == ["ui_filtrar", "estado"])
        // Conversación sin persona: catálogo completo (la variable no existe).
        #expect(almacenChat.herramientasPersonaParaSesion(sinPersona.id) == nil)
        // Conversación desconocida: nil.
        #expect(almacenChat.herramientasPersonaParaSesion(UUID()) == nil)
    }

    @Test("Cambiar la persona o sus herramientas cambia la identidad de la sesión omp")
    func laSesionSeRehaceCuandoCambianLasHerramientas() throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let memoria = almacen(en: dir)
        #expect(memoria.guardarPersona(id: nil, nombre: "Ana", instrucciones: "Hola",
                                       modelo: nil, herramientas: ["estado"]))
        #expect(memoria.guardarPersona(id: nil, nombre: "Beto", instrucciones: "Hola",
                                       modelo: nil, herramientas: ["ui_filtrar", "ui_navegar"]))
        let ana = try #require(memoria.personas.first { $0.nombre == "Ana" })
        let beto = try #require(memoria.personas.first { $0.nombre == "Beto" })

        let almacenChat = AlmacenChatVLM(memoriaPersonas: memoria)
        let conversacion = ConversacionVLM(modelo: "m", personaID: ana.id)
        almacenChat.aplicarConversacionesCapturaProyectos([conversacion], modeloActivo: "m")

        let inicial = almacenChat.herramientasPersonaParaSesion(conversacion.id)
        #expect(inicial == ["estado"])

        // Misma persona, otra lista: la sesión omp se rehace con la lista nueva.
        #expect(memoria.guardarPersona(id: ana.id, nombre: "Ana", instrucciones: "Hola",
                                       modelo: nil, herramientas: ["ui_navegar"]))
        #expect(almacenChat.herramientasPersonaParaSesion(conversacion.id) == ["ui_navegar"])
        #expect(almacenChat.herramientasPersonaParaSesion(conversacion.id) != inicial)

        // Lista vacía: la sesión se rehace sin herramientas (la variable viaja vacía).
        #expect(memoria.guardarPersona(id: ana.id, nombre: "Ana", instrucciones: "Hola",
                                       modelo: nil, herramientas: []))
        #expect(almacenChat.herramientasPersonaParaSesion(conversacion.id) == [])

        // Otra persona en la misma conversación: otra lista, otra sesión.
        var conBeto = conversacion
        conBeto.personaID = beto.id
        almacenChat.aplicarConversacionesCapturaProyectos([conBeto], modeloActivo: "m")
        #expect(almacenChat.herramientasPersonaParaSesion(conBeto.id) == ["ui_navegar", "ui_filtrar"])

        // Sin persona: catálogo completo, la variable no existe.
        var sinPersona = conversacion
        sinPersona.personaID = nil
        almacenChat.aplicarConversacionesCapturaProyectos([sinPersona], modeloActivo: "m")
        #expect(almacenChat.herramientasPersonaParaSesion(sinPersona.id) == nil)
    }

    @Test("La operación nueva del catálogo llega a la sesión del Asistente")
    func laOperacionNuevaLlegaALaSesion() throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let memoria = almacen(en: dir)
        #expect(memoria.guardarPersona(id: nil, nombre: "Ana", instrucciones: "Hola",
                                       modelo: nil, herramientas: ["reparar_rutas", "estado"]))
        let ana = try #require(memoria.personas.first)

        let almacenChat = AlmacenChatVLM(memoriaPersonas: memoria)
        let conversacion = ConversacionVLM(modelo: "m", personaID: ana.id)
        almacenChat.aplicarConversacionesCapturaProyectos([conversacion], modeloActivo: "m")

        // La lista de la sesión sale del catálogo: en orden y solo con lo que la persona permite.
        let lista = almacenChat.herramientasPersonaParaSesion(conversacion.id)
        #expect(lista == ["estado", "reparar_rutas"])

        // Y esa lista es la que viaja al servidor MCP en el mcp.json del agente.
        let servidor = ServidorMCPBrida(python: "/p", carpetaPaquete: "/c", entorno: [:])
            .conHerramientasPersona(lista)
        let carpeta = dir.appendingPathComponent("agente")
        try AgenteOmpAislado.preparar(en: carpeta, servidor: servidor, urlModelo: "http://127.0.0.1:9/v1",
                                      modelos: [ModeloSesionOmp(id: "brida-sim")])
        #expect(try envDelMcpJson(carpeta)["BRIDA_HERRAMIENTAS_PERSONA"] == "estado,reparar_rutas")
    }

    // MARK: - Catálogo canónico

    @Test("La lista de permisos trae cada herramienta una vez, con su título en los tres idiomas")
    func catalogoCanonico() {
        let todas = CatalogoHerramientasBrida.todas
        #expect(!todas.isEmpty)
        #expect(Set(todas.map(\.nombre)).count == todas.count)
        for herramienta in todas {
            let titulos = ["es", "en", "zh-Hans"].map { herramienta.titulo(locale: Locale(identifier: $0)) }
            #expect(Set(titulos).count == 3, "título sin traducir: \(herramienta.nombre)")
            #expect(!titulos.contains(herramienta.nombre), "título ausente: \(herramienta.nombre)")
        }
        // Agrupadas por áreas están todas menos la que solo cambia de área, que no hace nada por sí misma.
        let elegibles = CatalogoHerramientasBrida.elegibles.flatMap(\.herramientas).map(\.nombre)
        #expect(Set(elegibles) == Set(todas.map(\.nombre)).subtracting(["abrir_area"]))
        #expect(elegibles.count == Set(elegibles).count)
        #expect(CatalogoHerramientasBrida.elegibles.allSatisfy { !$0.titulo.isEmpty && $0.titulo != $0.id })
        // El nombre de la variable refleja brida_mcp/servidor.py.
        #expect(VariableHerramientasPersonaMCP.nombre == "BRIDA_HERRAMIENTAS_PERSONA")
    }

    @Test("Un catálogo que no encaja no cierra la app: queda sin herramientas y se sabe por qué")
    func catalogoQueNoEncaja() throws {
        let carpeta = FileManager.default.temporaryDirectory.appending(path: "catalogo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let sinCampo = carpeta.appending(path: "herramientas.json")
        // Lo que pasó al juntar dos ramas: a cada herramienta le faltaba un campo.
        try Data(#"{"areas": [], "herramientas": [{"nombre": "a", "area": "b", "titulos": {}, "limites": {}, "firma": []}]}"#.utf8)
            .write(to: sinCampo)
        for url in [sinCampo, carpeta.appending(path: "no-esta.json"), nil] {
            #expect(!CatalogoHerramientasBrida.comprobar(CatalogoHerramientasBrida.leer(url: url)))
        }
        #expect(CatalogoHerramientasBrida.seEntiende)
    }
}

// portabilidad: fixture sintético — archivos inventados en una carpeta temporal para las menciones @
//
//  MencionesChatVLMTests.swift — «@» adjunta solo archivos reales y no se dispara en código pegado
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Menciones @ del compositor", .estadoCompartidoEnSerie)
@MainActor
struct MencionesChatVLMTests {
    private func carpetaDePrueba() throws -> URL {
        let carpeta = FileManager.default.temporaryDirectory.appending(path: "menciones-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        for nombre in ["informe-2026.md", "foto.png", "presupuesto-año.pdf", "codigo.py"] {
            try Data("contenido".utf8).write(to: carpeta.appending(path: nombre))
        }
        try FileManager.default.createDirectory(at: carpeta.appending(path: "carpeta.md"), withIntermediateDirectories: true)
        return carpeta
    }

    @Test func soloEntranArchivosRealesYAdmitidos() throws {
        let carpeta = try carpetaDePrueba()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let coleccion = ColeccionDocumentos(id: "c", nombre: "C", estado: "listo", rutas: [
            carpeta.appending(path: "informe-2026.md").path,
            carpeta.appending(path: "foto.png").path,
            carpeta.appending(path: "codigo.py").path,
            carpeta.appending(path: "no-existe.md").path,
            carpeta.appending(path: "carpeta.md").path,
        ])
        let galeria = carpeta.appending(path: "presupuesto-año.pdf")
        let candidatos = MencionesChatVLM.candidatos(colecciones: [coleccion], galeria: [galeria])
        #expect(candidatos.map(\.nombre) == ["codigo.py", "foto.png", "informe-2026.md", "presupuesto-año.pdf"])
        #expect(candidatos.map(\.esImagen) == [false, true, false, false])
        let texto = "Resume @foto"
        let sugerencias = MencionesChatVLM.sugerencias(en: texto, candidatos: candidatos)
        #expect(sugerencias.map(\.nombre) == ["foto.png"])
        #expect(MencionesChatVLM.sugerencias(en: "@", candidatos: candidatos).count == 4)
        #expect(MencionesChatVLM.sugerencias(en: "@INFORME", candidatos: candidatos).map(\.nombre) == ["informe-2026.md"])
        #expect(MencionesChatVLM.sugerencias(en: "@presupuesto", candidatos: candidatos).map(\.nombre) == ["presupuesto-año.pdf"])
        #expect(MencionesChatVLM.sugerencias(en: "Mira @inf", candidatos: candidatos).map(\.nombre) == ["informe-2026.md"])
    }

    @Test func codigoPegadoCorreosYBloquesNoDisparanMenciones() throws {
        let carpeta = try carpetaDePrueba()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let candidatos = MencionesChatVLM.candidatos(colecciones: [ColeccionDocumentos(
            id: "c", nombre: "C", estado: "listo", rutas: [carpeta.appending(path: "informe-2026.md").path])])
        for texto in ["@decoradores", "    @decoradores", "def f():\n    @decoradores", "correo@informe",
                      "```\n@informe", "@informe.txt("] {
            #expect(MencionesChatVLM.consulta(en: texto) == nil || MencionesChatVLM.sugerencias(en: texto, candidatos: candidatos).isEmpty,
                    "no debe proponer nada para «\(texto)»")
        }
        #expect(MencionesChatVLM.sugerencias(en: "@decoradores", candidatos: candidatos).isEmpty)
        #expect(MencionesChatVLM.sugerencias(en: "correo@informe", candidatos: candidatos).isEmpty)
        #expect(MencionesChatVLM.sugerencias(en: "```\n@informe", candidatos: candidatos).isEmpty)
        #expect(MencionesChatVLM.consulta(en: "Mira @inf") == "inf")
    }

    @Test func elegirLaMencionLimpiaElBorrador() {
        #expect(MencionesChatVLM.quitarMencion(de: "Resume @inf") == "Resume")
        #expect(MencionesChatVLM.quitarMencion(de: "@inf") == "")
        #expect(MencionesChatVLM.quitarMencion(de: "Sin mención") == "Sin mención")
        #expect(MencionesChatVLM.quitarMencion(de: "correo@inf") == "correo@inf")
    }

    @Test("Con más de 200 archivos, la consulta llega a todos y la lista visible se corta después de filtrar")
    func masDeDoscientosArchivos() throws {
        let carpeta = FileManager.default.temporaryDirectory.appending(path: "menciones-200-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        var rutas: [String] = []
        for indice in 0..<230 {
            let nombre = String(format: "archivo-%03d.md", indice)
            let url = carpeta.appending(path: nombre)
            try Data("contenido".utf8).write(to: url)
            rutas.append(url.path)
        }
        let ultimo = carpeta.appending(path: "zz-final.md")
        try Data("contenido".utf8).write(to: ultimo)
        rutas.append(ultimo.path)
        let coleccion = ColeccionDocumentos(id: "c", nombre: "C", estado: "listo", rutas: rutas)
        let candidatos = MencionesChatVLM.candidatos(colecciones: [coleccion])
        #expect(candidatos.count == 231)
        #expect(MencionesChatVLM.sugerencias(en: "@zz", candidatos: candidatos).map(\.nombre) == ["zz-final.md"],
                "un archivo que ordena más allá del 200 debe poder encontrarse")
        #expect(MencionesChatVLM.sugerencias(en: "@", candidatos: candidatos).count == MencionesChatVLM.tope,
                "la lista visible sí se corta al final")
    }

    @Test("Dos archivos con el mismo nombre enseñan su carpeta; el nombre único va solo")
    func etiquetaConCarpeta() {
        let uno = MencionChatVLM(url: URL(fileURLWithPath: "/tmp/proyecto-a/informe.md"), nombre: "informe.md", esImagen: false)
        let otro = MencionChatVLM(url: URL(fileURLWithPath: "/tmp/proyecto-b/informe.md"), nombre: "informe.md", esImagen: false)
        let unico = MencionChatVLM(url: URL(fileURLWithPath: "/tmp/proyecto-a/foto.png"), nombre: "foto.png", esImagen: true)
        #expect(MencionesChatVLM.etiqueta(uno, entre: [uno, otro]) == "@informe.md — proyecto-a")
        #expect(MencionesChatVLM.etiqueta(otro, entre: [uno, otro]) == "@informe.md — proyecto-b")
        #expect(MencionesChatVLM.etiqueta(unico, entre: [uno, otro, unico]) == "@foto.png")
        // Con la carpeta también repetida se dicen las que hagan falta para distinguirlos.
        let a = MencionChatVLM(url: URL(fileURLWithPath: "/tmp/enero/docs/acta.md"), nombre: "acta.md", esImagen: false)
        let b = MencionChatVLM(url: URL(fileURLWithPath: "/tmp/mayo/docs/acta.md"), nombre: "acta.md", esImagen: false)
        #expect(MencionesChatVLM.etiqueta(a, entre: [a, b]) == "@acta.md — enero/docs")
        #expect(MencionesChatVLM.etiqueta(b, entre: [a, b]) == "@acta.md — mayo/docs")
    }

    @Test("Adjuntar la mención conserva lo escrito si el archivo no entra y lo quita si entra")
    func adjuntarMencionConservaElTexto() async throws {
        let carpeta = try carpetaDePrueba()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = AlmacenChatVLM(repositorio: RepositorioMencionesVacio(), centro: NotificationCenter())
        let interfaz = InterfazChatVLM()
        almacen.texto = "Resume @informe"
        await interfaz.adjuntarMencion(carpeta.appending(path: "no-existe.md"), a: almacen)
        #expect(almacen.texto == "Resume @informe", "si el archivo no está, la mención escrita sigue ahí")
        #expect(interfaz.errorAdjunto != nil, "y se explica el motivo")

        interfaz.errorAdjunto = nil
        almacen.texto = "Resume @informe"
        await interfaz.adjuntarMencion(carpeta.appending(path: "informe-2026.md"), a: almacen)
        #expect(interfaz.errorAdjunto == nil)
        #expect(almacen.texto == "Resume", "cuando entra, la mención se sustituye por el adjunto")
        #expect(almacen.documentosAdjuntos.count == 1)
    }

    @Test("Dos Retornos seguidos adjuntan una vez, y lo escrito mientras se lee el archivo se conserva")
    func adjuntarMencionUnaSolaVez() async throws {
        let carpeta = try carpetaDePrueba()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = AlmacenChatVLM(repositorio: RepositorioMencionesVacio(), centro: NotificationCenter())
        let interfaz = InterfazChatVLM(leerGaleria: { [] })
        almacen.texto = "Resume @informe"
        let archivo = carpeta.appending(path: "informe-2026.md")
        let primera = Task { await interfaz.adjuntarMencion(archivo, a: almacen) }
        let segunda = Task { await interfaz.adjuntarMencion(archivo, a: almacen) }
        await Task.yield()
        almacen.texto += " en tres líneas"
        await primera.value
        await segunda.value
        #expect(almacen.documentosAdjuntos.count == 1)
        #expect(almacen.texto == "Resume en tres líneas")
    }

    @Test("Con el chat abierto, una imagen recién hecha sale al escribir «@»")
    func imagenNuevaDeLaGaleria() async throws {
        let galeria = GaleriaInventada()
        let interfaz = InterfazChatVLM(leerGaleria: { galeria.imagenes })
        let almacen = AlmacenChatVLM(repositorio: RepositorioMencionesVacio(), centro: NotificationCenter())
        let carpeta = try carpetaDePrueba()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let arbol = ArbolAccesible(VistaChatVLM(almacen: almacen, interfaz: interfaz).environment(SuperposicionesBrida()),
                                   ancho: 1000, alto: 760)
        defer { arbol.cerrar() }
        try await arbol.esperar("El chat no llega a cargar") { almacen.estado != .inicial }
        let nueva = carpeta.appending(path: "faro-nuevo.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: nueva)
        galeria.imagenes = [nueva]
        almacen.texto = "Describe @faro"
        _ = try await arbol.nodo(TextosZona02a.t("chat.mencion.adjuntar-imagen", "@faro-nuevo.png"))

        // Al empezar otra conversación con lo mismo escrito, el menú no se queda abierto.
        interfaz.alCambiarConversacion(texto: almacen.texto)
        try await arbol.esperar("Las sugerencias siguen abiertas") {
            arbol.nodos(TextosZona02a.t("chat.mencion.adjuntar-imagen", "@faro-nuevo.png")).isEmpty
        }
        almacen.texto = "Describe @faro-"
        _ = try await arbol.nodo(TextosZona02a.t("chat.mencion.adjuntar-imagen", "@faro-nuevo.png"))
    }
}

nonisolated private final class GaleriaInventada: @unchecked Sendable {
    private let candado = NSLock()
    private var guardadas: [URL] = []
    var imagenes: [URL] {
        get { candado.withLock { guardadas } }
        set { candado.withLock { guardadas = newValue } }
    }
}

private struct RepositorioMencionesVacio: RepositorioConversacionesVLM {
    func cargar() throws -> [ConversacionVLM] { [] }
    func guardar(_ conversacion: ConversacionVLM) throws {}
    func borrar(id: UUID) throws {}
}

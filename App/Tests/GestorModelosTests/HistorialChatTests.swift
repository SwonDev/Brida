import Foundation
import CryptoKit
import GestorModelosCore
import Testing

private struct EntradaIndiceConversacionPrueba: Codable {
    let embedding: [Double]
    let texto: String
    let fecha: Double
}

private struct IndiceConversacionPrueba: Codable {
    let version: Int
    let documentos: [String: EntradaIndiceConversacionPrueba]
}
@testable import GestorModelos

@Suite("Historial organizable y portable", .estadoDePruebaPropio)
struct HistorialChatTests {
    private func carpetaTemporal() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("g3-historial-\(UUID().uuidString)", isDirectory: true)
    }

    private func respuestaB11(modo: String, ids: [UUID]) throws -> RespuestaBusquedaSemantica {
        let resultados: [[String: Any]] = ids.map { id in
            ["id": id.uuidString, "ambito": "conversaciones", "titulo": "Coincidencia",
             "puntuacion": 0.9, "procedencia": "Historial local", "fragmento": "Texto portable"]
        }
        let objeto: [String: Any] = [
            "version_contrato": 1, "error": NSNull(), "modo": modo, "aviso": NSNull(),
            "resultados": resultados
        ]
        let datos = try JSONSerialization.data(withJSONObject: objeto, options: [.sortedKeys])
        return try JSONDecoder().decode(RespuestaBusquedaSemantica.self, from: datos)
    }

    @Test("Las conversaciones antiguas se migran sin perder datos y las carpetas sobreviven al cierre")
    func carpetasPersistenYCompatibilidad() throws {
        let raiz = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        let id = UUID()
        let fecha: TimeInterval = 1_800_000_000
        let antiguo = """
        {"version":1,"conversacion":{"id":"\(id.uuidString.lowercased())","titulo":"Sesión antigua","tituloManual":false,"creada":\(fecha),"actualizada":\(fecha),"modelo":"org/qwen3.5-0.8b","razonamiento":"off","mensajes":[],"fijada":true}}
        """
        try Data(antiguo.utf8).write(to: raiz.appendingPathComponent("\(id.uuidString.lowercased()).json"))

        let repo = DirectorioConversacionesVLM(directorio: raiz)
        var conversacion = try #require(repo.cargar().first)
        #expect(conversacion.titulo == "Sesión antigua")
        #expect(conversacion.fijada)
        #expect(conversacion.carpetaID == nil)
        #expect(conversacion.harness == nil)

        let carpeta = CarpetaConversacionesVLM(nombre: "Investigación",
                                               creada: Date(timeIntervalSince1970: 1_700_000_000),
                                               actualizada: Date(timeIntervalSince1970: 1_700_000_100))
        try repo.guardarCarpetas([carpeta])
        conversacion.carpetaID = carpeta.id
        conversacion.harness = "omp"
        try repo.guardar(conversacion)

        let reabierto = DirectorioConversacionesVLM(directorio: raiz)
        #expect(try reabierto.cargarCarpetas() == [carpeta])
        let restaurada = try #require(reabierto.cargar().first)
        #expect(restaurada.id == id)
        #expect(restaurada.carpetaID == carpeta.id)
        #expect(restaurada.harness == "omp")
        #expect(restaurada.fijada)
        #expect(restaurada.actualizada == Date(timeIntervalSince1970: fecha))

        let archivos = try FileManager.default.contentsOfDirectory(at: raiz, includingPropertiesForKeys: nil)
        let metadatos = try #require(archivos.first { $0.lastPathComponent.hasPrefix(".") })
        let permisos = try FileManager.default.attributesOfItem(atPath: metadatos.path)[.posixPermissions] as? NSNumber
        #expect(permisos?.intValue == 0o600)
    }

    @Test("La búsqueda filtra por título y contenido dentro de la carpeta elegida")
    @MainActor
    func buscarDentroDeCarpeta() async throws {
        let raiz = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let repo = DirectorioConversacionesVLM(directorio: raiz)
        let carpeta = CarpetaConversacionesVLM(nombre: "Diseño")
        let otra = CarpetaConversacionesVLM(nombre: "Notas")
        try repo.guardarCarpetas([carpeta, otra])
        let enCarpeta = ConversacionVLM(
            titulo: "Diseño de historial", modelo: "org/qwen3.5-0.8b",
            mensajes: [MensajeConversacionVLM(rol: .usuario, texto: "Revisar el contraste de la lista")],
            carpetaID: carpeta.id, harness: "omp")
        let fuera = ConversacionVLM(
            titulo: "Otra consulta", modelo: "inkling-2-mini",
            mensajes: [MensajeConversacionVLM(rol: .usuario, texto: "Contraste del icono")],
            carpetaID: otra.id)
        try repo.guardar(enCarpeta)
        try repo.guardar(fuera)

        let almacen = AlmacenChatVLM(repositorio: repo)
        await almacen.cargar()
        almacen.filtroCarpeta = .carpeta(carpeta.id)
        almacen.busquedaConversaciones = "contraste"
        #expect(almacen.conversacionesFiltradas.map(\.id) == [enCarpeta.id])

        almacen.moverConversacion(id: enCarpeta.id, a: otra.id)
        #expect(almacen.conversacionesFiltradas.isEmpty)
        almacen.filtroCarpeta = .carpeta(otra.id)
        #expect(Set(almacen.conversacionesFiltradas.map(\.id)) == Set([enCarpeta.id, fuera.id]))
        #expect(almacen.conversacionActiva == nil)

        let reabierto = AlmacenChatVLM(repositorio: DirectorioConversacionesVLM(directorio: raiz))
        await reabierto.cargar()
        let movida = try #require(reabierto.conversaciones.first { $0.id == enCarpeta.id })
        #expect(movida.carpetaID == otra.id)
        #expect(movida.harness == "omp")
    }

    @Test("Buscar por significado ordena coincidencias que no contienen las palabras de consulta")
    @MainActor
    func buscarPorSignificadoOrdena() async throws {
        let raiz = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let repo = DirectorioConversacionesVLM(directorio: raiz)
        let coincidencia = ConversacionVLM(
            titulo: "Debate botánico", modelo: "org/qwen3.5-0.8b",
            mensajes: [MensajeConversacionVLM(rol: .usuario, texto: "Explícame el proceso vegetal.")])
        let otra = ConversacionVLM(titulo: "Notas de viaje", modelo: "inkling-2-mini")
        try repo.guardar(coincidencia)
        try repo.guardar(otra)
        let respuesta = try respuestaB11(modo: "semantico", ids: [coincidencia.id])

        let almacen = AlmacenChatVLM(repositorio: repo, buscadorSemanticoHistorial: { _, _ in respuesta })
        await almacen.cargar()
        almacen.busquedaConversaciones = "fotosíntesis durante el invierno"
        await almacen.buscarConversacionesPorSignificado()

        #expect(almacen.busquedaPorSignificadoActiva)
        #expect(!almacen.busquedaPorSignificadoNoDisponible)
        #expect(almacen.conversacionesFiltradas.map(\.id) == [coincidencia.id])

        // Un onChange repetido con la misma consulta (p. ej., al montar el campo nativo)
        // no debe descartar los resultados ya cargados.
        almacen.cambiarConsultaHistorial()
        #expect(almacen.busquedaPorSignificadoActiva)
        #expect(almacen.conversacionesFiltradas.map(\.id) == [coincidencia.id])

        almacen.busquedaConversaciones += " actualizada"
        almacen.cambiarConsultaHistorial()
        #expect(!almacen.busquedaPorSignificadoActiva)
        #expect(almacen.conversacionesFiltradas.isEmpty)
    }

    @Test("Si `busqueda_semantica` devuelve modo texto, avisa y mantiene la búsqueda literal")
    @MainActor
    func buscarPorSignificadoDegradaATexto() async throws {
        let raiz = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let repo = DirectorioConversacionesVLM(directorio: raiz)
        let conversacion = ConversacionVLM(
            titulo: "Revisión de interfaz", modelo: "org/qwen3.5-0.8b",
            mensajes: [MensajeConversacionVLM(rol: .usuario, texto: "Comprobar el contraste de la lista")])
        try repo.guardar(conversacion)
        let respuesta = try respuestaB11(modo: "texto", ids: [])

        let almacen = AlmacenChatVLM(repositorio: repo, buscadorSemanticoHistorial: { _, _ in respuesta })
        await almacen.cargar()
        almacen.busquedaConversaciones = "contraste"
        await almacen.buscarConversacionesPorSignificado()

        #expect(almacen.busquedaPorSignificadoNoDisponible)
        #expect(almacen.conversacionesFiltradas.map(\.id) == [conversacion.id])
    }

    @Test("Borrar una conversación elimina también su índice privado")
    func borrarEliminaIndiceSemantico() throws {
        let raiz = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let repo = DirectorioConversacionesVLM(directorio: raiz)
        let texto = "Borrar este mensaje indexado"
        let conversacion = ConversacionVLM(
            titulo: "Borrar", modelo: "qwen3.5-0.8b",
            mensajes: [MensajeConversacionVLM(rol: .usuario, texto: texto)]
        )
        try repo.guardar(conversacion)
        let indice = raiz.appendingPathComponent(".busqueda-conversaciones-\(conversacion.id.uuidString.lowercased()).json")
        let hash = SHA256.hash(data: Data(texto.utf8)).map { String(format: "%02x", $0) }.joined()
        let registro = EntradaIndiceConversacionPrueba(
            embedding: [1, 0, 0, 0], texto: texto, fecha: Date().timeIntervalSince1970
        )
        let datosIndice = try JSONEncoder().encode(IndiceConversacionPrueba(version: 1, documentos: [hash: registro]))
        try datosIndice.write(to: indice)
        let cargado = try JSONDecoder().decode(IndiceConversacionPrueba.self, from: Data(contentsOf: indice))
        #expect(cargado.version == 1)
        #expect(cargado.documentos[hash]?.texto == texto)
        #expect(cargado.documentos[hash]?.embedding == [1, 0, 0, 0])

        try repo.borrar(id: conversacion.id)

        #expect(!FileManager.default.fileExists(atPath: indice.path))
        #expect(try repo.cargar().isEmpty)
    }

    @Test("El DTO `busqueda_semantica` solo añade el directorio local al ámbito conversaciones")
    func dtoB11IncluyeDirectorioLocal() throws {
        let entrada = EntradaBusquedaSemantica(
            consulta: "proceso vegetal", ambitos: ["conversaciones"], limite: 50,
            directorioConversaciones: "/tmp/historial")
        let datos = try JSONEncoder().encode(entrada)
        let objeto = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(objeto["directorio_conversaciones"] as? String == "/tmp/historial")
        #expect(objeto["ambitos"] as? [String] == ["conversaciones"])

        let anterior = EntradaBusquedaSemantica(consulta: "modelo", ambitos: ["catalogo"], limite: 5)
        let datosAnteriores = try JSONEncoder().encode(anterior)
        let objetoAnterior = try #require(JSONSerialization.jsonObject(with: datosAnteriores) as? [String: Any])
        #expect(objetoAnterior["directorio_conversaciones"] == nil)
    }

    @Test("Las conversaciones fijadas aparecen arriba y conservan el orden al reabrir")
    @MainActor
    func fijadasPrimeroPersisten() async throws {
        let raiz = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let repo = DirectorioConversacionesVLM(directorio: raiz)
        let antigua = ConversacionVLM(
            titulo: "Conversación antigua",
            actualizada: Date(timeIntervalSince1970: 1_700_000_000),
            modelo: "qwen3.5-0.8b"
        )
        let reciente = ConversacionVLM(
            titulo: "Conversación reciente",
            actualizada: Date(timeIntervalSince1970: 1_700_000_100),
            modelo: "qwen3.5-0.8b"
        )
        try repo.guardar(antigua)
        try repo.guardar(reciente)

        let almacen = AlmacenChatVLM(repositorio: repo)
        await almacen.cargar()
        #expect(almacen.conversaciones.first?.id == reciente.id)

        almacen.alternarFijacion(antigua.id)
        #expect(almacen.conversaciones.first?.id == antigua.id)

        let reabierto = AlmacenChatVLM(repositorio: DirectorioConversacionesVLM(directorio: raiz))
        await reabierto.cargar()
        #expect(reabierto.conversaciones.first?.id == antigua.id)
        #expect(reabierto.conversaciones.first?.fijada == true)
    }

    @Test("Borrar una carpeta conserva sus conversaciones en sin carpeta")
    @MainActor
    func borrarCarpetaConservaConversaciones() async throws {
        let raiz = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let repo = DirectorioConversacionesVLM(directorio: raiz)
        let carpeta = CarpetaConversacionesVLM(nombre: "Temporal")
        let conversacion = ConversacionVLM(titulo: "No borrar", modelo: "qwen3.5-0.8b", carpetaID: carpeta.id)
        try repo.guardarCarpetas([carpeta])
        try repo.guardar(conversacion)

        let almacen = AlmacenChatVLM(repositorio: repo)
        await almacen.cargar()
        almacen.borrarCarpetaConfirmado(carpeta.id)

        #expect(almacen.carpetas.isEmpty)
        #expect(try repo.cargar().first?.id == conversacion.id)
        #expect(try repo.cargar().first?.carpetaID == nil)
    }

    @Test("Crear y renombrar carpetas valida nombres y persiste el cambio")
    @MainActor
    func crearYRenombrarCarpeta() async throws {
        let raiz = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let repo = DirectorioConversacionesVLM(directorio: raiz)
        let almacen = AlmacenChatVLM(repositorio: repo)
        await almacen.cargar()

        #expect(almacen.crearCarpeta("Investigación"))
        #expect(!almacen.crearCarpeta(" investigacion "))
        #expect(!almacen.crearCarpeta("../Privado"))
        let carpeta = try #require(almacen.carpetas.first)
        almacen.pedirRenombradoCarpeta(carpeta.id)
        almacen.nombreCarpetaEdicion = "Notas de diseño"
        #expect(almacen.renombrarCarpetaConfirmado())
        #expect(try repo.cargarCarpetas().first?.nombre == "Notas de diseño")
    }

    @Test("La captura de historial usa conversaciones de muestra aisladas y completas")
    @MainActor
    func capturaHistorialSembrada() throws {
        let raiz = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let repo = DirectorioConversacionesVLM(directorio: raiz)
        let almacen = AlmacenChatVLM(repositorio: repo)
        try almacen.prepararCapturaHistorial("resultados-semanticos", ahora: ArgumentosCaptura.fechaCongelada)
        #expect(almacen.capturaSimulada)
        #expect(almacen.conversaciones.count == 3)
        #expect(almacen.carpetas.count == 2)
        #expect(almacen.conversaciones.first?.fijada == true)
        #expect(almacen.conversaciones.first?.mensajes.filter(\.visibleEnChat).count == 2)
        #expect(almacen.conversaciones.first?.harness == nil)
        #expect(almacen.conversaciones.contains { $0.harness == HarnessChat.omp.rawValue })
        #expect(try repo.cargar().map(\.id) == almacen.conversaciones.map(\.id))
        #expect(try repo.cargarCarpetas() == almacen.carpetas)
        #expect(almacen.conversaciones.first?.mensajes.first?.creado == ArgumentosCaptura.fechaCongelada.addingTimeInterval(-3_600))
    }

    @Test("captura-vlm conserva la escena y el estado de envío")
    @MainActor
    func capturaVLMConservaEscenaP3b() {
        let almacen = AlmacenChatVLM(repositorio: DirectorioConversacionesVLM(directorio: carpetaTemporal()))
        almacen.prepararCaptura(rutaImagen: nil, modelo: "org/qwen3.5-0.8b")

        #expect(almacen.carpetas.isEmpty)
        #expect(almacen.conversaciones.count == 1)
        #expect(almacen.conversaciones.first?.titulo == "Degradado azul y magenta")
        #expect(almacen.conversaciones.first?.mensajes.map(\.texto) == [
            "¿Qué colores aparecen en esta imagen?",
            "La imagen muestra un degradado continuo que pasa de azul y cian a magenta y rosa; no se aprecian objetos ni texto."
        ])
        #expect(almacen.texto == "¿Puedes describir el detalle de la imagen?")
        #expect(almacen.estado == .enviando)
    }

    @Test("JSON y Markdown exportan solo texto portable y el JSON se importa en una carpeta nueva")
    @MainActor
    func exportarSanearEImportar() async throws {
        let raiz = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let repo = DirectorioConversacionesVLM(directorio: raiz)
        let conv = ConversacionVLM(
            titulo: "Revisión visual", tituloManual: true,
            creada: Date(timeIntervalSince1970: 1_700_000_000),
            actualizada: Date(timeIntervalSince1970: 1_700_000_100),
            modelo: "org/qwen3.5-0.8b",
            mensajes: [
                MensajeConversacionVLM(rol: .usuario, texto: "Describe el gráfico", imagenes: [
                    ReferenciaImagenConversacionVLM(
                        ruta: "/Users/usuario-prueba/Privado/grafico.png", nombre: "grafico.png",
                        mime: "image/png", bookmark: Data([0, 1, 2, 255]))
                ]),
                MensajeConversacionVLM(rol: .modelo, texto: "Una serie ascendente."),
                MensajeConversacionVLM(rol: .modelo, texto: "contexto interno confidencial", interno: true)
            ], fijada: true, harness: "omp")
        try repo.guardar(conv)

        let json = try ExportadorHistorialChatVLM.json(conversaciones: [conv], carpetaNombre: "Investigación")
        let textoJSON = try #require(String(data: json, encoding: .utf8))
        #expect(!textoJSON.contains("/Users/usuario-prueba"))
        #expect(!textoJSON.localizedCaseInsensitiveContains("bookmark"))
        #expect(!textoJSON.localizedCaseInsensitiveContains("\"ruta\""))
        #expect(!textoJSON.contains("contexto interno confidencial"))

        let markdown = ExportadorHistorialChatVLM.markdown(conversaciones: [conv], carpetaNombre: "Investigación")
        #expect(markdown.contains("Revisión visual"))
        #expect(markdown.contains("Describe el gráfico"))
        #expect(markdown.contains("grafico.png"))
        #expect(!markdown.contains("/Users/usuario-prueba"))
        #expect(!markdown.contains("contexto interno confidencial"))

        let almacen = AlmacenChatVLM(repositorio: repo)
        await almacen.cargar()
        #expect(almacen.importarJSON(json))
        let importadas = try repo.cargar().filter { $0.id != conv.id }
        let importada = try #require(importadas.first)
        #expect(importada.id != conv.id)
        #expect(importada.titulo == conv.titulo)
        #expect(importada.fijada)
        #expect(importada.harness == "omp")
        let carpetaImportadaID = try #require(repo.cargarCarpetas().first?.id)
        #expect(importada.carpetaID == carpetaImportadaID)
        let imagen = try #require(importada.mensajes.first?.imagenes.first)
        #expect(imagen.ruta.isEmpty)
        #expect(imagen.bookmark == nil)
        #expect(try #require(almacen.carpetas.first).nombre == "Investigación")
    }

    @Test("Exportar una carpeta solo incluye sus conversaciones")
    func exportarCarpetaFiltraConversaciones() throws {
        let carpeta = CarpetaConversacionesVLM(nombre: "Diseño")
        let otra = CarpetaConversacionesVLM(nombre: "Referencias")
        let seleccionadas = [
            ConversacionVLM(titulo: "Diseño y producción", modelo: "m1", carpetaID: carpeta.id),
            ConversacionVLM(titulo: "Notas de diseño", modelo: "m1", carpetaID: carpeta.id),
            ConversacionVLM(titulo: "Referencia externa", modelo: "m1", carpetaID: otra.id),
        ]

        let exportadas = ExportadorHistorialChatVLM.conversacionesDeCarpeta(carpeta, en: seleccionadas)
        let datos = try ExportadorHistorialChatVLM.json(conversaciones: exportadas, carpetaNombre: carpeta.nombre)
        let documento = try ExportadorHistorialChatVLM.decodificar(datos)

        #expect(documento.carpetaNombre == "Diseño")
        #expect(documento.conversaciones.map(\.conversacion.titulo) == ["Diseño y producción", "Notas de diseño"])
    }

    @Test("Un título largo y muchos mensajes exportados se pueden reimportar")
    @MainActor
    func exportarTituloLargoYMuchosMensajesReimporta() async throws {
        let raiz = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let repo = DirectorioConversacionesVLM(directorio: raiz)
        let titulo = String(repeating: "Diseño y producción de una conversación larga ", count: 5)
        let mensajes = (0..<1_200).map { indice in
            MensajeConversacionVLM(rol: indice.isMultiple(of: 2) ? .usuario : .modelo,
                                   texto: "Mensaje \(indice): análisis y decisión de diseño")
        }
        let original = ConversacionVLM(titulo: titulo, tituloManual: true, modelo: "org/modelo-local", mensajes: mensajes)
        try repo.guardar(original)

        let datos = try ExportadorHistorialChatVLM.json(conversaciones: [original])
        let almacen = AlmacenChatVLM(repositorio: repo)
        await almacen.cargar()
        #expect(almacen.importarJSON(datos))
        let importada = try #require(repo.cargar().first { $0.id != original.id })

        #expect(titulo.count > 100)
        #expect(importada.titulo == titulo)
        #expect(importada.mensajes.count == 1_200)
    }

    @Test("JSON de historial rechaza versión desconocida y campos de rutas o bookmarks")
    func importarJSONValidaVersionYPrivacidad() throws {
        let conv = ConversacionVLM(titulo: "Portátil", modelo: "qwen3.5-0.8b",
                                   mensajes: [MensajeConversacionVLM(rol: .usuario, texto: "Pregunta")])
        let datos = try ExportadorHistorialChatVLM.json(conversaciones: [conv])
        var objeto = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        objeto["version"] = 99
        let version = try JSONSerialization.data(withJSONObject: objeto)
        #expect(throws: ErrorExportacionHistorialVLM.self) {
            try ExportadorHistorialChatVLM.decodificar(version)
        }

        objeto["version"] = 1
        objeto["ruta"] = "/Users/usuario-prueba/Privado"
        let conRuta = try JSONSerialization.data(withJSONObject: objeto)
        #expect(throws: ErrorExportacionHistorialVLM.self) {
            try ExportadorHistorialChatVLM.decodificar(conRuta)
        }

        objeto.removeValue(forKey: "ruta")
        var entradas = try #require(objeto["conversaciones"] as? [[String: Any]])
        var entrada = try #require(entradas.first)
        var portable = try #require(entrada["conversacion"] as? [String: Any])
        var mensajes = try #require(portable["mensajes"] as? [[String: Any]])
        var mensaje = try #require(mensajes.first)
        mensaje["rol"] = "comando"
        mensajes[0] = mensaje
        portable["mensajes"] = mensajes
        entrada["conversacion"] = portable
        entradas[0] = entrada
        objeto["conversaciones"] = entradas
        let rolInvalido = try JSONSerialization.data(withJSONObject: objeto)
        #expect(throws: ErrorExportacionHistorialVLM.self) {
            try ExportadorHistorialChatVLM.decodificar(rolInvalido)
        }
    }

    @Test("Borrar durante una búsqueda por significado en curso no resucita la conversación ni deja índice huérfano")
    @MainActor
    func carreraBorrarDuranteBusquedaPorSignificadoNoResucitaNiDejaIndice() async throws {
        let raiz = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let repo = DirectorioConversacionesVLM(directorio: raiz)
        let borrada = ConversacionVLM(
            titulo: "Bicicleta antigua", modelo: "org/qwen3.5-0.8b",
            mensajes: [MensajeConversacionVLM(rol: .usuario, texto: "Ajuste de frenos de bicicleta")])
        let vigente = ConversacionVLM(
            titulo: "Bicicleta urbana", modelo: "org/qwen3.5-0.8b",
            mensajes: [MensajeConversacionVLM(rol: .usuario, texto: "Cadena de bicicleta urbana")])
        try repo.guardar(borrada)
        try repo.guardar(vigente)

        let indiceBorrada = raiz.appendingPathComponent(".busqueda-conversaciones-\(borrada.id.uuidString.lowercased()).json")
        let datosIndice = try JSONEncoder().encode(IndiceConversacionPrueba(
            version: 1,
            documentos: ["h1": EntradaIndiceConversacionPrueba(embedding: [1, 0], texto: "Ajuste de frenos", fecha: 1)]
        ))
        try datosIndice.write(to: indiceBorrada)

        let respuestaEnVuelo = try respuestaB11(modo: "semantico", ids: [borrada.id, vigente.id])
        actor PuertaBusqueda {
            private var iniciada = false
            private var esperaInicio: CheckedContinuation<Void, Never>?
            private var respuestaPendiente: CheckedContinuation<RespuestaBusquedaSemantica, Error>?
            private var resultadoListo: RespuestaBusquedaSemantica?

            func esperarLlamada() async {
                if iniciada { return }
                await withCheckedContinuation { cont in esperaInicio = cont }
            }

            func suspenderEnBusqueda() async throws -> RespuestaBusquedaSemantica {
                iniciada = true
                esperaInicio?.resume()
                esperaInicio = nil
                if let listo = resultadoListo { return listo }
                return try await withCheckedThrowingContinuation { cont in
                    respuestaPendiente = cont
                }
            }

            func liberar(con respuesta: RespuestaBusquedaSemantica) {
                if let cont = respuestaPendiente {
                    respuestaPendiente = nil
                    cont.resume(returning: respuesta)
                } else {
                    resultadoListo = respuesta
                }
            }
        }
        let puerta = PuertaBusqueda()

        let almacen = AlmacenChatVLM(repositorio: repo, buscadorSemanticoHistorial: { _, _ in
            try await puerta.suspenderEnBusqueda()
        })
        await almacen.cargar()
        almacen.busquedaConversaciones = "bicicleta"

        let tareaBusqueda = Task {
            await almacen.buscarConversacionesPorSignificado()
        }
        await puerta.esperarLlamada()

        // Mientras la búsqueda semántica está en vuelo, el usuario borra la conversación.
        almacen.conversacionParaBorrar = borrada.id
        almacen.borrarConfirmado()

        // El backend responde con la instantánea anterior al borrado.
        await puerta.liberar(con: respuestaEnVuelo)
        await tareaBusqueda.value

        #expect(!almacen.conversaciones.contains { $0.id == borrada.id })
        #expect(almacen.conversacionesFiltradas.map(\.id) == [vigente.id])
        #expect(!FileManager.default.fileExists(atPath: indiceBorrada.path))
        #expect(try repo.cargar().map(\.id) == [vigente.id])
        // Tampoco puede quedar el ID borrado en el orden interno de resultados semánticos.
        #expect(!almacen.idsResultadosPorSignificadoParaPruebas.contains(borrada.id))
        #expect(almacen.idsResultadosPorSignificadoParaPruebas == [vigente.id])
    }

    @Test("Borrar durante una búsqueda por texto o degradada a texto no resucita la conversación")
    @MainActor
    func carreraBorrarDuranteBusquedaPorTextoNoResucita() async throws {
        let raiz = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let repo = DirectorioConversacionesVLM(directorio: raiz)
        let borrada = ConversacionVLM(
            titulo: "Bicicleta borrada", modelo: "org/qwen3.5-0.8b",
            mensajes: [MensajeConversacionVLM(rol: .usuario, texto: "Ruedas de bicicleta")])
        let vigente = ConversacionVLM(
            titulo: "Bicicleta vigente", modelo: "org/qwen3.5-0.8b",
            mensajes: [MensajeConversacionVLM(rol: .usuario, texto: "Pedales de bicicleta")])
        try repo.guardar(borrada)
        try repo.guardar(vigente)

        let respuestaDegradada = try respuestaB11(modo: "texto", ids: [borrada.id, vigente.id])
        actor PuertaTexto {
            private var iniciada = false
            private var esperaInicio: CheckedContinuation<Void, Never>?
            private var respuestaPendiente: CheckedContinuation<RespuestaBusquedaSemantica, Error>?
            private var resultadoListo: RespuestaBusquedaSemantica?
            func esperarLlamada() async {
                if iniciada { return }
                await withCheckedContinuation { cont in esperaInicio = cont }
            }
            func suspender() async throws -> RespuestaBusquedaSemantica {
                iniciada = true
                esperaInicio?.resume()
                esperaInicio = nil
                if let listo = resultadoListo { return listo }
                return try await withCheckedThrowingContinuation { cont in respuestaPendiente = cont }
            }
            func liberar(con respuesta: RespuestaBusquedaSemantica) {
                if let cont = respuestaPendiente {
                    respuestaPendiente = nil
                    cont.resume(returning: respuesta)
                } else {
                    resultadoListo = respuesta
                }
            }
        }
        let puerta = PuertaTexto()

        let almacen = AlmacenChatVLM(repositorio: repo, buscadorSemanticoHistorial: { _, _ in
            try await puerta.suspender()
        })
        await almacen.cargar()
        almacen.busquedaConversaciones = "bicicleta"
        #expect(Set(almacen.conversacionesFiltradas.map(\.id)) == Set([borrada.id, vigente.id]))

        let tarea = Task { await almacen.buscarConversacionesPorSignificado() }
        await puerta.esperarLlamada()

        almacen.conversacionParaBorrar = borrada.id
        almacen.borrarConfirmado()

        await puerta.liberar(con: respuestaDegradada)
        await tarea.value

        #expect(almacen.busquedaPorSignificadoNoDisponible)
        #expect(almacen.conversacionesFiltradas.map(\.id) == [vigente.id])
        #expect(!almacen.conversaciones.contains { $0.id == borrada.id })
        #expect(try repo.cargar().map(\.id) == [vigente.id])
    }

    @Test("El bloqueo de índice del repositorio serializa hilos reales del mismo proceso")
    nonisolated func bloqueoIndiceRepositorioSerializaHilosConcurrentes() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("g3-historial-lock-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)

        final class ContadorConcurrencia: @unchecked Sendable {
            private let lock = NSLock()
            var dentro = 0
            var maxDentro = 0
            var error: Error?
            nonisolated func entrar() {
                lock.lock()
                dentro += 1
                maxDentro = max(maxDentro, dentro)
                lock.unlock()
            }
            nonisolated func salir() {
                lock.lock()
                dentro -= 1
                lock.unlock()
            }
            nonisolated func registrarError(_ e: Error) {
                lock.lock()
                error = error ?? e
                lock.unlock()
            }
        }

        let contador = ContadorConcurrencia()
        let primeroDentro = DispatchSemaphore(value: 0)
        let grupo = DispatchGroup()

        grupo.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { grupo.leave() }
            do {
                try DirectorioConversacionesVLM.ejecutarConBloqueoDeIndiceParaPruebas(en: raiz) {
                    contador.entrar()
                    primeroDentro.signal()
                    Thread.sleep(forTimeInterval: 0.15)
                    contador.salir()
                }
            } catch {
                contador.registrarError(error)
            }
        }

        grupo.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { grupo.leave() }
            _ = primeroDentro.wait(timeout: .now() + 5)
            do {
                try DirectorioConversacionesVLM.ejecutarConBloqueoDeIndiceParaPruebas(en: raiz) {
                    contador.entrar()
                    Thread.sleep(forTimeInterval: 0.05)
                    contador.salir()
                }
            } catch {
                contador.registrarError(error)
            }
        }

        #expect(grupo.wait(timeout: .now() + 10) == .success)
        #expect(contador.error == nil)
        #expect(contador.maxDentro == 1)
    }
}

import Foundation
import Testing
@testable import GestorModelos
import GestorModelosCore

@Suite("Espacios locales de proyecto", .estadoDePruebaPropio)
struct ProyectosLocalesTests {
    @Test("Las fuentes adjuntas quedan aisladas por proyecto y conversación")
    func aislamientoEntreProyectos() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = AlmacenProyectos(repositorio: RepositorioProyectosLocal(archivo: carpeta.appendingPathComponent("proyectos.json")))
        let proyectoA = try almacen.crear(nombre: "Investigación térmica")
        let proyectoB = try almacen.crear(nombre: "Catálogo de verano")
        let chatA = UUID()
        let chatB = UUID()

        try almacen.asociarConversacion(chatA, a: proyectoA.id)
        try almacen.asociarConversacion(chatB, a: proyectoB.id)
        try almacen.asociarColeccion("coleccion-a", a: proyectoA.id)
        try almacen.asociarColeccion("coleccion-b", a: proyectoB.id)
        try almacen.fijarFuentesAdjuntas(["coleccion-a"], conversacion: chatA, en: proyectoA.id)
        try almacen.fijarFuentesAdjuntas(["coleccion-b"], conversacion: chatB, en: proyectoB.id)

        #expect(almacen.fuentesAdjuntas(proyecto: proyectoA.id, conversacion: chatA) == ["coleccion-a"])
        #expect(almacen.fuentesAdjuntas(proyecto: proyectoB.id, conversacion: chatB) == ["coleccion-b"])
        #expect(almacen.fuentesAdjuntas(proyecto: proyectoA.id, conversacion: chatB).isEmpty)
        #expect(almacen.fuentesAdjuntas(proyecto: proyectoB.id, conversacion: chatA).isEmpty)
    }

    @Test("Solo la conversación abierta desde su proyecto recibe sus colecciones elegidas")
    func contextoDeEnvioAislado() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let proyectos = AlmacenProyectos(
            repositorio: RepositorioProyectosLocal(archivo: carpeta.appendingPathComponent("proyectos.json")))
        let proyectoA = try proyectos.crear(nombre: "Campo norte")
        let proyectoB = try proyectos.crear(nombre: "Campo sur")
        let chatA = UUID()
        let chatB = UUID()
        try proyectos.asociarConversacion(chatA, a: proyectoA.id)
        try proyectos.asociarConversacion(chatB, a: proyectoB.id)
        try proyectos.asociarColeccion("norte", a: proyectoA.id)
        try proyectos.asociarColeccion("sur", a: proyectoB.id)
        try proyectos.fijarFuentesAdjuntas(["norte"], conversacion: chatA, en: proyectoA.id)
        try proyectos.fijarFuentesAdjuntas(["sur"], conversacion: chatB, en: proyectoB.id)

        let chat = AlmacenChatVLM(
            transporte: TransporteContextoProyectoFalso(),
            repositorio: RepositorioConversacionesTemporal(),
            proyectos: proyectos,
            recuperadorContextoProyecto: { contexto, pregunta in
                "\(contexto.proyecto)|\(contexto.coleccionesID.joined(separator: ","))|\(pregunta)"
            })

        try proyectos.abrirContexto(proyecto: proyectoA.id, conversacion: chatA)
        #expect(await chat.contextoProyectoParaEnviar(conversacion: chatA, pregunta: "Muestra norte")
                == "Campo norte|norte|Muestra norte")
        #expect(await chat.contextoProyectoParaEnviar(conversacion: chatB, pregunta: "Muestra sur") == nil)

        proyectos.alCambiarConversacionActiva(chatB)
        #expect(await chat.contextoProyectoParaEnviar(conversacion: chatA, pregunta: "Otra consulta") == nil)

        try proyectos.abrirContexto(proyecto: proyectoB.id, conversacion: chatB)
        #expect(await chat.contextoProyectoParaEnviar(conversacion: chatB, pregunta: "Muestra sur")
                == "Campo sur|sur|Muestra sur")
    }

    @Test("Borrar un proyecto conserva conversaciones, índices y resultados originales")
    func borrarSoloDesasocia() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacenLocal = carpeta.appendingPathComponent("datos", isDirectory: true)
        let conversacionID = UUID()
        let rutas = [
            almacenLocal.appendingPathComponent("conversaciones/\(conversacionID.uuidString).json"),
            almacenLocal.appendingPathComponent("documentos/coleccion-a/indice.json"),
            almacenLocal.appendingPathComponent("generaciones/trabajo-a/receta.json"),
            almacenLocal.appendingPathComponent("generaciones/trabajo-a/resultado.png"),
        ]
        for ruta in rutas {
            try FileManager.default.createDirectory(at: ruta.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("dato original".utf8).write(to: ruta)
        }

        let almacen = AlmacenProyectos(repositorio: RepositorioProyectosLocal(archivo: carpeta.appendingPathComponent("proyectos.json")))
        let proyecto = try almacen.crear(nombre: "Proyecto efímero")
        try almacen.asociarConversacion(conversacionID, a: proyecto.id)
        try almacen.asociarColeccion("coleccion-a", a: proyecto.id)
        try almacen.asociarResultado("trabajo-a", tipos: [.receta, .trabajo, .artefacto], a: proyecto.id)
        #expect(almacen.impacto(proyecto: proyecto.id).conversaciones == 1)

        try almacen.borrarConfirmado(proyecto.id)

        #expect(almacen.proyecto(id: proyecto.id) == nil)
        #expect(rutas.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        #expect(try RepositorioProyectosLocal(archivo: carpeta.appendingPathComponent("proyectos.json")).cargar().isEmpty)
    }

    @Test("Las preferencias distintas producen una propuesta sin mutar el chat activo")
    func requiereConfirmacionDePreferencias() async {
        let activas = PreferenciasChatActivasProyecto(modelo: "modelo-a", harness: nil, perfil: "perfil-a")
        let proyecto = PreferenciasProyecto(modelo: "modelo-b", harness: "omp", perfil: "perfil-b")

        let propuesta = EvaluadorPreferenciasProyecto.evaluar(proyecto: proyecto, activas: activas)

        #expect(propuesta == .requiereConfirmacion)
        #expect(activas == PreferenciasChatActivasProyecto(modelo: "modelo-a", harness: nil, perfil: "perfil-a"))

        let conversacion = ConversacionVLM(id: UUID(), titulo: "Reanudada", modelo: "modelo-guardado")
        let chat = AlmacenChatVLM(
            transporte: TransporteContextoProyectoFalso(),
            repositorio: RepositorioConversacionesTemporal(conversaciones: [conversacion])
        )
        chat.modelo = "modelo-activo"
        await chat.cargar()
        chat.abrir(conversacion.id, mantenerModeloActivo: true)

        #expect(chat.modelo == "modelo-activo")
    }

    @Test("Un proyecto vuelve a abrirse desde el almacén local sin duplicar enlaces")
    func persistenciaSinDuplicados() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("proyectos.json")
        let idChat = UUID()
        let repositorio = RepositorioProyectosLocal(archivo: archivo)
        let primerAlmacen = AlmacenProyectos(repositorio: repositorio)
        let proyecto = try primerAlmacen.crear(nombre: "Lectura")
        try primerAlmacen.asociarConversacion(idChat, a: proyecto.id)
        try primerAlmacen.asociarConversacion(idChat, a: proyecto.id)

        let reabierto = AlmacenProyectos(repositorio: repositorio)

        #expect(reabierto.proyectos.filter { $0.id == proyecto.id }.count == 1)
        #expect(reabierto.proyecto(id: proyecto.id)?.conversaciones.map(\.conversacionID) == [idChat])
    }

    @Test("Los escenarios visuales de proyectos solo se activan en capturas de Proyectos")
    func escenarioVisualAislado() {
        #expect(ArgumentosCaptura.proyectosCaptura(en: [
            "Brida", "--seccion=proyectos", "--proyectos-captura=contenido",
        ]) == "contenido")
        #expect(ArgumentosCaptura.proyectosCaptura(en: [
            "Brida", "--seccion=proyectos", "--proyectos-captura=desconocido",
        ]) == nil)
        #expect(ArgumentosCaptura.proyectosCaptura(en: [
            "Brida", "--seccion=asistente", "--proyectos-captura=contenido",
        ]) == nil)
        #expect(ArgumentosCaptura.proyectosCaptura(en: [
            "Brida", "--seccion=proyectos", "--semilla=proyectos:borrado",
        ]) == "borrado")
        #expect(ArgumentosCaptura.proyectosCaptura(en: [
            "Brida", "--seccion=asistente", "--semilla=proyectos:borrado",
        ]) == nil)
        #expect(ArgumentosCaptura.proyectosCaptura(en: [
            "Brida", "--proyectos-captura=contenido",
        ]) == nil)
    }

    @Test("La semilla reproducible de captura crea varios proyectos en memoria sin escribir en disco")
    @MainActor
    func semillaReproducibleDeCaptura() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("proyectos.json")
        let almacen = AlmacenProyectos(repositorio: RepositorioProyectosLocal(archivo: archivo))

        almacen.aplicarSemillaCaptura("contenido")
        #expect(almacen.activos.count == 3)
        #expect(almacen.archivados.count == 1)
        let seleccionado = try #require(almacen.proyectoSeleccionadoID.flatMap { almacen.proyecto(id: $0) })
        let impacto = almacen.impacto(proyecto: seleccionado.id)
        #expect(impacto.conversaciones >= 2)
        #expect(impacto.coleccionesDocumentos >= 1)
        #expect(impacto.recetas >= 1)
        #expect(impacto.trabajos >= 1)
        #expect(impacto.artefactos >= 1)
        #expect(!FileManager.default.fileExists(atPath: archivo.path))

        almacen.aplicarSemillaCaptura("vacio")
        #expect(almacen.proyectos.isEmpty)
        #expect(almacen.proyectoSeleccionadoID == nil)
    }

    @Test("Si el índice no devuelve fuentes o falla, se distingue el estado y se expone un aviso")
    @MainActor
    func avisoCuandoT35NoDevuelveFuentesOFalla() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let proyectos = AlmacenProyectos(
            repositorio: RepositorioProyectosLocal(archivo: carpeta.appendingPathComponent("proyectos.json")))
        let proyecto = try proyectos.crear(nombre: "Memoria técnica")
        let chatID = UUID()
        try proyectos.asociarConversacion(chatID, a: proyecto.id)
        try proyectos.asociarColeccion("manual-termico", a: proyecto.id)
        try proyectos.fijarFuentesAdjuntas(["manual-termico"], conversacion: chatID, en: proyecto.id)
        try proyectos.abrirContexto(proyecto: proyecto.id, conversacion: chatID)

        // Caso 1: el índice responde sin fragmentos (nil) -> aviso de sin
        // fuentes
        let chatSinFuentes = AlmacenChatVLM(
            transporte: TransporteContextoProyectoFalso(),
            repositorio: RepositorioConversacionesTemporal(),
            proyectos: proyectos,
            recuperadorContextoProyecto: { _, _ in nil }
        )
        let contextoVacio = await chatSinFuentes.contextoProyectoParaEnviar(conversacion: chatID, pregunta: "Consulta sin coincidencias")
        #expect(contextoVacio == nil)
        if case .sinFuentes(let aviso) = chatSinFuentes.estadoFuentesProyecto {
            #expect(aviso.contains("Memoria técnica"))
        } else {
            Issue.record("Se esperaba estado .sinFuentes, se obtuvo \(chatSinFuentes.estadoFuentesProyecto)")
        }
        #expect(chatSinFuentes.avisoFuentesProyecto != nil)

        chatSinFuentes.limpiarAvisoFuentesProyecto()
        #expect(chatSinFuentes.estadoFuentesProyecto == .inactivo)
        #expect(chatSinFuentes.avisoFuentesProyecto == nil)

        // Caso 2: el índice falla (lanza error) -> aviso de error distinguible de sin
        // fuentes
        struct ErrorIndiceFalso: Error {}
        let chatConError = AlmacenChatVLM(
            transporte: TransporteContextoProyectoFalso(),
            repositorio: RepositorioConversacionesTemporal(),
            proyectos: proyectos,
            recuperadorContextoProyecto: { _, _ in throw ErrorIndiceFalso() }
        )
        let contextoFallido = await chatConError.contextoProyectoParaEnviar(conversacion: chatID, pregunta: "Consulta con fallo")
        #expect(contextoFallido == nil)
        if case .error(let aviso) = chatConError.estadoFuentesProyecto {
            #expect(aviso.contains("Memoria técnica"))
        } else {
            Issue.record("Se esperaba estado .error, se obtuvo \(chatConError.estadoFuentesProyecto)")
        }
        #expect(chatConError.avisoFuentesProyecto != nil)

        // Caso 3: el índice devuelve contexto -> estado .recuperadas sin aviso
        let chatConFuentes = AlmacenChatVLM(
            transporte: TransporteContextoProyectoFalso(),
            repositorio: RepositorioConversacionesTemporal(),
            proyectos: proyectos,
            recuperadorContextoProyecto: { _, _ in "[1] manual.pdf · pág. 3\nFragmento relevante" },
            centro: NotificationCenter()
        )
        let contextoValido = await chatConFuentes.contextoProyectoParaEnviar(conversacion: chatID, pregunta: "Consulta válida")
        #expect(contextoValido != nil)
        #expect(chatConFuentes.estadoFuentesProyecto == .recuperadas(1))
        #expect(chatConFuentes.avisoFuentesProyecto == nil)

        // Lo recuperado son documentos y páginas: desde ahí nada se firma solo.
        let chat = ConversacionVLM(id: chatID, modelo: ChatDeMuestra.modelo)
        chatConFuentes.aplicarConversacionesCapturaProyectos([chat], modeloActivo: ChatDeMuestra.modelo)
        chatConFuentes.abrir(chatID)
        try proyectos.abrirContexto(proyecto: proyecto.id, conversacion: chatID)
        chatConFuentes.texto = "Consulta válida"
        await chatConFuentes.enviar()
        #expect(chatConFuentes.conversacionActiva?.leyoDeFuera == true)
    }

    @Test("Crear desde una plantilla aplica motor, instrucciones y recetas")
    func crearDesdePlantillaAplicaConfiguracion() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("proyectos.json")
        let almacen = AlmacenProyectos(repositorio: RepositorioProyectosLocal(archivo: archivo))
        let plantilla = try #require(CatalogoPlantillasProyecto.plantilla(id: "integrada/documentos"))

        let proyecto = try almacen.crearDesdePlantilla(plantilla)

        #expect(proyecto.nombre == plantilla.nombre)
        #expect(proyecto.descripcion == plantilla.detalle)
        #expect(proyecto.preferencias == plantilla.preferencias)
        #expect(proyecto.instrucciones == plantilla.instrucciones)
        #expect(proyecto.recetasProyecto.count == plantilla.recetas.count)
        #expect(Set(proyecto.recetasProyecto.map(\.id)).isDisjoint(with: Set(plantilla.recetas.map(\.id))))

        let reabierto = AlmacenProyectos(repositorio: RepositorioProyectosLocal(archivo: archivo))
        #expect(reabierto.proyecto(id: proyecto.id)?.instrucciones == plantilla.instrucciones)
        #expect(reabierto.proyecto(id: proyecto.id)?.recetasProyecto.map(\.nombre) == plantilla.recetas.map(\.nombre))
    }

    @Test("Guardar como plantilla, reutilizarla, renombrarla y eliminarla")
    func plantillasPropiasPersistenYSeGestionan() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("proyectos.json")
        let almacen = AlmacenProyectos(repositorio: RepositorioProyectosLocal(archivo: archivo))
        let receta = RecetaProyecto(nombre: "Retrato base", modalidad: .imagen, indicacion: "Luz suave y fondo neutro.")
        let origen = try almacen.crear(
            nombre: "Serie de retratos",
            descripcion: "Pruebas de luz",
            color: .musgo,
            preferencias: PreferenciasProyecto(modelo: "modelo-a", harness: "directo", perfil: nil),
            instrucciones: "Conserva la luz entre variantes.",
            recetasProyecto: [receta]
        )

        let plantilla = try almacen.guardarComoPlantilla(origen.id, nombre: "Serie de retratos · plantilla")
        #expect(plantilla.origen == .propia)
        #expect(almacen.plantilla(id: plantilla.id)?.nombre == plantilla.nombre)
        #expect(almacen.plantilla(id: plantilla.id)?.instrucciones == origen.instrucciones)

        let segundo = try almacen.crearDesdePlantilla(plantilla, nombre: "Serie nueva")
        #expect(segundo.instrucciones == origen.instrucciones)
        #expect(segundo.preferencias == origen.preferencias)
        #expect(segundo.recetasProyecto.count == 1)
        #expect(segundo.recetasProyecto[0].id != receta.id)

        try almacen.renombrarPlantilla(plantilla.id, nombre: "Serie renombrada")
        #expect(almacen.plantilla(id: plantilla.id)?.nombre == "Serie renombrada")
        let reabierto = AlmacenProyectos(repositorio: RepositorioProyectosLocal(archivo: archivo))
        #expect(reabierto.plantilla(id: plantilla.id)?.nombre == "Serie renombrada")

        try almacen.borrarPlantilla(plantilla.id)
        #expect(almacen.plantilla(id: plantilla.id) == nil)
        #expect(throws: ErrorProyectoLocal.plantillaIntegradaInmutable) {
            try almacen.borrarPlantilla("integrada/imagen")
        }
    }

    @Test("Duplicar conserva preferencias, instrucciones, fuentes, resultados y chats")
    func duplicarProyectoConservaConfiguracion() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("proyectos.json")
        let almacen = AlmacenProyectos(repositorio: RepositorioProyectosLocal(archivo: archivo))
        let chatA = UUID()
        let chatB = UUID()
        let receta = RecetaProyecto(nombre: "Ficha base", modalidad: .imagen, indicacion: "Fondo neutro.")
        let origen = try almacen.crear(
            nombre: "Serie",
            descripcion: "Catálogo breve",
            color: .tinta,
            preferencias: PreferenciasProyecto(modelo: "modelo-a", harness: "omp", perfil: nil),
            instrucciones: "Mantén el encuadre.",
            recetasProyecto: [receta]
        )
        try almacen.asociarConversacion(chatA, a: origen.id)
        try almacen.asociarConversacion(chatB, a: origen.id)
        try almacen.asociarColeccion("col-a", a: origen.id)
        try almacen.asociarResultado("imagen/resultado-a", tipos: [.receta, .trabajo, .artefacto], a: origen.id)

        let chatNuevo = UUID()
        let copia = try almacen.duplicar(origen.id, mapaConversaciones: [chatA: chatNuevo])

        #expect(copia.nombre == "Serie · copia")
        #expect(!copia.archivado)
        #expect(copia.preferencias == origen.preferencias)
        #expect(copia.instrucciones == origen.instrucciones)
        #expect(copia.conversaciones.map(\.conversacionID) == [chatNuevo])
        #expect(copia.coleccionesDocumentos == ["col-a"])
        #expect(copia.recetas == ["imagen/resultado-a"])
        #expect(copia.trabajos == ["imagen/resultado-a"])
        #expect(copia.artefactos == ["imagen/resultado-a"])
        #expect(copia.recetasProyecto.map(\.id) != origen.recetasProyecto.map(\.id))
        #expect(almacen.proyecto(id: origen.id)?.conversaciones.count == 2)

        let otraCopia = try almacen.duplicar(origen.id)
        #expect(otraCopia.nombre == "Serie · copia 2")

        let reabierto = AlmacenProyectos(repositorio: RepositorioProyectosLocal(archivo: archivo))
        #expect(reabierto.proyecto(id: copia.id)?.conversaciones.map(\.conversacionID) == [chatNuevo])
    }

    @Test("Exportar e importar un proyecto con chats, sin secretos, y abrirlo en el Asistente")
    func proyectoPortableIdaYVuelta() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("proyectos.json")
        let almacen = AlmacenProyectos(repositorio: RepositorioProyectosLocal(archivo: archivo))
        let chatID = UUID()
        let receta = RecetaProyecto(nombre: "Resumen con citas", modalidad: .chat, indicacion: "Cita cada fuente.")
        let proyecto = try almacen.crear(
            nombre: "Investigación térmica",
            descripcion: "Curvas y notas de campo",
            color: .arcilla,
            preferencias: PreferenciasProyecto(modelo: "modelo-a", harness: "directo", perfil: nil),
            instrucciones: "Separa hechos de inferencias.",
            recetasProyecto: [receta]
        )
        try almacen.asociarConversacion(chatID, a: proyecto.id)
        try almacen.asociarColeccion("col-termica", a: proyecto.id)
        let conversacion = ConversacionVLM(
            id: chatID,
            titulo: "Curvas de disipación",
            modelo: "modelo-a",
            mensajes: [MensajeConversacionVLM(rol: .usuario, texto: "Resume la curva.")]
        )
        let datosHistorial = try ExportadorHistorialChatVLM.json(conversaciones: [conversacion])
        let historial = try ExportadorHistorialChatVLM.decodificar(datosHistorial)

        let datos = try almacen.exportar(proyecto.id, historial: historial)
        let texto = String(decoding: datos, as: UTF8.self)
        #expect(texto.contains("brida.proyecto"))
        #expect(!texto.contains("bookmark"))
        #expect(!texto.contains("\"ruta\""))

        let destino = AlmacenProyectos(
            repositorio: RepositorioProyectosLocal(archivo: carpeta.appendingPathComponent("destino.json")))
        let resultado = try destino.importar(datos)
        #expect(resultado.proyecto.nombre == "Investigación térmica")
        #expect(resultado.proyecto.instrucciones == "Separa hechos de inferencias.")
        #expect(resultado.proyecto.recetasProyecto.map(\.nombre) == ["Resumen con citas"])
        #expect(resultado.proyecto.coleccionesDocumentos == ["col-termica"])
        #expect(resultado.historial?.conversaciones.count == 1)

        let importadas = ExportadorHistorialChatVLM.conversacionesImportadas(
            desde: try #require(resultado.historial), carpetaID: nil)
        try destino.asociarConversacion(importadas[0].id, a: resultado.proyecto.id)
        try destino.abrirContexto(proyecto: resultado.proyecto.id, conversacion: importadas[0].id)
        #expect(destino.contextoAdjuntoParaChat(importadas[0].id)?.proyecto == "Investigación térmica")
        #expect(importadas[0].mensajes.map(\.texto) == ["Resume la curva."])

        let segunda = try destino.importar(datos)
        #expect(segunda.proyecto.nombre == "Investigación térmica 2")
    }

    @Test("Importar rechaza documentos ajenos o incompatibles sin tocar proyectos")
    func importarRechazaArchivosInvalidos() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("proyectos.json")
        let almacen = AlmacenProyectos(repositorio: RepositorioProyectosLocal(archivo: archivo))
        _ = try almacen.crear(nombre: "Existente")

        #expect(throws: ErrorProyectoLocal.archivoProyectoIncompatible) {
            try almacen.importar(Data("{}".utf8))
        }
        let proyecto = try almacen.crear(nombre: "Origen")
        let datos = try almacen.exportar(proyecto.id, historial: nil)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var documento = try decoder.decode(DocumentoProyectoPortable.self, from: datos)
        documento.tipo = "otro.formato"
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let ajeno = try encoder.encode(documento)
        #expect(throws: ErrorProyectoLocal.archivoProyectoIncompatible) {
            try almacen.importar(ajeno)
        }
        #expect(almacen.proyectos.count == 2)
        #expect(throws: ErrorProyectoLocal.instruccionesDemasiadoLargas) {
            try almacen.crear(nombre: "Largo", instrucciones: String(repeating: "a", count: 4001))
        }
        #expect(throws: ErrorProyectoLocal.recetaNombreVacio) {
            try almacen.agregarReceta(
                RecetaProyecto(nombre: " ", modalidad: .imagen, indicacion: "Sin nombre"), a: proyecto.id)
        }
    }

    @Test("Un archivo de proyectos de la versión 1 se lee con valores nuevos por defecto")
    func versionUnoSeLeeSinPlantillas() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("proyectos.json")
        let datos = """
        {
          "version_contrato": 1,
          "proyectos": [{
            "id": "55555555-5555-4555-8555-555555555501",
            "nombre": "Proyecto antiguo",
            "descripcion": "",
            "color": "grafito",
            "preferencias": {},
            "conversaciones": [],
            "coleccionesDocumentos": [],
            "recetas": [],
            "trabajos": [],
            "artefactos": [],
            "archivado": false,
            "creado": "2026-01-01T00:00:00Z",
            "actualizado": "2026-01-01T00:00:00Z"
          }]
        }
        """
        try Data(datos.utf8).write(to: archivo)

        let almacen = AlmacenProyectos(repositorio: RepositorioProyectosLocal(archivo: archivo))
        #expect(almacen.proyectos.count == 1)
        #expect(almacen.proyectos[0].instrucciones.isEmpty)
        #expect(almacen.proyectos[0].recetasProyecto.isEmpty)
        #expect(almacen.plantillasPropias.isEmpty)
        #expect(almacen.plantillas.count == CatalogoPlantillasProyecto.integradas.count)
    }

    @Test("El importado sin chats abre su primer chat en el Asistente")
    func importadoSinChatsAbreEnAsistente() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = AlmacenProyectos(
            repositorio: RepositorioProyectosLocal(archivo: carpeta.appendingPathComponent("proyectos.json")))
        let proyecto = try almacen.crear(nombre: "Recién importado", instrucciones: "Cita cada fuente.")
        let datos = try almacen.exportar(proyecto.id, historial: nil)

        let destino = AlmacenProyectos(
            repositorio: RepositorioProyectosLocal(archivo: carpeta.appendingPathComponent("destino.json")))
        let resultado = try destino.importar(datos)

        #expect(resultado.historial == nil)
        #expect(PlanAperturaProyecto.elegir(conversaciones: [], disponibles: []) == .crearChat)
        #expect(PlanAperturaProyecto.elegir(
            conversaciones: resultado.proyecto.conversaciones.map(\.conversacionID),
            disponibles: []) == .crearChat)
        let chat = UUID()
        #expect(PlanAperturaProyecto.elegir(conversaciones: [chat], disponibles: [chat]) == .abrirChat(chat))
    }

    @Test("Las instrucciones se preparan al abrir el primer chat sin pisar el mensaje")
    func instruccionesAlAbrirSinPisarMensaje() {
        #expect(MensajeConInstruccionesProyecto.preparar(instrucciones: "Cita fuentes.", mensajeActual: "") == "Cita fuentes.")
        #expect(MensajeConInstruccionesProyecto.preparar(instrucciones: "Cita fuentes.", mensajeActual: "  \n ") == "Cita fuentes.")
        #expect(MensajeConInstruccionesProyecto.preparar(instrucciones: "Cita fuentes.", mensajeActual: "Ya escribí esto") == nil)
        #expect(MensajeConInstruccionesProyecto.preparar(instrucciones: "   ", mensajeActual: "") == nil)

        var registro = RegistroInstruccionesProyecto()
        let proyecto = UUID()
        let primera = registro.reclamar(proyecto)
        let segunda = registro.reclamar(proyecto)
        let otro = registro.reclamar(UUID())
        #expect(primera)
        #expect(!segunda)
        #expect(otro)
    }

    @Test("Los textos nuevos no usan jerga y el motor se nombra como en el Asistente")
    func textosDeProyectoSinJerga() {
        for plantilla in CatalogoPlantillasProyecto.integradas {
            let textos = [plantilla.nombre, plantilla.detalle, plantilla.instrucciones]
                + plantilla.recetas.flatMap { [$0.nombre, $0.indicacion] }
            for texto in textos {
                #expect(!texto.lowercased().contains("harness"), "«harness» aparece en «\(texto)»")
                #expect(!texto.lowercased().contains("brief"), "«brief» aparece en «\(texto)»")
                #expect(texto.range(of: "\\bomp\\b", options: [.regularExpression, .caseInsensitive]) == nil,
                        "«omp» aparece en «\(texto)»")
            }
        }
        #expect(NombreMotorProyecto.titulo(HarnessChat.omp.rawValue) == "Con las herramientas de Brida")
        #expect(!NombreMotorProyecto.titulo("omp").contains("("))
        #expect(NombreMotorProyecto.titulo("omp") != "omp")
        #expect(NombreMotorProyecto.titulo("directo") == "Solo conversar")
        #expect(NombreMotorProyecto.titulo(nil) == "Sin preferencia")
        #expect(TituloPrimerChatProyecto.titulo(nombre: "Serie") == "Serie · primer chat")
    }

    @Test("La exportación no incluye la ruta ni el bookmark plantados")
    func exportacionSinRutasNiBookmarksPlantados() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = AlmacenProyectos(
            repositorio: RepositorioProyectosLocal(archivo: carpeta.appendingPathComponent("proyectos.json")))
        let rutaPrivada = "/volumen-simulado/privado/contrato-confidencial.png"
        let secreto = "bookmark-secreto-123"
        let imagen = ReferenciaImagenConversacionVLM(
            ruta: rutaPrivada, nombre: "contrato-confidencial.png", mime: "image/png",
            bookmark: Data(secreto.utf8))
        let conversacion = ConversacionVLM(
            titulo: "Con imagen privada", modelo: "modelo-a",
            mensajes: [MensajeConversacionVLM(rol: .usuario, texto: "Mira el archivo.", imagenes: [imagen])])
        let proyecto = try almacen.crear(nombre: "Privado")
        let historial = try ExportadorHistorialChatVLM.decodificar(
            try ExportadorHistorialChatVLM.json(conversaciones: [conversacion]))
        let datos = try almacen.exportar(proyecto.id, historial: historial)
        let texto = String(decoding: datos, as: UTF8.self)

        #expect(!texto.contains(rutaPrivada))
        #expect(!texto.contains(secreto))
        #expect(!texto.contains(Data(secreto.utf8).base64EncodedString()))
        #expect(!texto.lowercased().contains("bookmark"))
        #expect(texto.contains("contrato-confidencial.png"))
    }

    @Test("El perfil de la plantilla solo se conserva si es del modelo elegido")
    func perfilDePlantillaSoloSiCoincideConElModelo() {
        #expect(PerfilPreferidoProyecto.resolver(
            perfil: "modelo-a", modeloPreferido: "", modeloActivo: "modelo-a") == "modelo-a")
        #expect(PerfilPreferidoProyecto.resolver(
            perfil: "modelo-a", modeloPreferido: "modelo-b", modeloActivo: "modelo-a") == nil)
        #expect(PerfilPreferidoProyecto.resolver(
            perfil: "modelo-a", modeloPreferido: "modelo-a", modeloActivo: "modelo-b") == "modelo-a")
        #expect(PerfilPreferidoProyecto.resolver(
            perfil: nil, modeloPreferido: "modelo-a", modeloActivo: "modelo-a") == nil)
    }

    @Test("Si una copia falla a mitad, el duplicado borra las ya escritas")
    func duplicadoDeshaceCopiasParciales() {
        struct FallaAlGuardar: Error {}
        let originales = [
            ConversacionVLM(titulo: "Primera", modelo: "modelo-a"),
            ConversacionVLM(titulo: "Segunda", modelo: "modelo-a"),
        ]
        var escritas: [UUID] = []
        var borradas: [UUID] = []
        #expect(throws: FallaAlGuardar.self) {
            try CopiadorConversacionesProyecto.copiar(
                originales,
                guardar: { copia in
                    if escritas.count == 1 { throw FallaAlGuardar() }
                    escritas.append(copia.id)
                },
                borrar: { borradas.append($0) })
        }
        #expect(escritas.count == 1)
        #expect(borradas == escritas)
    }

    @Test("El almacén avisa con un error propio si el documento no cabe")
    func almacenAvisaDelLimite() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("proyectos.json")
        let almacen = AlmacenProyectos(
            repositorio: RepositorioProyectosLocal(archivo: archivo, maximoBytes: 700))

        #expect(throws: ErrorProyectoLocal.almacenDemasiadoGrande) {
            try almacen.crear(nombre: "Demasiado grande",
                              instrucciones: String(repeating: "a", count: 1000))
        }
        #expect(almacen.proyectos.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: archivo.path))
        #expect(almacen.mensajeError == ErrorProyectoLocal.almacenDemasiadoGrande.errorDescription)
    }

    @Test("Un proyecto sin enlaces no describe una lista vacía")
    func impactoSinEnlacesNoSeDescribeComoLista() {
        let vacio = ImpactoProyecto(conversaciones: 0, coleccionesDocumentos: 0,
                                    recetas: 0, trabajos: 0, artefactos: 0)
        #expect(vacio.resumenLegible == nil)

        let lleno = ImpactoProyecto(conversaciones: 2, coleccionesDocumentos: 1,
                                    recetas: 3, trabajos: 1, artefactos: 0)
        #expect(lleno.resumenLegible == "2 chats, 1 colección, 3 recetas, 1 trabajo")
    }

    @Test("Un chat creado desde el proyecto queda disponible sin reiniciar")
    func chatCreadoSeLeeSinReiniciar() async throws {
        let repositorio = RepositorioConversacionesMutable()
        let almacen = AlmacenChatVLM(transporte: TransporteContextoProyectoFalso(),
                                     repositorio: repositorio)
        await almacen.cargar()
        #expect(almacen.conversaciones.isEmpty)

        let nueva = ConversacionVLM(titulo: "Ensayo térmico · primer chat", modelo: "modelo-a")
        try repositorio.guardar(nueva)
        await almacen.cargar()
        #expect(almacen.conversaciones.isEmpty)

        await almacen.cargar(forzar: true)
        #expect(almacen.conversaciones.map(\.id) == [nueva.id])
    }

    @Test("El archivo escrito sigue en contrato 1 y un lector anterior ve los proyectos")
    func escrituraConservaElContratoUno() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("proyectos.json")
        let almacen = AlmacenProyectos(repositorio: RepositorioProyectosLocal(archivo: archivo))
        let plantilla = try #require(CatalogoPlantillasProyecto.plantilla(id: "integrada/documentos"))
        let proyecto = try almacen.crearDesdePlantilla(plantilla, nombre: "Con plantilla")
        _ = try almacen.guardarComoPlantilla(proyecto.id, nombre: "Propia")

        let datos = try Data(contentsOf: archivo)
        let texto = String(decoding: datos, as: UTF8.self)
        #expect(texto.contains("\"version_contrato\":1"))
        #expect(texto.contains("\"plantillas\""))

        let anterior = try LectorProyectosV1.decodificar(datos)
        #expect(anterior.versionContrato == 1)
        #expect(anterior.proyectos.map(\.id) == [proyecto.id])
        #expect(anterior.proyectos.first?.nombre == "Con plantilla")
        #expect(anterior.proyectos.first?.preferencias == plantilla.preferencias)
    }

    @Test("La primera escritura con campos nuevos deja una copia fechada intacta")
    func copiaPreviaAntesDeCamposNuevos() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("proyectos.json")
        let anterior = try documentoV1()
        try anterior.write(to: archivo)

        let almacen = AlmacenProyectos(repositorio: RepositorioProyectosLocal(archivo: archivo))
        try almacen.crear(nombre: "Primero", instrucciones: "Guía propia.")
        let copias = try copiasDeSeguridad(en: carpeta)
        #expect(copias.count == 1)
        let contenidoCopia = try copias.first.map { try Data(contentsOf: $0) }
        #expect(contenidoCopia == anterior)

        try almacen.crear(nombre: "Segundo", instrucciones: "Otra guía.")
        let despues = try copiasDeSeguridad(en: carpeta)
        #expect(despues.map(\.lastPathComponent) == copias.map(\.lastPathComponent))
        let contenidoDespues = try despues.first.map { try Data(contentsOf: $0) }
        #expect(contenidoDespues == anterior)

        let carpetaNueva = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpetaNueva) }
        let nueva = AlmacenProyectos(
            repositorio: RepositorioProyectosLocal(archivo: carpetaNueva.appendingPathComponent("proyectos.json")))
        try nueva.crear(nombre: "Sin historia previa")
        #expect(try copiasDeSeguridad(en: carpetaNueva).isEmpty)
    }

    @Test("La copia de sesión cubre también un archivo ya en contrato 2")
    func copiaDeSesionCubreElContratoDos() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("proyectos.json")
        var objeto = try #require(JSONSerialization.jsonObject(with: documentoV1()) as? [String: Any])
        objeto["version_contrato"] = 2
        objeto["plantillas"] = []
        let original = try JSONSerialization.data(withJSONObject: objeto, options: [.sortedKeys])
        try original.write(to: archivo)

        let primeraSesion = AlmacenProyectos(repositorio: RepositorioProyectosLocal(
            archivo: archivo, versionApp: "1.0 (1)", sesion: "sesion-a"))
        try primeraSesion.crear(nombre: "Segundo")
        let primera = try copiasDeSesion(en: carpeta)
        #expect(primera.count == 1)
        let contenidoPrimera = try primera.first.map { try Data(contentsOf: $0) }
        #expect(contenidoPrimera == original)

        try primeraSesion.crear(nombre: "Tercero")
        let mismaSesion = try copiasDeSesion(en: carpeta)
        #expect(mismaSesion.count == 1)

        let segundaSesion = AlmacenProyectos(repositorio: RepositorioProyectosLocal(
            archivo: archivo, versionApp: "1.0 (1)", sesion: "sesion-b"))
        try segundaSesion.crear(nombre: "Cuarto")
        let dosSesiones = try copiasDeSesion(en: carpeta)
        #expect(dosSesiones.count == 2)

        let versionNueva = AlmacenProyectos(repositorio: RepositorioProyectosLocal(
            archivo: archivo, versionApp: "1.1 (2)", sesion: "sesion-b"))
        try versionNueva.crear(nombre: "Quinto")
        let dosVersiones = try copiasDeSesion(en: carpeta)
        #expect(dosVersiones.count == 3)
    }

    @Test("Con el reloj atrasado, la copia de sesión recién hecha no se borra al podar")
    func copiaDeSesionConElRelojAtrasado() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("proyectos.json")
        try documentoV1().write(to: archivo)
        for dia in 1...5 {
            try Data("futura".utf8).write(to: carpeta.appendingPathComponent("proyectos.json.sesion-2999010\(dia)-000000"))
        }
        for indice in 1...12 {
            let anterior = try Data(contentsOf: archivo)
            try AlmacenProyectos(repositorio: RepositorioProyectosLocal(
                archivo: archivo, versionApp: "1.0 (1)", sesion: "sesion-\(indice)")).crear(nombre: "Proyecto \(indice)")
            let copias = try copiasDeSesion(en: carpeta)
            #expect(copias.count == 5)
            #expect(try copias.contains { try Data(contentsOf: $0) == anterior }, "falta la copia de la sesión \(indice)")
        }
    }

    @Test("Las copias de sesión se limitan a cinco y la de migración no se borra")
    func copiasDeSesionConRetencionAcotada() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("proyectos.json")
        let original = try documentoV1()
        try original.write(to: archivo)

        var creadas: [String] = []
        for indice in 1...7 {
            let almacen = AlmacenProyectos(repositorio: RepositorioProyectosLocal(
                archivo: archivo, versionApp: "1.0 (1)", sesion: "sesion-\(indice)"))
            try almacen.crear(nombre: "Proyecto \(indice)")
            let copias = try copiasDeSesion(en: carpeta)
            creadas.append(try #require(copias.last).lastPathComponent)
        }

        let migracion = try copiasDeSeguridad(en: carpeta)
        #expect(migracion.count == 1)
        let contenidoMigracion = try migracion.first.map { try Data(contentsOf: $0) }
        #expect(contenidoMigracion == original)

        let sesiones = try copiasDeSesion(en: carpeta)
        #expect(sesiones.map(\.lastPathComponent) == Array(creadas.suffix(5)),
                "quedan \(sesiones.map(\.lastPathComponent)) y se crearon \(creadas)")
    }

    @Test("Un archivo del contrato 2 escrito por una versión anterior se sigue leyendo")
    func contratoDosSeSigueLeyendo() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("proyectos.json")
        let almacen = AlmacenProyectos(repositorio: RepositorioProyectosLocal(archivo: archivo))
        let proyecto = try almacen.crear(nombre: "Con plantilla propia", instrucciones: "Cita fuentes.")
        _ = try almacen.guardarComoPlantilla(proyecto.id, nombre: "Plantilla previa")

        var objeto = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: archivo)) as? [String: Any])
        objeto["version_contrato"] = 2
        try JSONSerialization.data(withJSONObject: objeto).write(to: archivo)

        let reabierto = AlmacenProyectos(repositorio: RepositorioProyectosLocal(archivo: archivo))
        #expect(reabierto.proyectos.map(\.id) == [proyecto.id])
        #expect(reabierto.proyectos.first?.instrucciones == "Cita fuentes.")
        #expect(reabierto.plantillasPropias.count == 1)
    }

    @Test("Duplicar deja las copias visibles sin reiniciar")
    @MainActor
    func duplicadoConDiscoDejaLasCopiasVisibles() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let repositorio = DirectorioConversacionesVLM(
            directorio: carpeta.appendingPathComponent("conversaciones", isDirectory: true))
        let original = ConversacionVLM(
            titulo: "Ensayo térmico", modelo: "modelo-a",
            mensajes: [MensajeConversacionVLM(rol: .usuario, texto: "Mide el banco.")])
        try repositorio.guardar(original)

        let defaults = preferenciasDePrueba()
        let indexador = IndexadorSpotlightBrida(publicador: PublicadorSpotlightDoble(),
                                                defaults: defaults,
                                                permiteIndexarChats: { false })
        let chat = AlmacenChatVLM(transporte: TransporteContextoProyectoFalso(),
                                  repositorio: repositorio,
                                  indexadorSpotlight: indexador)
        await chat.cargar()
        #expect(chat.conversaciones.map(\.id) == [original.id])

        let mapa = try CopiadorConversacionesProyecto.copiar(
            [original],
            guardar: { try repositorio.guardar($0) },
            borrar: { _ = try? repositorio.borrar(id: $0) })
        #expect(mapa.count == 1)

        await chat.cargar()
        #expect(chat.conversaciones.map(\.id) == [original.id])

        await RefrescoHistoricoDuplicadoProyecto.recargar(chat, copias: mapa.count)
        let copia = try #require(mapa.values.first)
        #expect(Set(chat.conversaciones.map(\.id)) == Set([original.id, copia]))
        #expect(chat.conversaciones.first { $0.id == copia }?.titulo == "Ensayo térmico (copia)")
    }

    @Test("Duplicar cuenta los chats del disco aunque el historial no esté cargado")
    @MainActor
    func duplicadoCuentaLosChatsDelDisco() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let repositorio = DirectorioConversacionesVLM(directorio: carpeta)
        let original = ConversacionVLM(titulo: "Del proyecto", modelo: "modelo-a",
                                       mensajes: [MensajeConversacionVLM(rol: .usuario, texto: "Hola")])
        let ajeno = ConversacionVLM(titulo: "De otro proyecto", modelo: "modelo-a")
        try repositorio.guardar(original)
        try repositorio.guardar(ajeno)

        let defaults = preferenciasDePrueba()
        let chat = AlmacenChatVLM(
            transporte: TransporteContextoProyectoFalso(),
            repositorio: repositorio,
            indexadorSpotlight: IndexadorSpotlightBrida(publicador: PublicadorSpotlightDoble(),
                                                        defaults: defaults,
                                                        permiteIndexarChats: { false }))
        #expect(chat.conversaciones.isEmpty)

        let proyecto = ProyectoLocal(
            nombre: "Con un chat",
            conversaciones: [AsociacionConversacionProyecto(conversacionID: original.id)])
        let disponibles = await ChatsDuplicadoProyecto.cargarYFiltrar(proyecto, chat: chat)
        #expect(disponibles.map(\.id) == [original.id])
        #expect(ChatsDuplicadoProyecto.disponibles(ProyectoLocal(nombre: "Sin chats"), en: chat).isEmpty)
    }

    @Test("Duplicar con un turno en curso no pierde el turno y la copia aparece al terminar")
    @MainActor
    func duplicadoConTurnoEnCursoNoPierdeElTurno() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let repositorio = DirectorioConversacionesVLM(
            directorio: carpeta.appendingPathComponent("conversaciones", isDirectory: true))
        let original = ConversacionVLM(titulo: "En curso", modelo: "modelo-a")
        try repositorio.guardar(original)

        let defaults = preferenciasDePrueba()
        let transporte = TransporteTurnoControlado()
        let chat = AlmacenChatVLM(
            transporte: transporte,
            repositorio: repositorio,
            indexadorSpotlight: IndexadorSpotlightBrida(publicador: PublicadorSpotlightDoble(),
                                                        defaults: defaults,
                                                        permiteIndexarChats: { false }))
        await chat.cargar()
        chat.abrir(original.id, mantenerModeloActivo: true)
        chat.modelo = "modelo-a"
        chat.texto = "Mide el banco."

        let turno = Task { await chat.enviar() }
        #expect(await esperarConPlazo(cada: .milliseconds(5)) { chat.estado == .enviando })

        let mapa = try CopiadorConversacionesProyecto.copiar(
            [original],
            guardar: { try repositorio.guardar($0) },
            borrar: { _ = try? repositorio.borrar(id: $0) })
        await RefrescoHistoricoDuplicadoProyecto.recargar(chat, copias: mapa.count)

        // Con el turno en curso no se reemplaza nada: la copia espera al final.
        #expect(chat.estado == .enviando)
        #expect(chat.conversaciones.map(\.id) == [original.id])

        transporte.terminar(texto: "La curva se estabiliza en 58 °C.")
        await turno.value

        let copia = try #require(mapa.values.first)
        #expect(Set(chat.conversaciones.map(\.id)) == Set([original.id, copia]))
        let enDisco = try repositorio.cargar()
        #expect(enDisco.count == 2)
        let guardada = try #require(enDisco.first { $0.id == original.id })
        #expect(guardada.mensajes.contains { $0.rol == .modelo && $0.texto.contains("58 °C") })
    }

    @Test("Cargar sigue publicando el historial en Spotlight")
    @MainActor
    func cargarPublicaElHistorialEnSpotlight() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let repositorio = DirectorioConversacionesVLM(directorio: carpeta)
        let conversacion = ConversacionVLM(
            titulo: "Con historial", modelo: "modelo-a",
            mensajes: [MensajeConversacionVLM(rol: .usuario, texto: "Hola")])
        try repositorio.guardar(conversacion)

        let publicador = PublicadorSpotlightDoble()
        let defaults = preferenciasDePrueba()
        let indexador = IndexadorSpotlightBrida(publicador: publicador, defaults: defaults,
                                                permiteIndexarChats: { true })
        let chat = AlmacenChatVLM(transporte: TransporteContextoProyectoFalso(),
                                  repositorio: repositorio,
                                  indexadorSpotlight: indexador)
        await chat.cargar()
        #expect(await esperarConPlazo {
            publicador.indexados.contains {
                $0.identificador == ElementoSpotlightBrida.identificadorChat(conversacion.id)
            }
        })
    }

    @MainActor
    private func preferenciasDePrueba() -> UserDefaults {
        DefaultsDePrueba.nuevo()
    }

    private func documentoV1() throws -> Data {
        Data("""
        {
          "version_contrato": 1,
          "proyectos": [{
            "id": "55555555-5555-4555-8555-555555555501",
            "nombre": "Proyecto antiguo",
            "descripcion": "",
            "color": "grafito",
            "preferencias": {},
            "conversaciones": [],
            "coleccionesDocumentos": [],
            "recetas": [],
            "trabajos": [],
            "artefactos": [],
            "archivado": false,
            "creado": "2026-01-01T00:00:00Z",
            "actualizado": "2026-01-01T00:00:00Z"
          }]
        }
        """.utf8)
    }

    private func copiasDeSeguridad(en carpeta: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: carpeta, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("proyectos.json.bak-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func copiasDeSesion(en carpeta: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: carpeta, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".sesion-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func carpetaTemporal() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brida-proyectos-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private struct RepositorioConversacionesTemporal: RepositorioConversacionesVLM {
    let conversaciones: [ConversacionVLM]

    init(conversaciones: [ConversacionVLM] = []) {
        self.conversaciones = conversaciones
    }

    var directorioBusquedaSemantica: URL? { nil }
    func cargar() throws -> [ConversacionVLM] { conversaciones }
    func guardar(_ conversacion: ConversacionVLM) throws {}
    func borrar(id: UUID) throws {}
    func cargarCarpetas() throws -> [CarpetaConversacionesVLM] { [] }
    func guardarCarpetas(_ carpetas: [CarpetaConversacionesVLM]) throws {}
}

private struct TransporteContextoProyectoFalso: TransporteChat {
    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func detener() async {}
}

private final class RepositorioConversacionesMutable: RepositorioConversacionesVLM, @unchecked Sendable {
    private var lista: [ConversacionVLM] = []
    private var carpetas: [CarpetaConversacionesVLM] = []

    func cargar() throws -> [ConversacionVLM] { lista }
    func guardar(_ conversacion: ConversacionVLM) throws {
        lista.removeAll { $0.id == conversacion.id }
        lista.append(conversacion)
    }
    func borrar(id: UUID) throws { lista.removeAll { $0.id == id } }
    func cargarCarpetas() throws -> [CarpetaConversacionesVLM] { carpetas }
    func guardarCarpetas(_ carpetas: [CarpetaConversacionesVLM]) throws { self.carpetas = carpetas }
}

/// Forma exacta del documento que leía la app antes: contrato 1 y
/// `ProyectoLocal` sin `instrucciones` ni `recetasProyecto`. El `Decodable`
/// sintetizado ignora las claves desconocidas, igual que el lector anterior.
private enum LectorProyectosV1 {
    struct Documento: Decodable {
        let versionContrato: Int
        let proyectos: [Proyecto]

        enum CodingKeys: String, CodingKey {
            case versionContrato = "version_contrato"
            case proyectos
        }
    }

    struct Proyecto: Decodable {
        let id: UUID
        let nombre: String
        let descripcion: String
        let color: ColorProyecto
        let preferencias: PreferenciasProyecto
        let conversaciones: [AsociacionConversacionProyecto]
        let coleccionesDocumentos: [String]
        let recetas: [String]
        let trabajos: [String]
        let artefactos: [String]
        let archivado: Bool
        let creado: Date
        let actualizado: Date
    }

    static func decodificar(_ datos: Data) throws -> Documento {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let documento = try decoder.decode(Documento.self, from: datos)
        guard documento.versionContrato == 1,
              documento.proyectos.count <= 250,
              Set(documento.proyectos.map(\.id)).count == documento.proyectos.count else {
            throw ErrorProyectoLocal.archivoIncompatible
        }
        return documento
    }
}

/// Transporte con un turno que no termina hasta que la prueba lo cierra, para
/// comprobar qué pasa si el refresco forzado llega con el chat respondiendo.
private final class TransporteTurnoControlado: TransporteChat, @unchecked Sendable {
    private var continuacion: AsyncThrowingStream<EventoChatVLM, Error>.Continuation?

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        AsyncThrowingStream { continuacion in
            self.continuacion = continuacion
        }
    }

    func detener() async {
        continuacion?.finish()
    }

    func terminar(texto: String) {
        continuacion?.yield(.texto(texto))
        continuacion?.yield(.fin(FinRespuestaChatVLM(texto: texto, razonamiento: nil,
                                                     truncado: false, modelo: "modelo-a")))
        continuacion?.finish()
    }
}

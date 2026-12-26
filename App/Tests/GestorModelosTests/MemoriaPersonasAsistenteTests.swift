//
//  MemoriaPersonasAsistenteTests.swift — pruebas de comportamiento
//
//  Cubre: persistencia en la biblioteca (y su rechazo sin volumen), validación, edición y
//  borrado con origen, composición del mensaje de sistema (persona y memoria solo si el
//  chat la activa), y copia de seguridad (exportar, verificar, restaurar por sección y
//  compatibilidad con copias anteriores).
//

import Foundation
@testable import GestorModelos
@testable import GestorModelosCore
import Testing

/// Detector falso: no reporta ningún volumen.
struct DetectorVacio: DetectorVolumenes {
    func montados() -> [VolumenMontado] { [] }
}

/// Transporte falso: guarda la última solicitud que recibe y responde con un texto fijo.
private final class TransporteMemoria: TransporteChat, @unchecked Sendable {
    private let candado = NSLock()
    private var guardada: SolicitudChatVLM?

    var ultima: SolicitudChatVLM? { candado.withLock { guardada } }

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        candado.withLock { guardada = solicitud }
        return AsyncThrowingStream { continuacion in
            continuacion.yield(.texto("Listo."))
            continuacion.yield(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil,
                                                        truncado: false, modelo: "modelo-a")))
            continuacion.finish()
        }
    }

    func detener() async {}
}

@MainActor
@Suite("Memoria y personas del Asistente", .estadoDePruebaPropio)
struct MemoriaPersonasAsistenteTests {

    /// Directorio temporal propio de cada prueba. Nunca apunta a la biblioteca real.
    private func directorioTemporal() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("memoria-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func almacen(en directorio: URL) -> AlmacenMemoriaPersonas {
        AlmacenMemoriaPersonas(repositorio: DirectorioMemoriaPersonasAsistente(directorio: directorio))
    }

    private func origen(titulo: String = "Chat de prueba") -> OrigenHechoAsistente {
        OrigenHechoAsistente(conversacionID: UUID(), mensajeID: UUID(), conversacionTitulo: titulo, fecha: .now)
    }

    // MARK: - Persistencia y rechazo sin volumen

    @Test("Un dato recordado sobrevive a un reinicio y conserva su origen")
    func persistenciaConOrigen() throws {
        let dir = try directorioTemporal()
        let primero = almacen(en: dir)
        #expect(primero.recordar("Vivo en Valencia", origen: origen(titulo: "Viaje")))

        let despues = almacen(en: dir)
        let hecho = try #require(despues.hechos.first)
        #expect(hecho.texto == "Vivo en Valencia")
        #expect(hecho.origen?.conversacionTitulo == "Viaje")
        #expect(hecho.origen?.mensajeID != nil)
    }

    @Test("Sin volumen NVMe válido no hay carpeta de datos y nunca se usa el disco interno")
    func sinVolumenNoCreaNada() throws {
        // El directorio temporal está en el disco del sistema: no es un volumen NVMe válido.
        let interno = try directorioTemporal()
        #expect(RaizNVMeMemoria.resolver(entorno: [:], home: interno, detector: DetectorVacio()) == nil)
        #expect(RaizNVMeMemoria.resolver(entorno: [:], home: interno, detector: DetectorVacio()) == nil)

        let sinVolumen = AlmacenMemoriaPersonas(repositorio: nil)
        #expect(!sinVolumen.disponible)
        #expect(!sinVolumen.recordar("Dato", origen: nil))
        #expect(sinVolumen.error == ErrorMemoriaPersonasAsistente.volumenNoMontado.mensaje)
        #expect(sinVolumen.hechos.isEmpty)
    }

    @Test("En pruebas el almacén compartido resuelve una carpeta temporal, nunca la de producción")
    func almacenCompartidoAisladoEnPruebas() throws {
        let destino = try #require(DirectorioMemoriaPersonasAsistente.porOmision()?.directorio)
        let temporal = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        #expect(destino.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(temporal))
        #expect(!destino.path.hasPrefix("/Volumes/"))
        #expect(AlmacenMemoriaPersonas.compartido.disponible)
    }

    @Test("La carpeta de estado sale de raices.json y no existe si la clave no apunta a un directorio")
    func estadoDesdeRaicesJson() throws {
        let raiz = try directorioTemporal()
        let estado = raiz.appendingPathComponent("estado", isDirectory: true)
        try FileManager.default.createDirectory(at: estado, withIntermediateDirectories: true)
        let config = raiz.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let entorno = ["BRIDA_CONFIG_DIR": config.path]
        let raices = config.appendingPathComponent("raices.json")

        try JSONSerialization.data(withJSONObject: ["estado": estado.path]).write(to: raices)
        #expect(RaizEstadoMemoria.resolver(entorno: entorno, home: raiz)?.path == estado.standardizedFileURL.path)

        try JSONSerialization.data(withJSONObject: ["estado": raiz.appendingPathComponent("no-existe").path])
            .write(to: raices)
        #expect(RaizEstadoMemoria.resolver(entorno: entorno, home: raiz) == nil)

        // Un Mac recién instalado no declara nada: vale la carpeta de estado que ya usa el resto de Brida.
        try FileManager.default.removeItem(at: raices)
        #expect(RaizEstadoMemoria.resolver(entorno: entorno, home: raiz) == nil)
        let deSiempre = raiz.appendingPathComponent(".local/state/modelos-motores", isDirectory: true)
        try FileManager.default.createDirectory(at: deSiempre, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: deSiempre.appendingPathComponent("vigilante.json"))
        #expect(RaizEstadoMemoria.resolver(entorno: entorno, home: raiz)?.path == deSiempre.path)
        // En un proceso de pruebas nunca hay origen NVMe, con o sin raices.json.
        #expect(DirectorioMemoriaPersonasAsistente.legadoNVMe() == nil)
    }

    @Test("La migración desde el NVMe copia solo sin datos previos y deja el original intacto")
    func migracionNoDestructiva() throws {
        let antiguoDir = try directorioTemporal()
        let vacioDir = try directorioTemporal()
        let conDatosDir = try directorioTemporal()
        #expect(almacen(en: antiguoDir).recordar("Dato antiguo", origen: nil))
        #expect(almacen(en: conDatosDir).recordar("Dato nuevo", origen: nil))
        let antiguo = DirectorioMemoriaPersonasAsistente(directorio: antiguoDir)
        let original = try Data(contentsOf: antiguoDir.appendingPathComponent(DirectorioMemoriaPersonasAsistente.nombreArchivo))

        // Destino sin archivo: copia y el original queda byte a byte igual.
        let copiado = try DirectorioMemoriaPersonasAsistente(directorio: vacioDir).migrarDesde(antiguo)
        #expect(copiado)
        #expect(almacen(en: vacioDir).hechos.map(\.texto) == ["Dato antiguo"])
        let tras = try Data(contentsOf: antiguoDir.appendingPathComponent(DirectorioMemoriaPersonasAsistente.nombreArchivo))
        #expect(tras == original)

        // Destino con datos: no sobrescribe y no toca nada.
        let noCopiado = try DirectorioMemoriaPersonasAsistente(directorio: conDatosDir).migrarDesde(antiguo)
        #expect(!noCopiado)
        #expect(almacen(en: conDatosDir).hechos.map(\.texto) == ["Dato nuevo"])

        // El almacén aplica la migración al crearse, sin fallar la carga.
        let vivo = AlmacenMemoriaPersonas(repositorio: DirectorioMemoriaPersonasAsistente(
            directorio: try directorioTemporal()), legado: antiguo)
        #expect(vivo.error == nil)
        #expect(vivo.hechos.map(\.texto) == ["Dato antiguo"])
    }

    @Test("Un proceso de pruebas que escribe fuera de su temporal falla cerrado y no crea nada")
    func escrituraFueraDeLaTemporalFallaCerrado() throws {
        let fuera = DirectorioMemoriaPersonasAsistente(
            directorio: URL(fileURLWithPath: "/Volumes/memoria-fuera-\(UUID().uuidString)/AI/brida-asistente",
                            isDirectory: true))
        do {
            try fuera.guardar(DocumentoMemoriaPersonasAsistente())
            Issue.record("Debía fallar: la escritura salió de la carpeta temporal de la prueba")
        } catch let error as ErrorMemoriaPersonasAsistente {
            #expect(error == .fueraDePruebas)
        }
    }

    @Test("La persona y la memoria llegan a la solicitud solo si el chat activa la memoria")
    func personaYMemoriaLleganALaSolicitud() async throws {
        let dir = try directorioTemporal()
        let memoria = almacen(en: dir)
        #expect(memoria.recordar("Vivo en Valencia", origen: nil))
        #expect(memoria.guardarPersona(id: nil, nombre: "Traductora", instrucciones: "Traduce al inglés.", modelo: nil))
        let persona = try #require(memoria.personas.first)
        let chats = DirectorioConversacionesVLM(directorio: dir.appendingPathComponent("chats", isDirectory: true))
        let c1 = ConversacionVLM(titulo: "Chat", modelo: "modelo-a", harness: HarnessChat.omp.rawValue)
        try chats.guardar(c1)

        let transporte = TransporteMemoria()
        let chat = AlmacenChatVLM(
            repositorio: chats,
            harnessesAptos: [.omp],
            transporteHarness: transporte,
            modelosHarness: ["modelo-a"],
            repositorioBiblioteca: DirectorioBibliotecaChatVLM(
                directorio: dir.appendingPathComponent("biblioteca", isDirectory: true)),
            memoriaPersonas: memoria
        )
        await chat.cargar()
        await chat.elegirHarness(.omp)
        chat.abrir(c1.id)
        #expect(chat.aplicarPersona(persona.id, modelosDisponibles: ["modelo-a"]))

        // Sin memoria activa: entra la persona y la memoria no.
        chat.texto = "Hola"
        await chat.enviar()
        let sinMemoria = try #require(transporte.ultima)
        #expect(sinMemoria.sistema.contains("Traduce al inglés.") == true)
        #expect(sinMemoria.sistema.contains("Vivo en Valencia") == false)

        // Con memoria activa: entran ambas.
        chat.actualizarMemoriaActiva(true)
        chat.texto = "Otra pregunta"
        await chat.enviar()
        let conMemoria = try #require(transporte.ultima)
        #expect(conMemoria.sistema.contains("Traduce al inglés.") == true)
        #expect(conMemoria.sistema.contains("Vivo en Valencia") == true)
    }

    // MARK: - Validación

    @Test("Un dato vacío, demasiado largo o con caracteres de control se rechaza")
    func validacionDeDatos() throws {
        let dir = try directorioTemporal()
        let store = almacen(en: dir)
        #expect(!store.recordar("   ", origen: nil))
        #expect(!store.recordar(String(repeating: "a", count: HechoAsistente.limiteCaracteres + 1), origen: nil))
        #expect(!store.recordar("uno\u{0007}dos", origen: nil))
        #expect(store.recordar(String(repeating: "a", count: HechoAsistente.limiteCaracteres), origen: nil))
        #expect(store.hechos.count == 1)
    }

    @Test("Dos personas no pueden llamarse igual sin distinguir mayúsculas")
    func personaDuplicada() throws {
        let dir = try directorioTemporal()
        let store = almacen(en: dir)
        #expect(store.guardarPersona(id: nil, nombre: "Traductora", instrucciones: "Traduce.", modelo: nil))
        #expect(!store.guardarPersona(id: nil, nombre: "traductora", instrucciones: "Otra.", modelo: nil))
        #expect(store.error == ErrorMemoriaPersonasAsistente.personaDuplicada.mensaje)
        #expect(store.personas.count == 1)
    }

    // MARK: - Editar y borrar

    @Test("Editar cambia el texto y marca la fecha; borrar un dato no toca las personas")
    func editarYBorrar() throws {
        let dir = try directorioTemporal()
        let store = almacen(en: dir)
        #expect(store.recordar("Prefiero el español", origen: nil))
        #expect(store.guardarPersona(id: nil, nombre: "Revisor", instrucciones: "Revisa.", modelo: nil))
        let id = try #require(store.hechos.first?.id)

        #expect(store.editarHecho(id, texto: "Prefiero el inglés", alAbrir: "Prefiero el español"))
        #expect(store.hechos.first?.texto == "Prefiero el inglés")
        #expect(store.hechos.first?.editado != nil)

        #expect(store.borrarHecho(id))
        #expect(store.hechos.isEmpty)
        #expect(store.personas.count == 1)

        let despues = almacen(en: dir)
        #expect(despues.hechos.isEmpty)
        #expect(despues.personas.count == 1)
    }

    @Test("Borrar toda la memoria deja las personas")
    func borrarTodaLaMemoria() throws {
        let dir = try directorioTemporal()
        let store = almacen(en: dir)
        #expect(store.recordar("Uno", origen: nil))
        #expect(store.recordar("Dos", origen: origen()))
        #expect(store.guardarPersona(id: nil, nombre: "Ayudante", instrucciones: "", modelo: "modelo-x"))
        #expect(store.borrarMemoria())
        #expect(store.hechos.isEmpty)
        #expect(almacen(en: dir).personas.first?.modelo == "modelo-x")
    }

    // MARK: - Composición del mensaje de sistema

    @Test("La persona y la memoria solo llegan al sistema si el chat activa la memoria")
    func composicionSoloConMemoriaActiva() throws {
        let persona = PersonaAsistente(nombre: "Editora", instrucciones: "Sé breve.")
        let hechos = [HechoAsistente(texto: "Trabajo de noche")]
        let sinMemoria = ComponerSistemaAsistente.componer(
            instrucciones: "Responde en español.", persona: persona, hechos: hechos, memoriaActiva: false)
        #expect(sinMemoria == "Sé breve.\n\nResponde en español.")
        #expect(!sinMemoria.contains("Trabajo de noche"))

        let conMemoria = ComponerSistemaAsistente.componer(
            instrucciones: "Responde en español.", persona: persona, hechos: hechos, memoriaActiva: true)
        #expect(conMemoria.hasPrefix("Sé breve."))
        #expect(conMemoria.contains("- Trabajo de noche"))
    }

    @Test("La composición respeta el límite total y sin persona ni memoria devuelve las instrucciones")
    func composicionLimitada() {
        let muchos = (0..<200).map { HechoAsistente(texto: "Dato número \($0) con texto de relleno") }
        let compuesto = ComponerSistemaAsistente.componer(
            instrucciones: "", persona: nil, hechos: muchos, memoriaActiva: true)
        #expect(compuesto.count <= ComponerSistemaAsistente.limiteTotal)
        #expect(compuesto.hasPrefix(ComponerSistemaAsistente.encabezadoMemoria))

        #expect(ComponerSistemaAsistente.componer(instrucciones: "Hola", persona: nil,
                                                  hechos: muchos, memoriaActiva: false) == "Hola")
    }

    // MARK: - Persona y modelo por chat

    @Test("La persona aplicada fija su modelo en el chat y lo recupera al reabrirlo, también tras reiniciar")
    func personaFijaModeloEnElChat() async throws {
        let dir = try directorioTemporal()
        let memoria = almacen(en: dir)
        #expect(memoria.guardarPersona(id: nil, nombre: "Traductora", instrucciones: "Traduce.", modelo: "modelo-b"))
        let persona = try #require(memoria.personas.first)
        let chats = DirectorioConversacionesVLM(directorio: dir.appendingPathComponent("chats", isDirectory: true))
        let c1 = ConversacionVLM(titulo: "Uno", modelo: "modelo-a")
        let c2 = ConversacionVLM(titulo: "Dos", modelo: "modelo-a")
        try chats.guardar(c1)
        try chats.guardar(c2)

        let chat = AlmacenChatVLM(repositorio: chats, memoriaPersonas: memoria)
        await chat.cargar()
        chat.abrir(c1.id)
        #expect(chat.aplicarPersona(persona.id, modelosDisponibles: ["modelo-a", "modelo-b"]))
        chat.abrir(c2.id)
        chat.abrir(c1.id)
        #expect(chat.modelo == "modelo-b")

        // Simula reiniciar la app: un almacén nuevo sobre los mismos datos en disco.
        let reiniciado = AlmacenChatVLM(repositorio: chats, memoriaPersonas: memoria)
        await reiniciado.cargar()
        reiniciado.abrir(c1.id)
        #expect(reiniciado.modelo == "modelo-b")
        #expect(reiniciado.conversacionActiva?.personaID == persona.id)
    }

    @Test("Aplicar una persona a un chat no cambia el modelo ni la persona de los demás chats")
    func personaAisladaPorChat() async throws {
        let dir = try directorioTemporal()
        let memoria = almacen(en: dir)
        #expect(memoria.guardarPersona(id: nil, nombre: "Revisora", instrucciones: "Revisa.", modelo: "modelo-b"))
        let persona = try #require(memoria.personas.first)
        let chats = DirectorioConversacionesVLM(directorio: dir.appendingPathComponent("chats", isDirectory: true))
        let c1 = ConversacionVLM(titulo: "Con persona", modelo: "modelo-a")
        let c2 = ConversacionVLM(titulo: "Sin persona", modelo: "modelo-a")
        try chats.guardar(c1)
        try chats.guardar(c2)

        let chat = AlmacenChatVLM(repositorio: chats, memoriaPersonas: memoria)
        await chat.cargar()
        chat.abrir(c1.id)
        #expect(chat.aplicarPersona(persona.id, modelosDisponibles: ["modelo-a", "modelo-b"]))

        chat.abrir(c2.id)
        #expect(chat.conversacionActiva?.personaID == nil)
        #expect(chat.conversacionActiva?.modelo == "modelo-a")
        #expect(chat.modelo == "modelo-a")

        let reiniciado = AlmacenChatVLM(repositorio: chats, memoriaPersonas: memoria)
        await reiniciado.cargar()
        reiniciado.abrir(c2.id)
        #expect(reiniciado.conversacionActiva?.personaID == nil)
        #expect(reiniciado.modelo == "modelo-a")
    }

    // MARK: - Copia de seguridad

    @Test("Una copia con memoria y personas pasa la verificación y se restaura por sección")
    func copiaIdaYVuelta() throws {
        let hecho = HechoAsistente(texto: "Tengo un perro", origen: origen())
        let persona = PersonaAsistente(nombre: "Guía", instrucciones: "Explica paso a paso.", modelo: "mi-modelo")
        let documento = try copia(memoria: [hecho], personas: [persona])

        #expect(esValida(ExportadorBrida.verificarIntegridad(documento)))
        let datos = try #require(documento.codificado())
        guard case .success(let leido) = ExportadorBrida.importar(datos) else {
            Issue.record("La copia con memoria no se pudo importar")
            return
        }
        #expect(esValida(ExportadorBrida.verificarIntegridad(leido)))
        // Las fechas pasan por el códec canónico (segundos desde 1970): se comparan los datos, no el instante exacto.
        #expect(leido.memoriaAsistente?.map(\.texto) == [hecho.texto])
        #expect(leido.memoriaAsistente?.first?.origen?.conversacionID == hecho.origen?.conversacionID)
        #expect(leido.personasAsistente?.map(\.nombre) == [persona.nombre])
        #expect(leido.personasAsistente?.first?.modelo == "mi-modelo")
    }

    @Test("Un documento anterior, sin estas secciones, sigue verificando")
    func copiaAnteriorSigueValida() throws {
        let anterior = try copia(memoria: nil, personas: nil)
        #expect(anterior.memoriaAsistente == nil)
        #expect(esValida(ExportadorBrida.verificarIntegridad(anterior)))
        #expect(try !ExportadorBrida.calcularIntegridad(de: anterior).secciones.contains { $0.seccion == "memoria_asistente" })
    }

    @Test("Restaurar en fusión conserva lo local y omite personas con un nombre ya usado")
    func restauracionFusionada() throws {
        let dir = try directorioTemporal()
        let store = almacen(en: dir)
        #expect(store.recordar("Local", origen: nil))
        #expect(store.guardarPersona(id: nil, nombre: "Ana", instrucciones: "Local.", modelo: nil))

        let importada = [HechoAsistente(texto: "Importado")]
        let anaImportada = PersonaAsistente(nombre: "ana", instrucciones: "Importada.")
        let otraPersona = PersonaAsistente(nombre: "Luis", instrucciones: "Nueva.")
        try store.restaurar(memoria: importada, personas: [anaImportada, otraPersona], fusionar: true)

        #expect(store.hechos.map(\.texto).sorted() == ["Importado", "Local"])
        #expect(store.personas.map(\.nombre).sorted() == ["Ana", "Luis"])
        #expect(store.personas.first { $0.nombre == "Ana" }?.instrucciones == "Local.")
    }

    @Test("Restaurar sustituyendo solo cambia la sección elegida")
    func restauracionSustituyendoUnaSeccion() throws {
        let dir = try directorioTemporal()
        let store = almacen(en: dir)
        #expect(store.recordar("Antiguo", origen: nil))
        #expect(store.guardarPersona(id: nil, nombre: "Conservada", instrucciones: "", modelo: nil))

        try store.restaurar(memoria: [HechoAsistente(texto: "Nuevo")], personas: nil, fusionar: false)
        #expect(store.hechos.map(\.texto) == ["Nuevo"])
        #expect(store.personas.map(\.nombre) == ["Conservada"])
    }

    // MARK: - Ayudas

    private func esValida(_ resultado: Result<Void, ErrorImportacionBrida>) -> Bool {
        if case .success = resultado { return true }
        return false
    }

    private func copia(memoria: [HechoAsistente]?, personas: [PersonaAsistente]?) throws -> DocumentoBrida {
        try ExportadorBrida.construirDocumentoCompleto(
            generado: "2026-12-03T10:00:00Z",
            preferencias: PreferenciasExportadas(),
            ajustesExtendidos: AjustesExtendidosExportados(
                miraNavegacion: true, avisosActivados: true, sonidosInterfaz: false,
                guardarSiempreGeneraciones: false, contenidoAdultos: false, difuminarAdultos: true,
                prometheusArchivo: false, atajosPersonalizados: nil
            ),
            manifiesto: [],
            favoritos: .vacio,
            conversaciones: [],
            coleccionesX: [],
            perfilesInferencia: [],
            recetasModelos: [],
            cuentasReferencia: [],
            memoriaAsistente: memoria,
            personasAsistente: personas
        )
    }
}

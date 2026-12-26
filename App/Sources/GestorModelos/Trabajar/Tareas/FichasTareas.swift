//
//  FichasTareas.swift — lo que se lee aparte de cada tarea: su copia, lo que pide de internet y si encaja con la carpeta
//
//  La cola dice en qué punto está cada una en cada vuelta. Esto cuesta más, así que solo se lee de lo que se tiene delante.
//

import Foundation
import GestorModelosCore
import Observation

@MainActor
@Observable
final class FichasTareas {
    /// Cómo acabó lo último que se pidió con ella, hasta que se pide otra cosa.
    enum Remate: Equatable {
        /// Está en la carpeta. `saltados`: los que la persona cambió mientras se ponían. `motivo`: por qué quedan sin confirmar en git.
        case llevada(saltados: [String], motivo: String?)
        /// No había nada que llevar.
        case nada
        /// `seQuedan`: los que la persona cambió después de llevarla.
        case deshecha(seQuedan: [String])
        /// Sigue en la carpeta: esos archivos no se pueden dejar como estaban.
        case noSeDeshace([String])
        /// No se ha tocado nada en la carpeta.
        case choca([String])
        case rechazada([PruebaLlevar.Archivo])
        case sinUnir([String])
        /// Aún no se han visto sus cambios: se enseñan antes de llevarla.
        case sinVer
        /// Ha cambiado entre que se miró y que se pidió: no se ha llevado nada.
        case cambiada
        case fallo(String)
    }

    private(set) var copias: [UUID: CopiaTrabajo] = [:]
    private(set) var internet: [UUID: InternetTarea] = [:]
    /// Si las que están listas siguen encajando con la carpeta, por su copia. Sin dato, no se sabe.
    private(set) var encajan: [String: PruebaLlevar] = [:]
    private(set) var cabida: CabidaTareas?
    /// Lo que pidió la persona, tal cual.
    private(set) var encargos: [UUID: String] = [:]
    var remates: [UUID: Remate] = [:]
    /// La foto de los últimos cambios que se han tenido delante. Solo se lleva a la carpeta lo que se ha visto.
    private(set) var vistas: [UUID: String] = [:]
    /// Las que tienen algo pedido que aún no ha contestado.
    private(set) var ocupadas: Set<UUID> = []

    private let cliente: AgentesCliente
    @ObservationIgnored private var revisiones: [Mirador: AlmacenRevision] = [:]
    /// Desde qué guardado se ha enseñado ya solo lo nuevo de cada una.
    @ObservationIgnored private var nuevos: [UUID: Int] = [:]

    /// Cada ventana lleva su revisión: moverse por los archivos en una no mueve la otra.
    private struct Mirador: Hashable {
        let tarea: UUID
        let ventana: UUID
    }

    private func revisiones(de tarea: UUID) -> [AlmacenRevision] { revisiones.filter { $0.key.tarea == tarea }.map(\.value) }

    /// Dónde se guardan los comentarios de una copia, y las preferencias de la revisión.
    private let comentarios: (String) -> RegistroComentarios
    private let defaults: UserDefaults

    init(cliente: AgentesCliente, comentarios: @escaping (String) -> RegistroComentarios = { .de(clave: $0) }, defaults: UserDefaults = .standard) {
        self.cliente = cliente
        self.comentarios = comentarios
        self.defaults = defaults
    }

    func leerCopia(de tarea: TareaBrida) async {
        guard let copia = tarea.copia else { return }
        do {
            let leida = try await cliente.copia(copia)
            if copias[tarea.id] != leida { copias[tarea.id] = leida }
            for revision in revisiones(de: tarea.id) { revision.ponerAlDia(leida) }
        } catch {
            // Se queda la que hubiera: sus guardados no se borran solos.
        }
    }

    func leerEncargo(de tarea: TareaBrida) async {
        guard encargos[tarea.id] == nil else { return }
        do {
            let hecho = try await cliente.hacer(.verUna(tarea.id))
            encargos[tarea.id] = hecho.tarea?.encargo
        } catch {
            // Sin él se ve el título, que sale de su primera línea.
        }
    }

    /// Lo que está preguntando. Se contesta sola que no en menos de un minuto, así que mientras pregunte se mira seguido.
    func seguirInternet(de tarea: TareaBrida, cada: Duration = .seconds(2)) async {
        guard let copia = tarea.copia else { return }
        repeat {
            do {
                let leido = try await cliente.internet(copia: copia)
                if internet[tarea.id] != leido { internet[tarea.id] = leido }
            } catch {
                return
            }
            guard tarea.fase == .teEspera(que: "internet") else { return }
            do { try await Task.sleep(for: cada) } catch { return }
        } while !Task.isCancelled
    }

    func contestar(_ tarea: TareaBrida, a destino: String, permitir: Bool, todoElProyecto: Bool) async {
        guard let copia = tarea.copia else { return }
        await haciendo(tarea.id) {
            do {
                try await cliente.contestarInternet(copia: copia, destino: destino, permitir: permitir, todoElProyecto: todoElProyecto)
                internet[tarea.id] = try await cliente.internet(copia: copia)
            } catch {
                remates[tarea.id] = .fallo(ErrorLegible.causa(error))
            }
        }
    }

    /// Las que están listas en cada una de esas carpetas: tras llevar una, otra puede dejar de encajar.
    func comprobar(_ carpetas: Set<String>) async {
        for carpeta in carpetas.sorted() {
            do {
                let pruebas = try await cliente.comprobarCopias(carpeta: carpeta)
                encajan.merge(pruebas) { _, nueva in nueva }
                // Lo que chocó puede haber dejado de chocar. Si se siguiera diciendo, no habría forma de llevarla.
                for (tarea, copia) in copias {
                    guard case .choca = remates[tarea], let prueba = pruebas[copia.id], prueba.resultado != .choca else { continue }
                    remates[tarea] = nil
                }
                // Una revisión ya abierta diría lo de antes.
                for revision in revisiones.values {
                    if case .copia(let copia) = revision.origen, let prueba = pruebas[copia.id] { revision.encaja(prueba) }
                }
            } catch {
                continue
            }
        }
    }

    /// Lo que se llevaría ahora mismo.
    struct Mirada: Equatable {
        let foto: String
        /// Cuántos archivos conviene mirar antes. Nil si hay demasiado para saberlo.
        let avisos: Int?
        /// Es lo último que la persona ha tenido delante. Nil: no ha llegado a ver sus cambios.
        let vista: Bool?
    }

    /// Nil si no se ha podido leer, y el motivo queda en la tarea: sin saber qué hay no se lleva nada.
    func mirar(_ tarea: TareaBrida) async -> Mirada? {
        guard let copia = tarea.copia else { return nil }
        do {
            let cambios = try await cliente.cambios(.verCopia(copia, desde: nil, .archivos))
            guard let foto = cambios.foto else { throw RunnerError.contratoInvalido }
            return Mirada(foto: foto, avisos: cambios.sinMirar ? nil : cambios.archivos.count { !$0.avisos.isEmpty }, vista: vistas[tarea.id].map { $0 == foto })
        } catch {
            remates[tarea.id] = .fallo(ErrorLegible.causa(error))
            return nil
        }
    }

    /// Se ha intentado llevar y ya no era lo que se había visto.
    func releer(_ id: UUID) async {
        // Lo que pasaría al llevarla era de antes: hasta volver a mirarlo no se dice nada.
        for revision in revisiones(de: id) { revision.encaja(nil) }
        for revision in revisiones(de: id) { await revision.cargar() }
    }

    /// Se tienen delante esos cambios. Los que se cuentan desde un guardado valen si lo último que se había visto era justo ese guardado:
    /// si la copia cambió entre medias, hay algo que no se ha visto.
    func seVe(_ tarea: UUID, _ vista: AlmacenRevision.ALaVista) {
        if let desde = vista.desde {
            guard let guardado = copias[tarea]?.guardados.first(where: { $0.n == desde })?.foto, vistas[tarea] == guardado else { return }
        }
        if vistas[tarea] != vista.foto { vistas[tarea] = vista.foto }
    }

    /// Los archivos que cambia una copia y siguen en ella.
    func rutasCambiadas(copia: String) async -> [String] {
        do {
            return try await cliente.cambios(.verCopia(copia, desde: nil, .archivos)).archivos.filter { $0.tipo != .borrado && $0.clase != .enlace }.map(\.ruta)
        } catch {
            return []
        }
    }

    func leerCabida() async {
        do { cabida = try await cliente.caben() } catch { cabida = nil }
    }

    /// Lo que la persona ya ha confirmado no se pierde porque la tarea esté con otra cosa.
    func esperarTurno(_ id: UUID) async {
        while ocupadas.contains(id) {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
    }

    func haciendo(_ id: UUID, _ hacer: () async -> Void) async {
        guard ocupadas.insert(id).inserted else { return }
        await hacer()
        ocupadas.remove(id)
    }

    /// La revisión de una tarea en una ventana, la misma mientras esté abierta: al volver a ella se sigue donde se estaba.
    func revision(de tarea: TareaBrida, en ventana: UUID) -> AlmacenRevision? {
        let mirador = Mirador(tarea: tarea.id, ventana: ventana)
        if let hecha = revisiones[mirador] { return hecha }
        guard let copia = copias[tarea.id] else { return nil }
        // Tras pedir arreglos, primero lo que ha cambiado desde entonces.
        let nueva = AlmacenRevision(origen: .copia(copia), desde: tarea.nuevoDesde, cliente: cliente, registro: comentarios(copia.id), defaults: defaults)
        revisiones[mirador] = nueva
        return nueva
    }

    /// Ha vuelto con lo que se le pidió: lo primero que se ve es solo lo nuevo.
    func ensenarLoNuevo(de tarea: TareaBrida) async {
        guard case .lista = tarea.fase, let desde = tarea.nuevoDesde, nuevos[tarea.id] != desde else { return }
        nuevos[tarea.id] = desde
        for revision in revisiones(de: tarea.id) { await revision.cambiarDesde(desde) }
    }

    /// Todo lo que se llevaría, tal como está ahora.
    func ensenarTodo(de tarea: TareaBrida, en ventana: UUID) async {
        nuevos[tarea.id] = tarea.nuevoDesde
        if copias[tarea.id] == nil { await leerCopia(de: tarea) }
        guard let revision = revision(de: tarea, en: ventana) else { return }
        if revision.desde == nil { await revision.cargar() } else { await revision.cambiarDesde(nil) }
    }

    /// Esa ventana se ha cerrado.
    func olvidar(ventana: UUID) { revisiones = revisiones.filter { $0.key.ventana != ventana } }

    func olvidar(salvo quedan: Set<UUID>) {
        copias = copias.filter { quedan.contains($0.key) }
        encargos = encargos.filter { quedan.contains($0.key) }
        internet = internet.filter { quedan.contains($0.key) }
        remates = remates.filter { quedan.contains($0.key) }
        vistas = vistas.filter { quedan.contains($0.key) }
        nuevos = nuevos.filter { quedan.contains($0.key) }
        revisiones = revisiones.filter { quedan.contains($0.key.tarea) }
    }
}

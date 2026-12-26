//
//  DatosSesion.swift — lo que Brida recuerda de una sesión: su carpeta, su modelo y si pregunta antes de cambiar algo
//
//  La conversación la guarda el programa con el mismo identificador. Aquí no hay nada de lo que se dijo.
//

import Foundation
import GestorModelosCore

struct DatosSesion: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let carpeta: String
    var modelo: String
    /// Pide permiso antes de cambiar archivos o de ejecutar algo.
    var pregunta: Bool
    var usada: Date
    /// Distingue las de una misma carpeta: «web», «web 2». No cambia mientras exista.
    let numero: Int
    /// El que le ponga la persona.
    var nombre: String?
    /// Se ha pedido otro modelo u otro permiso y el programa que hubiera sigue con los de antes: no vale volver a él, tiene que
    /// acabar. Se guarda, para no decir que pregunta uno que no lo hace.
    var porReabrir: Bool?
    /// Con qué se trabaja. Nil: OMP con un modelo de este Mac.
    var programa: ProgramaTrabajo?
    /// Es la de una tarea: trabaja en una copia de `carpeta`, dentro de su recinto, y cuándo se abre lo decide la cola.
    var tarea: Bool?

    var esDeTarea: Bool { tarea == true }
    var con: ProgramaTrabajo { programa ?? .omp }
    /// Trabaja con la cuenta de la persona, y no con un modelo de este Mac.
    var deCuenta: Bool { con.esDeCuenta }

    init(id: UUID = UUID(), carpeta: URL, modelo: String, programa: ProgramaTrabajo = .omp, pregunta: Bool, usada: Date = .now, numero: Int = 1) {
        self.id = id
        self.carpeta = carpeta.standardizedFileURL.path
        self.modelo = programa.esDeCuenta ? "" : modelo
        self.programa = programa.esDeCuenta ? programa : nil
        self.pregunta = pregunta
        self.usada = usada
        self.numero = numero
    }

    /// Cómo se llama entre las demás: el nombre que le puso la persona o el de su carpeta, con tantas de encima como hagan falta
    /// para que ninguna otra se llame igual.
    func titulo(entre todas: [DatosSesion]) -> String {
        if let nombre { return nombre }
        let otras = todas.filter { $0.carpeta != carpeta }, niveles = tramos.count
        let nivel = (1..<max(niveles, 1)).first { nivel in
            !otras.contains { $0.tramos.suffix(nivel) == tramos.suffix(nivel) || $0.titulo(niveles: nivel) == titulo(niveles: nivel) }
        }
        return titulo(niveles: nivel ?? niveles)
    }

    private var tramos: [Substring] { carpeta.split(separator: "/") }

    private func titulo(niveles: Int) -> String { Self.numerado(tramos.suffix(niveles).joined(separator: "/"), numero) }

    /// Con la ruta entera, distinto para cada sesión.
    var completo: String { Self.numerado(carpeta, numero) }

    static func numerado(_ base: String, _ numero: Int) -> String { numero > 1 ? "\(base) \(numero)" : base }
}

/// Un encargo sin empezar, para que siga ahí al volver a abrir Brida.
struct DatosBorrador: Codable, Equatable, Sendable {
    var modelo: String?
    var programa: ProgramaTrabajo?
    let carpeta: String?
    let encargo: String
    var pregunta: Bool?
    let deFuera: Bool
    /// Como tarea, en una copia de la carpeta. Nil: no se ha dicho.
    var enCopia: Bool?
    var tarea: OpcionesTarea?
}

/// Las últimas sesiones, lo escrito sin empezar y lo que se eligió en cada carpeta, entre un arranque y otro.
struct MemoriaTrabajar {
    /// De las cerradas. Las abiertas se guardan todas: sus programas pueden seguir vivos al salir.
    static let maximo = 12
    private static let claveSesiones = "trabajar.sesiones"
    private static let claveSinPreguntar = "trabajar.sin-preguntar"
    private static let claveBorradores = "trabajar.borradores"
    private static let claveAMedias = "trabajar.a-medias"
    let defaults: UserDefaults

    func sesiones() -> [DatosSesion] { leer(Self.claveSesiones) }

    /// Los encargos escritos que no se han empezado.
    func borradores() -> [DatosBorrador] { leer(Self.claveBorradores) }
    func guardar(borradores: [DatosBorrador]) { escribir(borradores, en: Self.claveBorradores) }

    /// Las sesiones que tenían algo a medias al salir de Brida.
    func aMedias() -> [UUID] { leer(Self.claveAMedias) }
    func guardar(aMedias: [UUID]) { escribir(aMedias, en: Self.claveAMedias) }

    private func leer<Dato: Decodable>(_ clave: String) -> [Dato] {
        guard let datos = defaults.data(forKey: clave) else { return [] }
        do {
            return try JSONDecoder().decode([Dato].self, from: datos)
        } catch {
            return []   // de otra versión: las conversaciones siguen en el programa
        }
    }

    /// La pone la primera. `abiertas`: las que tienen pestaña ahora.
    func guardar(_ sesion: DatosSesion, abiertas: Set<UUID>) {
        var cerradas = 0
        escribir(([sesion] + sesiones().filter { $0.id != sesion.id }).filter { otra in
            if abiertas.contains(otra.id) { return true }
            cerradas += 1
            return cerradas <= Self.maximo
        }, en: Self.claveSesiones)
    }

    /// El primero libre. La segunda de «web» no puede ser «web 2» si hay una carpeta que se llama así.
    func numero(en carpeta: URL, abiertas: [DatosSesion]) -> Int {
        let ruta = carpeta.standardizedFileURL.path
        let ocupados = Set((sesiones() + abiertas).map(\.completo))
        return (1...).first { !ocupados.contains(DatosSesion.numerado(ruta, $0)) } ?? 1
    }

    func olvidar(_ id: UUID) { escribir(sesiones().filter { $0.id != id }, en: Self.claveSesiones) }

    private func escribir(_ lista: [some Encodable], en clave: String) {
        guard !lista.isEmpty else { return defaults.removeObject(forKey: clave) }
        do {
            defaults.set(try JSONEncoder().encode(lista), forKey: clave)
        } catch {
            assertionFailure("Solo lleva texto, fechas e identificadores: \(error)")
        }
    }

    /// Pregunta siempre, también en la carpeta de Brida, salvo donde la persona lo haya quitado: la carpeta es dónde empieza el
    /// programa, no un límite, y sin preguntar puede ejecutar cualquier cosa en el Mac.
    func pregunta(en carpeta: URL) -> Bool {
        !(defaults.stringArray(forKey: Self.claveSinPreguntar) ?? []).contains(carpeta.standardizedFileURL.path)
    }

    func recordar(pregunta: Bool, en carpeta: String) {
        let otras = (defaults.stringArray(forKey: Self.claveSinPreguntar) ?? []).filter { $0 != carpeta }
        defaults.set(pregunta ? otras : otras + [carpeta], forKey: Self.claveSinPreguntar)
    }
}

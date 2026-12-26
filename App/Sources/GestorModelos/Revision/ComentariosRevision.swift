//
//  ComentariosRevision.swift — lo que la persona escribe sobre los cambios, y cómo sigue a su línea
//
//  Un comentario recuerda el texto que comenta y el de alrededor. Cuando el archivo cambia se busca ese texto, no el
//  número: la línea puede haber bajado, y un número puede ser ya de otra cosa.
//

import CryptoKit
import Foundation
import GestorModelosCore

nonisolated struct ComentarioRevision: Codable, Sendable, Identifiable, Equatable {
    /// Las líneas de las que habla.
    struct Ancla: Codable, Sendable, Equatable {
        let lado: LadoRevision
        var desde: Int
        var hasta: Int
        let citado: [String]
        /// Hasta tres líneas de cada lado: distinguen una llave de otra.
        var arriba: [String]
        var abajo: [String]
    }

    let id: UUID
    var archivo: String
    /// `nil` si habla del archivo entero.
    var ancla: Ancla?
    var texto: String
    let creado: Date

    init(id: UUID = UUID(), archivo: String, ancla: Ancla? = nil, texto: String, creado: Date = .now) {
        self.id = id
        self.archivo = archivo
        self.ancla = ancla
        self.texto = texto
        self.creado = creado
    }
}

/// Dónde está ahora lo que comentaba.
nonisolated enum SituacionComentario: Sendable, Equatable {
    case archivo
    case lineas(desde: Int, hasta: Int)
    /// La línea ya no dice lo mismo: el número es el de la que ocupa su sitio.
    case cambiada(cerca: Int)
    /// Sigue en el archivo, pero ya no está entre los cambios.
    case sinCambios(linea: Int)
    case desaparecida
    /// El archivo no se ha enseñado entero: puede estar más abajo.
    case sinVer
}

nonisolated enum AnclajeComentario {
    static let alrededor = 3

    /// Las líneas de un lado, seguidas, con su número. Entre dos trozos hay un hueco.
    private static func lineas(_ trozo: TrozoCambio, _ lado: LadoRevision) -> [(numero: Int, texto: String)] {
        trozo.lineas.compactMap { linea in
            // Pasar un archivo a los finales de Windows no cambia lo que dice cada línea.
            (lado == .ahora ? linea.despues : linea.antes).map { ($0, String(FinDeLinea.sinRetorno(linea.texto).cuerpo)) }
        }
    }

    static func anclar(_ lado: LadoRevision, desde: Int, hasta: Int, en trozos: [TrozoCambio]) -> ComentarioRevision.Ancla? {
        for trozo in trozos {
            let lineas = lineas(trozo, lado)
            guard let i = lineas.firstIndex(where: { $0.numero == desde }) else { continue }
            // Una selección que pasa de un trozo a otro se queda en lo que está seguido.
            let f = lineas.lastIndex(where: { $0.numero <= hasta }) ?? i
            let textos = lineas.map(\.texto)
            return ancla(lado, textos, i...max(i, f), numero: lineas[i].numero)
        }
        return nil
    }

    private static func ancla(_ lado: LadoRevision, _ textos: [String], _ tramo: ClosedRange<Int>,
                              numero: Int) -> ComentarioRevision.Ancla {
        .init(lado: lado, desde: numero, hasta: numero + tramo.count - 1, citado: Array(textos[tramo]),
              arriba: Array(textos[..<tramo.lowerBound].suffix(alrededor)),
              abajo: Array(textos[(tramo.upperBound + 1)...].prefix(alrededor)))
    }

    /// Busca lo comentado en los cambios de ahora. Devuelve también el ancla puesta al día si lo encuentra.
    static func seguir(_ ancla: ComentarioRevision.Ancla, en trozos: [TrozoCambio], recortado: Bool = false)
        -> (situacion: SituacionComentario, ancla: ComentarioRevision.Ancla?) {
        var mejor: (puntos: Int, lejos: Int, ancla: ComentarioRevision.Ancla)?
        var cerca: Int?
        for trozo in trozos {
            let lineas = lineas(trozo, ancla.lado)
            let textos = lineas.map(\.texto)
            if let hallada = buscar(ancla, en: textos, numero: { lineas[$0].numero }),
               mejor.map({ (hallada.puntos, -hallada.lejos) > ($0.puntos, -$0.lejos) }) ?? true {
                mejor = hallada
            }
            cerca = cerca ?? hueco(ancla, en: textos).map { lineas[$0].numero }
        }
        if let mejor {
            return (.lineas(desde: mejor.ancla.desde, hasta: mejor.ancla.hasta), mejor.ancla)
        }
        if let cerca { return (.cambiada(cerca: cerca), nil) }
        return (recortado ? .sinVer : .desaparecida, nil)
    }

    /// Lo mismo en el archivo entero: dice si la línea sigue en él aunque ya no cambie.
    static func buscarEnArchivo(_ ancla: ComentarioRevision.Ancla, lineas: [String]) -> Int? {
        buscar(ancla, en: lineas, numero: { $0 + 1 })?.ancla.desde
    }

    /// El sitio donde está lo citado; si hay varios, el que mejor coincide con lo de alrededor y, después, el más cercano.
    private static func buscar(_ ancla: ComentarioRevision.Ancla, en textos: [String], numero: (Int) -> Int)
        -> (puntos: Int, lejos: Int, ancla: ComentarioRevision.Ancla)? {
        let largo = ancla.citado.count
        guard largo > 0, textos.count >= largo else { return nil }
        var mejor: (puntos: Int, lejos: Int, i: Int)?
        for i in 0...(textos.count - largo) where textos[i] == ancla.citado[0] {
            guard textos[i..<i + largo].elementsEqual(ancla.citado) else { continue }
            let arriba = zip(textos[..<i].reversed(), ancla.arriba.reversed()).prefix { $0 == $1 }.count
            let abajo = zip(textos[(i + largo)...], ancla.abajo).prefix { $0 == $1 }.count
            let candidata = (puntos: arriba + abajo, lejos: abs(numero(i) - ancla.desde), i: i)
            if mejor.map({ (candidata.puntos, -candidata.lejos) > ($0.puntos, -$0.lejos) }) ?? true { mejor = candidata }
        }
        return mejor.map { hallada in
            (hallada.puntos, hallada.lejos,
             Self.ancla(ancla.lado, textos, hallada.i...hallada.i + largo - 1, numero: numero(hallada.i)))
        }
    }

    /// La línea que ha ocupado el sitio de lo citado: entre la de arriba y la de abajo de entonces.
    private static func hueco(_ ancla: ComentarioRevision.Ancla, en textos: [String]) -> Int? {
        guard let arriba = ancla.arriba.last, let abajo = ancla.abajo.first,
              !(arriba + abajo).allSatisfy({ $0.isWhitespace || "{}()[];,".contains($0) }) else { return nil }
        for i in textos.indices where textos[i] == arriba {
            let siguientes = textos[(i + 1)...].prefix(ancla.citado.count + alrededor + 1)
            if let j = siguientes.firstIndex(of: abajo), j > i + 1 { return i + 1 }
        }
        return nil
    }
}

/// Lo que se está escribiendo: uno nuevo o la corrección de otro.
nonisolated struct BorradorComentario: Codable, Sendable, Equatable {
    var comentario: ComentarioRevision
    let nuevo: Bool
}

/// Los comentarios de una carpeta o de una copia, lo que se está escribiendo y los archivos ya vistos, en su propio
/// archivo.
@Observable
@MainActor
final class RegistroComentarios {
    private struct Documento: Codable {
        let versionContrato: Int
        let comentarios: [ComentarioRevision]
        /// Los archivos que la persona ha dado por vistos, y cómo eran entonces.
        let vistos: [String: String]?
        let borrador: BorradorComentario?
        /// Los que ya se le han pedido al agente.
        let pedidos: Set<UUID>?

        enum CodingKeys: String, CodingKey {
            case comentarios, vistos, borrador, pedidos
            case versionContrato = "version_contrato"
        }
    }

    private(set) var comentarios: [ComentarioRevision] = []
    private(set) var vistos: [String: String] = [:]
    /// Sigue aquí al salir de la revisión, o si Brida se cierra.
    private(set) var borrador: BorradorComentario?
    /// Los que ya se le han pedido al agente: no se piden dos veces.
    private(set) var pedidos: Set<UUID> = []
    /// No se han podido leer o guardar: se dice, y lo que hay en el disco no se pisa.
    private(set) var fallo: String?

    /// Las revisiones abiertas con estos comentarios. Pueden ser varias: la misma carpeta en dos ventanas.
    @ObservationIgnored private var revisiones: [(quien: () -> AnyObject?, avisar: () -> Void)] = []
    @ObservationIgnored @RutaDeBrida private var archivo: URL
    @ObservationIgnored private let deshacer: PilaDeshacer
    @ObservationIgnored private var ilegible = false
    @ObservationIgnored private var guardadoPendiente: Task<Void, Never>?
    /// Todo lo que está a medio escribir: con dos ventanas pueden ser dos. En el disco queda lo último.
    @ObservationIgnored private var escritos: [BorradorComentario] = []

    private static var abiertos: [String: RegistroComentarios] = [:]

    /// El de `clave`, uno solo para toda la app: con dos, ⌘Z después de cerrar la revisión guardaría la lista vieja.
    static func de(clave: String) -> RegistroComentarios {
        if let abierto = abiertos[clave], !abierto.ilegible { return abierto }
        let nuevo = RegistroComentarios(clave: clave)
        abiertos[clave] = nuevo
        return nuevo
    }

    /// `clave` es la ruta de la carpeta o el identificador de la copia. El nombre del archivo no la enseña.
    init(clave: String, directorio: URL = AlmacenBrida.base(), deshacer: PilaDeshacer = .compartida) {
        let nombre = SHA256.hash(data: Data(clave.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        _archivo = RutaDeBrida(directorio.appending(path: "revisar/comentarios-\(nombre).json"))
        self.deshacer = deshacer
        leer()
    }

    private func leer() {
        guard FileManager.default.fileExists(atPath: archivo.path) else { return }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let documento = try decoder.decode(Documento.self, from: Data(contentsOf: archivo))
            comentarios = documento.comentarios
            vistos = documento.vistos ?? [:]
            borrador = documento.borrador
            escritos = borrador.map { [$0] } ?? []
            pedidos = documento.pedidos ?? []
        } catch {
            ilegible = true
            fallo = TextosRevision.t("comentarios.no-se-leen")
        }
    }

    /// Avisa a `quien` cada vez que cambian, mientras exista.
    func alCambiar(para quien: AnyObject, _ avisar: @escaping () -> Void) {
        revisiones.removeAll { $0.quien() == nil }
        revisiones.append(({ [weak quien] in quien }, avisar))
    }

    var porPedir: [ComentarioRevision] { comentarios.filter { !pedidos.contains($0.id) } }

    func marcarPedidos(_ ids: [UUID]) {
        pedidos.formUnion(ids)
        guardar(comentarios)
    }

    func de(_ archivo: String) -> [ComentarioRevision] { comentarios.filter { $0.archivo == archivo } }

    /// `false` si no se ha podido guardar: quien lo escribía no debe perderlo.
    @discardableResult
    func poner(_ comentario: ComentarioRevision) -> Bool {
        var nuevos = comentarios
        if let i = nuevos.firstIndex(where: { $0.id == comentario.id }) {
            nuevos[i] = comentario
        } else {
            nuevos.append(comentario)
        }
        return guardar(nuevos)
    }

    /// Se borra sin preguntar: ⌘Z lo devuelve.
    func borrar(_ id: UUID) {
        guard let comentario = comentarios.first(where: { $0.id == id }) else { return }
        guard guardar(comentarios.filter { $0.id != id }) else { return }
        deshacer.registrarAccion(
            titulo: TextosRevision.t("comentarios.borrar-uno"), tipo: .comentarios,
            deshacer: { [weak self] in
                guard let self, !comentarios.contains(where: { $0.id == id }) else { return false }
                return guardar(comentarios + [comentario])
            },
            rehacer: { [weak self] in
                guard let self, comentarios.contains(where: { $0.id == id }) else { return false }
                return guardar(comentarios.filter { $0.id != id })
            })
    }

    /// Quita el que ha dejado su sitio a otro.
    func sustituir(_ id: UUID) { guardar(comentarios.filter { $0.id != id }) }

    func marcar(_ ruta: String, vistoComo huella: String?) {
        var nuevos = vistos
        nuevos[ruta] = huella
        guard nuevos != vistos else { return }
        guardar(comentarios, vistos: nuevos)
    }

    /// Se guarda al dejar de teclear un momento, no con cada letra. `anterior`: el que deja de escribirse, si era otro. El de otra ventana
    /// no se toca.
    func poner(borrador nuevo: BorradorComentario?, enLugarDe anterior: UUID? = nil) {
        var todos = escritos.filter { $0.comentario.id != anterior && $0.comentario.id != nuevo?.comentario.id }
        if let nuevo { todos.append(nuevo) }
        guard todos != escritos else { return }
        escritos = todos
        borrador = todos.last
        guardadoPendiente?.cancel()
        guardadoPendiente = Task { [weak self] in
            // Se cancela al teclear otra vez: guardará la siguiente.
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard let self else { return }
            guardar(comentarios)
        }
    }

    /// Cambia varios de una vez, sin tocar el disco si todo sigue igual.
    func ponerAlDia(_ cambio: (inout ComentarioRevision) -> Void) {
        var nuevos = comentarios
        for i in nuevos.indices { cambio(&nuevos[i]) }
        if nuevos != comentarios { guardar(nuevos) }
    }

    @discardableResult
    private func guardar(_ nuevos: [ComentarioRevision], vistos nuevosVistos: [String: String]? = nil) -> Bool {
        guard !ilegible else { return false }
        let vistos = nuevosVistos ?? vistos
        // Lo que se estaba escribiendo ya es uno de ellos: si Brida se cerrara ahora, al volver saldría dos veces.
        let borrador = escritos.last { !nuevos.contains($0.comentario) }
        let pedidos = pedidos.intersection(nuevos.map(\.id))
        do {
            let gestor = FileManager.default
            if nuevos.isEmpty, vistos.isEmpty, borrador == nil {
                if gestor.fileExists(atPath: archivo.path) { try gestor.removeItem(at: archivo) }
            } else {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.sortedKeys]
                try gestor.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true,
                                           attributes: [.posixPermissions: 0o700])
                try encoder.encode(Documento(versionContrato: 1, comentarios: nuevos, vistos: vistos, borrador: borrador,
                                              pedidos: pedidos.isEmpty ? nil : pedidos)).write(to: archivo, options: .atomic)
                // Citan código de la persona.
                PermisosBrida.restringir(archivo, a: 0o600, motivo: "comentarios de una revisión")
            }
            let cambian = comentarios != nuevos
            comentarios = nuevos
            self.vistos = vistos
            fallo = nil
            if cambian { for revision in revisiones where revision.quien() != nil { revision.avisar() } }
            return true
        } catch {
            fallo = TextosRevision.t("comentarios.no-se-guardan", ErrorLegible.causaEnFrase(error))
            return false
        }
    }
}

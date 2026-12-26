//
//  AlmacenMemoriaPersonas.swift — estado de la memoria explícita y las personas del Asistente
//
//  Lee y escribe el archivo a través de DirectorioMemoriaPersonasAsistente. En pruebas y
//  ranuras la carpeta es temporal o del almacén de la ranura; en producción, la de estado
//  de Brida. Sin carpeta válida no hay memoria ni personas: cada acción falla con un
//  mensaje claro y no crea nada. Nunca se guarda un dato sin una acción del usuario.
//

import Foundation
import GestorModelosCore

@MainActor
@Observable
final class AlmacenMemoriaPersonas {
    static let compartido = AlmacenMemoriaPersonas()

    private let repositorio: DirectorioMemoriaPersonasAsistente?
    /// Donde la guardaba una Brida anterior.
    private let legado: DirectorioMemoriaPersonasAsistente?
    @ObservationIgnored private let compartido: ArchivoCompartido
    /// Dice dónde ha quedado un archivo que no se entendía.
    @ObservationIgnored private let anunciar: @MainActor (String) -> Void
    /// El archivo existe y no se entiende: se aparta antes de escribir otro en su sitio.
    private(set) var ilegible = false
    /// Se recuerda hasta decirlo, aunque el guardado que la apartó falle.
    @ObservationIgnored private var copiaSinAnunciar: URL?
    private(set) var documento = DocumentoMemoriaPersonasAsistente()
    /// Último error de lectura o escritura; vacío si todo fue bien.
    private(set) var error: String?

    init(repositorio: DirectorioMemoriaPersonasAsistente? = DirectorioMemoriaPersonasAsistente.porOmision(),
         legado: DirectorioMemoriaPersonasAsistente? = DirectorioMemoriaPersonasAsistente.legadoNVMe(),
         anunciar: @escaping @MainActor (String) -> Void = { PilaDeshacer.compartida.mostrarAviso($0) }) {
        self.repositorio = repositorio
        self.legado = legado
        self.anunciar = anunciar
        self.compartido = ArchivoCompartido { repositorio?.archivo }
        var falloMigracion: String?
        if let repositorio, let legado, repositorio.ensayo {
            recargar()
            leerLegado(legado, si: repositorio)
            return
        }
        if let repositorio, let legado {
            do { try repositorio.migrarDesde(legado) }
            catch let fallo as ErrorMemoriaPersonasAsistente { falloMigracion = fallo.mensaje }
            catch { falloMigracion = ErrorMemoriaPersonasAsistente.lecturaInvalida.mensaje }
        }
        recargar()
        // Un fallo de migración no se borra con la recarga: el original sigue intacto y se avisa.
        if let falloMigracion { error = falloMigracion }
    }

    /// Un ensayo enseña lo que la app copiaría de una Brida anterior, sin copiarlo. Si aquello no se entiende, la app sigue sin
    /// ello, y el ensayo también.
    private func leerLegado(_ legado: DirectorioMemoriaPersonasAsistente, si actual: DirectorioMemoriaPersonasAsistente) {
        do {
            guard try !ilegible && actual.siExiste() == nil, let anterior = try legado.siExiste() else { return }
            documento = anterior
        } catch {}
    }

    var disponible: Bool { repositorio != nil }

    var hechos: [HechoAsistente] {
        documento.hechos.sorted { $0.creado > $1.creado }
    }

    var personas: [PersonaAsistente] {
        documento.personas.sorted { $0.nombre.localizedStandardCompare($1.nombre) == .orderedAscending }
    }

    func persona(id: UUID?) -> PersonaAsistente? {
        guard let id else { return nil }
        return documento.personas.first { $0.id == id }
    }

    func recargar() {
        guard let repositorio else {
            documento = DocumentoMemoriaPersonasAsistente()
            error = ErrorMemoriaPersonasAsistente.volumenNoMontado.mensaje
            return
        }
        // Lo que no se entiende no borra lo que ya se veía.
        do {
            documento = try compartido.leer { try repositorio.cargar() }
            ilegible = false
            error = nil
        } catch let fallo as ErrorMemoriaPersonasAsistente {
            ilegible = true
            error = fallo.mensaje
        } catch {
            ilegible = true
            self.error = ErrorMemoriaPersonasAsistente.lecturaInvalida.mensaje
        }
    }

    /// Guarda un hecho nuevo. Solo lo llama una acción explícita (botón «Recordar» o alta manual).
    @discardableResult
    func recordar(_ texto: String, origen: OrigenHechoAsistente?) -> Bool {
        let hecho = HechoAsistente(texto: texto, origen: origen)
        guard hecho.esValido else { return fallar(.hechoInvalido) }
        return cambiar { $0.hechos.append(hecho) }
    }

    /// `alAbrir` es lo que decía cuando se empezó a editar: si ya no dice eso, no se pisa.
    @discardableResult
    func editarHecho(_ id: UUID, texto: String, alAbrir: String) -> Bool {
        cambiar { nuevo in
            guard let indice = nuevo.hechos.firstIndex(where: { $0.id == id }) else {
                throw ErrorMemoriaPersonasAsistente.noEncontrado
            }
            var hecho = nuevo.hechos[indice]
            guard hecho.texto == alAbrir else { throw ErrorMemoriaPersonasAsistente.cambiadoPorFuera }
            hecho.texto = texto.trimmingCharacters(in: .whitespacesAndNewlines)
            guard hecho.esValido else { throw ErrorMemoriaPersonasAsistente.hechoInvalido }
            hecho.editado = .now
            nuevo.hechos[indice] = hecho
        }
    }

    @discardableResult
    func borrarHecho(_ id: UUID) -> Bool {
        cambiar { $0.hechos.removeAll { $0.id == id } }
    }

    /// Hay copias de un archivo que no se entendía: guardan recuerdos que aquí ya no se ven.
    var hayCopiasApartadas: Bool {
        do { return try repositorio?.copiasApartadas().isEmpty == false || legadoIlegible } catch { return true }
    }

    /// Lo que dejó una Brida anterior no se entiende: es otra copia dañada, y al borrar la memoria se va entera.
    private var legadoIlegible: Bool {
        do {
            _ = try legado?.siExiste()
            return false
        } catch { return true }
    }

    /// Dónde está la última, mientras exista: se dice cada vez que se abre la memoria, no solo al apartarla.
    var avisoDeCopia: String? {
        do {
            return try repositorio?.copiasApartadas().max { $0.lastPathComponent < $1.lastPathComponent }.map(ArchivoApartado.aviso)
        } catch { return nil }
    }

    /// Borra todos los hechos de donde estén: también de las copias apartadas, que se van enteras porque no se entienden, y
    /// de donde los guardaba una Brida anterior. Las personas del archivo no se tocan.
    @discardableResult
    func borrarMemoria() -> Bool {
        // La copia que se aparte aquí se borra a continuación: decir dónde está sería mandar a un sitio que ya no existe.
        guard cambiar(anunciando: false, { $0.hechos = [] }) else { return false }
        do {
            try repositorio?.borrarCopiasApartadas()
            copiaSinAnunciar = nil
            if legadoIlegible {
                try legado?.borrarTodo()
            } else if let legado, var antigua = try legado.siExiste(), !antigua.hechos.isEmpty {
                antigua.hechos = []
                try legado.guardar(antigua)
            }
            error = nil
            return true
        } catch {
            return fallar(.quedanCopias)
        }
    }

    /// Crea o cambia una persona. El nombre es único sin distinguir mayúsculas. Las herramientas
    /// son la lista de brida_mcp que la sesión de esta persona puede usar.
    @discardableResult
    func guardarPersona(id: UUID?, nombre: String, instrucciones: String, modelo: String?,
                        herramientas: [String] = []) -> Bool {
        let limpia = PersonaAsistente(id: id ?? UUID(), nombre: nombre, instrucciones: instrucciones,
                                      modelo: modelo, herramientas: herramientas)
        guard limpia.esValida, !limpia.nombre.isEmpty else { return fallar(.personaInvalida) }
        return cambiar { nuevo in
            let repetida = nuevo.personas.contains {
                $0.id != limpia.id && $0.nombre.lowercased() == limpia.nombre.lowercased()
            }
            guard !repetida else { throw ErrorMemoriaPersonasAsistente.personaDuplicada }
            if let indice = nuevo.personas.firstIndex(where: { $0.id == limpia.id }) {
                nuevo.personas[indice] = limpia
            } else {
                guard nuevo.personas.count < DocumentoMemoriaPersonasAsistente.limitePersonas else {
                    throw ErrorMemoriaPersonasAsistente.limiteAlcanzado
                }
                nuevo.personas.append(limpia)
            }
        }
    }

    @discardableResult
    func borrarPersona(_ id: UUID) -> Bool {
        cambiar { $0.personas.removeAll { $0.id == id } }
    }

    /// Aplica las secciones importadas. Fusionar conserva lo local y añade lo importado cuyo id no
    /// exista (una persona con un nombre ya usado se omite). Sustituir cambia la sección entera.
    /// Sin memoria disponible lanza el error y no escribe nada.
    func restaurar(memoria importada: [HechoAsistente]?, personas importadas: [PersonaAsistente]?,
                   fusionar: Bool) throws {
        guard let repositorio else { throw ErrorMemoriaPersonasAsistente.volumenNoMontado }
        try compartido.editar(releer: recargar) {
            let nuevo = try Self.combinar(documento, memoria: importada, personas: importadas, fusionar: fusionar)
            try guardar(nuevo, en: repositorio)
        }
        anunciarCopia()
    }

    private static func combinar(_ actual: DocumentoMemoriaPersonasAsistente, memoria importada: [HechoAsistente]?,
                                 personas importadas: [PersonaAsistente]?,
                                 fusionar: Bool) throws -> DocumentoMemoriaPersonasAsistente {
        var nuevo = actual
        if let importada {
            if fusionar {
                let ids = Set(nuevo.hechos.map(\.id))
                nuevo.hechos += importada.filter { !ids.contains($0.id) }
            } else {
                nuevo.hechos = importada
            }
        }
        if let importadas {
            if fusionar {
                let ids = Set(nuevo.personas.map(\.id))
                var nombres = Set(nuevo.personas.map { $0.nombre.lowercased() })
                for persona in importadas where !ids.contains(persona.id) {
                    guard nombres.insert(persona.nombre.lowercased()).inserted else { continue }
                    nuevo.personas.append(persona)
                }
            } else {
                nuevo.personas = importadas
            }
        }
        guard nuevo.esValido else { throw ErrorMemoriaPersonasAsistente.documentoInvalido }
        return nuevo
    }

    /// Lectura para la copia de seguridad. nil si no hay carpeta de datos: la copia no lleva memoria ni personas, y se dice.
    /// Un archivo dañado se guarda aparte. Si el disco no deja leerlo, lanza: una copia sin esto pasaría por buena.
    func instantaneaParaCopia() throws -> DocumentoMemoriaPersonasAsistente? {
        guard let repositorio else { return nil }
        do {
            return try repositorio.cargar()
        } catch ErrorMemoriaPersonasAsistente.lecturaInvalida {
            guard let copia = AlmacenBrida.apartarDanado(repositorio.archivo) else {
                throw ErrorMemoriaPersonasAsistente.lecturaInvalida
            }
            anunciar(ArchivoApartado.aviso([copia]))
            recargar()
            return documento
        }
    }

    /// Aplica el cambio a lo que hay ahora en el disco y lo guarda.
    private func cambiar(anunciando: Bool = true,
                         _ cambio: (inout DocumentoMemoriaPersonasAsistente) throws -> Void) -> Bool {
        guard let repositorio else { return fallar(.volumenNoMontado) }
        do {
            try compartido.editar(releer: recargar) {
                var nuevo = documento
                try cambio(&nuevo)
                guard nuevo.esValido else { throw ErrorMemoriaPersonasAsistente.limiteAlcanzado }
                try guardar(nuevo, en: repositorio)
            }
            if anunciando { anunciarCopia() }
            return true
        } catch let fallo as ErrorMemoriaPersonasAsistente {
            return fallar(fallo)
        } catch {
            return fallar(.documentoInvalido)
        }
    }

    private func guardar(_ nuevo: DocumentoMemoriaPersonasAsistente,
                         en repositorio: DirectorioMemoriaPersonasAsistente) throws {
        if ilegible {
            guard let copia = AlmacenBrida.apartarDanado(repositorio.archivo) else {
                throw ErrorMemoriaPersonasAsistente.lecturaInvalida
            }
            copiaSinAnunciar = copia
            ilegible = false
        }
        try repositorio.guardar(nuevo)
        documento = nuevo
        error = nil
    }

    private func anunciarCopia() {
        if let copia = copiaSinAnunciar { anunciar(ArchivoApartado.aviso(copia)) }
        copiaSinAnunciar = nil
    }

    private func fallar(_ fallo: ErrorMemoriaPersonasAsistente) -> Bool {
        error = fallo.mensaje
        return false
    }
}

/// Origen de un hecho que nace de un mensaje de un chat.
enum OrigenHechoChat {
    static func desde(conversacion: ConversacionVLM, mensaje: MensajeConversacionVLM) -> OrigenHechoAsistente {
        OrigenHechoAsistente(conversacionID: conversacion.id, mensajeID: mensaje.id,
                             conversacionTitulo: conversacion.titulo, fecha: .now)
    }
}

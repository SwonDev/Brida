//
//  OrdenPersonal.swift — lo que la persona guarda en Brida, para que el Asistente lo lea y lo cambie
//
//  Favoritos, alias, proyectos, estilos, glosario, prompts y memoria viven en archivos de la app. Estas órdenes usan
//  los mismos almacenes que sus pantallas, así que valen las mismas reglas y no hay otra copia de los datos.
//  Todo cambio se prepara antes: `preparar` lo ensaya sin escribir y dice qué había y qué quedará; `aplicar` lo repite
//  solo si sale lo mismo. Las personas del Asistente se quedan fuera: deciden qué herramientas tiene.
//

import Combine
import CryptoKit
import Foundation
import GestorModelosCore

enum OrdenPersonal {
    enum Cosa: String, Codable, CaseIterable {
        case favoritos, alias, proyectos, estilos, glosario, prompts, memoria
    }

    struct Pedido: Codable {
        let que: Cosa
        var accion: String?
        /// A cuál se refiere: su id o su nombre.
        var cual: String?
        /// Cómo se llama lo nuevo, o cómo pasa a llamarse.
        var nombre: String?
        /// Lo que dice: el dato, el prompt, las instrucciones o el modificador del estilo.
        var texto: String?
        var detalle: String?
        var modelo: String?
        var coleccion: String?
        var modalidad: String?
        var plantilla: String?
        var resultado: String?
        var color: String?
        /// Con qué programa se abre el chat del proyecto.
        var motor: String?
        /// Si el proyecto usa el perfil de su modelo.
        var perfil: Bool?
        var documentos: String?
        var negativo: String?
        /// Vacío, quita el que hubiera.
        var aspecto: String?
        /// Negativa, quita la que hubiera.
        var semilla: Int?
        var categoria: String?
        var ambito: String?
        var activo: Bool?
        /// La de lo que se preparó; solo al aplicar.
        var huella: String?
    }

    struct Fila: Encodable {
        let id: String
        var nombre: String?
        var texto: String?
        var detalle: String?
        var modelo: String?
        var coleccion: String?
        var modalidad: String?
        var negativo: String?
        var aspecto: String?
        var semilla: Int?
        var categoria: String?
        var ambito: String?
        var contiene: String?
        var recetas: String?
        var resultados: String?
        var documentos: String?
        var color: String?
        var motor: String?
        var origen: String?
        var fecha: String?
        /// Un término en uso, un proyecto sin archivar o el estilo elegido.
        var activo: Bool?
    }

    struct Lista: Encodable {
        let elementos: [Fila]
        /// Las colecciones de favoritos y las plantillas de proyecto, con lo vacío incluido.
        var grupos: String?
    }

    struct Cambio: Encodable {
        let nombre: String
        var antes: String?
        var ahora: String?
        var huella = ""
    }

    // MARK: - Las tres órdenes

    static func ver(_ pedido: Pedido, _ contexto: ContextoOrdenApp) throws -> Lista {
        let almacenes = AlmacenesPersonales(contexto.carpetas, ensayo: true)
        return switch pedido.que {
        case .favoritos: try verFavoritos(almacenes)
        case .alias: try verAlias(almacenes)
        case .proyectos: try verProyectos(almacenes)
        case .estilos: try verEstilos(almacenes)
        case .glosario: try verGlosario(almacenes)
        case .prompts: try verPrompts(almacenes)
        case .memoria: try verMemoria(almacenes)
        }
    }

    static func preparar(_ pedido: Pedido, _ contexto: ContextoOrdenApp) throws -> Cambio {
        try cambiar(pedido, contexto, modelos: nombresDeModelos(pedido, contexto), ensayo: true)
    }

    static func aplicar(_ pedido: Pedido, _ contexto: ContextoOrdenApp) throws -> Cambio {
        let modelos = try nombresDeModelos(pedido, contexto)
        let hecho = try ArchivoCompartido.conTurno {
            let previsto = try cambiar(pedido, contexto, modelos: modelos, ensayo: true)
            guard previsto.huella == pedido.huella else { throw ErrorOrdenApp(mensaje: t("ha-cambiado")) }
            return try cambiar(pedido, contexto, modelos: modelos, ensayo: false)
        }
        contexto.avisarPersonal()
        return hecho
    }

    /// Solo un alias necesita los nombres de los demás modelos, y preguntarlos lleva su tiempo.
    private static func nombresDeModelos(_ pedido: Pedido, _ contexto: ContextoOrdenApp) throws -> [String: String] {
        pedido.que == .alias && pedido.accion == AccionAlias.poner.rawValue ? try contexto.modelos() : [:]
    }

    private static func cambiar(_ pedido: Pedido, _ contexto: ContextoOrdenApp, modelos: [String: String],
                                ensayo: Bool) throws -> Cambio {
        let pedido = pedido.sinMarcas
        let almacenes = AlmacenesPersonales(contexto.carpetas, ensayo: ensayo)
        var cambio = switch pedido.que {
        case .favoritos: try cambiarFavoritos(pedido, almacenes)
        case .alias: try cambiarAlias(pedido, almacenes, modelos: modelos)
        case .proyectos: try cambiarProyectos(pedido, almacenes)
        case .estilos: try cambiarEstilos(pedido, almacenes)
        case .glosario: try cambiarGlosario(pedido, almacenes)
        case .prompts: try cambiarPrompts(pedido, almacenes)
        case .memoria: try cambiarMemoria(pedido, almacenes)
        }
        guard cambio.antes != cambio.ahora else { throw ErrorOrdenApp(mensaje: t("nada-que-cambiar")) }
        cambio.huella = try huella(de: cambio, pedido)
        return cambio
    }

    /// Ata lo que se enseñó y la petición entera: nada de lo que se guarda puede cambiar entre preparar y aplicar.
    private static func huella(de cambio: Cambio, _ pedido: Pedido) throws -> String {
        var pedido = pedido
        pedido.huella = nil
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys]
        return huella(String(decoding: try codificador.encode(pedido) + codificador.encode(cambio), as: UTF8.self))
    }

    // MARK: - Ayudas comunes

    static func t(_ clave: String, _ argumentos: String...) -> String {
        let cadena = TextosZona02a.t("orden-personal.\(clave)")
        return argumentos.reduce(cadena) { parcial, argumento in
            parcial.range(of: "%@").map { parcial.replacingCharacters(in: $0, with: argumento) } ?? parcial
        }
    }

    /// El día en que pasó, como dato.
    static func dia(_ fecha: Date) -> String { String(FavoritoBrida.fechaAhora(fecha).prefix(10)) }

    static func exigir(_ valor: String?, _ campo: String) throws -> String {
        guard let limpio = valor?.trimmingCharacters(in: .whitespacesAndNewlines), !limpio.isEmpty else {
            throw ErrorOrdenApp(mensaje: t("falta", campo))
        }
        return limpio
    }

    static func opcion<Valor: RawRepresentable & CaseIterable>(
        _ valor: String?, _ campo: String, _ tipo: Valor.Type = Valor.self
    ) throws -> Valor? where Valor.RawValue == String {
        guard let valor, !valor.isEmpty else { return nil }
        guard let elegido = Valor(rawValue: valor) else {
            throw ErrorOrdenApp(mensaje: TextosZona02a.t("orden-app.valor", campo,
                                                         Valor.allCases.map(\.rawValue).joined(separator: ", ")))
        }
        return elegido
    }

    /// Ocho caracteres que un modelo copia sin equivocarse. No son los primeros del identificador: los estilos de
    /// fábrica empiezan igual.
    static func corto(_ id: UUID) -> String { huella(id.uuidString, caracteres: 8) }

    private static func huella(_ texto: String, caracteres: Int = 64) -> String {
        String(SHA256.hash(data: Data(texto.utf8)).map { String(format: "%02x", $0) }.joined().prefix(caracteres))
    }

    /// El que tiene ese id o se llama así; si no, el único cuyo nombre lleva lo pedido: «Krea» es «Krea 2 Raw». Con dos que encajan
    /// no se adivina.
    static func buscar<Elemento>(_ cual: String?, en lista: [Elemento], id: (Elemento) -> String,
                                 nombre: (Elemento) -> String) throws -> Elemento {
        let pedido = try exigir(cual, "cual")
        if let exacto = lista.first(where: { id($0).caseInsensitiveCompare(pedido) == .orderedSame }) { return exacto }
        let clave = ValidacionAliasModelo.clave(pedido), palabras = Set(Self.palabras(clave))
        var iguales = lista.filter { ValidacionAliasModelo.clave(nombre($0)) == clave }
        if iguales.isEmpty, !palabras.isEmpty {
            iguales = lista.filter { palabras.isSubset(of: Self.palabras(ValidacionAliasModelo.clave(nombre($0)))) }
        }
        guard iguales.count <= 1 else {
            throw ErrorOrdenApp(mensaje: t("varios", pedido, iguales.map(id).joined(separator: ", ")))
        }
        guard let unico = iguales.first else {
            // Sin enumerar lo guardado: es de la persona, y un nombre pudo escribirlo un texto de fuera. Quien lo consulta lo marca.
            throw ErrorOrdenApp(mensaje: t("no-esta", pedido) + (lista.isEmpty ? "" : " " + t("consulta-antes")))
        }
        return unico
    }

    private static func palabras(_ clave: String) -> [String] {
        clave.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Lo que cambia, campo a campo: solo las líneas que no quedan igual.
    static func diferencias(_ nombre: String, _ campos: [(clave: String, antes: String?, ahora: String?)]) -> Cambio {
        func lineas(_ valor: ((clave: String, antes: String?, ahora: String?)) -> String?) -> String {
            campos.filter { ($0.antes ?? "") != ($0.ahora ?? "") }.map { campo in
                let dicho = valor(campo).flatMap { $0.isEmpty ? nil : $0 } ?? t("vacio")
                return t("campo." + campo.clave) + ": " + dicho
            }.joined(separator: "\n")
        }
        return Cambio(nombre: nombre, antes: lineas { $0.antes }, ahora: lineas { $0.ahora })
    }
}

private extension OrdenPersonal.Pedido {
    /// Lo que escribe el Asistente lo lee después otro modelo, como instrucciones o dentro de un prompt: no puede
    /// traer marcas que abran un turno.
    var sinMarcas: Self {
        var limpio = self
        for campo in [\Self.nombre, \.texto, \.detalle, \.negativo, \.coleccion, \.modelo, \.resultado, \.documentos] {
            limpio[keyPath: campo] = self[keyPath: campo].map(MarcasDeTurno.quitar)
        }
        return limpio
    }
}

/// Dónde están los datos de la persona para una orden. `nil` si su disco no está conectado.
struct CarpetasPersonales {
    let datos: URL?
    let memoria: DirectorioMemoriaPersonasAsistente?
    var memoriaAnterior: DirectorioMemoriaPersonasAsistente?

    /// Las que usa la ventana de esta cuenta.
    static func deLaCuenta() -> CarpetasPersonales {
        let base = AlmacenBrida.base()
        return CarpetasPersonales(datos: base == BaseSegunTroncal.inerte ? nil : base, memoria: .porOmision(),
                                  memoriaAnterior: .legadoNVMe())
    }

    /// macOS no mira `HOME` para Application Support: con otra carpeta personal hay que resolverlas a partir de ella, o
    /// la orden cambiaría los datos de la cuenta.
    static func de(_ hogar: URL, entorno: [String: String]) -> CarpetasPersonales {
        let base = BaseSegunTroncal.calcular(
            porOmision: hogar.appending(path: "Library/Application Support/Brida"),
            destinos: .reales(carpetaPersonal: hogar), detector: DetectorVolumenesSistema())
        let memoria = RaizEstadoMemoria.resolver(entorno: entorno, home: hogar).map {
            DirectorioMemoriaPersonasAsistente(directorio: $0.appending(path: "asistente"))
        }
        return CarpetasPersonales(datos: base == BaseSegunTroncal.inerte ? nil : base, memoria: memoria)
    }
}

/// Los almacenes de la app sobre esas carpetas. En un ensayo hacen lo mismo, pero no escriben.
struct AlmacenesPersonales {
    let carpetas: CarpetasPersonales
    let ensayo: Bool

    init(_ carpetas: CarpetasPersonales, ensayo: Bool) {
        self.carpetas = carpetas
        self.ensayo = ensayo
    }

    private func datos() throws -> URL {
        guard let datos = carpetas.datos else { throw ErrorOrdenApp(mensaje: OrdenPersonal.t("sin-disco")) }
        return datos
    }

    private func comprobar(_ ilegible: Bool) throws {
        if ilegible { throw ErrorOrdenApp(mensaje: OrdenPersonal.t("ilegible")) }
    }

    func favoritos() throws -> AlmacenFavoritos {
        let almacen = ensayo
            ? AlmacenFavoritos(directorio: try datos(), deshacer: PilaDeshacer(), guardarDatos: { _, _ in })
            : AlmacenFavoritos(directorio: try datos(), deshacer: PilaDeshacer())
        try comprobar(almacen.ilegible)
        return almacen
    }

    func alias() throws -> AlmacenAliasModelos {
        let almacen = ensayo ? AlmacenAliasModelos(directorio: try datos(), guardarDatos: { _, _ in })
            : AlmacenAliasModelos(directorio: try datos())
        try comprobar(almacen.ilegible)
        return almacen
    }

    func proyectos() throws -> AlmacenProyectos {
        let repositorio = RepositorioProyectosLocal(
            archivo: try datos().appending(path: "proyectos/proyectos.json"),
            sesion: RepositorioProyectosLocal.sesionDelAsistente, ensayo: ensayo)
        let almacen = AlmacenProyectos(repositorio: repositorio, deshacer: PilaDeshacer())
        try comprobar(almacen.cargaFallida)
        return almacen
    }

    func estilos() throws -> AlmacenEstilosEstudio {
        let almacen = AlmacenEstilosEstudio(repositorio: RepositorioEstilosEstudio(
            directorio: try datos().appending(path: "estudio"), ensayo: ensayo))
        try comprobar(almacen.ilegible)
        return almacen
    }

    func glosario() throws -> AlmacenGlosarioPrompt {
        let almacen = AlmacenGlosarioPrompt(repositorio: RepositorioGlosarioPrompt(
            directorio: try datos().appending(path: "estudio"), ensayo: ensayo))
        try comprobar(almacen.ilegible)
        return almacen
    }

    func prompts() throws -> BibliotecaPromptsChat {
        let biblioteca = BibliotecaPromptsChat(repositorio: DirectorioBibliotecaChatVLM(
            directorio: try datos().appending(path: "biblioteca-chat"), ensayo: ensayo))
        biblioteca.recargar()
        try comprobar(biblioteca.ilegible)
        return biblioteca
    }

    func memoria() throws -> AlmacenMemoriaPersonas {
        guard let directorio = carpetas.memoria?.directorio else {
            throw ErrorOrdenApp(mensaje: ErrorMemoriaPersonasAsistente.volumenNoMontado.mensaje)
        }
        let almacen = AlmacenMemoriaPersonas(
            repositorio: DirectorioMemoriaPersonasAsistente(directorio: directorio, ensayo: ensayo),
            legado: carpetas.memoriaAnterior.map { DirectorioMemoriaPersonasAsistente(directorio: $0.directorio, ensayo: ensayo) })
        try comprobar(almacen.ilegible)
        return almacen
    }
}

/// El aviso entre la orden y la Brida abierta. No dice qué ha cambiado: la app vuelve a leer sus archivos.
enum AvisoPersonal {
    private static let nombre = Notification.Name("app.brida.datos-de-la-persona-cambiados")
    /// Dentro de la app, para los almacenes que no son únicos: hay un chat por ventana.
    nonisolated static let releido = Notification.Name("brida.datos-de-la-persona.releer")

    private static var emisor: String { Bundle.main.bundleIdentifier ?? "brida" }

    static func publicar() {
        DistributedNotificationCenter.default().postNotificationName(
            nombre, object: emisor, userInfo: nil, deliverImmediately: true)
    }

    private static var escucha: AnyCancellable?

    /// Escucha mientras viva la app, haya o no una ventana abierta.
    static func escuchar(_ alLlegar: @escaping @MainActor () -> Void) {
        escucha = DistributedNotificationCenter.default().publisher(for: nombre, object: emisor as NSString)
            .receive(on: RunLoop.main)
            .sink { _ in MainActor.assumeIsolated(alLlegar) }
    }

    /// Pone al día lo que está en memoria en la app abierta.
    static func releer(favoritos: AlmacenFavoritos, alias: AlmacenAliasModelos = .compartido,
                       proyectos: AlmacenProyectos = .compartido, estilos: AlmacenEstilosEstudio = .compartido,
                       glosario: AlmacenGlosarioPrompt = .compartido, memoria: AlmacenMemoriaPersonas = .compartido,
                       centro: NotificationCenter = .default) {
        favoritos.recargar()
        alias.recargar()
        proyectos.cargar()
        estilos.recargar()
        glosario.recargar()
        memoria.recargar()
        centro.post(name: releido, object: nil)
    }
}

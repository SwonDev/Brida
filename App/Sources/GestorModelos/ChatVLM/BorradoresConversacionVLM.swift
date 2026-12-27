//
//  BorradoresConversacionVLM.swift — lo escrito y sin enviar de cada conversación
//
//  Cada conversación guarda lo suyo, y la nueva también: cambiar de una a otra no borra nada. Los de la ventana principal y los de
//  conversaciones que ya existen van a un archivo; lo que se escribe en una conversación nueva de otra ventana solo vive
//  mientras esa ventana, para que dos no se pisen. Con la misma conversación abierta en dos, cada una lleva su cuadro: lo de una
//  no pisa ni borra lo de la otra. En modo seguro no se lee ni se escribe nada.
//

import Foundation
import GestorModelosCore

struct BorradorConversacionVLM: Codable, Sendable, Equatable {
    var texto = ""
    var adjuntos: [ReferenciaImagenConversacionVLM] = []
    var documentos: [AdjuntoDocumentoConversacionVLM] = []
    /// El mensaje ya enviado que se estaba editando.
    var edicion: EdicionPendienteVLM?

    var vacio: Bool { texto.allSatisfy(\.isWhitespace) && adjuntos.isEmpty && documentos.isEmpty && edicion == nil }
    var rutasDeImagenes: [String] { (adjuntos + (edicion?.adjuntos ?? [])).map(\.ruta) }

    /// Los dos en uno, sin repetir lo que ya está.
    func junto(a otro: Self) -> Self {
        var junto = self
        junto.sumar(otro.texto, otro.adjuntos, otro.documentos)
        if let suya = otro.edicion {
            if edicion == nil { junto.edicion = suya } else if suya != edicion { junto.sumar(suya.texto, suya.adjuntos, suya.documentos) }
        }
        return junto
    }

    /// Lo que se editaba, como texto sin enviar: su mensaje ya no está.
    var sinEdicion: Self {
        guard let edicion else { return self }
        var suelto = self
        suelto.edicion = nil
        suelto.sumar(edicion.texto, edicion.adjuntos, edicion.documentos)
        return suelto
    }

    private mutating func sumar(_ otro: String, _ imagenes: [ReferenciaImagenConversacionVLM], _ archivos: [AdjuntoDocumentoConversacionVLM]) {
        if texto.allSatisfy(\.isWhitespace) || otro.contains(texto) { texto = otro.allSatisfy(\.isWhitespace) ? texto : otro }
        else if !otro.allSatisfy(\.isWhitespace), !texto.contains(otro) { texto += "\n\n" + otro }
        adjuntos += imagenes.filter { nueva in !adjuntos.contains { $0.id == nueva.id } }
        documentos += archivos.filter { nuevo in !documentos.contains { $0.id == nuevo.id } }
    }
}

struct EdicionPendienteVLM: Codable, Sendable, Equatable {
    var mensaje: UUID
    var texto: String
    var adjuntos: [ReferenciaImagenConversacionVLM]
    var documentos: [AdjuntoDocumentoConversacionVLM]
}

@MainActor
final class BorradoresConversacionVLM {
    /// La clave de la conversación nueva de la ventana principal.
    static let nueva = "nueva"
    static let compartidos = BorradoresConversacionVLM(archivo: {
        AlmacenRecuperacionEstudio.compartido.directorio.appendingPathComponent("borradores-chat.json", isDirectory: false)
    })
    private static let version = 1

    private struct Documento: Codable {
        let version: Int
        var borradores: [String: BorradorConversacionVLM]
        /// Dónde se escribió lo último: al volver a abrir Brida se sigue por ahí.
        var ultimo: String?
    }

    private let archivo: () -> URL?
    private let modoSeguro: () -> Bool
    private struct EnCuadro {
        weak var ventana: AnyObject?
        var borrador: BorradorConversacionVLM
    }

    /// Los que no tiene ninguna ventana en su cuadro.
    private var sueltos: [String: BorradorConversacionVLM] = [:]
    private var enCuadros: [String: [EnCuadro]] = [:]
    private var ultimo: String?
    private var leido = false
    private var escritura: Task<Void, Never>?
    /// Por qué no se ha podido guardar lo último, si no se ha podido.
    private(set) var aviso: String?

    /// Sin archivo, viven en memoria.
    init(modoSeguro: @escaping () -> Bool = { ModoSeguro.activoGlobal }, archivo: @escaping () -> URL? = { nil }) {
        self.archivo = archivo
        self.modoSeguro = modoSeguro
    }

    static func clave(_ conversacion: UUID?, nueva: String = nueva) -> String { conversacion?.uuidString ?? nueva }

    /// Todo lo que hay sin enviar en esa conversación, esté o no en el cuadro de alguna ventana.
    func borrador(_ clave: String) -> BorradorConversacionVLM? {
        leer()
        return juntos(clave)
    }

    private func juntos(_ clave: String) -> BorradorConversacionVLM? {
        ([sueltos[clave]].compactMap(\.self) + (enCuadros[clave] ?? []).map(\.borrador)).reduce(nil) { $0?.junto(a: $1) ?? $1 }
    }

    private var todos: [String: BorradorConversacionVLM] {
        Set(sueltos.keys).union(enCuadros.keys).reduce(into: [:]) { $0[$1] = juntos($1) }
    }

    /// Lo que esperaba en esa conversación pasa al cuadro de `ventana`. Lo que otra tiene en el suyo se queda en él.
    func tomar(_ clave: String, para ventana: AnyObject) -> BorradorConversacionVLM? {
        leer()
        var cuadros = enCuadros[clave] ?? []
        for cerrado in cuadros where cerrado.ventana == nil || cerrado.ventana === ventana {
            sueltos[clave] = sueltos[clave]?.junto(a: cerrado.borrador) ?? cerrado.borrador
        }
        cuadros.removeAll { $0.ventana == nil || $0.ventana === ventana }
        let tomado = sueltos.removeValue(forKey: clave)
        if let tomado { cuadros.append(EnCuadro(ventana: ventana, borrador: tomado)) }
        enCuadros[clave] = cuadros.isEmpty ? nil : cuadros
        return tomado
    }

    /// La ventana deja esa conversación: lo suyo espera a quien la abra.
    func soltar(_ clave: String, de ventana: AnyObject) {
        guard let suyo = enCuadros[clave]?.first(where: { $0.ventana === ventana })?.borrador else { return }
        poner(nil, en: clave, de: ventana)
        sueltos[clave] = sueltos[clave]?.junto(a: suyo) ?? suyo
        programar()
    }

    /// La conversación en la que se escribió lo último, si se quedó sin enviar.
    var ultimaConversacion: UUID? {
        leer()
        return ultimo.flatMap { juntos($0) == nil ? nil : UUID(uuidString: $0) }
    }

    /// Todas las imágenes que esperan en algún cuadro. Nada si no se ha podido leer el archivo: entonces no se sabe.
    var rutasDeImagenes: Set<String>? {
        leer()
        guard leido else { return nil }
        return Set(todos.values.flatMap(\.rutasDeImagenes))
    }

    func guardar(_ borrador: BorradorConversacionVLM, en clave: String, de ventana: AnyObject) {
        leer()
        let nuevo = borrador.vacio ? nil : borrador
        guard enCuadros[clave]?.first(where: { $0.ventana === ventana })?.borrador != nuevo else { return }
        poner(nuevo, en: clave, de: ventana)
        ultimo = nuevo == nil ? (ultimo == clave && juntos(clave) == nil ? nil : ultimo) : clave
        programar()
    }

    /// Suma algo a lo que espera en una conversación que ya no está en el cuadro de quien lo trae.
    func sumar(_ borrador: BorradorConversacionVLM, en clave: String) {
        leer()
        sueltos[clave] = sueltos[clave]?.junto(a: borrador) ?? borrador
        programar()
    }

    private func poner(_ borrador: BorradorConversacionVLM?, en clave: String, de ventana: AnyObject) {
        var cuadros = (enCuadros[clave] ?? []).filter { $0.ventana !== ventana }
        if let borrador { cuadros.append(EnCuadro(ventana: ventana, borrador: borrador)) }
        enCuadros[clave] = cuadros.isEmpty ? nil : cuadros
    }

    func quitar(_ claves: some Sequence<String>) {
        leer()
        for clave in claves where sueltos[clave] != nil || enCuadros[clave] != nil {
            (sueltos[clave], enCuadros[clave]) = (nil, nil)
            if ultimo == clave { ultimo = nil }
            programar()
        }
    }

    /// Quita los de conversaciones que ya no están.
    func conservar(_ vivas: Set<UUID>) {
        leer()
        quitar(todos.keys.filter { clave in UUID(uuidString: clave).map { !vivas.contains($0) } ?? false })
    }

    private func leer() {
        guard !leido, !modoSeguro() else { return }
        leido = true
        guard let archivo = archivo(), FileManager.default.fileExists(atPath: archivo.path) else { return }
        do {
            let documento = try JSONDecoder().decode(Documento.self, from: Data(contentsOf: archivo))
            guard documento.version == Self.version else { throw ErrorRepositorioConversacionesVLM.versionNoCompatible(documento.version) }
            // Lo que se haya escrito ya en esta sesión manda.
            sueltos.merge(documento.borradores) { ahora, _ in ahora }
            ultimo = ultimo ?? documento.ultimo
        } catch is CocoaError {
            // El disco no lo da: no se escribe encima.
            leido = false
        } catch {
            _ = AlmacenBrida.apartarDanado(archivo)
        }
    }

    private func programar() {
        escritura?.cancel()
        guard archivo() != nil else { return }
        // Una pausa, para no escribir en cada tecla.
        escritura = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            self?.escribir()
        }
    }

    /// Lo escribe ya.
    func escribir() {
        escritura?.cancel()
        guard leido, !modoSeguro(), let archivo = archivo() else { return }
        let suyos = todos.filter { $0.key == Self.nueva || UUID(uuidString: $0.key) != nil }
        do {
            let gestor = FileManager.default
            guard !suyos.isEmpty else {
                if gestor.fileExists(atPath: archivo.path) { try gestor.removeItem(at: archivo) }
                aviso = nil
                return
            }
            try gestor.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(Documento(version: Self.version, borradores: suyos, ultimo: ultimo)).write(to: archivo, options: .atomic)
            try gestor.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archivo.path)
            aviso = nil
        } catch {
            aviso = TextosZona02a.t("zona02a.almacenborradoresmensajeswift.002")
        }
    }
}

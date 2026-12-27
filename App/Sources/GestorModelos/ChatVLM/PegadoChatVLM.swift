//
//  PegadoChatVLM.swift — lo que se pega en el cuadro del chat y no cabe en él: archivos, imágenes y textos muy largos
//
//  Una imagen copiada no tiene archivo, y la conversación solo guarda rutas: se escribe en una carpeta de Brida que solo lee la
//  persona, y se borra cuando ninguna conversación ni ningún borrador la usa.
//

import AppKit
import GestorModelosCore
import ImageIO
import UniformTypeIdentifiers

/// Cuánto texto se admite. El tope sigue a la ventana del modelo cuando se conoce.
nonisolated enum LimitesTextoChatVLM {
    /// Lo que se escribe en el mensaje; lo que pase de aquí va como archivo adjunto.
    static let enMensaje = 8_000
    static let sinContexto = LimitesLecturaAdjunto().caracteres
    static let maximo = 120_000
    /// Letras por token, por lo bajo.
    private static let letrasPorToken = 3

    /// Un archivo, como mucho, media ventana.
    static func porAdjunto(contexto: Int?) -> Int {
        guard let contexto, contexto > 0 else { return sinContexto }
        return min(max(min(contexto, maximo) * letrasPorToken / 2, enMensaje), maximo)
    }

    /// Entre todos dejan un cuarto de la ventana para la conversación y la respuesta.
    static func entreTodos(contexto: Int?) -> Int {
        guard let contexto, contexto > 0 else { return sinContexto * 4 }
        return min(max(min(contexto, maximo * 4) * letrasPorToken * 3 / 4, enMensaje), maximo * 4)
    }
}

enum PegadoChatVLM: Equatable {
    case archivos([URL])
    case imagen(Data)
    case textoLargo(String)

    /// Lo que hay en el portapapeles, si no es un texto que quepa en el cuadro. Si la imagen viene con su texto, como al copiar de una
    /// página o de un documento, manda el texto; si ese texto es solo su dirección, como al copiar una imagen de Safari, manda ella.
    static func leer(_ portapapeles: NSPasteboard = .general) -> PegadoChatVLM? {
        let archivos = portapapeles.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !archivos.isEmpty { return .archivos(archivos) }
        let imagen = portapapeles.data(forType: .png) ?? portapapeles.data(forType: .tiff)
        if let texto = portapapeles.string(forType: .string), !texto.isEmpty, imagen == nil || !esDireccion(texto) {
            return texto.count > LimitesTextoChatVLM.enMensaje ? .textoLargo(texto) : nil
        }
        return imagen.map(PegadoChatVLM.imagen)
    }

    private static func esDireccion(_ texto: String) -> Bool {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.contains(where: \.isWhitespace), let url = URL(string: limpio), let esquema = url.scheme?.lowercased() else { return false }
        return ["http", "https", "data", "blob"].contains(esquema)
    }
}

nonisolated enum ErrorImagenPegada: Error { case noEsImagen, demasiadoGrande }

/// La carpeta de las imágenes pegadas.
nonisolated struct ImagenesPegadasChat: Sendable {
    /// Más que esto no se lee: es más de lo que ocupa una captura de una pantalla de 6K sin comprimir.
    static let maximoEntrada = 128 * 1024 * 1024
    @RutaDeBrida private var directorio: URL

    init(directorio: URL? = nil) {
        _directorio = RutaDeBrida(directorio ?? AlmacenBrida.base().appendingPathComponent("imagenes-pegadas", isDirectory: true))
    }

    /// Escribe la imagen en PNG, o en JPEG si en PNG no cabría en una petición.
    func guardar(_ datos: Data, nombre: String) throws -> URL {
        guard datos.count <= Self.maximoEntrada else { throw ErrorImagenPegada.demasiadoGrande }
        guard let mapa = NSBitmapImageRep(data: datos), let png = mapa.representation(using: .png, properties: [:]) else {
            throw ErrorImagenPegada.noEsImagen
        }
        let cabe = png.count <= ErrorChatVLM.maximoImagen
        let salida = cabe ? png : try ImagenChatVLM.transcodificarAJPEG(png, nombre: nombre, maximo: ErrorChatVLM.maximoImagen)
        return try escribir(salida, nombre: nombre, extension: cabe ? "png" : "jpg")
    }

    /// Escribe tal cual una imagen que trae una copia de seguridad, si es un PNG o un JPEG que se puede abrir.
    func restaurar(_ datos: Data, nombre: String) throws -> URL {
        guard datos.count <= ErrorChatVLM.maximoImagen else { throw ErrorImagenPegada.demasiadoGrande }
        guard let fuente = CGImageSourceCreateWithData(datos as CFData, nil), let tipo = CGImageSourceGetType(fuente) as String?,
              CGImageSourceGetStatus(fuente) == .statusComplete, CGImageSourceCopyPropertiesAtIndex(fuente, 0, nil) != nil,
              let suya = [UTType.png.identifier: "png", UTType.jpeg.identifier: "jpg"][tipo] else { throw ErrorImagenPegada.noEsImagen }
        return try escribir(datos, nombre: nombre, extension: suya)
    }

    private func escribir(_ salida: Data, nombre: String, extension suya: String) throws -> URL {
        let gestor = FileManager.default
        try gestor.createDirectory(at: directorio, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try gestor.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directorio.path)
        let identidad = UUID().uuidString.prefix(8).lowercased()
        let destino = directorio.appendingPathComponent("\(nombre) \(identidad).\(suya)", isDirectory: false)
        try salida.write(to: destino, options: .atomic)
        try gestor.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destino.path)
        return destino
    }

    func esSuya(_ ruta: String) -> Bool {
        URL(fileURLWithPath: ruta).standardizedFileURL.deletingLastPathComponent().path == directorio.standardizedFileURL.path
    }

    /// Dónde está ahora. Al llevar los archivos de Brida a otro disco la imagen viaja, y la conversación guarda la ruta de antes.
    func actual(_ ruta: String) -> String {
        let gestor = FileManager.default, antes = URL(fileURLWithPath: ruta)
        guard !esSuya(ruta), antes.deletingLastPathComponent().lastPathComponent == directorio.lastPathComponent,
              !gestor.fileExists(atPath: ruta) else { return ruta }
        let aqui = directorio.appendingPathComponent(antes.lastPathComponent, isDirectory: false).path
        return gestor.fileExists(atPath: aqui) ? aqui : ruta
    }

    /// La imagen, si es de esta carpeta. Se lee por aquí y no por su marcador de macOS, que sigue señalando al disco de antes.
    func propia(_ ruta: String) -> URL? {
        let aqui = actual(ruta)
        return esSuya(aqui) ? URL(fileURLWithPath: aqui) : nil
    }

    /// Borra las que nadie usa. Con `solo`, únicamente entre esas; sin él, las que llevan más de un día sin usarse.
    func limpiar(enUso: Set<String>, solo: Set<String>? = nil, ahora: Date = .now) throws {
        let gestor = FileManager.default
        guard gestor.fileExists(atPath: directorio.path) else { return }
        let usadas = Set(enUso.map { URL(fileURLWithPath: $0).lastPathComponent })
        let elegidas = solo.map { Set($0.filter(esSuya).map { URL(fileURLWithPath: $0).lastPathComponent }) }
        for archivo in try gestor.contentsOfDirectory(at: directorio, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]) {
            let nombre = archivo.lastPathComponent
            guard !usadas.contains(nombre), elegidas?.contains(nombre) ?? true else { continue }
            let valores = try archivo.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard valores.isRegularFile == true else { continue }
            if elegidas == nil, ahora.timeIntervalSince(valores.contentModificationDate ?? ahora) < 86_400 { continue }
            try gestor.removeItem(at: archivo)
        }
    }
}

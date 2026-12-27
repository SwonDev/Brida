//
//  ModeloX.swift — publicaciones de X guardadas en Brida: datos, procedencia y captura validada
//
//  Solo texto plano, enlaces salientes y medios https. Nada de HTML, cookies ni datos de la
//  sesión de X: esa sesión vive en su propio almacén de WebKit.
//

import Foundation

/// Una publicación de X tal como se guarda.
public struct PublicacionX: Codable, Equatable, Hashable, Sendable {
    /// Usuario sin «@», tal como aparece en la URL.
    public let usuario: String
    /// Identificador numérico del tweet.
    public let identificador: String
    /// Clave canónica `https://x.com/<usuario>/status/<id>`.
    public let urlCanonica: String
    public let texto: String
    /// Fecha de publicación, si el script pudo leerla.
    public let fecha: Date?
    public let medios: [URL]
    public let enlaces: [EnlaceX]
    /// La publicación de otra persona que esta cita, si la página la enseñaba.
    public var cita: CitaX? = nil

    /// El enlace con el que se guardó no decía de quién era.
    public var sinAutor: Bool { URLCanonicaX.esSinUsuario(usuario) }

    /// Solo se conoce lo que da el menú Compartir: el enlace y, a veces, un texto.
    var esSoloCompartida: Bool { fecha == nil && medios.isEmpty && enlaces.isEmpty }

    /// Con lo que trae otra captura de la misma publicación y a esta le falta: el autor, o lo que se ve en la
    /// página y el menú Compartir no da. El texto que ya había se conserva cuando la otra no trae ninguno.
    func completada(con otra: PublicacionX) -> PublicacionX {
        guard identificador == otra.identificador else { return self }
        let faltaAutor = sinAutor && !otra.sinAutor
        let faltaTexto = esSoloCompartida && (!otra.esSoloCompartida || (texto.isEmpty && !otra.texto.isEmpty))
        let faltanImagenes = medios.isEmpty && !otra.medios.isEmpty
        // Lo que se guardó con enlaces acortados aprende adónde van.
        let faltanDestinos = !otra.enlaces.isEmpty && otra.enlaces.count(where: \.acortado) < enlaces.count(where: \.acortado)
        let faltaCita = cita == nil && otra.cita != nil
        guard faltaAutor || faltaTexto || faltanImagenes || faltanDestinos || faltaCita else { return self }
        let conAutor = faltaAutor ? otra : self
        let conTexto = (faltaAutor || faltaTexto) && !otra.texto.isEmpty ? otra : self
        return PublicacionX(usuario: conAutor.usuario, identificador: identificador, urlCanonica: conAutor.urlCanonica,
                            texto: conTexto.texto, fecha: otra.fecha ?? fecha,
                            medios: otra.medios.isEmpty ? medios : otra.medios,
                            enlaces: otra.enlaces.isEmpty ? enlaces : otra.enlaces, cita: cita ?? otra.cita)
    }
}

/// Una publicación citada dentro de otra: quién, cuál y qué decía.
public struct CitaX: Codable, Equatable, Hashable, Sendable {
    public static let maximoTexto = 4_000
    public let usuario: String
    public let urlCanonica: String
    public let texto: String

    /// `nil` si el enlace no es de una publicación de X o no dice nada.
    public init?(url: String, texto: String) {
        let limpio = String(texto.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maximoTexto))
        guard let tweet = URLCanonicaX.tweet(de: url), !limpio.isEmpty else { return nil }
        (usuario, urlCanonica, self.texto) = (tweet.usuario, URLCanonicaX.clave(tweet), limpio)
    }

    var esValida: Bool { CitaX(url: urlCanonica, texto: texto) == self }
}

/// Enlace saliente de una publicación. Un enlace acortado por X (`t.co`) se marca: su destino real
/// no se conoce sin red, así que no se presenta como si lo fuera.
public struct EnlaceX: Codable, Equatable, Hashable, Sendable {
    public let url: URL
    public let acortado: Bool
}

/// Cómo llegó un elemento al almacén.
public enum OrigenCapturaX: String, Codable, Sendable {
    /// El usuario pulsó «Guardar en Brida» en esa publicación.
    case botonBrida
    /// El usuario eligió Brida en el menú Compartir de macOS.
    case hojaCompartir
    /// El usuario pidió traer sus marcadores de X, desde la sección o al Asistente.
    case marcadorX
    /// El usuario pidió guardar un enlace que tenía copiado.
    case enlaceCopiado
}

/// De dónde sale un elemento: cuándo, desde qué página y con qué selectores.
public struct ProcedenciaX: Codable, Equatable, Sendable {
    public let origen: OrigenCapturaX
    public let capturadaEn: Date
    /// URL canónica de la publicación desde la que se guardó, o `https://x.com` si la página no era una publicación.
    public let paginaOrigen: String
    /// Versión del módulo de selectores que extrajo los datos.
    public let versionSelectores: String
}

/// Elemento guardado: una publicación, las respuestas de su hilo y su procedencia.
public struct ElementoX: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    /// URL canónica de la publicación raíz.
    public let clave: String
    public var coleccion: String
    public let raiz: PublicacionX
    /// Respuestas consecutivas del mismo autor, en orden.
    public let respuestas: [PublicacionX]
    public let procedencia: ProcedenciaX
    /// Marcador de Brida. `nil` hasta que el usuario marca el elemento; el archivo sigue en versión 1 mientras no haya ninguno.
    public var marcador: MarcadorBridaX? = nil
    /// Se trajo de los marcadores de X y, al volver a recorrerlos, ya no estaba.
    public var fueraDeX: Bool? = nil

    /// Raíz y respuestas.
    public var publicaciones: [PublicacionX] { [raiz] + respuestas }

    /// No trae nada que leer: se compartió solo el enlace.
    public var soloEnlace: Bool {
        publicaciones.allSatisfy { $0.texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.enlaces.isEmpty }
    }

    /// La primera imagen de la publicación, en su tamaño pequeño y solo del servidor de imágenes de X.
    public var miniatura: URL? { publicaciones.lazy.flatMap(\.medios).compactMap(MedioX.init).first?.pequena }

    /// Las imágenes y las carátulas de sus vídeos, sin repetir.
    public var imagenes: [MedioX] {
        var vistas = Set<URL>()
        return publicaciones.flatMap(\.medios).compactMap(MedioX.init).filter { vistas.insert($0.pequena).inserted }
    }
}

/// Una imagen de una publicación o la carátula de un vídeo suyo. Solo del servidor de imágenes de X.
public struct MedioX: Equatable, Identifiable, Sendable {
    public let pequena: URL
    public let grande: URL
    /// X guarda la carátula de cada vídeo en una carpeta propia; el vídeo no se descarga.
    public let esVideo: Bool
    public var id: URL { pequena }

    public init?(_ medio: URL) {
        guard PoliticaImagenes.permiteInicial(medio), medio.host?.lowercased() == PoliticaImagenes.hostX,
              let pequena = Self.tamano("small", de: medio), let grande = Self.tamano("large", de: medio) else { return nil }
        self.pequena = pequena
        self.grande = grande
        esVideo = medio.pathComponents.contains { ["ext_tw_video_thumb", "amplify_video_thumb", "tweet_video_thumb"].contains($0) }
    }

    private static func tamano(_ nombre: String, de medio: URL) -> URL? {
        guard var partes = URLComponents(url: medio, resolvingAgainstBaseURL: false) else { return nil }
        if let parametros = partes.queryItems, parametros.contains(where: { $0.name == "name" }) {
            partes.queryItems = parametros.map { $0.name == "name" ? URLQueryItem(name: "name", value: nombre) : $0 }
        }
        return partes.url
    }
}

/// Captura ya validada, lista para guardarse.
public struct CapturaX: Equatable, Sendable {
    public let raiz: PublicacionX
    public let respuestas: [PublicacionX]
    public let paginaOrigen: String
    public let versionSelectores: String
}

extension CapturaX {
    /// Captura de una publicación compartida desde macOS: solo se conocen su enlace y su texto.
    /// `nil` si el enlace no es de una publicación de X.
    /// La de un enlace suelto: solo dice qué publicación es.
    public init?(enlace: String) {
        self.init(compartida: EnvioCompartidoX(url: enlace, texto: ""))
    }

    public init?(compartida envio: EnvioCompartidoX) {
        guard let tweet = URLCanonicaX.tweet(de: envio.url) else { return nil }
        let urlCanonica = URLCanonicaX.clave(tweet)
        self.init(
            raiz: PublicacionX(usuario: tweet.usuario, identificador: tweet.identificador, urlCanonica: urlCanonica,
                               texto: envio.texto, fecha: nil, medios: [], enlaces: []),
            respuestas: [], paginaOrigen: urlCanonica, versionSelectores: "hoja-compartir-1")
    }
}

/// Por qué una captura no es fiable. Cada motivo se muestra al usuario como «captura de X no disponible».
public enum MotivoRoturaX: Error, Equatable, Sendable {
    /// Hay artículos en la página, pero ninguno expone su enlace permanente.
    case estructuraCambiada
    /// La publicación no tiene una identidad válida (usuario o enlace).
    case sinIdentidad
    /// La publicación no tiene texto ni medios.
    case sinContenido
}

public enum ErrorCapturaX: Error, Equatable, Sendable {
    /// El mensaje no tiene el formato del script.
    case formatoNoReconocido
    case noDisponible(MotivoRoturaX)
}

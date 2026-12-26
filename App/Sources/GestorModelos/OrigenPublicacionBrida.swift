//
//  OrigenPublicacionBrida.swift — de qué repositorio salió esta copia de Brida
//
//  El guion de publicación escribe en Info.plist el repositorio y la clave pública
//  de sus publicaciones. Una copia compilada en local no lleva ninguno de los dos:
//  no tiene dónde buscar versiones nuevas y Ajustes lo explica así.
//

import Foundation

nonisolated struct OrigenPublicacionBrida: Sendable, Equatable {
    static let claveInfoRepositorio = "BridaPublicacionesRepositorio"
    static let claveInfoClavePublica = "BridaPublicacionesClavePublica"

    let repositorio: String
    let clavePublica: String

    /// `nil` cuando el paquete no declara un repositorio con la forma correcta o no trae la clave
    /// con la que comprobarlo: sin clave, quien controlara el repositorio podría colar su paquete.
    init?(info: [String: Any]?) {
        let repositorio = (info?[Self.claveInfoRepositorio] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let clavePublica = (info?[Self.claveInfoClavePublica] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard ConfiguracionActualizacionBrida.repositorioValido(repositorio),
              Data(base64Encoded: clavePublica)?.count == 32 else { return nil }
        self.repositorio = repositorio
        self.clavePublica = clavePublica
    }

    /// GitHub no distingue mayúsculas en los nombres.
    func esElRepositorio(_ otro: String) -> Bool {
        repositorio.caseInsensitiveCompare(otro) == .orderedSame
    }
}

extension ConfiguracionActualizacionBrida {
    /// Manda el repositorio que haya escrito la persona; sin él, el de la publicación de la que viene la
    /// copia. La clave de una copia publicada es siempre la que trae el paquete: así, ni otro repositorio
    /// ni unas preferencias cambiadas instalan nada que no haya firmado el proyecto. Una copia sin
    /// certificado no tiene otra defensa, porque su firma local no la ata a nadie. Una compilación propia
    /// usa la clave que escriba la persona.
    static func vigente(origen: OrigenPublicacionBrida?, preferencias: UserDefaults,
                        prueba: PruebaActualizacionBrida? = .actual)
        -> ConfiguracionActualizacionBrida {
        var configuracion = ConfiguracionActualizacionBrida()
        if let prueba { configuracion.baseAPI = prueba.servidor }
        let elegido = preferencias.string(forKey: AlmacenActualizacionBrida.claveRepositorio) ?? ""
        if let origen {
            configuracion.repositorio = elegido.isEmpty || origen.esElRepositorio(elegido) ? origen.repositorio : elegido
            configuracion.clavePublica = origen.clavePublica
        } else {
            configuracion.repositorio = elegido
            configuracion.clavePublica = preferencias.string(forKey: AlmacenActualizacionBrida.claveClavePublica) ?? ""
        }
        return configuracion
    }
}

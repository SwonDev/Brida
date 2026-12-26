//
//  ProteccionAlmacenX.swift — puerta única del borrado del almacén de X
//
//  El almacén de la Brida real no se borra desde una prueba, una ranura ni una copia de
//  desarrollo. Todo borrado o vaciado pasa por `PuertaBorradoAlmacenX`: si el almacén es el
//  de producción y el proceso no es la app real interactiva, la operación se rechaza antes
//  de tocar WebKit y queda registrada. El identificador de producción es privado; un doble
//  del clasificador en pruebas solo puede provocar un rechazo, nunca un borrado.
//

import Foundation
import GestorModelosCore
import OSLog
import WebKit

/// Clasifica un almacén como el de producción. La implementación real compara con el UUID
/// privado; las pruebas pueden usar un doble para ejercitar el rechazo sin conocerlo.
@MainActor
protocol ClasificadorAlmacenX {
    func esProduccion(_ identificador: UUID) -> Bool
}

@MainActor
private struct ClasificadorAlmacenProduccion: ClasificadorAlmacenX {
    func esProduccion(_ identificador: UUID) -> Bool {
        AlmacenWebX.esAlmacenDeProduccion(identificador)
    }
}

/// Operaciones destructivas del almacén. La implementación real es la única que llama a las
/// APIs de borrado de WebKit; el resto del código usa `PuertaBorradoAlmacenX`.
@MainActor
protocol OperacionesAlmacenX {
    func cookies(de identificador: UUID) async -> [HTTPCookie]
    func borrarCookie(_ cookie: HTTPCookie, de identificador: UUID) async
    func vaciarDatos(de identificador: UUID) async
    func retirarAlmacen(_ identificador: UUID) async throws
}

@MainActor
private struct OperacionesAlmacenWebKit: OperacionesAlmacenX {
    let almacenInyectado: WKWebsiteDataStore?

    init(almacenInyectado: WKWebsiteDataStore? = nil) {
        self.almacenInyectado = almacenInyectado
    }

    private func almacen(para identificador: UUID) -> WKWebsiteDataStore {
        almacenInyectado ?? WKWebsiteDataStore(forIdentifier: identificador)
    }

    func cookies(de identificador: UUID) async -> [HTTPCookie] {
        await almacen(para: identificador).httpCookieStore.allCookies()
    }

    func borrarCookie(_ cookie: HTTPCookie, de identificador: UUID) async {
        await almacen(para: identificador).httpCookieStore.deleteCookie(cookie)
    }

    func vaciarDatos(de identificador: UUID) async {
        await almacen(para: identificador)
            .removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    func retirarAlmacen(_ identificador: UUID) async throws {
        if let almacenInyectado {
            if let id = almacenInyectado.identifier {
                try await WKWebsiteDataStore.remove(forIdentifier: id)
            }
            return
        }
        try await WKWebsiteDataStore.remove(forIdentifier: identificador)
    }
}

/// El borrado se rechazó porque el almacén es el de producción y el proceso no es la app real.
struct BorradoAlmacenRechazado: LocalizedError, Equatable {
    var errorDescription: String? {
        TextosZona02d.t("x.almacen.borrado-rechazado")
    }
}

/// Puerta de todo borrado del almacén de X. El contexto de ejecución se consulta al proceso
/// real y no se inyecta: un doble solo puede clasificar un almacén como producción, y eso
/// únicamente añade un rechazo.
@MainActor
struct PuertaBorradoAlmacenX {
    let identificador: UUID
    private let identificadorAlmacenInyectado: UUID?
    private let clasificador: any ClasificadorAlmacenX
    private let operaciones: any OperacionesAlmacenX
    private let registrar: @MainActor (String) -> Void

    /// Las implementaciones reales son privadas del archivo: fuera de aquí no se puede
    /// construir una puerta que hable con WebKit sin pasar por la comprobación. Las pruebas
    /// inyectan un clasificador y unas operaciones espía, o un almacén no persistente.
    init(
        identificador: UUID,
        clasificador: (any ClasificadorAlmacenX)? = nil,
        operaciones: (any OperacionesAlmacenX)? = nil,
        almacenWebKit: WKWebsiteDataStore? = nil,
        registrar: @escaping @MainActor (String) -> Void = ProteccionAlmacenX.registrarRechazo
    ) {
        self.identificador = identificador
        self.identificadorAlmacenInyectado = almacenWebKit?.identifier
        self.clasificador = clasificador ?? ClasificadorAlmacenProduccion()
        self.operaciones = operaciones ?? OperacionesAlmacenWebKit(almacenInyectado: almacenWebKit)
        self.registrar = registrar
    }

    /// Vacía cookies y datos del almacén. Único punto de la app que llama a `removeData`.
    func vaciar() async throws {
        try exigirPermiso()
        for cookie in await operaciones.cookies(de: identificador) {
            await operaciones.borrarCookie(cookie, de: identificador)
        }
        await operaciones.vaciarDatos(de: identificador)
    }

    /// Retira el almacén entero. Único punto de la app que llama a `remove(forIdentifier:)`.
    func retirar() async throws {
        try exigirPermiso()
        try await operaciones.retirarAlmacen(identificador)
    }

    /// Lectura de cookies, sin borrar. No necesita la puerta.
    func cookies() async -> [HTTPCookie] {
        await operaciones.cookies(de: identificador)
    }

    private func exigirPermiso() throws {
        let esProduccion = AlmacenWebX.esAlmacenDeProduccion(identificador)
            || identificadorAlmacenInyectado.map(AlmacenWebX.esAlmacenDeProduccion) == true
            || clasificador.esProduccion(identificador)
        guard esProduccion else { return }
        guard ContextoAlmacenX.esAppRealInteractiva() else {
            registrar(ProteccionAlmacenX.mensajeRechazo)
            throw BorradoAlmacenRechazado()
        }
    }
}

@MainActor
enum ProteccionAlmacenX {
    static var mensajeRechazo: String {
        TextosZona02d.t("x.almacen.borrado-rechazado-log")
    }

    private static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "almacen-x")

    static func registrarRechazo(_ mensaje: String) {
        registro.error("\(mensaje, privacy: .public)")
    }
}

//
//  AlmacenWebX.swift — qué almacén de WebKit usa cada instancia de Brida
//
//  La Brida real conserva un identificador fijo e histórico: es la clave con la que WebKit
//  guarda sus cookies de X fuera del bundle, así que sobrevive a reinicios de la app, a
//  reinstalarla y a actualizarla. Las pruebas y las apps de las ranuras nunca usan ese
//  identificador: cada proceso de pruebas y cada bundle de ranura recibe el suyo, para que
//  ningún borrado de sesión de una prueba pueda tocar la sesión real del usuario.
//
//  El identificador de producción es privado: ninguna API lo devuelve. Solo
//  `identificadorDeEstaInstancia` lo resuelve, y únicamente cuando el proceso es la app real
//  interactiva. Desde pruebas no hay forma de obtenerlo ni de pedirlo.
//

import CryptoKit
import Foundation

public enum AlmacenWebX {
    /// Bundle de la app instalada. Solo él usa el identificador histórico.
    public static let bundleProduccion = IdentidadBrida.aplicacion

    /// Prefijo de los bundles de las ranuras (`…pruebas` y `…pruebas.N`).
    public static let prefijoBundlesPruebas = IdentidadBrida.pruebas

    /// Identificador del almacén de la Brida real. Privado a propósito: ni las pruebas ni
    /// ninguna otra capa pueden pedirlo. Cambiarlo cierra la sesión de X de todos los usuarios;
    /// `huellaIdentificadorProduccion` lo fija en una prueba sin exponerlo.
    private static let identificadorProduccion = UUID(uuidString: "7D3A1F52-6C1B-4E8A-9B7E-2A5C0D4F81B3")!

    /// Huella SHA-256 del identificador histórico, en minúsculas. Permite fijar el valor en una
    /// prueba sin que el UUID sea accesible desde el código de pruebas.
    public static let huellaIdentificadorProduccion: String = {
        SHA256.hash(data: Data(identificadorProduccion.uuidString.lowercased().utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }()

    /// Semilla de este proceso de pruebas. Un UUID por ejecución aísla también dos suites que
    /// corran a la vez, sin depender de que nadie limpie el almacén de la ejecución anterior.
    private static let semillaPruebas = UUID()

    /// Identificador del almacén de esta instancia. No admite parámetros: la única forma de
    /// obtener el histórico es ser la app real interactiva, y eso lo decide el proceso, no
    /// quien llama.
    ///
    /// - App real interactiva: el histórico.
    /// - Proceso de pruebas: uno propio de la ejecución.
    /// - Cualquier otro bundle (ranuras, ejecuciones de desarrollo): uno estable derivado del
    ///   bundle. Se falla cerrado: lo desconocido no hereda la sesión real.
    public static func identificadorDeEstaInstancia() -> UUID {
        if ContextoAlmacenX.esAppRealInteractiva() {
            return identificadorProduccion
        }
        if ContextoAlmacenX.esProcesoDePrueba() {
            return derivado(de: "pruebas-\(semillaPruebas.uuidString)")
        }
        return identificador(paraBundle: Bundle.main.bundleIdentifier)
    }

    /// Almacén derivado y estable de un bundle, para las ranuras y las pruebas de derivación.
    /// Nunca devuelve el histórico: el bundle de producción que llegue aquí también falla
    /// cerrado, porque la vía de producción es solo `identificadorDeEstaInstancia`.
    public static func identificador(paraBundle identificadorBundle: String?) -> UUID {
        derivado(de: identificadorBundle ?? "sin-bundle")
    }

    /// `true` solo si el identificador es el histórico. Compara sin revelar el UUID.
    public static func esAlmacenDeProduccion(_ identificador: UUID) -> Bool {
        identificador == identificadorProduccion
    }

    /// UUID v8 estable a partir de una semilla: el mismo bundle usa siempre el mismo almacén,
    /// aunque cambie el nombre del build o se reinstale la app de la ranura.
    static func derivado(de semilla: String) -> UUID {
        let resumen = SHA256.hash(data: Data(("\(bundleProduccion).x.almacen.\(semilla)").utf8))
        var bytes = Array(resumen.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}

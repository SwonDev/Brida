//
//  PeticionUtilidad.swift — Brida pide a su barra que enseñe una utilidad
//
//  Un aviso entre los dos procesos con el nombre de la utilidad y nada más. Cualquier programa de la cuenta podría mandarlo:
//  solo abre el panel, nunca enciende nada, y un nombre que no se conoce lleva a la lista para elegir.
//

import Foundation

public enum PeticionUtilidad {
    static let nombre = Notification.Name("app.brida.mostrar-utilidad")
    private static let clave = "utilidad"
    private static let argumento = "--utilidad="

    /// `barra` es el identificador de la barra que lo tiene que atender: puede haber otra copia de Brida.
    public static func enviar(_ id: IdUtilidadBarra?, aLaBarra barra: String) {
        DistributedNotificationCenter.default().postNotificationName(nombre, object: barra, userInfo: [clave: id?.rawValue ?? ""], deliverImmediately: true)
    }

    @MainActor
    public static func recibir(enLaBarra barra: String, _ mostrar: @escaping @MainActor (IdUtilidadBarra?) -> Void) -> any NSObjectProtocol {
        DistributedNotificationCenter.default().addObserver(forName: nombre, object: barra, queue: .main) { aviso in
            let id = (aviso.userInfo?[clave] as? String).flatMap(IdUtilidadBarra.init(rawValue:))
            MainActor.assumeIsolated { mostrar(id) }
        }
    }

    /// Para una barra que aún no está abierta: lo recibe al arrancar.
    public static func argumento(_ id: IdUtilidadBarra?) -> String { argumento + (id?.rawValue ?? "") }

    /// `nil` si no se pide nada; dentro, `nil` si se pide la lista para elegir.
    public static func leer(_ argumentos: [String]) -> IdUtilidadBarra?? {
        argumentos.last { $0.hasPrefix(argumento) }.map { IdUtilidadBarra(rawValue: String($0.dropFirst(argumento.count))) }
    }
}

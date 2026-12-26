//
//  PoliticaAyudanteBarra.swift — qué copia de Brida registra, arranca, sale y se da de baja del ayudante de la barra
//
//  La instalación canónica es la que tiene el bundle id de Brida (`IdentidadBrida.aplicacion`)
//  y, dentro, el ayudante `IdentidadBrida.ayudante`, esté donde esté la app: Brida es
//  portable. Solo esa se registra como elemento de inicio y es la única que nunca sale sola;
//  la cierra la app al preparar la desinstalación.
//  Toda otra combinación es una copia de prueba: no se registra, sale cuando su app principal
//  ya no corre y se da de baja al salir, para que launchd no la relance.
//  `--probar-barra` o `BRIDA_PROBAR_BARRA=1` solo mantienen viva una copia no canónica
//  para las capturas de la barra.
//

import Foundation

public enum PoliticaAyudanteBarra {
    public static let argumentoProbarBarra = "--probar-barra"
    public static let variableProbarBarra = "BRIDA_PROBAR_BARRA"
    public static let identificadorCanonicoApp = IdentidadBrida.aplicacion
    public static let identificadorCanonicoAyudante = IdentidadBrida.ayudante

    /// `true` si la app tiene el bundle id canónico de Brida, esté donde esté.
    public static func esAppCanonica(identificadorApp: String?) -> Bool {
        identificadorApp == identificadorCanonicoApp
    }

    /// `true` si el ayudante es el canónico: su bundle id es `IdentidadBrida.ayudante` y
    /// su app contenedora tiene el id canónico de Brida. Es lo único que puede registrarse.
    public static func esAyudanteCanonico(identificadorAyudante: String?, rutaAyudante: URL) -> Bool {
        guard identificadorAyudante == identificadorCanonicoAyudante,
              let app = appContenedora(deAyudante: rutaAyudante) else { return false }
        return esAppCanonica(identificadorApp: Bundle(url: app)?.bundleIdentifier)
    }

    /// `true` si la app debe lanzar su ayudante de la barra: la canónica, o cualquier copia con
    /// la bandera explícita (capturas de la barra).
    public static func debeArrancarAyudante(
        canonica: Bool,
        argumentos: [String],
        entorno: [String: String]
    ) -> Bool {
        canonica || banderaProbarBarra(argumentos: argumentos, entorno: entorno)
    }

    /// `true` si la bandera explícita (`--probar-barra` o `BRIDA_PROBAR_BARRA=1`) está puesta.
    /// Lo usan la app de pruebas y las capturas de la barra.
    public static func banderaProbarBarra(argumentos: [String], entorno: [String: String]) -> Bool {
        argumentos.contains(argumentoProbarBarra) || entorno[variableProbarBarra] == "1"
    }

    /// `true` si una copia no canónica debe darse de baja del arranque al salir. Nunca se
    /// toca la etiqueta canónica, aunque la copia que la usa no sea canónica.
    public static func debeDarseDeBaja(identificadorAyudante: String?, canonica: Bool) -> Bool {
        guard !canonica, let identificadorAyudante else { return false }
        return identificadorAyudante != identificadorCanonicoAyudante
    }

    /// App que contiene al ayudante: el primer ancestro con extensión `.app`. En
    /// `App.app/Contents/Library/LoginItems/BridaBarra.app` está tres niveles por
    /// encima de `LoginItems`. `nil` si el ayudante no vive dentro de una app.
    public static func appContenedora(deAyudante ayudante: URL) -> URL? {
        var actual = ayudante.deletingLastPathComponent()
        while actual.pathComponents.count > 1 {
            if actual.pathExtension == "app" { return actual }
            actual = actual.deletingLastPathComponent()
        }
        return nil
    }

    /// `true` si una copia no canónica debe terminar: su app principal no corre (o no existe)
    /// y no se ha pedido el ayudante de forma explícita (`bandera`). El canónico no sale nunca.
    public static func debeSalir(canonico: Bool, principalEnMarcha: Bool, bandera: Bool) -> Bool {
        !canonico && !principalEnMarcha && !bandera
    }

    /// `true` si hay que abrir la barra de esta app: ninguna de las vivas ejecuta el archivo que está instalado ahora. La de
    /// una versión anterior sigue con el suyo, aunque la app se apartara, se borrara o se sustituyera en su sitio. La nueva
    /// cierra a la que encuentre.
    public static func debeAbrirBarra(vivas: [IdentidadArchivo?], instalado: IdentidadArchivo?) -> Bool {
        guard let instalado else { return false }
        return !vivas.contains(instalado)
    }
}

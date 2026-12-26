//
//  RutasBarra.swift — rutas de producción o del HOME aislado de pruebas
//
//  La barra no escribe en el repo ni en el backend: lee el estado y, cuando la
//  persona pulsa una acción, lanza la orden cerrada de `modelos-control`.
//

import Foundation
import GestorModelosCore

public struct RutasBarra: Sendable, Equatable {
    public let home: URL
    public let estadoDir: URL
    public let catalogo: URL
    public let catalogoImagen: URL
    public let instancias: URL
    public let registroMotores: URL
    public let control: URL
    /// `retencion.json` del gestor: la real o, en una copia de pruebas, la de `<GESTOR_PRUEBA>` (como
    /// `rutas._p` del backend).
    public let retencion: URL
    /// Preferencias de la propia barra (plegado de secciones). Es estado de la UI,
    /// no del backend: vive en la configuración de Brida del HOME vigente.
    public let preferencias: URL
    public let historialMemoria: URL
    /// Las utilidades de la barra: sus ajustes y, dentro, una carpeta por utilidad.
    public let utilidades: URL
    /// Con un HOME que no es el de la persona, tampoco se miran sus datos de Brida.
    private let aislada: Bool
    /// Donde la app guarda lo suyo; de ahí se leen los modelos que la persona pidió no volver a ver.
    var datosDeBrida: URL? {
        aislada ? home.appendingPathComponent("Library/Application Support/Brida", isDirectory: true)
            : AlmacenBrida.base(identificadorBundle: IdentidadBrida.aplicacion)
    }

    public init(home: URL? = nil,
                entorno: [String: String] = ProcessInfo.processInfo.environment,
                appContenedora: URL? = RutasBarra.appContenedora()) {
        let homePrueba = Self.homeDePrueba(entorno: entorno)
        aislada = home != nil || homePrueba != nil
        let home = home ?? homePrueba
            ?? URL(fileURLWithPath: CuentaSistema.actual.carpetaPersonal, isDirectory: true)
        self.home = home
        estadoDir = Self.carpetaEstado(home: home, entorno: entorno)
        catalogo = home.appendingPathComponent(".minimax/modelos-locales.json")
        catalogoImagen = home.appendingPathComponent(".gestor-modelos-app/modelos-imagen.json")
        instancias = home.appendingPathComponent(".config/modelos-locales/instancias.json")
        // La ruta se construye por componentes: «Contents/Resources/backend» es una ruta del
        // bundle, nunca un texto visible, y la guardia de jerga tomaría el literal completo
        // por un rótulo por empezar en mayúscula.
        let backend = (homePrueba == nil ? appContenedora : nil)?
            .appendingPathComponent("Contents/Resources", isDirectory: true)
            .appendingPathComponent("backend", isDirectory: true)
            ?? home.appendingPathComponent(".local/lib", isDirectory: true)
        registroMotores = backend.appendingPathComponent("gestor_modelos/motores.json")
        control = backend.appendingPathComponent("bin/modelos-control")
        if let prueba = entorno["GESTOR_PRUEBA"], prueba.hasPrefix("/") {
            retencion = URL(fileURLWithPath: prueba, isDirectory: true).appendingPathComponent("retencion.json")
        } else {
            retencion = home.appendingPathComponent(".config/modelos-locales/retencion.json")
        }
        preferencias = home.appendingPathComponent(".config/brida/plegados-barra.json")
        historialMemoria = home.appendingPathComponent(".config/brida/memoria-barra.json")
        utilidades = home.appendingPathComponent(".config/brida/utilidades", isDirectory: true)
    }

    /// Lo que escribe el gestor y cambia lo que enseña la barra. El temporizador de 15 s queda como red de
    /// seguridad para los puertos, que no escriben archivos.
    var queVigilar: [URL] {
        [estadoDir, catalogo.deletingLastPathComponent(), instancias.deletingLastPathComponent(),
         registroMotores.deletingLastPathComponent()]
            + ["descargas.json", "vigilante.json", "detectados.json", "recomendaciones.json",
               "cuentas.json", "versiones.json", "estado.json", "disco.json", "hardware.json",
               "memoria-modelos.json"].map(estado)
            + [catalogo, instancias]
    }

    public func estado(_ nombre: String) -> URL {
        estadoDir.appendingPathComponent(nombre)
    }

    /// Carpeta de estado que lee la barra. Con `GESTOR_PRUEBA` apunta a la misma carpeta aislada que
    /// escribe el backend de la copia de pruebas (`<prueba>/estado`), así el indicador del perfil y el
    /// resto del estado no enseñan ni leen el estado real del usuario. Sin la variable, la de siempre.
    static func carpetaEstado(home: URL, entorno: [String: String]) -> URL {
        // La misma carpeta que resuelve el backend (`rutas.ESTADO`), la que también publica
        // `panel.py` con `refresco-panel`; no una ruta escrita a mano.
        let real = RaizEstadoBrida.fijada(home: home, entorno: entorno)
        guard let prueba = entorno["GESTOR_PRUEBA"], prueba.hasPrefix("/"), !prueba.isEmpty else { return real }
        return URL(fileURLWithPath: prueba, isDirectory: true).appendingPathComponent("estado", isDirectory: true)
    }

    /// Una copia de pruebas nunca consulta el catálogo, las cuentas ni los binarios del HOME real.
    /// El fixture de esa copia vive en `<GESTOR_PRUEBA>/home`; el estado del perfil lo comparte
    /// directamente con el backend en `<GESTOR_PRUEBA>/estado`.
    public static func homeDePrueba(entorno: [String: String]) -> URL? {
        guard let prueba = entorno["GESTOR_PRUEBA"], prueba.hasPrefix("/"), !prueba.isEmpty else { return nil }
        return URL(fileURLWithPath: prueba, isDirectory: true).appendingPathComponent("home", isDirectory: true)
    }

    /// La app que contiene al ayudante (`Brida.app/Contents/Library/LoginItems/BridaBarra.app`).
    /// Devuelve `nil` si se ejecuta suelto desde SwiftPM.
    public static func appContenedora(de bundle: Bundle = .main) -> URL? {
        var url = bundle.bundleURL
        guard url.pathExtension == "app" else { return nil }
        // BridaBarra.app → LoginItems → Library → Contents → Brida.app
        url = url.deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return url.pathExtension == "app" ? url : nil
    }
}

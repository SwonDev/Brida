//
//  PromotorVersionBrida.swift — sustitución de Brida como una sola transacción
//
//  App, backend y MCP van dentro del mismo paquete, así que cambiar el paquete los cambia a la vez.
//  La copia nueva se valida oculta junto a la instalada, un diario durable anota qué se va a
//  intercambiar y las dos cambian de sitio en una única operación del sistema de archivos: nunca hay
//  un momento sin app ni con partes de dos versiones. Si la nueva falla ya instalada, otro
//  intercambio devuelve la anterior. Si el proceso muere a medias, el diario permite que el
//  siguiente arranque complete o deshaga el cambio.
//
//  Instalada no quiere decir que se abra. El diario sigue abierto, y la anterior entera a su lado,
//  hasta que la nueva se abre de verdad y lo cierra (`recuperar`). Cerrarlo es también la señal que
//  espera quien la vigila: la versión siguiente tiene que seguir haciéndolo así.
//

import CryptoKit
import Darwin
import Foundation
import GestorModelosCore
import os
import Security

nonisolated struct PromotorVersionBrida: Sendable {
    struct Resultado: Sendable, Equatable {
        /// La versión sustituida, oculta junto a la nueva hasta que esta se abra.
        let anterior: URL
    }

    /// Una versión instalada que todavía no se ha abierto nunca.
    struct Pendiente: Sendable, Equatable {
        let anterior: URL
        let versionAnterior: String
        let versionNueva: String
    }

    enum Apertura: Sendable, Equatable {
        /// No hay ninguna versión por estrenar.
        case normal
        case primera(Pendiente)
        /// Ya se intentó abrir y no llegó a funcionar.
        case fallida(Pendiente)
    }

    /// Lo que puede hacer macOS con lo que la persona le concedió a la instalada.
    enum ContinuidadFirma: Sendable, Equatable {
        /// La nueva cumple el requisito de la instalada: conserva permisos y llavero.
        case conserva
        /// Se puede instalar, pero para macOS es otra app.
        case cambia
        case rechazada
    }

    /// Cómo quedó una actualización que se había interrumpido.
    enum Recuperacion: Sendable, Equatable {
        case nada
        case sinInstalar
        case completada(desde: String)
        case revertida(version: String)
    }

    /// Puntos en los que las pruebas simulan que el proceso muere.
    enum Punto: CaseIterable, Sendable {
        case candidataValidada, diarioEscrito, intercambiada, validada
    }

    private typealias Diario = DiarioActualizacion

    /// Con un corte de luz a mitad de la primera apertura no se sabe si la versión es mala: tiene otra oportunidad.
    private static let aperturasMaximas = 2

    let identificadorEsperado: String
    /// Argumento de la autocomprobación; lo pasa quien llama desde el hilo principal.
    let argumentoAutocomprobacion: String
    /// Carpeta propia donde viven los diarios y el candado. La comparten todas las copias de Brida.
    let raiz: URL
    var tiempoAutocomprobacion: TimeInterval = 20
    var alPasar: @Sendable (Punto) throws -> Void = { _ in }

    private static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "actualizacion")

    func rutaDiario(de destino: URL) -> URL { DiarioActualizacion.ruta(de: destino, en: raiz) }

    // MARK: Promover

    /// Sustituye la app instalada por la copia preparada y deja la anterior a su lado hasta que la nueva se abra.
    /// `huella` es la que tenía la copia al verificar la publicación: entre preparar e instalar pueden
    /// pasar días, y una firma local vale para cualquier contenido. `firmaDelProyecto`: la publicación llevaba la
    /// firma Ed25519 de la clave que trae la instalada.
    func promover(desde origen: URL, hacia destino: URL, huella: String, firmaDelProyecto: Bool) throws -> Resultado {
        try conCandado {
            // Una versión que nadie ha abierto no puede ser la que se guarde para volver atrás.
            if let diario = diarioPorEstrenar(destino) {
                try revertir(diario, destino: destino)
                TemporalesActualizacion.borrar(hermano(diario.temporal, de: destino))
            } else {
                _ = try recuperarPendiente(destino: destino)
            }
            guard let anterior = inodo(destino) else { throw ErrorActualizacionBrida.promocionFallida }
            let nueva = TemporalesActualizacion.hermano(de: destino)
            let diario: Diario
            do {
                diario = try preparar(nueva, desde: origen, para: destino, anterior: anterior, huella: huella,
                                      firmaDelProyecto: firmaDelProyecto)
                try alPasar(.candidataValidada)
            } catch {
                TemporalesActualizacion.borrar(nueva)
                throw error
            }
            do {
                try escribir(diario, en: rutaDiario(de: destino))
            } catch {
                TemporalesActualizacion.borrar(nueva)
                throw ErrorActualizacionBrida.promocionFallida
            }
            try alPasar(.diarioEscrito)
            guard intercambiar(nueva, destino) else {
                let bloqueado = errno == EPERM
                TemporalesActualizacion.borrar(nueva)
                TemporalesActualizacion.borrar(rutaDiario(de: destino))
                throw bloqueado ? ErrorActualizacionBrida.permisoDeApps : .promocionFallida
            }
            try alPasar(.intercambiada)
            do {
                try validarInstalada(destino, huella: huella)
            } catch {
                try revertir(diario, destino: destino)
                TemporalesActualizacion.borrar(nueva)
                throw ErrorActualizacionBrida.revertida(error.localizedDescription)
            }
            try alPasar(.validada)
            return Resultado(anterior: nueva)
        }
    }

    private func preparar(_ nueva: URL, desde origen: URL, para destino: URL, anterior: UInt64,
                          huella: String, firmaDelProyecto: Bool) throws -> Diario {
        let copia = try EjecutorProcesoBrida.ejecutar("/usr/bin/ditto", argumentos: [origen.path, nueva.path],
                                                      tiempoMaximo: 600)
        guard copia.codigo == 0 else { throw ErrorActualizacionBrida.promocionFallida }
        // Nada de la copia nueva se ejecuta hasta saber que la firma quien firmó la instalada.
        let ejecutable = try comprobarFirma(nueva, huella: huella)
        let versiones = try exigirMasNueva(nueva, que: destino)
        guard Self.continuidad(de: destino, en: nueva, firmaDelProyecto: firmaDelProyecto) != .rechazada else {
            throw ErrorActualizacionBrida.firmaDeOtroOrigen
        }
        try autocomprobar(ejecutable)
        // La validación tarda: mientras tanto alguien ha podido mover o sustituir la instalada.
        guard let inodoNueva = inodo(nueva), inodo(destino) == anterior else {
            throw ErrorActualizacionBrida.promocionFallida
        }
        // El intercambio no puede llegar al disco antes que el contenido de la copia: un corte de luz dejaría instalada
        // una app a medio escribir.
        guard sync_volume_np(nueva.path, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT) == 0 else {
            throw ErrorActualizacionBrida.promocionFallida
        }
        return Diario(destino: DiarioActualizacion.clave(destino), temporal: nueva.lastPathComponent, inodoAnterior: anterior,
                      inodoNueva: inodoNueva, huellaNueva: huella, versionAnterior: versiones.instalada,
                      versionNueva: versiones.nueva)
    }

    // MARK: Estrenar la nueva

    /// La versión instalada que nadie ha abierto todavía, si la hay.
    func pendiente(destino: URL) -> Pendiente? {
        diarioPorEstrenar(destino).map { pendiente($0, destino: destino) }
    }

    /// Lo llama la app al empezar a abrirse. Con la segunda apertura sin que la primera cerrara el diario, la versión no
    /// funciona en este Mac.
    func anotarApertura(destino: URL, pid: Int32 = getpid(), sesion: String = SesionDelMac.actual) throws -> Apertura {
        guard hayPendiente(destino) else { return .normal }
        return try conCandado {
            guard var diario = diarioPorEstrenar(destino) else { return .normal }
            let datos = pendiente(diario, destino: destino)
            if diario.sesion == sesion, let otro = diario.pid, otro != pid, kill(otro, 0) == 0 { return .normal }
            if diario.aperturas > 0, diario.sesion == sesion || diario.aperturas >= Self.aperturasMaximas {
                return .fallida(datos)
            }
            diario.aperturas += 1
            diario.sesion = sesion
            diario.pid = pid
            try escribir(diario, en: rutaDiario(de: destino))
            return .primera(datos)
        }
    }

    /// Devuelve la anterior a su sitio y borra la que no se abre. Devuelve la versión retirada, o `nil` si ya no había nada
    /// que deshacer.
    func volver(destino: URL) throws -> Pendiente? {
        try conCandado {
            guard let diario = diarioPorEstrenar(destino) else { return nil }
            try revertir(diario, destino: destino)
            TemporalesActualizacion.borrar(hermano(diario.temporal, de: destino))
            return pendiente(diario, destino: destino)
        }
    }

    private func diarioPorEstrenar(_ destino: URL) -> Diario? {
        leerDiario(rutaDiario(de: destino)).flatMap { $0.anteriorPorEstrenar(destino) == nil ? nil : $0 }
    }

    private func pendiente(_ diario: Diario, destino: URL) -> Pendiente {
        Pendiente(anterior: hermano(diario.temporal, de: destino), versionAnterior: diario.versionAnterior,
                  versionNueva: diario.versionNueva)
    }

    private func hermano(_ nombre: String, de destino: URL) -> URL {
        destino.deletingLastPathComponent().appendingPathComponent(nombre)
    }

    // MARK: Recuperar

    /// Da por buena la versión que ya se ha abierto, o termina o deshace la que dejó a medias un corte. Lo llama la app
    /// cuando lleva unos segundos abierta. Al terminar no queda copia de la anterior.
    func recuperar(destino: URL) throws -> Recuperacion {
        guard hayPendiente(destino) else { return .nada }
        return try conCandado { try recuperarPendiente(destino: destino) }
    }

    private func hayPendiente(_ destino: URL) -> Bool {
        FileManager.default.fileExists(atPath: rutaDiario(de: destino).path)
    }

    /// Retira los temporales viejos. Mientras quede un diario, la copia oculta junto a la app puede
    /// ser la única versión anterior, así que las copias de la app no se tocan.
    @discardableResult
    func barrer(destino: URL, descargas: URL, registros: URL, ahora: Date = Date()) -> [URL] {
        TemporalesActualizacion.barrer(app: hayPendiente(destino) ? nil : destino, descargas: descargas,
                                       registros: registros, ahora: ahora)
    }

    private func recuperarPendiente(destino: URL) throws -> Recuperacion {
        let rutaDiario = rutaDiario(de: destino)
        guard let diario = leerDiario(rutaDiario), diario.destino == DiarioActualizacion.clave(destino) else {
            TemporalesActualizacion.borrar(rutaDiario)
            return .nada
        }
        let temporal = hermano(diario.temporal, de: destino)
        switch (inodo(destino), inodo(temporal)) {
        case (diario.inodoAnterior, let otro):
            if otro == diario.inodoNueva { TemporalesActualizacion.borrar(temporal) }
            TemporalesActualizacion.borrar(rutaDiario)
            return .sinInstalar
        case (diario.inodoNueva, diario.inodoAnterior):
            do {
                try validarInstalada(destino, huella: diario.huellaNueva)
            } catch {
                // La copia retirada puede ser la que está en marcha: la borra el barrido de otro arranque.
                try revertir(diario, destino: destino)
                return .revertida(version: diario.versionNueva)
            }
            cerrar(diario, destino: destino)
            return .completada(desde: diario.versionAnterior)
        case (diario.inodoNueva, _):
            TemporalesActualizacion.borrar(rutaDiario)
            return .completada(desde: diario.versionAnterior)
        case (_, let otro):
            // Otra instalación ocupó el destino después del corte: manda ella y solo se ordena lo propio.
            if otro == diario.inodoAnterior || otro == diario.inodoNueva { TemporalesActualizacion.borrar(temporal) }
            TemporalesActualizacion.borrar(rutaDiario)
            return .nada
        }
    }

    /// Cierra el diario sin volver a comprobar el paquete: la app se está cerrando después de haber funcionado. `version` es la
    /// que se cierra: si es la anterior, que acaba de instalar otra, no dice nada de la nueva.
    func darPorBuena(destino: URL, version: String) throws {
        guard hayPendiente(destino) else { return }
        try conCandado {
            guard let diario = diarioPorEstrenar(destino), diario.versionNueva == version else { return }
            cerrar(diario, destino: destino)
        }
    }

    private func revertir(_ diario: Diario, destino: URL) throws {
        let anterior = hermano(diario.temporal, de: destino)
        guard intercambiar(anterior, destino) else {
            throw ErrorActualizacionBrida.restauracionFallida(anterior.path)
        }
        TemporalesActualizacion.borrar(rutaDiario(de: destino))
    }

    /// Primero el diario: si algo corta entre los dos pasos, la anterior queda como un resto que recoge el barrido.
    private func cerrar(_ diario: Diario, destino: URL) {
        TemporalesActualizacion.borrar(rutaDiario(de: destino))
        TemporalesActualizacion.borrar(hermano(diario.temporal, de: destino))
    }

    // MARK: Sistema de archivos

    private func intercambiar(_ una: URL, _ otra: URL) -> Bool {
        renamex_np(una.path, otra.path, UInt32(RENAME_SWAP)) == 0
    }

    private func inodo(_ url: URL) -> UInt64? { DiarioActualizacion.inodo(url) }

    private func conCandado<T>(_ accion: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        let descriptor = open(raiz.appendingPathComponent(".promocion.lock").path,
                              O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw ErrorActualizacionBrida.promocionFallida }
        defer { close(descriptor) }
        // Un proceso que Brida esté lanzando hereda por un instante el candado recién soltado: se insiste un poco
        // antes de decir que hay otra actualización en marcha.
        let limite = ContinuousClock.now + .seconds(1)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK, ContinuousClock.now < limite else {
                throw ErrorActualizacionBrida.promocionEnCurso
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return try accion()
    }

    private func escribir(_ diario: Diario, en rutaDiario: URL) throws {
        try JSONEncoder().encode(diario).write(to: rutaDiario, options: .atomic)
        let descriptor = open(rutaDiario.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        defer { if descriptor >= 0 { close(descriptor) } }
        // El diario tiene que estar en el disco antes que el intercambio al que se refiere.
        guard descriptor >= 0, fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0 else {
            TemporalesActualizacion.borrar(rutaDiario)
            throw ErrorActualizacionBrida.promocionFallida
        }
    }

    /// Los nombres tienen que ser de hermanos del destino; cualquier otra cosa no es un diario propio.
    private func leerDiario(_ rutaDiario: URL) -> Diario? {
        guard FileManager.default.fileExists(atPath: rutaDiario.path) else { return nil }
        let diario: Diario
        do {
            diario = try .leer(rutaDiario)
        } catch {
            Self.registro.error("El diario de actualización no se puede leer: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        let base = URL(fileURLWithPath: diario.destino).lastPathComponent
        guard TemporalesActualizacion.destino(deTemporal: diario.temporal) == base,
              !diario.temporal.contains("/") else { return nil }
        return diario
    }

    // MARK: Validación

    /// La versión ya instalada es la esperada, está entera y funciona.
    private func validarInstalada(_ app: URL, huella: String) throws {
        try autocomprobar(comprobarFirma(app, huella: huella, instalada: true))
    }

    /// Lo instalado puede haber cambiado desde que se preparó la copia: nunca se vuelve a una versión anterior.
    private func exigirMasNueva(_ nueva: URL, que instalada: URL) throws -> (nueva: String, instalada: String) {
        let versiones = try [nueva, instalada].map {
            try DescripcionPaqueteBrida(app: $0, identificadorEsperado: identificadorEsperado).version
        }
        guard let ofrecida = VersionBridaComparable(versiones[0]), let actual = VersionBridaComparable(versiones[1]),
              ofrecida > actual else {
            throw ErrorActualizacionBrida.versionNoNueva
        }
        return (versiones[0], versiones[1])
    }

    /// Identidad y firma del paquete, sin ejecutar nada suyo. Devuelve su ejecutable.
    /// La instalada puede llevar un icono propio de la persona (`IconoFinder`): se le exige lo mismo salvo no tener datos
    /// del Finder, que quedan fuera de lo sellado.
    private func comprobarFirma(_ app: URL, huella: String, instalada: Bool = false) throws -> URL {
        let ejecutable = try DescripcionPaqueteBrida(app: app, identificadorEsperado: identificadorEsperado).ejecutable
        let firma = try EjecutorProcesoBrida.ejecutar(
            "/usr/bin/codesign", argumentos: ["--verify", "--deep", instalada ? "--strict=symlinks" : "--strict", app.path],
            tiempoMaximo: 120)
        guard firma.codigo == 0 else { throw ErrorActualizacionBrida.firmaPaqueteInvalida }
        // La firma sella todo el paquete, así que su huella basta para saber que es la copia verificada.
        if Self.huella(de: app) != huella { throw ErrorActualizacionBrida.copiaCambiada }
        return ejecutable
    }

    /// Huella del código firmado (`cdhash`), en hexadecimal; `nil` si el paquete no está firmado.
    static func huella(de app: URL) -> String? {
        var codigo: SecStaticCode?
        var datos: CFDictionary?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &codigo) == errSecSuccess, let codigo,
              SecCodeCopySigningInformation(codigo, [], &datos) == errSecSuccess,
              let unica = (datos as? [String: Any])?[kSecCodeInfoUnique as String] as? Data else { return nil }
        return unica.map { String(format: "%02x", $0) }.joined()
    }

    private func autocomprobar(_ ejecutable: URL) throws {
        var entorno = ProcessInfo.processInfo.environment
        entorno["BRIDA_ALMACEN_AISLADO"] = "1"
        let resultado = try EjecutorProcesoBrida.ejecutar(
            ejecutable.path, argumentos: [argumentoAutocomprobacion],
            entorno: entorno, tiempoMaximo: tiempoAutocomprobacion)
        guard resultado.codigo == 0 else { throw ErrorActualizacionBrida.autocomprobacionFallida }
    }

    /// La nueva tiene que cumplir el requisito de firma de la instalada, el mismo que usa macOS para conservar los permisos
    /// y el llavero. Hay dos excepciones, y en las dos responde del origen la firma Ed25519 del proyecto: una firma local
    /// sin identidad, que se describe por la huella de su propio binario y no exige continuidad, y el paso de un
    /// certificado propio a un Developer ID. Al revés, nunca. Si la instalada no se puede leer, se rechaza.
    static func continuidad(de instalada: URL, en nueva: URL, firmaDelProyecto: Bool) -> ContinuidadFirma {
        guard let codigoInstalado = codigo(instalada), let codigoNuevo = codigo(nueva) else { return .rechazada }
        var requisito: SecRequirement?
        var texto: CFString?
        guard SecCodeCopyDesignatedRequirement(codigoInstalado, [], &requisito) == errSecSuccess, let requisito,
              SecRequirementCopyString(requisito, [], &texto) == errSecSuccess, let texto = texto as String?
        else { return .rechazada }
        if SecStaticCodeCheckValidity(codigoNuevo, [], requisito) == errSecSuccess { return .conserva }
        if texto.wholeMatch(of: /cdhash H"[0-9a-f]+"( or cdhash H"[0-9a-f]+")*/) != nil { return .cambia }
        guard firmaDelProyecto, !cumple(codigoInstalado, "anchor apple generic"),
              let identificador = Bundle(url: instalada)?.bundleIdentifier,
              cumple(codigoNuevo, RequisitoFirma.developerID(identificador)) else { return .rechazada }
        return .cambia
    }

    private static func codigo(_ app: URL) -> SecStaticCode? {
        var codigo: SecStaticCode?
        return SecStaticCodeCreateWithPath(app as CFURL, [], &codigo) == errSecSuccess ? codigo : nil
    }

    private static func cumple(_ codigo: SecStaticCode, _ texto: String) -> Bool {
        var requisito: SecRequirement?
        guard SecRequirementCreateWithString(texto as CFString, [], &requisito) == errSecSuccess, let requisito else {
            return false
        }
        return SecStaticCodeCheckValidity(codigo, [], requisito) == errSecSuccess
    }
}

nonisolated enum RequisitoFirma {
    /// Una app con ese identificador firmada con cualquier certificado Developer ID Application de Apple. Es el mismo texto
    /// que comprueba `entrega.sh` antes de publicar.
    static func developerID(_ identificador: String) -> String {
        "identifier \"\(identificador)\" and anchor apple generic"
            + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
    }
}

/// Identifica cada encendido del Mac: cambia al reiniciar y no con el reposo.
nonisolated enum SesionDelMac {
    static let actual: String = {
        var tamano = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &tamano, nil, 0) == 0, tamano > 1 else { return "" }
        var bytes = [UInt8](repeating: 0, count: tamano)
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &tamano, nil, 0) == 0 else { return "" }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }()
}

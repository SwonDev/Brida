//
//  ConfiguracionReversibleJSONC.swift — transacciones locales con backup y undo
//

import CryptoKit
import Foundation

public enum ErrorConfiguracionReversible: Error, Sendable, Equatable, LocalizedError {
    case rutaRelativaInsegura
    case enlaceSimbolico
    case enlaceNoVerificable
    case cambioConcurrente
    case noHayCambios
    case faltaRespaldo
    case respaldoModificado
    case respaldoSinHash
    case noSePudoLimpiarRespaldo
    case permisosOriginalesNoDisponibles
    case configuracionModificada
    case estadoNoValido

    public var errorDescription: String? {
        switch self {
        case .rutaRelativaInsegura:
            TextosBrida.texto("harness.error.claves.ruta-relativa-insegura",
                              respaldo: "La ruta de configuración debe permanecer dentro de la carpeta del usuario.")
        case .enlaceSimbolico:
            TextosBrida.texto("harness.error.claves.enlace-simbolico",
                              respaldo: "La ruta contiene un enlace simbólico; Brida no ha escrito en ella.")
        case .enlaceNoVerificable:
            TextosBrida.texto("harness.error.claves.enlace-no-verificable",
                              respaldo: "No se pudo comprobar que la ruta no sea un enlace simbólico; Brida no ha escrito en ella.")
        case .cambioConcurrente:
            TextosBrida.texto("harness.error.claves.cambio-concurrente",
                              respaldo: "La configuración cambió mientras se revisaba el diff. Vuelve a prepararlo.")
        case .noHayCambios:
            TextosBrida.texto("harness.error.claves.no-hay-cambios",
                              respaldo: "La configuración ya contiene este perfil; no hay cambios que guardar.")
        case .faltaRespaldo:
            TextosBrida.texto("harness.error.claves.falta-respaldo",
                              respaldo: "No se encontró la copia de seguridad necesaria para deshacer.")
        case .respaldoModificado:
            TextosBrida.texto("harness.error.claves.respaldo-modificado",
                              respaldo: "La copia de seguridad no coincide con su huella guardada; no se ha restaurado ni eliminado.")
        case .respaldoSinHash:
            TextosBrida.texto("harness.error.claves.respaldo-sin-hash",
                              respaldo: "El registro no contiene la huella de la copia de seguridad; no se ha restaurado.")
        case .noSePudoLimpiarRespaldo:
            TextosBrida.texto("harness.error.claves.no-se-pudo-limpiar-respaldo",
                              respaldo: "El perfil se deshizo, pero no se pudo eliminar la copia de seguridad.")
        case .permisosOriginalesNoDisponibles:
            TextosBrida.texto("harness.error.claves.permisos-originales-no-disponibles",
                              respaldo: "No se guardaron los permisos originales; no se puede restaurar el archivo con seguridad.")
        case .configuracionModificada:
            TextosBrida.texto("harness.error.claves.configuracion-modificada",
                              respaldo: "No se puede deshacer con seguridad: el archivo cambió y no se pudo retirar solo el perfil de Brida.")
        case .estadoNoValido:
            TextosBrida.texto("harness.error.claves.estado-no-valido",
                              respaldo: "El registro local de deshacer no se pudo leer; se conservan el archivo y la copia de seguridad.")
        }
    }
}

public struct PlanConfiguracionHarness: Sendable, Equatable {
    public let harnessID: String
    public let archivoRelativo: String
    public let rutasAnadidas: [[String]]
    public let rutasYaPresentes: [[String]]
    public let lineasDiff: [String]
    /// Huella del archivo sobre el que se preparó; nil si no existía.
    fileprivate let hashBase: String?
    /// El archivo sin nada de Brida: lo que se guarda para deshacer. Nil si lo crea ella.
    fileprivate let contenidoSinBrida: Data?
    fileprivate let contenidoPropuesto: Data
    fileprivate let camposRetirables: [CampoJSONC]
    fileprivate let rutasContenedorasRetirables: [[String]]
}

public struct ResultadoAplicacionConfiguracion: Sendable, Equatable {
    public let archivoRelativo: String
    public let respaldoRelativo: String?
    public let rutasAnadidas: [[String]]
    public let lineasDiff: [String]
}

public struct ResultadoDeshacerConfiguracion: Sendable, Equatable {
    public let archivoRelativo: String
    public let rutasRetiradas: [[String]]
    public let seRestauroOriginal: Bool
}

/// Escritura acotada a rutas JSON/JSONC dentro del hogar del usuario. La vista
/// puede mostrar primero el diff y solo entonces llamar a `aplicar`.
public struct ConfiguracionReversibleJSONC {
    private struct Registro: Codable, Sendable {
        let harnessID: String
        let archivoRelativo: String
        let respaldoRelativo: String?
        let hashRespaldo: String?
        let permisosOriginales: Int?
        let hashAplicado: String
        let habiaArchivo: Bool
        let camposRetirables: [CampoJSONC]
        let rutasContenedorasRetirables: [[String]]?
    }

    private struct Estado: Codable, Sendable {
        var registros: [String: Registro] = [:]
    }

    private let directorioUsuario: URL
    private let directorioRespaldo: URL
    private let archivoEstado: URL
    private let administrador = FileManager.default

    public init(directorioUsuario: URL, directorioRespaldo: URL, archivoEstado: URL) {
        self.directorioUsuario = directorioUsuario.standardizedFileURL
        self.directorioRespaldo = directorioRespaldo.standardizedFileURL
        self.archivoEstado = archivoEstado.standardizedFileURL
    }

    /// Vale para la primera conexión y para cambiar las claves de un harness ya conectado: en ese caso se calcula
    /// el archivo completo antes de escribir, así que un conflicto deja la conexión anterior como estaba.
    public func preparar(
        harnessID: String,
        archivoRelativo: String,
        campos: [CampoJSONC]
    ) throws -> PlanConfiguracionHarness {
        try validarIdentificador(harnessID)
        let destino = try urlSegura(archivoRelativo)
        try rechazarEnlacesSimbolicos(hasta: destino)
        let actual = administrador.fileExists(atPath: destino.path) ? try Data(contentsOf: destino) : nil
        let registro = try cargarEstado().registros[harnessID]
        let original = try registro.map { try contenidoSinBrida(actual, registro: $0, archivoRelativo: archivoRelativo) }
            ?? actual
        let fusion = try FusionadorJSONC.fusionar(original: original, campos: campos)
        // El fusionador informa del primer subárbol insertado. Si el archivo
        // estaba vacío puede ser un ancestro compartido, como «providers»;
        // registrar ese objeto entero impediría deshacer Pi después de que
        // Gentle AI añadiera su proveedor hermano. Guardamos cada campo Brida
        // declarado que quedó dentro del subárbol nuevo y retiramos solo eso.
        let rutasRetirables = fusion.rutasAnadidas.flatMap { rutaAnadida in
            let camposNuevosCubiertos = campos.map(\.ruta).filter { $0.starts(with: rutaAnadida) }
            return camposNuevosCubiertos.isEmpty ? [rutaAnadida] : camposNuevosCubiertos
        }
        var rutasVistas: Set<[String]> = []
        let retirables = try rutasRetirables.compactMap { ruta -> CampoJSONC? in
            guard rutasVistas.insert(ruta).inserted else { return nil }
            guard let valor = valorConstruido(en: ruta, desde: campos) else {
                throw ErrorConfiguracionReversible.estadoNoValido
            }
            return CampoJSONC(ruta: ruta, valor: valor)
        }
        guard !retirables.isEmpty, fusion.contenido != actual else { throw ErrorConfiguracionReversible.noHayCambios }
        var rutasContenedoras = Set<[String]>()
        for rutaNueva in fusion.rutasAnadidas {
            for campo in campos.map(\.ruta) where campo.starts(with: rutaNueva) && campo.count > rutaNueva.count {
                for longitud in rutaNueva.count..<campo.count {
                    rutasContenedoras.insert(Array(campo.prefix(longitud)))
                }
            }
        }
        let diff = registro.map { Self.diffCambio(de: $0.camposRetirables, a: campos) }
            ?? Self.lineasDiff(campos: campos, rutasAnadidas: fusion.rutasAnadidas)
        return PlanConfiguracionHarness(
            harnessID: harnessID,
            archivoRelativo: archivoRelativo,
            rutasAnadidas: fusion.rutasAnadidas,
            rutasYaPresentes: fusion.rutasYaPresentes,
            lineasDiff: diff,
            hashBase: actual.map(Self.hash),
            contenidoSinBrida: original,
            contenidoPropuesto: fusion.contenido,
            camposRetirables: retirables,
            rutasContenedorasRetirables: rutasContenedoras.sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return $0.lexicographicallyPrecedes($1)
            }
        )
    }

    /// Lo que quedaría en el archivo si se deshiciera la conexión. Si nadie lo ha editado es el original guardado;
    /// si no, el archivo actual sin las claves de Brida.
    private func contenidoSinBrida(_ actual: Data?, registro: Registro, archivoRelativo: String) throws -> Data? {
        guard registro.archivoRelativo == archivoRelativo else { throw ErrorConfiguracionReversible.estadoNoValido }
        guard let actual else { throw ErrorConfiguracionReversible.configuracionModificada }
        if Self.hash(actual) == registro.hashAplicado {
            guard let respaldoRelativo = registro.respaldoRelativo else {
                guard !registro.habiaArchivo else { throw ErrorConfiguracionReversible.faltaRespaldo }
                return nil
            }
            if let original = try? Data(contentsOf: urlSeguraEnDirectorioRespaldo(respaldoRelativo)),
               Self.hash(original) == registro.hashRespaldo { return original }
        }
        return try sinClaves(de: registro, en: actual).contenido
    }

    private func sinClaves(de registro: Registro, en actual: Data) throws -> ResultadoRetiradaJSONC {
        do {
            let resultado = try FusionadorJSONC.retirar(original: actual, campos: registro.camposRetirables)
            let limpieza = try FusionadorJSONC.retirarContenedoresVacios(
                original: resultado.contenido, rutas: registro.rutasContenedorasRetirables ?? [])
            return ResultadoRetiradaJSONC(contenido: limpieza.contenido,
                                          rutasRetiradas: resultado.rutasRetiradas + limpieza.rutasRetiradas)
        } catch {
            throw ErrorConfiguracionReversible.configuracionModificada
        }
    }

    private static func diffCambio(de antes: [CampoJSONC], a campos: [CampoJSONC]) -> [String] {
        let retiradas = lineasDiff(campos: antes, rutasAnadidas: antes.map(\.ruta), signo: "-")
        let nuevas = lineasDiff(campos: campos, rutasAnadidas: campos.map(\.ruta))
        let iguales = Set(retiradas.map { $0.dropFirst() }).intersection(nuevas.map { $0.dropFirst() })
        return (retiradas + nuevas).filter { !iguales.contains($0.dropFirst()) }
    }

    public func tieneRegistro(harnessID: String) throws -> Bool {
        try cargarEstado().registros[harnessID] != nil
    }

    public func archivoRelativo(harnessID: String) throws -> String? {
        try cargarEstado().registros[harnessID]?.archivoRelativo
    }

    public func aplicar(_ plan: PlanConfiguracionHarness) throws -> ResultadoAplicacionConfiguracion {
        try validarIdentificador(plan.harnessID)
        let destino = try urlSegura(plan.archivoRelativo)
        try rechazarEnlacesSimbolicos(hasta: destino)
        let existeAhora = administrador.fileExists(atPath: destino.path)
        let original = existeAhora ? try Data(contentsOf: destino) : nil
        guard original.map(Self.hash) == plan.hashBase else { throw ErrorConfiguracionReversible.cambioConcurrente }

        let permisosOriginales: Int?
        if existeAhora {
            let atributos = try administrador.attributesOfItem(atPath: destino.path)
            guard let numero = atributos[.posixPermissions] as? NSNumber else {
                throw ErrorConfiguracionReversible.permisosOriginalesNoDisponibles
            }
            permisosOriginales = numero.intValue
        } else {
            permisosOriginales = nil
        }

        var estado = try cargarEstado()
        let respaldoAnterior = estado.registros[plan.harnessID]?.respaldoRelativo
        var respaldoRelativo: String?
        var hashRespaldo: String?
        if let contenidoSinBrida = plan.contenidoSinBrida {
            let subdirectorio = directorioRespaldo.appending(path: plan.harnessID, directoryHint: .isDirectory)
            try crearDirectorioPrivado(subdirectorio)
            let nombre = "\(UUID().uuidString.lowercased()).jsonc.bak"
            let respaldo = subdirectorio.appending(path: nombre)
            try validarRutaDentroDelHogar(respaldo)
            try contenidoSinBrida.write(to: respaldo, options: .atomic)
            try administrador.setAttributes([.posixPermissions: 0o600], ofItemAtPath: respaldo.path)
            respaldoRelativo = caminoRelativo(respaldo, desde: directorioUsuario)
            hashRespaldo = Self.hash(contenidoSinBrida)
        }

        try administrador.createDirectory(at: destino.deletingLastPathComponent(),
                                           withIntermediateDirectories: true,
                                           attributes: [.posixPermissions: 0o700])
        do {
            try plan.contenidoPropuesto.write(to: destino, options: .atomic)
            try administrador.setAttributes([.posixPermissions: permisosOriginales ?? 0o600], ofItemAtPath: destino.path)
            let registro = Registro(harnessID: plan.harnessID,
                                    archivoRelativo: plan.archivoRelativo,
                                    respaldoRelativo: respaldoRelativo,
                                    hashRespaldo: hashRespaldo,
                                    permisosOriginales: permisosOriginales,
                                    hashAplicado: Self.hash(plan.contenidoPropuesto),
                                    habiaArchivo: plan.contenidoSinBrida != nil,
                                    camposRetirables: plan.camposRetirables,
                                    rutasContenedorasRetirables: plan.rutasContenedorasRetirables)
            estado.registros[plan.harnessID] = registro
            try guardarEstado(estado)
        } catch {
            // Si falló el registro después de escribir, devuelve el archivo a
            // su estado previo antes de propagar el error.
            RegistroHarnesses.intentar("reponer la configuración anterior") {
                guard let original else { return try administrador.removeItem(at: destino) }
                try original.write(to: destino, options: .atomic)
                if let permisosOriginales {
                    try administrador.setAttributes([.posixPermissions: permisosOriginales], ofItemAtPath: destino.path)
                }
            }
            if let respaldoRelativo { retirarRespaldo(respaldoRelativo) }
            throw error
        }

        if let respaldoAnterior { retirarRespaldo(respaldoAnterior) }
        return ResultadoAplicacionConfiguracion(archivoRelativo: plan.archivoRelativo,
                                                respaldoRelativo: respaldoRelativo,
                                                rutasAnadidas: plan.rutasAnadidas,
                                                lineasDiff: plan.lineasDiff)
    }

    private func retirarRespaldo(_ relativo: String) {
        RegistroHarnesses.intentar("borrar una copia que ya no hace falta") {
            try administrador.removeItem(at: urlSeguraEnDirectorioRespaldo(relativo))
        }
    }

    public func deshacer(harnessID: String) throws -> ResultadoDeshacerConfiguracion {
        try validarIdentificador(harnessID)
        var estado = try cargarEstado()
        guard let registro = estado.registros[harnessID] else { throw ErrorConfiguracionReversible.faltaRespaldo }
        let destino = try urlSegura(registro.archivoRelativo)
        try rechazarEnlacesSimbolicos(hasta: destino)
        guard administrador.fileExists(atPath: destino.path), let actual = try? Data(contentsOf: destino) else {
            throw ErrorConfiguracionReversible.configuracionModificada
        }

        var respaldo: URL?
        var contenidoRespaldo: Data?
        var respaldoVerificado = false
        if let respaldoRelativo = registro.respaldoRelativo {
            let url = try urlSeguraEnDirectorioRespaldo(respaldoRelativo)
            guard let contenido = try? Data(contentsOf: url) else {
                throw ErrorConfiguracionReversible.faltaRespaldo
            }
            respaldo = url
            contenidoRespaldo = contenido
            if let hashEsperado = registro.hashRespaldo {
                guard Self.hash(contenido) == hashEsperado else {
                    throw ErrorConfiguracionReversible.respaldoModificado
                }
                respaldoVerificado = true
            }
        } else if registro.habiaArchivo {
            throw ErrorConfiguracionReversible.faltaRespaldo
        }

        let rutas = registro.camposRetirables.map(\.ruta)
        let restaurado: Bool
        let retiradas: [[String]]
        let hashActual = Self.hash(actual)
        let esPerfilAplicado = hashActual == registro.hashAplicado
        let yaEsOriginal = respaldoVerificado && registro.hashRespaldo == hashActual
        let atributosActuales = try? administrador.attributesOfItem(atPath: destino.path)
        let permisosActuales = (atributosActuales?[.posixPermissions] as? NSNumber)?.intValue

        if esPerfilAplicado || yaEsOriginal {
            if registro.habiaArchivo {
                guard let original = contenidoRespaldo else {
                    throw ErrorConfiguracionReversible.faltaRespaldo
                }
                guard let hashEsperado = registro.hashRespaldo,
                      Self.hash(original) == hashEsperado else {
                    throw ErrorConfiguracionReversible.respaldoSinHash
                }
                guard let permisosOriginales = registro.permisosOriginales else {
                    throw ErrorConfiguracionReversible.permisosOriginalesNoDisponibles
                }
                guard respaldo != nil else {
                    throw ErrorConfiguracionReversible.faltaRespaldo
                }
                try original.write(to: destino, options: .atomic)
                try administrador.setAttributes([.posixPermissions: permisosOriginales], ofItemAtPath: destino.path)
                retiradas = rutas
            } else {
                try administrador.removeItem(at: destino)
                retiradas = rutas
            }
            restaurado = true
        } else {
            let limpio = try sinClaves(de: registro, en: actual)
            do {
                try limpio.contenido.write(to: destino, options: .atomic)
                if let permisosActuales {
                    try administrador.setAttributes([.posixPermissions: permisosActuales], ofItemAtPath: destino.path)
                }
                retiradas = limpio.rutasRetiradas
            } catch {
                throw ErrorConfiguracionReversible.configuracionModificada
            }
            restaurado = false
        }
        estado.registros.removeValue(forKey: harnessID)
        try guardarEstado(estado)
        if respaldoVerificado, let respaldo {
            do {
                try administrador.removeItem(at: respaldo)
                try? administrador.removeItem(at: respaldo.deletingLastPathComponent())
            } catch {
                estado.registros[harnessID] = registro
                try? guardarEstado(estado)
                throw ErrorConfiguracionReversible.noSePudoLimpiarRespaldo
            }
        }
        return ResultadoDeshacerConfiguracion(archivoRelativo: registro.archivoRelativo,
                                              rutasRetiradas: retiradas,
                                              seRestauroOriginal: restaurado)
    }

    private func urlSegura(_ relativo: String) throws -> URL {
        guard !relativo.hasPrefix("/"), !relativo.isEmpty else {
            throw ErrorConfiguracionReversible.rutaRelativaInsegura
        }
        let componentes = relativo.split(separator: "/", omittingEmptySubsequences: false)
        guard componentes.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw ErrorConfiguracionReversible.rutaRelativaInsegura
        }
        let destino = componentes.reduce(directorioUsuario) { $0.appending(path: String($1)) }.standardizedFileURL
        guard destino.path.hasPrefix(directorioUsuario.path + "/") else {
            throw ErrorConfiguracionReversible.rutaRelativaInsegura
        }
        return destino
    }

    /// Falla cerrado: un componente que no se puede inspeccionar no se da por
    /// «sin enlace»; se rechaza la ruta entera, igual que un enlace simbólico.
    private func rechazarEnlacesSimbolicos(hasta destino: URL) throws {
        var actual = directorioUsuario
        for componente in destino.pathComponents.dropFirst(directorioUsuario.pathComponents.count) {
            actual.append(path: componente)
            let valores: URLResourceValues
            do {
                valores = try actual.resourceValues(forKeys: [.isSymbolicLinkKey])
            } catch {
                // Un tramo que aún no existe no puede ser un enlace: al crear el
                // archivo por primera vez no hay nada que inspeccionar. Cualquier
                // otro fallo (permiso, tramo que no es directorio) se rechaza.
                let ns = error as NSError
                if ns.domain == NSCocoaErrorDomain, ns.code == NSFileReadNoSuchFileError { return }
                throw ErrorConfiguracionReversible.enlaceNoVerificable
            }
            if valores.isSymbolicLink == true {
                throw ErrorConfiguracionReversible.enlaceSimbolico
            }
        }
    }

    private func urlSeguraEnDirectorioRespaldo(_ relativo: String) throws -> URL {
        let componentes = relativo.split(separator: "/", omittingEmptySubsequences: false)
        guard !relativo.hasPrefix("/"), !componentes.isEmpty,
              componentes.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw ErrorConfiguracionReversible.rutaRelativaInsegura
        }
        let destino = componentes.reduce(directorioUsuario) { $0.appending(path: String($1)) }.standardizedFileURL
        guard directorioRespaldo.path.hasPrefix(directorioUsuario.path + "/"),
              destino.path.hasPrefix(directorioRespaldo.path + "/") else {
            throw ErrorConfiguracionReversible.rutaRelativaInsegura
        }
        try validarRutaDentroDelHogar(destino)
        return destino
    }

    private func validarIdentificador(_ identificador: String) throws {
        let valido = !identificador.isEmpty && identificador.utf8.allSatisfy {
            ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45
        }
        guard valido else { throw ErrorConfiguracionReversible.rutaRelativaInsegura }
    }

    private func validarRutaDentroDelHogar(_ url: URL) throws {
        let ruta = url.standardizedFileURL
        guard ruta.path.hasPrefix(directorioUsuario.path + "/") else {
            throw ErrorConfiguracionReversible.rutaRelativaInsegura
        }
        try rechazarEnlacesSimbolicos(hasta: ruta)
    }

    private func caminoRelativo(_ url: URL, desde raiz: URL) -> String {
        String(url.path.dropFirst(raiz.path.count + 1))
    }

    private func valorConstruido(en ruta: [String], desde campos: [CampoJSONC]) -> ValorJSONC? {
        if let exacto = campos.first(where: { $0.ruta == ruta }) { return exacto.valor }
        let hijos = Set(campos.compactMap { campo -> String? in
            guard campo.ruta.count > ruta.count, Array(campo.ruta.prefix(ruta.count)) == ruta else { return nil }
            return campo.ruta[ruta.count]
        })
        guard !hijos.isEmpty else { return nil }
        var objeto: [String: ValorJSONC] = [:]
        for hijo in hijos {
            guard let valor = valorConstruido(en: ruta + [hijo], desde: campos) else { return nil }
            objeto[hijo] = valor
        }
        return .objeto(objeto)
    }

    private static func lineasDiff(
        campos: [CampoJSONC], rutasAnadidas: [[String]], signo: String = "+"
    ) -> [String] {
        var hojas: [([String], ValorJSONC)] = []

        func aplanar(_ valor: ValorJSONC, ruta: [String]) {
            if case let .objeto(hijos) = valor {
                for clave in hijos.keys.sorted() {
                    if let hijo = hijos[clave] { aplanar(hijo, ruta: ruta + [clave]) }
                }
            } else {
                hojas.append((ruta, valor))
            }
        }

        for campo in campos { aplanar(campo.valor, ruta: campo.ruta) }
        return hojas
            .filter { ruta, _ in rutasAnadidas.contains(where: { ruta.starts(with: $0) }) }
            .sorted { $0.0.lexicographicallyPrecedes($1.0) }
            .map { ruta, valor in
                "\(signo) \(ruta.joined(separator: ".")) = \(describir(valor, clave: ruta.last ?? ""))"
            }
    }

    private static func describir(_ valor: ValorJSONC, clave: String) -> String {
        let nombre = clave.lowercased()
        // `max_tokens` cuenta palabras: no es una credencial.
        let esSecreto = !nombre.contains("tokens")
            && ["key", "token", "secret", "password", "authorization", "credential", "cookie"].contains(where: nombre.contains)
        guard !esSecreto else { return "[oculto]" }
        return switch valor {
        case let .cadena(texto): String(reflecting: texto)
        case let .numero(numero): String(numero)
        case let .entero(entero): String(entero)
        case let .booleano(booleano): String(booleano)
        case .nulo: "null"
        case let .arreglo(valores):
            "[" + valores.map { describir($0, clave: clave) }.joined(separator: ", ") + "]"
        case let .objeto(hijos):
            "{" + hijos.sorted { $0.key < $1.key }
                .map { "\($0.key): \(describir($0.value, clave: $0.key))" }.joined(separator: ", ") + "}"
        }
    }

    private func cargarEstado() throws -> Estado {
        try validarRutaDentroDelHogar(archivoEstado)
        guard administrador.fileExists(atPath: archivoEstado.path) else { return Estado() }
        do { return try JSONDecoder().decode(Estado.self, from: Data(contentsOf: archivoEstado)) }
        catch { throw ErrorConfiguracionReversible.estadoNoValido }
    }

    private func guardarEstado(_ estado: Estado) throws {
        try validarRutaDentroDelHogar(archivoEstado)
        try crearDirectorioPrivado(archivoEstado.deletingLastPathComponent())
        try validarRutaDentroDelHogar(archivoEstado)
        let datos = try JSONEncoder().encode(estado)
        try datos.write(to: archivoEstado, options: .atomic)
        try administrador.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archivoEstado.path)
    }

    private func crearDirectorioPrivado(_ url: URL) throws {
        try validarRutaDentroDelHogar(url)
        try administrador.createDirectory(at: url, withIntermediateDirectories: true,
                                          attributes: [.posixPermissions: 0o700])
        try validarRutaDentroDelHogar(url)
        try administrador.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    private static func hash(_ datos: Data) -> String {
        SHA256.hash(data: datos).map { String(format: "%02x", $0) }.joined()
    }
}

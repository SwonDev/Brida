//
//  NombresAnteriores.swift — nombres que usó una instalación antigua, para encontrar y mudar lo que guardó
//
//  Salen de `nombres_anteriores.json`, el mismo archivo que usa el backend. No se publica: sin él no hay ningún nombre
//  anterior y nada de esto hace nada.
//

import Foundation

public struct NombresAnteriores: Decodable, Sendable, Equatable {
    /// Identificador que tuvo la sección de almacenamiento en preferencias y enlaces.
    public let almacenamiento: String?
    /// Carpeta de los datos de Brida dentro de su disco.
    public let carpetaDatos: String?

    private enum CodingKeys: String, CodingKey {
        case almacenamiento
        case carpetaDatos = "carpeta_datos"
    }

    public init(almacenamiento: String? = nil, carpetaDatos: String? = nil) {
        self.almacenamiento = almacenamiento
        self.carpetaDatos = carpetaDatos
    }

    public static let deEstaApp = leer(
        Bundle.main.resourceURL?.appendingPathComponent("backend/gestor_modelos/nombres_anteriores.json"))

    static func leer(_ url: URL?) -> NombresAnteriores {
        guard let url, let datos = try? Data(contentsOf: url),
              let nombres = try? JSONDecoder().decode(NombresAnteriores.self, from: datos) else {
            return NombresAnteriores()
        }
        return nombres
    }

    // MARK: - Sección de almacenamiento

    /// El id vigente de una sección escrita con cualquiera de sus nombres: un enlace o un Atajo antiguo sigue abriendo.
    public func seccionVigente(_ id: String) -> String {
        id == almacenamiento ? Seccion.almacenamiento.id : id
    }

    /// Pasa al id vigente las preferencias guardadas con el anterior: claves (`vista.<id>.modo`), valores
    /// (la sección abierta) y lo que va dentro de un JSON (atajos, sesión). Lo ya guardado con el vigente manda.
    /// Devuelve cuántas claves ha tocado.
    @discardableResult
    public func mudarPreferencias(_ defaults: UserDefaults, dominio: String?) -> Int {
        guard let almacenamiento, let dominio, let guardadas = defaults.persistentDomain(forName: dominio) else {
            return 0
        }
        var tocadas = 0
        for (clave, valor) in guardadas {
            let nueva = mudar(clave, almacenamiento)
            let (mudado, cambia) = mudar(valor: valor, almacenamiento)
            guard cambia || nueva != clave else { continue }
            tocadas += 1
            if nueva == clave || guardadas[nueva] == nil { defaults.set(mudado, forKey: nueva) }
            if nueva != clave { defaults.removeObject(forKey: clave) }
        }
        return tocadas
    }

    /// Solo cambia un componente entero de un identificador con puntos; una ruta o una frase no se tocan.
    private func mudar(_ texto: String, _ anterior: String) -> String {
        guard texto.contains(anterior) else { return texto }
        return texto.split(separator: ".", omittingEmptySubsequences: false)
            .map { $0 == anterior ? Substring(Seccion.almacenamiento.id) : $0 }.joined(separator: ".")
    }

    private func mudar(valor: Any, _ anterior: String) -> (Any, Bool) {
        switch valor {
        case let texto as String:
            let nuevo = mudar(texto, anterior)
            return (nuevo, nuevo != texto)
        case let datos as Data:
            guard datos.range(of: Data(anterior.utf8)) != nil,
                  let objeto = try? JSONSerialization.jsonObject(with: datos),
                  case let (nuevo, true) = mudar(valor: objeto, anterior),
                  let codificado = try? JSONSerialization.data(withJSONObject: nuevo) else { return (datos, false) }
            return (codificado, true)
        case let lista as [Any]:
            let pares = lista.map { mudar(valor: $0, anterior) }
            return (pares.map(\.0), pares.contains(where: \.1))
        case let mapa as [String: Any]:
            var nuevo: [String: Any] = [:]
            var cambia = false
            for (clave, valor) in mapa {
                let claveNueva = mudar(clave, anterior)
                let (mudado, tocado) = mudar(valor: valor, anterior)
                cambia = cambia || tocado || claveNueva != clave
                if claveNueva == clave || mapa[claveNueva] == nil { nuevo[claveNueva] = mudado }
            }
            return (nuevo, cambia)
        default:
            return (valor, false)
        }
    }
}

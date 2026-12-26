//
//  ListasBloqueoNavegador.swift — compilación de las listas de bloqueo del navegador de Brida
//
//  El backend de Brida descarga, verifica y convierte las listas fijadas (EasyList y EasyPrivacy)
//  a JSON de WebKit bajo la raíz de datos (operación `listas-bloqueo`) y deja cada versión como
//  candidata. Este archivo las compila en segundo plano con WKContentRuleListStore y, solo cuando
//  todos sus bloques compilan sin error, activa la candidata con la orden explícita del contrato
//  App↔CLI (`listas-bloqueo activar <id> <versión> --compilada <identificador>`); el backend solo
//  la acepta para una candidata ya verificada cuyo identificador compilado corresponde a ella.
//  Ante cualquier fallo, la última versión válida sigue activa.
//
//  La cuota por bloque es conservadora: el límite de reglas del parser de WebKit varía entre
//  versiones (el código actual muestra 150 000, pero no es un contrato estable de Apple), así
//  que una lista grande se parte en varios bloques, cada uno su propia WKContentRuleList.
//
//  La sesión del navegador carga las versiones activas y las añade al WKUserContentController
//  antes de navegar; aquí se compilan, se activan, se conectan y se limpian.
//

import Foundation
import GestorModelosCore
import WebKit

/// Error de compilación de las listas de bloqueo.
enum ErrorListasBloqueo: Error, LocalizedError {
    case jsonInvalido(String)
    case sinReglas
    case compilacionFallida(String)

    var errorDescription: String? {
        switch self {
        case .jsonInvalido(let causa): return TextosZona02b.texto("zona02b.navegadorlistasbloqueonavegadors.001", [String(describing: (causa))])
        case .sinReglas: return TextosZona02b.texto("zona02b.navegadorlistasbloqueonavegadors.002")
        case .compilacionFallida(let causa): return TextosZona02b.texto("zona02b.navegadorlistasbloqueonavegadors.003", [String(describing: (causa))])
        }
    }
}

/// Compila un bloque de reglas WebKit en el almacén, o lanza.
/// Seam de pruebas: el compilador real usa WKContentRuleListStore; las pruebas inyectan uno falso.
protocol CompiladorListasBloqueo {
    func compilarBloque(identificador: String, reglasJSON: String) async throws
    func eliminarBloque(identificador: String) async throws
    func identificadoresDisponibles() async throws -> [String]
    func cargarBloque(identificador: String) async throws -> WKContentRuleList?
}

/// Compilador real: WKContentRuleListStore en un directorio de los datos de Brida.
/// Las pruebas crean el store con `WKContentRuleListStore(url:)` en su directorio temporal propio,
/// nunca en el HOME real.
final class CompiladorWebKitListas: CompiladorListasBloqueo {
    private let almacen: WKContentRuleListStore

    init(url: URL) {
        almacen = WKContentRuleListStore(url: url)
    }

    func compilarBloque(identificador: String, reglasJSON: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            almacen.compileContentRuleList(forIdentifier: identificador,
                                           encodedContentRuleList: reglasJSON) { lista, error in
                if let error {
                    continuation.resume(throwing:
                        ErrorListasBloqueo.compilacionFallida(error.localizedDescription))
                } else if lista == nil {
                    continuation.resume(throwing:
                        ErrorListasBloqueo.compilacionFallida(TextosZona02b.texto("zona02b.navegadorlistasbloqueonavegadors.004")))
                } else {
                    continuation.resume()
                }
            }
        }
    }

    func eliminarBloque(identificador: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            almacen.removeContentRuleList(forIdentifier: identificador) { error in
                if let error {
                    continuation.resume(throwing:
                        ErrorListasBloqueo.compilacionFallida(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            }
        }
    }

    func identificadoresDisponibles() async throws -> [String] {
        await almacen.availableIdentifiers() ?? []
    }

    func cargarBloque(identificador: String) async throws -> WKContentRuleList? {
        do {
            return try await almacen.contentRuleList(forIdentifier: identificador)
        } catch let error as NSError where error.domain == "WKErrorDomain" && error.code == 7 {
            // WebKit lanza WKErrorDomain Code=7 cuando el identificador no existe;
            // lo tratamos como bloque ausente (nil) para no abortar las demás listas.
            return nil
        }
    }
}

/// Activa en el backend una candidata que WebKit ya compiló: la orden explícita del contrato
/// App↔CLI `listas-bloqueo activar <id> <versión> --compilada <identificador>`, llevando el
/// identificador de la lista que la App obtuvo al compilar esa versión. Seam de pruebas: la
/// producción emite la orden por el runner de órdenes cerradas; las pruebas inyectan un doble
/// que la registra.
protocol ActivadorListasBloqueo {
    func activar(lista: String, version: String, compilada: String) async throws
}

protocol ReceptorListaReglas: AnyObject {
    func agregar(_ lista: WKContentRuleList)
}

extension WKUserContentController: ReceptorListaReglas {
    func agregar(_ lista: WKContentRuleList) { add(lista) }
}

/// Activador real: emite la orden por el runner de órdenes cerradas del backend. El backend solo
/// la acepta para una candidata ya verificada; si la rechaza, el fallo se propaga y la versión
/// anterior sigue activa.
struct ActivadorBackendListas: ActivadorListasBloqueo {
    private let ejecutor: any EjecutorBackend

    init(ejecutor: any EjecutorBackend = BackendProcessRunner()) {
        self.ejecutor = ejecutor
    }

    func activar(lista: String, version: String, compilada: String) async throws {
        let respuesta = try await ejecutor.ejecutar(.listasActivar(lista: lista, version: version,
                                                                    compilada: compilada),
                                                    jsonStdin: nil)
        guard respuesta.codigoSalida == 0 else {
            if case let .fallo(codigo, mensaje) = respuesta.contrato?.error ?? .ninguno {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
            }
            throw ErrorBackend.datosNoValidos(
                TextosZona02b.texto("zona02b.navegadorlistasbloqueonavegadors.005", [String(describing: (lista)), String(describing: (respuesta.codigoSalida))]))
        }
    }
}

/// Estado de una lista de bloqueo: versión activa, sus identificadores, reglas y último error.
struct EstadoListaBloqueo: Equatable {
    var version: String?
    var identificadores: [String] = []
    var reglas: Int = 0
    var ultimoError: String?
}

struct FalloCargaListaBloqueo: Equatable {
    let id: String
    let motivo: String
}

struct ResultadoAplicacionListasBloqueo: Equatable {
    var bloquesFaltantes: [String] = []
    var fallosCarga: [FalloCargaListaBloqueo] = []
}

/// Compila las candidatas del backend y las activa por la orden explícita del contrato solo si
/// compilan; conserva la última versión válida ante cualquier fallo.
final class ListasBloqueoNavegador {
    /// Cuota conservadora de reglas por bloque: el límite de WebKit varía entre versiones y no es
    /// un contrato estable; con este tope ninguna lista llega cerca de él.
    static let cuotaReglasPorBloque = 10_000

    private let compilador: CompiladorListasBloqueo
    private let activador: ActivadorListasBloqueo
    private let cuotaReglasPorBloque: Int
    private(set) var estados: [String: EstadoListaBloqueo] = [:]

    init(compilador: CompiladorListasBloqueo,
         activador: ActivadorListasBloqueo = ActivadorBackendListas(),
         cuotaReglasPorBloque: Int = ListasBloqueoNavegador.cuotaReglasPorBloque) {
        self.compilador = compilador
        self.activador = activador
        self.cuotaReglasPorBloque = cuotaReglasPorBloque
    }

    /// Compila una lista desde su JSON de WebKit y, si compila, activa su versión en el backend.
    /// La activación es la orden explícita del contrato App↔CLI: solo se emite cuando todos los
    /// bloques compilan; ante cualquier fallo la versión anterior sigue activa y los bloques
    /// parciales de la nueva se retiran del almacén.
    func actualizarLista(id: String, rutaJSON: URL, version: String) async -> EstadoListaBloqueo {
        var estado = estados[id] ?? EstadoListaBloqueo()
        // Los bloques de esta versión que ya existen en el almacén: el almacén de WebKit persiste
        // en disco, así que sobreviven a un reinicio (`estados` solo vive en memoria). Se leen
        // antes de compilar: si el listado falla, los caminos de fallo no retiran nada (ningún
        // bloque activo se borra a ciegas).
        let previos = await bloquesDeVersion(id: id, version: version)
        do {
            let reglas = try leerReglas(rutaJSON)
            let base = identificadorBase(id: id, version: version)
            var nuevos: [String] = []
            do {
                for (indice, bloque) in Self.dividir(reglas, cuota: cuotaReglasPorBloque).enumerated() {
                    let identificador = "\(base)-bloque\(indice)"
                    try await compilador.compilarBloque(identificador: identificador,
                                                        reglasJSON: try jsonDelBloque(bloque))
                    nuevos.append(identificador)
                }
            } catch {
                // Retira solo los bloques parciales que no estaban ya activos: reactivar la misma
                // versión conserva sus bloques (`previos` lee el almacén, no `estados`); la
                // anterior sigue activa.
                await retirarNoActivos(nuevos, previos: previos)
                estado.ultimoError = mensaje(error)
                estados[id] = estado
                return estado
            }
            // Solo si compila: activa la versión en el backend con la orden explícita del contrato,
            // llevando el identificador de la lista compilada en esa versión. Si el backend la
            // rechaza, los bloques de la nueva se retiran y la versión anterior sigue activa.
            do {
                try await activador.activar(lista: id, version: version, compilada: base)
            } catch {
                await retirarNoActivos(nuevos, previos: previos)
                estado.ultimoError = mensaje(error)
                estados[id] = estado
                return estado
            }
            // Activa la versión nueva: retira del almacén todo bloque de esta lista que no pertenezca
            // a la versión recién compilada. Así la versión anterior y los huérfanos de una instancia
            // previa (el almacén de WebKit persiste en disco; `estados` solo vive en memoria) dejan de
            // bloquear. Reactivar la misma versión no retira nada: sus bloques ya están en `nuevos`.
            await eliminarBestEffort(await huérfanosDeLista(id: id, conservando: nuevos))
            estado = EstadoListaBloqueo(version: version, identificadores: nuevos,
                                        reglas: reglas.count, ultimoError: nil)
            estados[id] = estado
            return estado
        } catch {
            estado.ultimoError = mensaje(error)
            estados[id] = estado
            return estado
        }
    }

    func estadoDe(id: String) -> EstadoListaBloqueo? {
        estados[id]
    }

    /// Conecta al WKWebView únicamente los bloques compilados que corresponden a versiones activas.
    /// Los bloques ausentes y los demás errores quedan diferenciados para construir un
    /// aviso preciso; ninguno impide intentar las demás listas.
    @discardableResult
    func aplicarActivas(_ activas: [(id: String, version: String, reglas: Int)],
                        en controlador: any ReceptorListaReglas) async throws -> ResultadoAplicacionListasBloqueo {
        var resultado = ResultadoAplicacionListasBloqueo()
        for activa in activas {
            guard ValidadorIdLocal.matches(activa.id), activa.reglas > 0 else { continue }
            let base = identificadorBase(id: activa.id, version: activa.version)
            let cantidad = (activa.reglas + cuotaReglasPorBloque - 1) / cuotaReglasPorBloque
            for indice in 0..<cantidad {
                let id = "\(base)-bloque\(indice)"
                do {
                    guard let lista = try await compilador.cargarBloque(identificador: id) else {
                        if !resultado.bloquesFaltantes.contains(activa.id) {
                            resultado.bloquesFaltantes.append(activa.id)
                        }
                        continue
                    }
                    controlador.agregar(lista)
                } catch {
                    let fallo = FalloCargaListaBloqueo(id: activa.id, motivo: error.localizedDescription)
                    if !resultado.fallosCarga.contains(fallo) { resultado.fallosCarga.append(fallo) }
                }
            }
        }
        return resultado
    }

    /// Parte las reglas en bloques de como máximo `cuota`; la cuota es conservadora e inyectable.
    static func dividir<T>(_ elementos: [T], cuota: Int) -> [[T]] {
        guard cuota > 0 else { return elementos.isEmpty ? [] : [elementos] }
        var bloques: [[T]] = []
        var indice = 0
        while indice < elementos.count {
            let fin = min(indice + cuota, elementos.count)
            bloques.append(Array(elementos[indice..<fin]))
            indice = fin
        }
        return bloques
    }

    private func leerReglas(_ ruta: URL) throws -> [[String: Any]] {
        let datos: Data
        do {
            datos = try Data(contentsOf: ruta)
        } catch {
            throw ErrorListasBloqueo.jsonInvalido(TextosZona02b.texto("zona02b.navegadorlistasbloqueonavegadors.007", [String(describing: (ruta.lastPathComponent))]))
        }
        let objeto: Any
        do {
            objeto = try JSONSerialization.jsonObject(with: datos)
        } catch {
            throw ErrorListasBloqueo.jsonInvalido(mensaje(error))
        }
        guard let reglas = objeto as? [[String: Any]], !reglas.isEmpty else {
            throw ErrorListasBloqueo.sinReglas
        }
        return reglas
    }

    private func jsonDelBloque(_ bloque: [[String: Any]]) throws -> String {
        let datos = try JSONSerialization.data(withJSONObject: bloque, options: [])
        return String(decoding: datos, as: UTF8.self)
    }

    private func identificadorBase(id: String, version: String) -> String {
        let segura = String(version.map {
            $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-" ? $0 : "-"
        })
        return "brida-listas-\(id)-\(segura)"
    }

    private func eliminarBestEffort(_ identificadores: [String]) async {
        for identificador in identificadores {
            // Best effort: un bloque que no se puede retirar no impide activar la versión nueva;
            // queda en el almacén y las reglas antiguas no bloquean dos veces lo mismo.
            try? await compilador.eliminarBloque(identificador: identificador)
        }
    }

    /// Bloques de esta lista presentes en el almacén que no pertenecen a la versión `conservando`:
    /// la versión anterior y los huérfanos de una instancia previa. Best effort: si el listado falla,
    /// no se retira nada (la activación de la versión nueva sigue siendo válida).
    private func huérfanosDeLista(id: String, conservando: [String]) async -> [String] {
        let prefijo = "brida-listas-\(id)-"
        let disponibles: [String]
        do {
            disponibles = try await compilador.identificadoresDisponibles()
        } catch {
            return []
        }
        return disponibles.filter { $0.hasPrefix(prefijo) && !conservando.contains($0) }
    }

    /// Retira los bloques de la versión en curso que no estaban ya activos en el almacén.
    /// `previos` nil (listado fallido) no retira nada: ningún bloque activo se borra a ciegas.
    private func retirarNoActivos(_ nuevos: [String], previos: [String]?) async {
        guard let previos else { return }
        await eliminarBestEffort(nuevos.filter { !previos.contains($0) })
    }

    /// Bloques de esta versión ya presentes en el almacén de WebKit: persisten entre reinicios
    /// (el almacén vive en disco; `estados` solo en memoria). Best effort: nil si el listado falla.
    private func bloquesDeVersion(id: String, version: String) async -> [String]? {
        let prefijo = identificadorBase(id: id, version: version)
        do {
            let disponibles = try await compilador.identificadoresDisponibles()
            return disponibles.filter { $0.hasPrefix(prefijo) }
        } catch {
            return nil
        }
    }

    private func mensaje(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

private enum ValidadorIdLocal {
    static func matches(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 64 && value.allSatisfy {
            $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "."
        }
    }
}

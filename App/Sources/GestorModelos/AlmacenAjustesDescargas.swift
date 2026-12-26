//
//  AlmacenAjustesDescargas.swift — espejo de Hugging Face, proxy, credencial, límite de caudal y reparación de modelos
//
//  Todo pasa por `descargas-ajustes`; nada se guarda en UserDefaults. Cada cambio
//  es una petición separada y su error vuelve al campo que lo causó. La
//  credencial del proxy nunca se guarda aquí ni se muestra: la recibe el backend
//  y la guarda en el Llavero. El backend informa solo si hay una guardada
//  (`proxy_http_credencial`, `proxy_https_credencial`); con una versión que no lo
//  informa, la pantalla solo la da por guardada tras un envío correcto en esta sesión.
//

import Foundation
import GestorModelosCore
import Observation

public enum FaseAjustesDescargas: Sendable, Equatable {
    case inicial, cargando, listo
    case error(String)
}

/// Campo de la pantalla de ajustes; la clave de los errores inline.
public enum CampoAjusteDescarga: Hashable, Sendable {
    case espejo, confianza, proxyHttp, proxyHttps, credencialHttp, credencialHttps, limite, reparacion
}

@Observable
@MainActor
public final class AlmacenAjustesDescargas {
    let cliente: BackendCliente

    public private(set) var ajustes: AjustesDescargas?
    public private(set) var fase: FaseAjustesDescargas = .inicial
    /// Error de cada campo, tal como lo devuelve el backend o la validación local.
    public private(set) var errores: [CampoAjusteDescarga: String] = [:]
    /// Campos con una petición en vuelo.
    public private(set) var guardando: Set<CampoAjusteDescarga> = []
    /// Credenciales enviadas con éxito en esta sesión (no consta en el backend tras reiniciar).
    public private(set) var credencialesEnviadas: Set<CampoAjusteDescarga> = []

    /// `argumentos` solo alimenta la semilla de capturas (`--descargas-semilla`); en uso normal no se usa.
    let argumentos: [String]

    public convenience init(cliente: BackendCliente = BackendCliente()) {
        self.init(cliente: cliente, argumentos: CommandLine.arguments)
    }

    init(cliente: BackendCliente, argumentos: [String]) {
        self.cliente = cliente
        self.argumentos = argumentos
    }

    public var esOficial: Bool { ajustes?.hfEndpoint == AjustesDescargas.oficial.hfEndpoint }

    public func cargar() async {
        fase = .cargando
        do {
#if BRIDA_SIN_CAPTURAS
            ajustes = try await cliente.ajustesDescargas()
#else
            // Solo capturas con `--descargas-semilla`: ajustes de muestra; sin ella, lo que devuelve el backend.
            if let semilla = SemillaCapturaAjustesDescargas.ajustes(en: argumentos) {
                ajustes = semilla
            } else {
                ajustes = try await cliente.ajustesDescargas()
            }
#endif
            fase = .listo
        } catch {
            fase = .error(AlmacenDescargas.texto(error))
        }
    }

    /// Envía un único cambio y devuelve si el backend lo aplicó. Un campo con
    /// una petición en vuelo no lanza otra: el segundo clic no duplica el cambio.
    @discardableResult
    public func guardar(_ cambio: CambioAjusteDescarga, en campo: CampoAjusteDescarga) async -> Bool {
        guard !guardando.contains(campo) else { return false }
        errores[campo] = nil
        guardando.insert(campo)
        defer { guardando.remove(campo) }
        do {
            ajustes = try await cliente.guardarAjusteDescarga(cambio)
            return true
        } catch {
            errores[campo] = AlmacenDescargas.texto(error)
            return false
        }
    }

    /// Cambia el espejo. Si cambia de host, la confianza anterior ya no vale: se retira.
    public func aplicarEspejo(_ texto: String) async -> Bool {
        let url = texto.trimmingCharacters(in: .whitespaces)
        guard let valida = Self.urlHTTPS(url) else {
            errores[.espejo] = TextosZona02a.t("zona02a.almacenajustesdescargasswift.004")
            return false
        }
        let anterior = ajustes
        guard await guardar(.hfEndpoint(valida), en: .espejo) else { return false }
        if let anterior, anterior.hfEndpoint != valida, anterior.espejoConfiable {
            await guardar(.espejoConfiable(false, confirmado: false), en: .confianza)
        }
        return true
    }

    /// Activa o desactiva la confianza en el espejo. `true` exige que la persona haya
    /// leído el aviso de riesgo: la vista lo muestra antes de llamar.
    public func confiarEnEspejo(_ valor: Bool) async -> Bool {
        await guardar(.espejoConfiable(valor, confirmado: valor), en: .confianza)
    }

    /// Guarda la URL del proxy sin credencial. Cadena vacía lo quita.
    /// Cambiar la dirección borra la credencial guardada: el backend lo hace así.
    public func aplicarProxy(_ campo: CampoAjusteDescarga, texto: String) async -> Bool {
        let url = texto.trimmingCharacters(in: .whitespaces)
        if !url.isEmpty, Self.urlProxy(url) == nil {
            errores[campo] = TextosZona02a.t("zona02a.almacenajustesdescargasswift.005")
            return false
        }
        let cambio: CambioAjusteDescarga = campo == .proxyHttp ? .proxyHttp(url) : .proxyHttps(url)
        let ok = await guardar(cambio, en: campo)
        if ok { credencialesEnviadas.remove(credencialDe(campo)) }
        return ok
    }

    /// Envía la credencial del proxy. El backend la guarda en el Llavero y la quita de la URL.
    public func guardarCredencial(_ campo: CampoAjusteDescarga, usuario: String, clave: String) async -> Bool {
        let base = campo == .proxyHttp ? ajustes?.proxyHttp : ajustes?.proxyHttps
        guard let base, !base.isEmpty else {
            errores[credencialDe(campo)] = TextosZona02a.t("zona02a.almacenajustesdescargasswift.001")
            return false
        }
        guard !usuario.isEmpty, !clave.isEmpty, let conCredencial = Self.conCredencial(base, usuario, clave) else {
            errores[credencialDe(campo)] = TextosZona02a.t("zona02a.almacenajustesdescargasswift.002")
            return false
        }
        let ok = await guardar(campo == .proxyHttp ? .proxyHttp(conCredencial) : .proxyHttps(conCredencial),
                               en: credencialDe(campo))
        if ok { credencialesEnviadas.insert(credencialDe(campo)) }
        return ok
    }

    /// Solo se ofrece quitar una credencial que consta guardada en el backend o
    /// enviada con éxito en esta sesión.
    public func puedeQuitarCredencial(_ campo: CampoAjusteDescarga) -> Bool {
        credencialGuardada(campo) == true || credencialesEnviadas.contains(credencialDe(campo))
    }

    /// Quita la credencial dejando la misma dirección sin usuario ni clave.
    public func quitarCredencial(_ campo: CampoAjusteDescarga) async -> Bool {
        let base = campo == .proxyHttp ? ajustes?.proxyHttp : ajustes?.proxyHttps
        guard let base, !base.isEmpty else { return true }
        let ok = await guardar(campo == .proxyHttp ? .proxyHttp(base) : .proxyHttps(base), en: credencialDe(campo))
        if ok { credencialesEnviadas.remove(credencialDe(campo)) }
        return ok
    }

    /// Estado de la credencial del proxy según el backend: `true`/`false`; `nil` si la versión no lo informa.
    public func credencialGuardada(_ campo: CampoAjusteDescarga) -> Bool? {
        campo == .proxyHttp ? ajustes?.proxyHttpCredencial : ajustes?.proxyHttpsCredencial
    }

    /// Límite de caudal en MiB/s: entero de 0 a 1024; 0 significa sin límite.
    public func aplicarLimite(_ texto: String) async -> Bool {
        guard let mibs = Int(texto.trimmingCharacters(in: .whitespaces)), (0...1024).contains(mibs) else {
            errores[.limite] = TextosZona02a.t("zona02a.almacenajustesdescargasswift.003")
            return false
        }
        return await guardar(.limiteMiBs(mibs), en: .limite)
    }

    /// Deja que Brida repare sola los modelos dañados o que solo avise.
    public func repararModelosSolo(_ valor: Bool) async -> Bool {
        await guardar(.repararModelosSolo(valor), en: .reparacion)
    }

    func credencialDe(_ campo: CampoAjusteDescarga) -> CampoAjusteDescarga {
        campo == .proxyHttp ? .credencialHttp : .credencialHttps
    }

    // MARK: - Validación local (la decisión final siempre es del backend)

    static func urlHTTPS(_ texto: String) -> String? {
        guard let partes = URLComponents(string: texto), partes.scheme == "https",
              partes.port == nil || partes.port == 443,
              let host = partes.host, !host.isEmpty, partes.path.isEmpty || partes.path == "/",
              partes.query == nil, partes.fragment == nil else { return nil }
        return "https://\(host)" + (partes.port.map { ":\($0)" } ?? "")
    }

    static func urlProxy(_ texto: String) -> String? {
        guard let partes = URLComponents(string: texto), ["http", "https"].contains(partes.scheme ?? ""),
              let host = partes.host, !host.isEmpty, partes.path.isEmpty || partes.path == "/",
              partes.query == nil, partes.fragment == nil, partes.user == nil else { return nil }
        return "\(partes.scheme ?? "http")://\(host)" + (partes.port.map { ":\($0)" } ?? "")
    }

    /// Inserta usuario y clave en la dirección, codificados como exige la URL.
    static func conCredencial(_ base: String, _ usuario: String, _ clave: String) -> String? {
        guard let partes = URLComponents(string: base), let esquema = partes.scheme, let host = partes.host else {
            return nil
        }
        let permitidos = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let u = usuario.addingPercentEncoding(withAllowedCharacters: permitidos),
              let c = clave.addingPercentEncoding(withAllowedCharacters: permitidos) else { return nil }
        return "\(esquema)://\(u):\(c)@\(host)" + (partes.port.map { ":\($0)" } ?? "")
    }
}

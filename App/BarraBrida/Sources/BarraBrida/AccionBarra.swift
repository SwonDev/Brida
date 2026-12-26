//
//  AccionBarra.swift — las órdenes que puede lanzar la barra
//
//  Allowlist cerrada de las acciones del menú actual sobre `modelos-control`.
//  Cada caso construye un argv tipado; el ejecutor nunca usa un shell. Las
//  acciones que el backend ya expone con JSON (pausar, reanudar, cancelar) se
//  llaman con sus formas exactas.
//

import Foundation
import GestorModelosCore

public enum AccionBarra: Sendable, Equatable, Hashable {
    /// Pregunta al servicio qué se cortaría; quien lo saca de la memoria es `quitarModelo`.
    case descargarModelo(String)
    /// Lo saca de la memoria con el permiso que dio la persona, o ninguno si nadie lo usaba.
    case quitarModelo(String, PermisoQuitarBarra)
    case cargarModelo(String)
    /// Apaga antes esos modelos, ya aceptados por la persona, si hacen falta para que quepa.
    case cargarApagando(String, [LoQueSeApagaBarra])
    case cerrarProceso(Int32)
    case liberarTodo
    case cancelarDescarga(String)
    case probarPendientes
    case pausarDescarga(String)
    case reanudarDescarga(String)
    case imagenCargar(String)
    case imagenDescargar(String)
    case activar(String)
    case ignorar(String)
    case descargarYAlta(String)
    case descargarDesdeEnlace
    case refrescarRecomendaciones
    case vincularCuenta(String)
    case desvincularCuenta(String)
    case actualizarMotores
    case sincronizar
    case reparar
    case contexto(ident: String, tokens: Int)
    case motor(ident: String, motor: String)
    case razonamiento(ident: String, nivel: String)
    case imponer(ident: String, forzar: Bool)
    case avisosReintentar(String)
    case avisosDescartar(String)
    case avisosRecargar(String)
    case avisosDepurar
    case retencionMantener(id: String, mantener: Bool)
    /// `puerto: nil` deja que lo elija Brida.
    case puerto(id: String, puerto: Int?)
    case repararRutas
    /// Deja OMP listo para abrirlo con el modelo de ese nombre: su gestor en marcha y los modelos al día.
    case prepararOMP(nombre: String)

    /// `nil` si un identificador no tiene la forma segura del backend.
    public var argumentos: [String]? {
        switch self {
        case let .descargarModelo(id):
            return Self.identificador(id).map { ["modelo", "liberar", $0, "--json"] }
        case let .quitarModelo(id, _):
            return Self.identificador(id).map { ["descargar", $0, "--json-stdin"] }
        case let .cargarModelo(id):
            return Self.identificador(id).map { ["cargar", $0] }
        case let .cargarApagando(id, apaga):
            let otros = apaga.compactMap { Self.identificador($0.id) }
            guard let id = Self.identificador(id), !otros.isEmpty, otros.count == apaga.count else { return nil }
            return ["cargar", id, "--apagando"] + otros
        case let .cerrarProceso(pid):
            return pid > 0 ? ["cerrar", String(pid)] : nil
        case .liberarTodo:
            return ["liberar", "--todos"]
        case let .cancelarDescarga(id):
            return Self.identificador(id).map { ["cancelar-descarga", $0] }
        case .probarPendientes:
            return ["probar-pendientes"]
        case let .pausarDescarga(id):
            return Self.identificador(id).map { ["trabajo", "pausar", $0, "--json"] }
        case let .reanudarDescarga(id):
            return Self.identificador(id).map { ["trabajo", "reanudar", $0, "--json"] }
        case let .imagenCargar(id):
            return Self.identificador(id).map { ["imagen", "cargar", $0] }
        case let .imagenDescargar(id):
            return Self.identificador(id).map { ["imagen", "descargar", $0] }
        case let .activar(repo):
            return Self.repositorio(repo).map { ["activar", $0] }
        case let .ignorar(repo):
            return Self.repositorio(repo).map { ["ignorar", $0] }
        case let .descargarYAlta(repo):
            return Self.repositorio(repo).map { ["descargar-modelo", $0] }
        case .descargarDesdeEnlace:
            return ["descargar-modelo"]
        case .refrescarRecomendaciones:
            return ["recomendaciones", "--refrescar"]
        case let .vincularCuenta(clave):
            return Self.cuenta(clave).map { ["cuenta", "vincular", $0] }
        case let .desvincularCuenta(clave):
            // Con `--json` el servicio no abre su propio diálogo: la barra ya ha preguntado.
            return Self.cuenta(clave).map { ["cuenta", "desvincular", $0, "--json"] }
        case .actualizarMotores:
            return ["actualizar-motores"]
        case .sincronizar:
            return ["sincronizar"]
        case .reparar:
            return ["reparar"]
        case let .contexto(ident, tokens):
            guard let ident = Self.identificador(ident), tokens > 0 else { return nil }
            return ["contexto", ident, String(tokens)]
        case let .motor(ident, motor):
            guard let ident = Self.identificador(ident), let motor = Self.identificador(motor) else { return nil }
            return ["motor", ident, motor]
        case let .razonamiento(ident, nivel):
            guard let ident = Self.identificador(ident), let nivel = Self.identificador(nivel) else { return nil }
            return ["razonamiento", ident, nivel]
        case let .imponer(ident, forzar):
            guard let ident = Self.identificador(ident) else { return nil }
            return ["imponer", ident, forzar ? "on" : "off"]
        case let .avisosReintentar(caso):
            return Self.casoPrueba(caso).map { ["avisos", "reintentar", $0] }
        case let .avisosDescartar(caso):
            return Self.casoPrueba(caso).map { ["avisos", "descartar", $0] }
        case let .avisosRecargar(chat):
            return Self.chat(chat).map { ["avisos", "recargar", $0] }
        case .avisosDepurar:
            return ["avisos", "depurar", "--json"]
        case let .retencionMantener(id, mantener):
            return Self.identificador(id).map { ["retencion", $0, "mantener", mantener ? "on" : "off"] }
        case let .puerto(id, puerto):
            guard let id = Self.identificador(id), puerto.map({ (1024...65535).contains($0) }) ?? true else { return nil }
            return ["puerto", id, puerto.map(String.init) ?? "auto", "--json"]
        case .repararRutas:
            return ["reparar-rutas", "--json"]
        case .prepararOMP:
            return ["base", "preparar", "omp", "--json"]
        }
    }

    /// Lo que la orden lee por la entrada estándar.
    public var entrada: Data? {
        guard case let .quitarModelo(_, permiso) = self else { return nil }
        return try? JSONEncoder().encode(["confirmacion": permiso])
    }

    /// Un programa empezó a usar el modelo después de preguntar: no se ha quitado y hay que preguntar otra vez.
    func empezoAUsarse(_ resultado: ResultadoBarra) -> Bool {
        guard case .quitarModelo = self else { return false }
        return (Self.json(resultado.salida)["error"] as? [String: Any])?["codigo"] as? String == "en-uso"
    }

    /// Lo que se le dice a la persona cuando la orden responde JSON; `nil` si su salida ya es una frase.
    func mensaje(de resultado: ResultadoBarra) -> (texto: String, correcto: Bool)? {
        switch self {
        case let .quitarModelo(id, _):
            if let motivo = (Self.json(resultado.salida)["error"] as? [String: Any])?["mensaje"] as? String { return (motivo, false) }
            return resultado.correcto ? (TextosZona02e.t("barra.modelo.quitado", NombreModelo.presentable(id)), true) : nil
        case let .puerto(id, _):
            let raiz = Self.json(resultado.salida)
            let nombre = NombreModelo.presentable(id)
            if let puerto = raiz["puerto"] as? Int, raiz["error"] is NSNull || raiz["error"] == nil {
                let fijo = raiz["puerto_fijo"] as? Bool == true
                let texto = fijo
                    ? TextosBrida.texto("barra.puerto.fijado", respaldo: "%@ usará siempre el puerto %@.", argumentos: [nombre, String(puerto)])
                    : TextosBrida.texto("barra.puerto.automatico", respaldo: "Brida elige el puerto de %@. Ahora es el %@.",
                                        argumentos: [nombre, String(puerto)])
                return (texto, true)
            }
            let codigo = (raiz["error"] as? [String: Any])?["codigo"] as? String
            if codigo == "puerto-ocupado",
               let quien = (raiz["ocupado_por"] as? [String: Any])?["nombre"] as? String {
                return (TextosBrida.texto("barra.puerto.ocupado", respaldo: "Ese puerto lo usa %@.", causa: quien), false)
            }
            if codigo == "sincronizar" {
                return (TextosBrida.texto("barra.puerto.sin-aplicar",
                                          respaldo: "El puerto de %@ se guardó, pero el servicio no se actualizó. Vuelve a elegirlo.",
                                          causa: nombre), false)
            }
            return (TextosBrida.texto("barra.puerto.fallo", respaldo: "No se pudo cambiar el puerto de %@.", causa: nombre), false)
        case .repararRutas:
            let raiz = Self.json(resultado.salida)
            let mensaje = raiz["mensaje"] as? String ?? (raiz["error"] as? [String: Any])?["mensaje"] as? String
            return mensaje.map { ($0, resultado.correcto && raiz["error"] as? [String: Any] == nil) }
        case let .desvincularCuenta(clave):
            let raiz = Self.json(resultado.salida)
            let nombre = Self.nombreCuenta(clave)
            guard resultado.correcto, raiz["vinculada"] as? Bool == false, !(raiz["error"] is [String: Any]) else {
                return (TextosZona02e.t("barra.cuenta.desvincular-fallo", nombre), false)
            }
            // La clave del archivo de secretos no se toca: si sigue ahí, Brida la sigue usando y hay que decirlo.
            let quedaEnArchivo = raiz["respaldo_activo"] as? Bool == true
            return (TextosZona02e.t(quedaEnArchivo ? "barra.cuenta.desvinculada-queda-archivo"
                                                   : "barra.cuenta.desvinculada", nombre), true)
        default:
            return nil
        }
    }

    private static func json(_ texto: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(texto.utf8))) as? [String: Any] ?? [:]
    }

    /// Operación del catálogo del backend (VISION §6.1) que esta acción lanza; `nil` si la
    /// acción no corresponde a una operación del catálogo. La orden emitida es el `orden_cli`
    /// de la operación sin el binario, que el ejecutor lanza directamente (sin shell).
    public var operacionCatalogo: String? {
        switch self {
        case .refrescarRecomendaciones: "recomendaciones_refrescar"
        case .retencionMantener: "modelo_mantener"
        case .puerto: "modelo_puerto"
        case .repararRutas: "reparar_rutas"
        default: nil
        }
    }

    public var requiereConfirmacion: Bool {
        switch self {
        case .liberarTodo, .cancelarDescarga, .desvincularCuenta: return true
        default: return false
        }
    }

    public var titulo: String {
        switch self {
        case let .descargarModelo(id), let .quitarModelo(id, _): return TextosZona02e.t("barra.accion.descargar", NombreModelo.presentable(id))
        case let .cargarModelo(id), let .cargarApagando(id, _): return TextosZona02e.t("barra.accion.cargar", NombreModelo.presentable(id))
        case .cerrarProceso: return TextosZona02e.t("barra.accion.cerrar-proceso")
        case .liberarTodo: return TextosZona02e.t("barra.accion.liberar-memoria")
        case let .cancelarDescarga(id): return TextosZona02e.t("barra.accion.cancelar-descarga", NombreModelo.presentable(id))
        case .probarPendientes: return TextosZona02e.t("barra.accion.probar-pendientes")
        case let .pausarDescarga(id): return TextosZona02e.t("barra.accion.pausar-descarga", NombreModelo.presentable(id))
        case let .reanudarDescarga(id): return TextosZona02e.t("barra.accion.reanudar-descarga", NombreModelo.presentable(id))
        case let .imagenCargar(id): return TextosZona02e.t("barra.accion.cargar-imagen", NombreModelo.presentable(id))
        case let .imagenDescargar(id): return TextosZona02e.t("barra.accion.descargar-imagen", NombreModelo.presentable(id))
        case let .activar(repo): return TextosZona02e.t("barra.accion.activar", NombreModelo.presentable(repo))
        case let .ignorar(repo): return TextosZona02e.t("barra.accion.ignorar", NombreModelo.presentable(repo))
        case let .descargarYAlta(repo): return TextosZona02e.t("barra.accion.descargar-alta", NombreModelo.presentable(repo))
        case .descargarDesdeEnlace: return TextosZona02e.t("barra.accion.descargar-enlace")
        case .refrescarRecomendaciones: return TextosZona02e.t("barra.accion.recomendaciones")
        case let .vincularCuenta(clave): return TextosZona02e.t("barra.accion.vincular", Self.nombreCuenta(clave))
        case let .desvincularCuenta(clave): return TextosZona02e.t("barra.accion.desvincular", Self.nombreCuenta(clave))
        case .actualizarMotores: return TextosZona02e.t("barra.accion.actualizar-motores")
        case .sincronizar: return TextosZona02e.t("barra.accion.sincronizar")
        case .reparar: return TextosZona02e.t("barra.accion.reparar")
        case let .contexto(_, tokens): return TextosZona02e.t("barra.accion.contexto", FormatoNumeros.contexto(tokens))
        case let .motor(_, motor): return TextosZona02e.t("barra.accion.motor", MotoresBarra.nombre(motor))
        case let .razonamiento(_, nivel): return TextosZona02e.t("barra.accion.razonamiento", MotoresBarra.etiquetaNivel(nivel))
        case let .imponer(_, forzar): return forzar ? TextosZona02e.t("barra.accion.imponer") : TextosZona02e.t("barra.accion.dejar-imponer")
        case .avisosReintentar: return TextosZona02e.t("barra.accion.reintentar-caso")
        case .avisosDescartar: return TextosZona02e.t("barra.accion.descartar-aviso")
        case .avisosRecargar: return TextosZona02e.t("barra.accion.recargar-chat")
        case .avisosDepurar: return TextosZona02e.t("barra.accion.avisos-depurar")
        case let .retencionMantener(id, mantener):
            return mantener ? TextosZona02e.t("barra.accion.mantener-cargado", NombreModelo.presentable(id))
                            : TextosZona02e.t("barra.accion.dejar-mantener", NombreModelo.presentable(id))
        case let .puerto(id, _):
            return TextosBrida.texto("barra.puerto.accion", respaldo: "Cambiar el puerto de %@",
                                     causa: NombreModelo.presentable(id))
        case .repararRutas: return DestinoAviso.repararRutas.titulo
        case let .prepararOMP(nombre): return TextosZona02e.t("barra.modelo.omp", nombre)
        }
    }

    public var confirmacion: String? {
        switch self {
        case .liberarTodo:
            return TextosZona02e.t("barra.confirmacion.liberar")
        case let .cancelarDescarga(id):
            return TextosZona02e.t("barra.confirmacion.cancelar-descarga", NombreModelo.presentable(id))
        case let .desvincularCuenta(clave):
            return TextosZona02e.t("barra.confirmacion.desvincular", Self.nombreCuenta(clave))
        default:
            return nil
        }
    }

    /// Las acciones que pueden tardar más de lo normal en el backend.
    public var plazo: Duration {
        switch self {
        case .activar, .descargarYAlta, .descargarDesdeEnlace, .vincularCuenta,
             .desvincularCuenta, .liberarTodo, .quitarModelo, .cargarModelo, .puerto:
            return .seconds(300)
        case .cargarApagando:
            return .seconds(1800)   // espera a que el otro acabe de contestar y, si este no arranca, vuelve a encender aquel
        case .reparar, .sincronizar, .actualizarMotores, .avisosRecargar, .repararRutas, .prepararOMP:
            return .seconds(180)
        default:
            return .seconds(60)
        }
    }

    static func identificador(_ texto: String) -> String? {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limpio.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$"#,
                           options: .regularExpression) != nil else { return nil }
        return limpio
    }

    static func repositorio(_ texto: String) -> String? {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limpio.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*(/[A-Za-z0-9][A-Za-z0-9._-]*)?$"#,
                           options: .regularExpression) != nil else { return nil }
        return limpio
    }

    static func nombreCuenta(_ clave: String) -> String { ProveedorCatalogo(rawValue: clave)?.titulo ?? clave }

    static func cuenta(_ clave: String) -> String? {
        ["hf", "civitai"].contains(clave) ? clave : nil
    }

    /// La forma exacta que acepta el menú vivo para un caso de prueba pesada.
    static func casoPrueba(_ texto: String) -> String? {
        guard texto.range(of: #"^[A-Za-z0-9_.:-]{1,120}$"#,
                          options: .regularExpression) != nil else { return nil }
        return texto
    }

    /// La forma exacta que acepta el menú vivo para el id de un chat.
    static func chat(_ texto: String) -> String? {
        guard texto.range(of: #"^[a-z0-9][a-z0-9._-]{0,99}$"#,
                          options: .regularExpression) != nil else { return nil }
        return texto
    }
}

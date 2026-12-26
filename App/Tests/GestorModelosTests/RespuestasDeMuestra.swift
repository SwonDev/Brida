//
//  RespuestasDeMuestra.swift — lo que contesta el servicio en las capturas, con sus respuestas grabadas
//
//  Cada orden se contesta con una respuesta de `Fixtures`, dicha en el idioma de la captura como la diría el servicio.
//  Lo que no tiene respuesta queda sin ella y se apunta. Nada llama al servicio, a la red ni a un modelo.
//

import Foundation
@testable import GestorModelosCore
import Testing
@testable import GestorModelos

/// Traduce una respuesta grabada en español con las mismas tablas que usa el servicio.
nonisolated struct TraductorRespuestas {
    private static let servicio = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { ruta, _ in
        ruta.deletingLastPathComponent()
    }.appendingPathComponent("backend/gestor_modelos")

    let locale: Locale
    private let frases = FrasesServicio(carpeta: Self.servicio.appendingPathComponent("frases"))
    private let campos: Set<String>

    init(locale: Locale) throws {
        self.locale = locale
        let ruta = Self.servicio.appendingPathComponent("frases_campos.json")
        let grupos = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: ruta)) as? [String: Any])
        campos = Set(["de_brida", "compartidos"].flatMap { grupos[$0] as? [String] ?? [] })
    }

    func traducir(_ datos: Data) throws -> Data {
        try JSONSerialization.data(withJSONObject: dicho(JSONSerialization.jsonObject(with: datos), campo: nil))
    }

    private func dicho(_ valor: Any, campo: String?) -> Any {
        switch valor {
        case let objeto as [String: Any]:
            Dictionary(uniqueKeysWithValues: objeto.map { ($0.key, dicho($0.value, campo: $0.key)) })
        case let lista as [Any]: lista.map { dicho($0, campo: campo) }
        case let texto as String: campo.map(campos.contains) == true ? frases.t(texto, locale: locale) : texto
        default: valor
        }
    }
}

/// Contesta cada orden con su respuesta y apunta las que no tiene. Con `carpeta`, las toma de ahí: un JSON por orden,
/// con sus argumentos unidos por «_». Sin ella, de `Fixtures`.
nonisolated final class RespuestasDeMuestra: EjecutorBackend, @unchecked Sendable {
    private static let fixtures = [
        "actividad_--json": "actividad", "actualizaciones_--json": "actualizaciones",
        "almacenamiento_--json": "almacenamiento", "autoaprovision_estado_--json": "puesta-en-marcha-estado-sin-plan",
        "capacidad_--json": "capacidad", "cuentas": "cuentas", "descargas": "descargas",
        "estado-app_--json": "estado-app", "explorar_--json-stdin_civitai_buscar": "civitai_buscar",
        "explorar_--json-stdin_hf_buscar": "hf_buscar_qwen", "generaciones_listar_--json-stdin": "generaciones_listar",
        "generar-recursos_--json": "estudio_recursos_reales", "harnesses_--json": "harnesses",
        "inventario-manifiesto_--json": "inventario-manifiesto", "medidas_--json": "medidas", "motores_--json": "motores",
        "peticiones": "peticiones", "prometheus": "prometheus", "recomendaciones_--json": "recomendaciones-senales",
        "retencion_--json": "retencion", "salud_estado_--json-stdin": "salud_estado",
        "uso_--json": "uso", "uso_--json_--dias_7": "uso",
        "benchmark-multimedia_--json": "benchmark-multimedia", "explorar_--json-stdin_civitai_enums": "civitai_buscar",
    ]

    private let carpeta: URL?
    private let traductor: TraductorRespuestas
    private let cerrojo = NSLock()
    private var faltan: Set<String> = []

    init(carpeta: String? = nil, locale: Locale) throws {
        self.carpeta = carpeta.map { URL(fileURLWithPath: $0, isDirectory: true) }
        traductor = try TraductorRespuestas(locale: locale)
    }

    static func nombre(_ orden: OrdenBackend, _ cuerpo: Data?) -> String {
        let pedido = (cuerpo.flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any]
        let extra = ["proveedor", "operacion"].compactMap { pedido?[$0] as? String }
        return (orden.argumentos + extra).joined(separator: "_").replacingOccurrences(of: "/", with: "-")
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let nombre = Self.nombre(orden, jsonStdin)
        guard let datos = leer(nombre) else {
            _ = cerrojo.withLock { faltan.insert(nombre) }
            throw DobleAlmacenError.sinRespuesta(orden)
        }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }

    func leer(_ nombre: String) -> Data? {
        if let carpeta { return try? Data(contentsOf: carpeta.appendingPathComponent("\(nombre).json")) }
        let grabada = switch nombre {
        case "perfiles_--json": Data(Self.perfiles.utf8)
        case "modelo-ejecucion_listar_--json":
            (try? Fixture.objeto("modelo_ejecucion_backend")["listar"] as? [String: Any]).flatMap { try? Fixture.datos($0) }
        case "gestion_inventario_--json-stdin": Data(Self.gestion.utf8)
        default: Self.fixtures[nombre].flatMap { try? Fixture.datos($0) }
        }
        return grabada.flatMap { try? traductor.traducir($0) }
    }

    var sinRespuesta: [String] { cerrojo.withLock { faltan.sorted() } }

    private static let gestion: String = {
        let tamanos = [("hy4-flash", 41.2), ("inkling-2-mini", 17.6), ("inkling-2-mini-afinado", 17.6),
                       ("ternary-bonsai-2.5-27b", 8.4), ("qwen2.5-0.5b-instruct", 0.5), ("qwen3.8-flash-next", 62.9)]
        let modelos = tamanos.map { id, gb in
            #"{"id":"\#(id)","bytes_total":\#(Int(gb * 1e9)),"bytes_liberables":\#(Int(gb * 1e9)),"protegido":false}"#
        }
        return #"{"version_contrato":1,"estado":"ok","operacion":"inventario","error":null,"datos":{"bytes_total":148200000000,"volumen":{"ruta":"/Volumes/Datos","total":2000000000000,"libre":640000000000},"modelos":[\#(modelos.joined(separator: ","))]}}"#
    }()

    private static let perfiles: String = {
        let filas = [("qwen", "Qwen3.5 9B", "mlx", "recomendado", true), ("gemma", "Gemma 4 12B", "llamacpp", "medido", false),
                     ("mistral", "Mistral 5 Nano", "llamacpp", "manual", false), ("lector", "Lector 0.8B", "omlx", "preset:preciso", false)]
        let limites = #"{"temperatura":{"min":0,"max":2},"top_p":{"min":0.01,"max":1},"top_k":{"min":0,"max":512},"repeticion":{"min":1,"max":2},"contexto":{"min":512,"max":1048576},"max_tokens":{"min":1,"max":65536},"admite_top_k":true,"admite_repeticion":true}"#
        let perfiles = filas.map { id, nombre, motor, origen, activo in
            #"{"id":"\#(id)","nombre":"\#(nombre)","motor":"\#(motor)","modalidad":"texto","perfil":{"temperatura":0.7,"top_p":0.9,"top_k":40,"repeticion":1.05,"contexto":65536,"max_tokens":4096,"sistema":"","plantilla":"","origen_plantilla":"motor","origen":"\#(origen)","origen_contexto":"medido","motor":"\#(motor)","contexto_modelo":262144},"personalizado":\#(origen == "manual"),"activo":\#(activo)}"#
        }
        return #"{"version_contrato":1,"estado":"ok","error":null,"limites":{"mlx":\#(limites),"llamacpp":\#(limites),"omlx":\#(limites)},"presets":[{"nombre":"preciso","detalle":""},{"nombre":"creativo","detalle":""},{"nombre":"equilibrado","detalle":""}],"perfiles":[\#(perfiles.joined(separator: ","))]}"#
    }()
}

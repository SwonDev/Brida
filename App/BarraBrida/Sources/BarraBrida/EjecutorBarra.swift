//
//  EjecutorBarra.swift — lanzador acotado de las órdenes del panel
//
//  Usa `ProcesoControl` del núcleo: ejecutable absoluto, argv como array, sin
//  shell, entorno allowlisted, salida acotada, plazo y escalada a SIGKILL. La
//  allowlist es `AccionBarra`; aquí no entra ninguna cadena libre.
//

import Foundation
import GestorModelosCore

public struct ResultadoBarra: Sendable, Equatable {
    public let codigo: Int32
    public let salida: String
    public let error: String

    public var correcto: Bool { codigo == 0 }
    public var mensaje: String {
        let limpio = salida.trimmingCharacters(in: .whitespacesAndNewlines)
        if !limpio.isEmpty { return limpio }
        let errores = error.trimmingCharacters(in: .whitespacesAndNewlines)
        return errores.isEmpty ? TextosZona02e.t("barra.ejecutor.orden-completada") : errores
    }
}

public enum ErrorEjecutorBarra: Error, Sendable, Equatable {
    case binarioNoDisponible
    case accionInvalida
    case tiempoAgotado
    case salidaExcesiva
    case noArranco
}

/// Lo que devuelve `preparar` de un reinicio: la huella a confirmar y lo que se cortaría.
public struct ResultadoPreparacionReinicioBarra: Sendable, Equatable {
    public let huella: String
    public let peticionesEnVuelo: Int
    public let activo: Bool
    public let nombre: String
}

/// El sí de la persona a sacar un modelo de la memoria: a quién acepta cortar, atado a la huella de lo que se le enseñó.
public struct PermisoQuitarBarra: Encodable, Sendable, Hashable {
    let confirmado = true
    public let huella: String
    public let interrumpir: [CorteModelo]

    public init(huella: String, interrumpir: [CorteModelo] = []) {
        self.huella = huella
        self.interrumpir = interrumpir
    }
}

public struct PreparacionQuitarBarra: Sendable, Equatable {
    public let permiso: PermisoQuitarBarra
    /// Qué pierden los programas del permiso.
    public let consecuencia: String?

    public init(permiso: PermisoQuitarBarra, consecuencia: String? = nil) {
        self.permiso = permiso
        self.consecuencia = consecuencia
    }

    var pregunta: String { (permiso.interrumpir.map(\.mensaje) + [consecuencia].compactMap(\.self)).joined(separator: "\n") }
}

public enum ErrorServidorMotorBarra: LocalizedError, Sendable, Equatable {
    case instanciaInvalida
    case fallo(String)

    public var errorDescription: String? {
        switch self {
        case .instanciaInvalida: return TextosZona02e.t("barra.servidor.nombre-invalido")
        case let .fallo(motivo): return motivo
        }
    }
}

/// Cuándo mira la barra las tareas en segundo plano de Brida, y qué pide.
public enum OcasionTareas: Sendable, CaseIterable {
    case alAbrirse, alCerrarseBrida, cadaPoco

    /// `asegurar` las repasa todas. Lo que se repite solo repone las que faltan: insistir con una que macOS rechaza
    /// cerraría cada vez un gestor en marcha.
    var orden: OrdenBackend { self == .cadaPoco ? .agentesReponer : .agentesAsegurar }

    /// Al cerrarse Brida se mira dos veces: la segunda recoge lo que macOS tardó en soltar.
    public var esperas: [Duration] { self == .alCerrarseBrida ? [.seconds(3), .seconds(30)] : [.zero] }
}

public actor EjecutorBarra {
    public let binario: URL
    public let entorno: [String: String]
    public let limiteSalida: Int
    private let reenviaAislamientoPrueba: Bool

    public init(binario: URL = RutasBarra().control,
                entorno: [String: String] = EjecutorBarra.entornoPredeterminado(
                    identificadorBundle: Bundle.main.bundleIdentifier,
                    argumentos: CommandLine.arguments),
                limiteSalida: Int = 1_048_576,
                reenviaAislamientoPrueba: Bool = EntornoProceso.reenviaPrueba(
                    identificadorBundle: Bundle.main.bundleIdentifier,
                    argumentos: CommandLine.arguments)) {
        self.binario = binario
        self.entorno = entorno
        self.limiteSalida = limiteSalida
        self.reenviaAislamientoPrueba = reenviaAislamientoPrueba
    }

    /// Entorno del hijo de la barra. Una copia de prueba de la barra (bundle `…pruebas.N.barra`)
    /// reenvía su aislamiento (`GESTOR_PRUEBA`, `BRIDA_TMP`) al backend, igual que la app de
    /// pruebas; si no lo hiciera, `modelos-control` leería el estado real y no el de la ranura.
    /// La app normal no reenvía nada.
    public static func entornoPredeterminado(
        identificadorBundle: String?,
        argumentos: [String],
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        EntornoProceso.construir(
            desde: base,
            reenviaPrueba: EntornoProceso.reenviaPrueba(identificadorBundle: identificadorBundle,
                                                        argumentos: argumentos)
        )
    }

    public func ejecutar(_ accion: AccionBarra) async throws -> ResultadoBarra {
        try await ejecutar(accion, plazo: nil)
    }

    public func ejecutar(_ accion: AccionBarra, plazo: Duration?) async throws -> ResultadoBarra {
        guard let argumentos = accion.argumentos, !argumentos.isEmpty else {
            throw ErrorEjecutorBarra.accionInvalida
        }
        return try await correr(argumentos, plazo: plazo ?? accion.plazo, entrada: accion.entrada)
    }

    /// Resumen de solo lectura de Autopiloto. La raíz de estado la decide el backend.
    public func estadoAutopiloto() async throws -> ResultadoBarra {
        try await correr(["autopiloto", "estado", "--json"], plazo: .seconds(20))
    }

    /// Mantiene cargadas las tareas de launchd de Brida: macOS suelta las que registró cuando se cierra, y la barra
    /// sigue viva.
    public func mantenerTareas(_ ocasion: OcasionTareas) async throws -> ResultadoBarra {
        try await correr(ocasion.orden.argumentos, plazo: .seconds(300))
    }

    /// Lectura de `motores-descubrir` de solo observación. Sin `--refrescar`: la caché del backend decide
    /// si hay red.
    public func motoresDescubrir() async throws -> ResultadoBarra {
        try await correr(["motores-descubrir", "--json"], plazo: .seconds(90))
    }

    /// Qué modelos se apagarían al cargar ese, según el servicio. Solo lectura: no carga nada.
    public func loQueSeApaga(alCargar id: String) async -> [LoQueSeApagaBarra] {
        guard let id = AccionBarra.identificador(id),
              let resultado = try? await correr(["modelo", "cargar", id, "--json"], plazo: .seconds(30)),
              let raiz = (try? JSONSerialization.jsonObject(with: Data(resultado.salida.utf8))) as? [String: Any],
              let apagar = raiz["apagar"] as? [[String: Any]] else { return [] }
        return apagar.compactMap { ($0["id"] as? String).map(LoQueSeApagaBarra.init(id:)) }
    }

    /// A quién se le corta algo si ese modelo sale de la memoria, según el servicio. Solo lectura: no lo para.
    public func prepararQuitar(_ id: String) async throws -> PreparacionQuitarBarra {
        let resultado = try await ejecutar(.descargarModelo(id), plazo: .seconds(20))
        guard let respuesta = try? JSONDecoder().decode(RespuestaAccionLocal.self, from: Data(resultado.salida.utf8)),
              case .ninguno = respuesta.error, let huella = respuesta.confirmacion?.huella else {
            throw ErrorServidorMotorBarra.fallo(Self.mensajeDe(json: resultado.salida, error: resultado.error))
        }
        return PreparacionQuitarBarra(
            permiso: PermisoQuitarBarra(huella: huella, interrumpir: respuesta.confirmacion?.interrumpir ?? []),
            consecuencia: respuesta.consecuencia)
    }

    /// Preparación de solo lectura de un reinicio de servidor (reinicio seguro): devuelve la
    /// huella que hay que confirmar y cuántas peticiones se cortarían. No cambia nada.
    public func prepararReinicioServidor(instancia: String) async throws -> ResultadoPreparacionReinicioBarra {
        guard let instancia = AccionBarra.identificador(instancia) else {
            throw ErrorServidorMotorBarra.instanciaInvalida
        }
        let resultado = try await correr(["servidor-motor", "preparar", "reiniciar", instancia, "--json"],
                                         plazo: .seconds(30))
        guard resultado.correcto,
              let datos = resultado.salida.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: datos)) as? [String: Any],
              (json["estado"] as? String) == "ok",
              let preparacion = json["preparacion"] as? [String: Any],
              let huella = preparacion["huella"] as? String, !huella.isEmpty
        else {
            throw ErrorServidorMotorBarra.fallo(Self.mensajeDe(json: resultado.salida, error: resultado.error))
        }
        return ResultadoPreparacionReinicioBarra(
            huella: huella,
            peticionesEnVuelo: (preparacion["en_vuelo"] as? Int) ?? 0,
            activo: (preparacion["activa"] as? Bool) ?? false,
            nombre: (preparacion["nombre"] as? String) ?? instancia
        )
    }

    /// Confirma el reinicio preparado. Solo actúa si la huella coincide; con peticiones
    /// en vuelo exige `forzar`, que la barra pide tras mostrar el número que se cortaría.
    public func confirmarReinicioServidor(instancia: String, huella: String,
                                          forzar: Bool) async throws -> ResultadoBarra {
        guard let instancia = AccionBarra.identificador(instancia), !huella.isEmpty else {
            throw ErrorServidorMotorBarra.instanciaInvalida
        }
        let entrada = try JSONSerialization.data(withJSONObject: [
            "version_contrato": 1,
            "accion": "reiniciar",
            "instancia": instancia,
            "huella": huella,
            "forzar": forzar,
        ])
        return try await correr(["servidor-motor", "confirmar", "--json-stdin"],
                                plazo: .seconds(60), entrada: entrada)
    }

    private static func mensajeDe(json: String, error: String) -> String {
        if let datos = json.data(using: .utf8),
           let raiz = (try? JSONSerialization.jsonObject(with: datos)) as? [String: Any],
           let fallo = raiz["error"] as? [String: Any],
           let mensaje = fallo["mensaje"] as? String, !mensaje.isEmpty {
            return mensaje
        }
        let limpio = error.trimmingCharacters(in: .whitespacesAndNewlines)
        return limpio.isEmpty ? TextosZona02e.t("barra.formato.error-reinicio") : limpio
    }

    func correr(_ argumentos: [String], plazo: Duration, entrada: Data? = nil) async throws -> ResultadoBarra {
        var esCarpeta: ObjCBool = false
        guard binario.path.hasPrefix("/"),
              FileManager.default.fileExists(atPath: binario.path, isDirectory: &esCarpeta),
              !esCarpeta.boolValue,
              FileManager.default.isExecutableFile(atPath: binario.path) else {
            throw ErrorEjecutorBarra.binarioNoDisponible
        }
        let control: ProcesoControl
        do {
            let entornoOrden = EntornoProceso.construir(
                desde: entorno,
                reenviaPrueba: reenviaAislamientoPrueba,
                binario: binario,
                idiomaOrden: IdiomaApp.codigoActivoEnProceso
            )
            control = try ProcesoControl(
                binario: binario,
                argumentos: argumentos,
                entorno: entornoOrden,
                entrada: entrada,
                limiteSalida: limiteSalida,
                gracia: .milliseconds(300)
            )
        } catch {
            throw ErrorEjecutorBarra.noArranco
        }
        let marca = MarcaPlazoBarra()
        return try await withTaskCancellationHandler {
            guard try control.iniciar() else { throw ErrorEjecutorBarra.noArranco }
            let vigilante = Task {
                try? await Task.sleep(for: plazo)
                guard !Task.isCancelled else { return }
                await marca.vencida()
                control.terminar()
            }
            await control.esperarAsync()
            vigilante.cancel()
            let recolectado = await control.salida()
            let codigo = control.codigoSalida
            control.cerrar()
            if await marca.estaVencida { throw ErrorEjecutorBarra.tiempoAgotado }
            guard !recolectado.excedido else { throw ErrorEjecutorBarra.salidaExcesiva }
            return ResultadoBarra(
                codigo: codigo,
                salida: String(decoding: recolectado.datos, as: UTF8.self),
                error: String(decoding: recolectado.errores, as: UTF8.self)
            )
        } onCancel: {
            control.terminar()
        }
    }
}

private actor MarcaPlazoBarra {
    private(set) var estaVencida = false

    func vencida() { estaVencida = true }
}

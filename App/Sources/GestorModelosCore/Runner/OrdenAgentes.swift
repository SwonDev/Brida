//
//  OrdenAgentes.swift — las órdenes de `brida agentes` que puede dar la app, y quién las ejecuta
//
//  La lista es cerrada, como `OrdenBackend`, pero corre otro programa: el `brida` que va dentro de la app. Lo que
//  cambia algo va aparte: las de una tarea (`OrdenTareas`) y las de una copia y su salida a internet (`OrdenCopia`).
//

import Foundation

public enum OrdenAgentes: Sendable, Equatable {
    /// Qué se quiere ver de los cambios.
    public enum Que: Sendable, Equatable {
        case archivos
        /// Los archivos y las líneas de los que quepan en una respuesta.
        case conLineas
        case archivo(String, todo: Bool)
        /// Lo que cambia y también lo que sigue igual, de la primera línea a la última.
        case archivoEntero(String)

        var argumentos: [String] {
            switch self {
            case .archivos: []
            case .conLineas: ["--lineas"]
            case .archivo(let ruta, let todo): ["--archivo", ruta] + (todo ? ["--todo"] : [])
            case .archivoEntero(let ruta): ["--archivo", ruta, "--entero"]
            }
        }
    }

    /// Lo que la persona tiene sin confirmar en su carpeta.
    case verCarpeta(String, Que)
    /// Lo que cambia una copia desde un guardado; sin él, lo que falta por llevar a la carpeta.
    case verCopia(String, desde: Int?, Que)
    case listarCopias(carpeta: String)
    /// Qué pasaría al llevar una copia a la carpeta. No la lleva.
    case probarLlevar(String)
    case tareas(OrdenTareas)
    case copia(OrdenCopia)
    case internet(OrdenInternet)
    case cuentas(OrdenCuentas)

    var argumentos: [String] {
        switch self {
        case .verCarpeta(let carpeta, let que):
            ["agentes", "ver", "--carpeta", carpeta] + que.argumentos
        case .verCopia(let id, let desde, let que):
            ["agentes", "copia", "ver", id] + (desde.map { ["--desde", String($0)] } ?? []) + que.argumentos
        case .listarCopias(let carpeta):
            ["agentes", "copia", "listar", "--carpeta", carpeta]
        case .probarLlevar(let id):
            ["agentes", "copia", "llevar", id, "--probar"]
        case .tareas(let orden):
            ["agentes"] + orden.argumentos
        case .copia(let orden):
            ["agentes"] + orden.argumentos
        case .internet(let orden):
            ["agentes"] + orden.argumentos
        case .cuentas(let orden):
            ["agentes"] + orden.argumentos
        }
    }

    var entrada: Data? {
        get throws {
            guard case .tareas(let orden) = self else { return nil }
            return try orden.entrada
        }
    }

    /// Una carpeta va con su ruta entera y un identificador son letras, cifras y guiones: ninguno puede pasar por otra
    /// opción de la orden.
    var bienEscrita: Bool {
        guard argumentos.allSatisfy({ !$0.contains("\0") }) else { return false }
        switch self {
        case .verCarpeta(let carpeta, _), .listarCopias(let carpeta):
            return carpeta.hasPrefix("/")
        case .probarLlevar(let id):
            return Self.esIdentificador(id)
        case .verCopia(let id, let desde, _):
            return Self.esIdentificador(id) && (desde ?? 0) >= 0
        case .tareas(let orden):
            return orden.bienEscrita
        case .copia(let orden):
            return orden.bienEscrita && (orden.copia.map(Self.esIdentificador) ?? true)
        case .internet(let orden):
            return Self.esIdentificador(orden.copia) && orden.bienEscrita
        case .cuentas(let orden):
            return orden.bienEscrita
        }
    }

    private static func esIdentificador(_ id: String) -> Bool {
        !id.isEmpty && !id.hasPrefix("-")
            && id.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2D }
    }

    /// Un archivo entero puede ser enorme, y una carpeta grande tarda en leerse la primera vez.
    static let limiteSalida = 128 << 20
    /// Copiar un proyecto con muchas dependencias tarda más que cualquier otra cosa, y cortarlo es tener que empezar otra vez.
    var plazo: Duration {
        switch self {
        case .tareas(.gesto(.preparar, _)): .seconds(3600)
        // Las pruebas y la lectura tienen el suyo, de 20 minutos y dos intentos: este solo está por si algo se queda colgado.
        case .tareas(.gesto(.repaso, _)): .seconds(3 * 3600)
        // Dos veces lo que se le da a un modelo para leer un proyecto.
        case .tareas(.repartir): .seconds(3600)
        // Mira una a una las copias de todas las que se quitan.
        case .tareas(.quitar): .seconds(1800)
        default: .seconds(180)
        }
    }
}

/// Quien ejecuta las órdenes; las pruebas ponen otro.
public protocol EjecutorAgentes: Sendable {
    func ejecutar(_ orden: OrdenAgentes) async throws -> Data
}

extension BackendProcessRunner: EjecutorAgentes {
    /// Deja acabar la orden aunque ya no interese la respuesta: si se cortara a mitad, dejaría sin recoger la foto de la
    /// carpeta que estaba haciendo.
    public func ejecutar(_ orden: OrdenAgentes) async throws -> Data {
        guard orden.bienEscrita else { throw RunnerError.ordenDenegada }
        guard let puerta = configuracion.puertaBrida else { throw RunnerError.procesoNoDisponible }
        let control = try ProcesoControl(
            binario: puerta,
            argumentos: orden.argumentos,
            entorno: EntornoProceso.construir(desde: configuracion.entornoBase,
                                              reenviaPrueba: configuracion.reenviaAislamientoPrueba,
                                              binario: puerta,
                                              idiomaOrden: IdiomaApp.codigoActivoEnProceso),
            entrada: try orden.entrada,
            limiteSalida: OrdenAgentes.limiteSalida,
            gracia: configuracion.graciaTerminacion
        )
        TrabajoPropioBrida.empieza()
        defer {
            TrabajoPropioBrida.acaba()
            control.cerrar()
        }
        guard try control.iniciar() else { throw RunnerError.cancelado }
        try await correrConLimite(control, plazo: orden.plazo)
        let salida = await control.salida()
        guard !salida.excedido else { throw RunnerError.salidaExcesiva }
        return salida.datos
    }
}

/// Las órdenes de `brida agentes`, ya leídas.
public struct AgentesCliente: Sendable {
    private let ejecutor: any EjecutorAgentes

    public init(ejecutor: any EjecutorAgentes = BackendProcessRunner()) {
        self.ejecutor = ejecutor
    }

    public func cambios(_ orden: OrdenAgentes) async throws -> CambiosAgentes {
        try await pedir(orden)
    }

    public func archivo(_ orden: OrdenAgentes) async throws -> ArchivoCambiado {
        try await pedir(orden)
    }

    public func probarLlevar(_ id: String) async throws -> PruebaLlevar {
        try await pedir(.probarLlevar(id))
    }

    public func copias(carpeta: String) async throws -> [CopiaTrabajo] {
        let lista: ListaCopias = try await pedir(.listarCopias(carpeta: carpeta))
        return lista.copias
    }

    /// Lee la respuesta fuera del hilo de quien pregunta: la de un archivo entero ocupa decenas de megas.
    @concurrent
    func pedir<T: Decodable & Sendable>(_ orden: OrdenAgentes) async throws -> T {
        let datos = try await ejecutor.ejecutar(orden)
        let sobre: SobreContratoComun
        do {
            sobre = try JSONDecoder().decode(SobreContratoComun.self, from: datos)
        } catch {
            throw RunnerError.contratoInvalido
        }
        if case let .fallo(codigo, mensaje) = sobre.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        do {
            return try JSONDecoder().decode(T.self, from: datos)
        } catch {
            throw RunnerError.contratoInvalido
        }
    }
}

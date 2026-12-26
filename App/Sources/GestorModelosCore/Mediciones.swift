//
//  Mediciones.swift — últimas mediciones válidas de pruebas.jsonl (dato orientativo)
//
//  Solo lectura. Se conserva la medición más reciente con `estado=ok` y `tok_s`
//  presente, agrupada por (modelo, motor). La fecha de la medición viaja con la
//  cifra como procedencia.
//

import Foundation

public struct MedicionPrueba: Codable, Sendable, Equatable {
    public let fecha: String
    public let motor: String
    public let modelo: String
    public let estado: String
    public let tokS: Double?
    public let detalle: String?

    public enum CodingKeys: String, CodingKey {
        case fecha, motor, modelo, estado, detalle
        case tokS = "tok_s"
    }

    public init(fecha: String, motor: String, modelo: String, estado: String,
                tokS: Double?, detalle: String?) {
        self.fecha = fecha
        self.motor = motor
        self.modelo = modelo
        self.estado = estado
        self.tokS = tokS
        self.detalle = detalle
    }
}

/// Fila de la tabla/inspector. El rendimiento y el estado salen de `ResumenModelo`
/// (única fuente de verdad): `tokS` es SOLO el benchmark publicado del motor actual.
public struct FilaModelo: Identifiable, Sendable, Equatable {
    public let resumen: ResumenModelo
    /// Última prueba corta del modelo (dato secundario), para quien necesite su fecha.
    public let medicion: MedicionPrueba?
    /// Modalidades que declara el backend para esta fila. Vacío = «sin clasificar».
    public let modalidades: [String]
    /// Memoria prevista que publica el backend (`capacidad` o la puerta del Estudio),
    /// en GiB.
    public let memoriaPrevistaGib: Double?
    /// Rendimiento real para modalidades sin tok/s (imágenes, vídeo, voz, música, 3D).
    public let rendimientoPublicado: RendimientoInventario?
    /// Repositorio de origen declarado por `motores` o, si no lo hay, el que vinculó la
    /// persona.
    public let repo: String?
    /// El modelo del que `repo` es una versión, según su ficha.
    public let origen: String?
    /// Se puede encender y apagar a mano. Los demás arrancan solos cuando se usan.
    public let cargaManual: Bool
    /// Si se puede ejecutar, con qué y por qué no. `nil` si el backend no lo ha publicado.
    public let ejecucion: ModeloEjecutable?
    /// Otros repositorios del disco que son este mismo modelo o piezas suyas: se cuentan en su ficha, no como otro modelo.
    public private(set) var copias: [ModeloEjecutable] = []

    public var modelo: ModeloSnapshot { resumen.modelo }
    public var id: String { resumen.id }
    public var tokS: Double? { resumen.tokS }
    public var estado: EstadoModelo { resumen.estado }

    /// Sus pesos están en este Mac y es un modelo: ni una pieza suelta ni una descarga a medias.
    public var estaEntero: Bool { ![.pieza, .faltanPesos].contains(ejecucion?.estado) }

    /// En marcha, pero no lo cargó Brida: un servicio de búsqueda o de clasificación, que se enciende y se apaga solo.
    public var esServicioEnMarcha: Bool { !cargaManual && modelo.activo }

    /// Procedencia en lenguaje de usuario, con versión, pasadas y fecha.
    public var tokFuente: String { rendimientoPublicado?.detalle ?? resumen.fuente }

    /// Memoria que se muestra como «prevista»: la lectura real si el modelo está
    /// cargado y, si no, la estimación publicada.
    public var memoriaVisibleGib: Double? { modelo.ramGib ?? memoriaPrevistaGib }

    public init(resumen: ResumenModelo, medicion: MedicionPrueba? = nil,
                modalidades: [String] = [], memoriaPrevistaGib: Double? = nil,
                rendimientoPublicado: RendimientoInventario? = nil, repo: String? = nil, origen: String? = nil,
                cargaManual: Bool = true, ejecucion: ModeloEjecutable? = nil) {
        self.resumen = resumen
        self.medicion = medicion
        self.modalidades = modalidades
        self.memoriaPrevistaGib = memoriaPrevistaGib
        self.rendimientoPublicado = rendimientoPublicado
        self.repo = repo
        self.origen = origen
        self.cargaManual = cargaManual
        self.ejecucion = ejecucion
    }

    /// El repositorio de la caché que se puede borrar desde aquí: ni lo gestiona el catálogo ni lo usa un motor instalado.
    public var repoBorrable: String? {
        guard !cargaManual, let ejecucion, ejecucion.estado != .motorHabitual, !ejecucion.repo.isEmpty else { return nil }
        return ejecucion.repo
    }

    mutating func anadir(copia: ModeloEjecutable) { copias.append(copia) }

    /// Fila sin benchmarks: la prueba corta pasa a ser el dato orientativo.
    public init(modelo: ModeloSnapshot, medicion: MedicionPrueba?) {
        let pruebas = medicion.map { [$0] } ?? []
        self.init(resumen: ResumenModelo.construir(modelo: modelo, medidas: nil, pruebas: pruebas),
                  medicion: medicion)
    }
}

public enum Mediciones {
    /// Clave estable `modelo|motor` para el diccionario de últimas mediciones.
    public static func clave(modelo: String, motor: String) -> String { "\(modelo)|\(motor)" }

    /// Última medición válida por (modelo, motor): `fecha` es ISO-like y ordenable.
    public static func ultimasValidas(_ pruebas: [MedicionPrueba]) -> [String: MedicionPrueba] {
        var resultado: [String: MedicionPrueba] = [:]
        for prueba in pruebas where prueba.estado == "ok" && prueba.tokS != nil {
            let clave = clave(modelo: prueba.modelo, motor: prueba.motor)
            if let anterior = resultado[clave], anterior.fecha > prueba.fecha { continue }
            resultado[clave] = prueba
        }
        return resultado
    }

    /// Prefiere el motor efectivo de `estado-app`; si no hay medición, usa otra
    /// del modelo.
    public static func resolver(
        modelo: ModeloSnapshot, en ultimas: [String: MedicionPrueba]
    ) -> MedicionPrueba? {
        if let motor = modelo.motor,
           let exacta = ultimas[clave(modelo: modelo.id, motor: motor)] { return exacta }
        return ultimas.filter { $0.key.hasPrefix("\(modelo.id)|") }
            .values.max { $0.fecha < $1.fecha }
    }
}

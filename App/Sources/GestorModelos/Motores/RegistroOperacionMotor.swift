//
//  RegistroOperacionMotor.swift — registro legible de `motor instalar`
//
//  El registro se compone SOLO con eventos publicados por el DTO `motor
//  instalar`. Un paso con ruta personal, token, variable de entorno o comando
//  se redacta antes de dibujarse: nunca se ofrece una consola ni un comando
//  reejecutable. Las horas no se inventan: si el contrato no las publica, se
//  dice «Sin dato».
//

import Foundation
import GestorModelosCore

struct EventoOperacionMotor: Identifiable, Sendable, Equatable {
    let id: String
    let titulo: String
    let detalle: String
    let hora: String
    let actual: Bool
}

struct ResumenOperacionMotor: Sendable, Equatable {
    let jobId: String?
    let motor: String?
    let version: String?
    let origen: String
    let integridad: String
    let estado: String
    let eventos: [EventoOperacionMotor]
    let resultado: String
    let rollback: String
    let causa: String?
    let cronologiaDisponible: Bool
    /// `motor instalar` no publica una operación tipada de reparación con plan
    /// y rollback. Mientras no exista, la UI no ofrece el botón.
    let reparacionSoportada: Bool

    init(job: RespuestaInstalacionDetalle) {
        jobId = job.jobId
        motor = job.motor
        version = job.version
        origen = Self.redactar(job.origenOficial ?? TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.001"))
        if job.sha256Verificado {
            integridad = TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.002")
        } else if let hash = job.sha256Esperado {
            integridad = TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.003", [String(describing: (hash))])
        } else {
            integridad = TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.001")
        }
        estado = Self.estado(job.estado)
        causa = Self.causa(job)
        resultado = Self.resultado(job)
        rollback = job.rollback.disponible
            ? (job.rollback.estado.map { TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.004", [String(describing: (PalabrasServicio.texto(Self.redactar($0))))]) } ?? TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.005"))
            : TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.006")
        var eventos: [EventoOperacionMotor] = []
        for (indice, fase) in (job.progreso?.fases ?? []).enumerated() {
            let texto = Self.redactar(fase)
            eventos.append(EventoOperacionMotor(
                id: "fase-\(indice)", titulo: Self.estado(texto), detalle: TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.007"),
                hora: TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.008"), actual: texto == job.estado))
        }
        for (indice, paso) in (job.progreso?.pasos ?? []).enumerated() {
            eventos.append(EventoOperacionMotor(
                id: "paso-\(indice)", titulo: TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.009", [String(describing: (indice + 1))]), detalle: Self.redactar(paso),
                hora: TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.008"), actual: false))
        }
        if let prueba = job.prueba?.estado, !prueba.isEmpty {
            eventos.append(EventoOperacionMotor(
                id: "prueba", titulo: TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.010"), detalle: PalabrasServicio.texto(Self.redactar(prueba)),
                hora: TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.008"), actual: false))
        }
        self.eventos = eventos
        // El DTO publica fases y pasos, sin marcas de tiempo ni historial.
        cronologiaDisponible = false
        reparacionSoportada = false
    }

    private static func estado(_ texto: String) -> String {
        switch texto.lowercased() {
        case "aceptado": return TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.011")
        case "descargando": return TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.012")
        case "verificando": return TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.013")
        case "compilando": return TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.014")
        case "probando": return TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.015")
        case "promoviendo": return TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.016")
        case "completado": return TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.017")
        case "fallido", "error": return TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.018")
        case "cancelando": return TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.019")
        case "cancelado": return TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.020")
        case "preparado": return TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.021")
        default: return PalabrasServicio.texto(Self.redactar(texto))
        }
    }

    private static func causa(_ job: RespuestaInstalacionDetalle) -> String? {
        if case let .fallo(_, mensaje) = job.error, !mensaje.isEmpty { return redactar(mensaje) }
        return nil
    }

    private static func resultado(_ job: RespuestaInstalacionDetalle) -> String {
        switch job.estado.lowercased() {
        case "completado": return TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.022")
        case "fallido", "error": return TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.023")
        case "cancelado": return TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.024")
        default: return TextosZona02b.texto("zona02b.motoresregistrooperacionmotorswi.025")
        }
    }

    /// Redacción determinista y pura. Quita rutas del usuario, tokens, variables
    /// de entorno y comandos; deja el resto del texto tal cual lo publicó `motor
    /// instalar`.
    static func redactar(_ texto: String) -> String {
        var salida = texto
        let patrones = [
            #"(?i)\b(token|api[_-]?key|secret|password|clave)[\s=:]+[^\s,;]+"#,
            #"(?i)\bbearer\s+[^\s,;]+"#,
            #"(?i)\b[A-Z_][A-Z0-9_]{2,}=[^\s,;]+"#,
            #"(?:~?/)(?:Users|Volumes|private|home)/[^\s,;]+"#,
            #"(?m)^\s*\$\s+.*$"#,
        ]
        for patron in patrones {
            guard let expresion = try? NSRegularExpression(pattern: patron) else { continue }
            let rango = NSRange(salida.startIndex..<salida.endIndex, in: salida)
            salida = expresion.stringByReplacingMatches(in: salida, range: rango,
                                                         withTemplate: "[redactado]")
        }
        return salida
    }
}

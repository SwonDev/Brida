//
//  UsoDatos.swift — proyección de `uso` sin prompts ni respuestas
//
//  Todo sale de la lectura recibida. Lo que el backend no informa permanece
//  «sin dato»: una fila sin muestras de caché nunca se cuenta como cero.
//

import Foundation
import GestorModelosCore

struct PuntoCalor: Identifiable, Sendable, Equatable {
    let id: String
    let dia: String
    let hora: Int
    let peticiones: Int

    var etiqueta: String { TextosZona02c.t("uso.hora-etiqueta", UsoDatos.diaCorto(dia), UsoDatos.horaLegible(hora)) }
}

struct TotalesUso: Sendable, Equatable {
    let peticiones: Int
    let promptTokens: Int
    let completionTokens: Int
    let cachedTokens: Int?
    let peticionesConCache: Int
    let ttftMedioS: Double?
    let prefillTokS: Double?
    let decodeTokS: Double?
    let tasaCache: Double?
    let desde: String?
    let hasta: String?

    var textoPeticiones: String { FormatoNumeros.entero(peticiones) }
    var textoPrompt: String { FormatoNumeros.entero(promptTokens) }
    var textoCompletion: String { FormatoNumeros.entero(completionTokens) }
    var textoCache: String? {
        guard let cachedTokens, peticionesConCache > 0 else { return nil }
        return FormatoNumeros.entero(cachedTokens)
    }
    var textoTtft: String? { ttftMedioS.map { FormatoNumeros.segundos($0) } }
    var textoPrefill: String? { prefillTokS.map(FormatoNumeros.tokS) }
    var textoDecode: String? { decodeTokS.map(FormatoNumeros.tokS) }
    var textoTasaCache: String {
        guard let tasaCache, peticionesConCache > 0 else { return FormatoNumeros.textoCatalogo("formato.sinDato") }
        return FormatoNumeros.porCiento("\(Int((tasaCache * 100).rounded()))")
    }
}

enum UsoDatos {
    /// El backend agrupa por hora; el mapa usa día y hora sin rellenar huecos.
    static func calor(_ uso: RespuestaUso?) -> [PuntoCalor] {
        (uso?.filas ?? []).compactMap { fila in
            let partes = fila.periodo.split(separator: "T", maxSplits: 1)
            guard partes.count == 2, let hora = Int(partes[1]), (0..<24).contains(hora) else { return nil }
            return PuntoCalor(
                id: "\(fila.periodo)|\(fila.modelo)|\(fila.motor)",
                dia: String(partes[0]), hora: hora, peticiones: fila.peticiones
            )
        }
    }

    /// Días del rango (el más antiguo primero) como «yyyy-MM-dd», terminando en el día de `ahora`.
    /// Un rango de 7 días son siempre 7 filas, haya o no peticiones.
    static func diasDelRango(_ dias: Int, ahora: Date, calendario: Calendar = .current) -> [String] {
        let formato = DateFormatter()
        formato.locale = Locale(identifier: "en_US_POSIX")
        formato.calendar = calendario
        formato.timeZone = calendario.timeZone
        formato.dateFormat = "yyyy-MM-dd"
        return (0..<max(1, dias)).reversed().compactMap { atras in
            calendario.date(byAdding: .day, value: -atras, to: ahora).map(formato.string(from:))
        }
    }

    /// Los días que dice el rótulo, enteros. El servicio cuenta hacia atrás desde esta hora y trae también el final del día
    /// de antes: «Hoy» sumaría lo de anoche.
    static func delRango(_ filas: [FilaUso], dias: Int, ahora: Date, calendario: Calendar = .current) -> [FilaUso] {
        guard let primero = diasDelRango(dias, ahora: ahora, calendario: calendario).first else { return filas }
        return filas.filter { $0.periodo >= primero }
    }

    static func fase(_ leida: FaseSeccion, filas: [FilaUso]) -> FaseSeccion {
        switch leida {
        case .listo, .obsoleto: filas.isEmpty ? .vacio : leida
        default: leida
        }
    }

    /// Rejilla completa día × 24 horas: las horas sin peticiones son celdas con 0, y las
    /// filas de varios modelos o motores en la misma hora se suman en una sola celda.
    static func rejillaCalor(_ uso: RespuestaUso?, dias: Int, ahora: Date,
                             calendario: Calendar = .current) -> [PuntoCalor] {
        var porCelda: [String: Int] = [:]
        for punto in calor(uso) { porCelda["\(punto.dia)|\(punto.hora)", default: 0] += punto.peticiones }
        var jornadas = diasDelRango(dias, ahora: ahora, calendario: calendario)
        // Un día con datos fuera del rango calculado (huso distinto) no se pierde.
        let extra = Set(calor(uso).map(\.dia)).subtracting(jornadas).sorted()
        jornadas = (jornadas + extra).sorted()
        return jornadas.flatMap { dia in
            (0..<24).map { hora in
                PuntoCalor(id: "\(dia)|\(hora)", dia: dia, hora: hora, peticiones: porCelda["\(dia)|\(hora)"] ?? 0)
            }
        }
    }

    /// «24/11/26 · hoy» · «18/11/26 – 24/11/26 · 7 días».
    static func textoRango(_ dias: Int, ahora: Date, calendario: Calendar = .current) -> String {
        let jornadas = diasDelRango(dias, ahora: ahora, calendario: calendario)
        guard let primero = jornadas.first, let ultimo = jornadas.last else { return "" }
        if jornadas.count == 1 { return TextosZona02c.t("uso.rango-hoy", diaLegible(ultimo)) }
        return TextosZona02c.t("uso.rango-dias", diaLegible(primero), diaLegible(ultimo), "\(jornadas.count)")
    }

    static func totales(_ uso: RespuestaUso?) -> TotalesUso {
        let filas = uso?.filas ?? []
        let conCache = filas.filter { ($0.informaCache ?? 0) > 0 && $0.tasaCache != nil }
        let pesoTokens = filas.reduce(0) { $0 + $1.promptTokens }
        /// Lo hecho entre lo que se tardó, sumando las filas que lo dicen. Una media de las velocidades de cada hora daría de más.
        let tiempos = filas.compactMap(\.tiempos)
        func entre(_ arriba: (TiemposUso) -> Double, _ abajo: (TiemposUso) -> Double) -> Double? {
            let total = tiempos.reduce(0) { $0 + abajo($1) }
            return total > 0 ? tiempos.reduce(0) { $0 + arriba($1) } / total : nil
        }
        // Sobre toda la entrada, la que se enseña al lado: también la de los motores que no informan de su caché.
        let enCache = conCache.compactMap(\.cachedTokens).reduce(0, +)
        let tasa: Double? = !conCache.isEmpty && pesoTokens > 0 ? Double(enCache) / Double(pesoTokens) : nil
        return TotalesUso(
            peticiones: filas.reduce(0) { $0 + $1.peticiones },
            promptTokens: pesoTokens,
            completionTokens: filas.reduce(0) { $0 + $1.completionTokens },
            cachedTokens: conCache.isEmpty ? nil : enCache,
            peticionesConCache: conCache.reduce(0) { $0 + $1.peticiones },
            ttftMedioS: entre(\.ttftS, { Double($0.ttftN) }),
            prefillTokS: entre({ Double($0.prefillTokens) }, \.prefillS),
            decodeTokS: entre({ Double($0.decodeTokens) }, \.decodeS),
            tasaCache: tasa,
            desde: filas.map(\.periodo).min(),
            hasta: filas.map(\.periodo).max()
        )
    }

    /// Avisa de que lo de antes de esa hora puede ir de más, si entra en lo que se enseña.
    static func avisoExactitud(_ uso: RespuestaUso?) -> String? {
        guard let desde = uso?.exactoDesde, uso?.filas.contains(where: { $0.periodo < desde }) == true,
              let dia = desde.split(separator: "T").first.map(String.init), let hora = desde.split(separator: "T").last,
              let fecha = FormatoNumeros.parsearFecha(dia) else { return nil }
        return TextosZona02c.t("uso.contado-de-mas", FormatoNumeros.dia(fecha), "\(hora):00")
    }

    /// Texto de historial vacío: cuándo empezará a contar, sin estimar cifras.
    static func motivoVacio(dias: Int) -> String {
        dias == 1 ? TextosZona02c.t("uso.vacio-hoy") : TextosZona02c.t("uso.vacio", "\(dias)")
    }
}

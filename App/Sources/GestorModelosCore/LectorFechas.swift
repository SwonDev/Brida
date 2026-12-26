//
//  LectorFechas.swift — lee las fechas que escribe el servicio sin crear un analizador por cada una
//
//  Actividad y el historial leen miles, y al ordenar cada una se consulta varias veces. Crear un `DateFormatter` por
//  texto paraba la ventana más de un segundo. Aquí solo se leen las dos formas que el servicio escribe siempre igual;
//  cualquier otra devuelve `nil` y la resuelve quien llama con el analizador completo.
//

import Foundation

enum LectorFechas {
    /// `2026-12-25T17:39:28Z`, con o sin fracciones y con `Z` o `±HH:MM`.
    static func iso(_ texto: String) -> Date? {
        leer(texto) { bytes in
            guard bytes.count >= 20, bytes[10] == UInt8(ascii: "T"), let civil = Civil(bytes, conSegundos: true) else { return nil }
            var posicion = 19
            var fraccion = 0.0
            if bytes[posicion] == UInt8(ascii: ".") {
                var peso = 0.1
                posicion += 1
                let inicio = posicion
                while posicion < bytes.count, let cifra = cifra(bytes[posicion]) {
                    fraccion += Double(cifra) * peso
                    peso /= 10
                    posicion += 1
                }
                guard posicion > inicio else { return nil }
            }
            guard posicion < bytes.count, let desfase = desfase(bytes, desde: posicion) else { return nil }
            return Date(timeIntervalSince1970: Double(civil.segundosUTC - desfase) + fraccion)
        }
    }

    /// `2026-12-25` o `2026-12-25 17:39[:28]`, en la hora de este Mac.
    static func local(_ texto: String, zona: TimeZone = .current) -> Date? {
        leer(texto) { bytes in
            let civil: Civil
            if bytes.count == 10 {
                guard let dia = Civil(dia: bytes) else { return nil }
                civil = dia
            } else {
                guard bytes.count == 16 || bytes.count == 19, bytes[10] == UInt8(ascii: " "),
                      let instante = Civil(bytes, conSegundos: bytes.count == 19) else { return nil }
                civil = instante
            }
            // La diferencia con UTC depende del propio instante: se corrige una vez con la de la primera estimación.
            let utc = Date(timeIntervalSince1970: Double(civil.segundosUTC))
            let primera = utc.addingTimeInterval(-Double(zona.secondsFromGMT(for: utc)))
            return utc.addingTimeInterval(-Double(zona.secondsFromGMT(for: primera)))
        }
    }

    // MARK: - Lectura

    private static func leer(_ texto: String, _ cuerpo: (UnsafeBufferPointer<UInt8>) -> Date?) -> Date? {
        var texto = texto
        return texto.withUTF8(cuerpo)
    }

    private static func cifra(_ byte: UInt8) -> Int? {
        byte >= 48 && byte <= 57 ? Int(byte) - 48 : nil
    }

    private static func par(_ bytes: UnsafeBufferPointer<UInt8>, _ posicion: Int) -> Int? {
        guard posicion + 1 < bytes.count, let decenas = cifra(bytes[posicion]), let unidades = cifra(bytes[posicion + 1])
        else { return nil }
        return decenas * 10 + unidades
    }

    private static func desfase(_ bytes: UnsafeBufferPointer<UInt8>, desde posicion: Int) -> Int? {
        if bytes[posicion] == UInt8(ascii: "Z") { return posicion == bytes.count - 1 ? 0 : nil }
        let signo = bytes[posicion] == UInt8(ascii: "+") ? 1 : bytes[posicion] == UInt8(ascii: "-") ? -1 : 0
        guard signo != 0, bytes.count == posicion + 6, bytes[posicion + 3] == UInt8(ascii: ":"),
              let horas = par(bytes, posicion + 1), let minutos = par(bytes, posicion + 4), horas < 15, minutos < 60
        else { return nil }
        return signo * (horas * 3600 + minutos * 60)
    }

    /// Una fecha de calendario comprobada. Con un día o una hora imposibles no hay valor.
    private struct Civil {
        let segundosUTC: Int

        init?(_ bytes: UnsafeBufferPointer<UInt8>, conSegundos: Bool) {
            guard bytes[13] == UInt8(ascii: ":"), let dia = Civil(dia: bytes),
                  let hora = par(bytes, 11), let minuto = par(bytes, 14) else { return nil }
            var segundo = 0
            if conSegundos {
                guard bytes[16] == UInt8(ascii: ":"), let leido = par(bytes, 17) else { return nil }
                segundo = leido
            }
            guard hora < 24, minuto < 60, segundo < 60 else { return nil }
            segundosUTC = dia.segundosUTC + hora * 3600 + minuto * 60 + segundo
        }

        /// Las doce de la noche de los diez primeros caracteres.
        init?(dia bytes: UnsafeBufferPointer<UInt8>) {
            guard bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-"),
                  let siglo = par(bytes, 0), let resto = par(bytes, 2), let mes = par(bytes, 5), let dia = par(bytes, 8)
            else { return nil }
            let año = siglo * 100 + resto
            let bisiesto = (año % 4 == 0 && año % 100 != 0) || año % 400 == 0
            let diasDelMes = [31, bisiesto ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
            guard (1...12).contains(mes), dia >= 1, dia <= diasDelMes[mes - 1] else { return nil }
            // Días desde 1970 contando los años desde marzo, para que el día bisiesto quede al final.
            let añoMarzo = mes > 2 ? año : año - 1
            let era = añoMarzo / 400
            let añoDeEra = añoMarzo - era * 400
            let diaDeAño = (153 * (mes > 2 ? mes - 3 : mes + 9) + 2) / 5 + dia - 1
            let diaDeEra = añoDeEra * 365 + añoDeEra / 4 - añoDeEra / 100 + diaDeAño
            segundosUTC = (era * 146_097 + diaDeEra - 719_468) * 86_400
        }
    }
}

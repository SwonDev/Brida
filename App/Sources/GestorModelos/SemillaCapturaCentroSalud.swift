#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaCentroSalud.swift — los siete estados del Centro en capturas
//
//  Con `--centro-salud=<vacio|carga|error|correcto|problemas|parcial|obsoleto|aplazada>`
//  la tarjeta parte de una instantánea fija con la forma real de `centro_salud` (la
//  misma que emite `salud estado`); no consulta el backend ni inventa cifras: los
//  valores salen de la instantánea sembrada y lo que no hay se queda «sin dato». Sin
//  argumento no siembra nada.
//

import Foundation
import GestorModelosCore

enum SemillaCapturaCentroSalud {
    static let escenarios = ["vacio", "carga", "error", "correcto", "problemas", "parcial", "obsoleto", "aplazada"]

    /// Escenario pedido por argumento; `nil` sin argumento.
    static func escenario(escenario valor: String? = ArgumentosCaptura.valor("centro-salud")) -> String? {
        guard let valor = valor?.lowercased(), escenarios.contains(valor) else { return nil }
        return valor
    }

    /// Instantánea sembrada. Vacío, carga y error se resuelven en la vista sin
    /// instantánea, así que aquí devuelven `nil`.
    static func instantanea(escenario valor: String? = nil) -> InstantaneaSalud? {
        guard let escenario = escenario(escenario: valor), let texto = json(escenario) else { return nil }
        do {
            return try JSONDecoder().decode(InstantaneaSalud.self, from: Data(texto.utf8))
        } catch {
            return nil
        }
    }

    private static func json(_ escenario: String) -> String? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let ahora = ArgumentosCaptura.ahora().addingTimeInterval(escenario == "obsoleto" ? -3_600 : -120)
        let capturado = iso.string(from: ahora), proxima = iso.string(from: ahora.addingTimeInterval(900))
        guard let (resumen, comprobaciones) = cuerpo(escenario) else { return nil }
        return """
        {"version_contrato": 1, "error": null, "capturado": "\(capturado)",
         "proxima_comprobacion": "\(proxima)", \(resumen),
         "comprobaciones": [\(comprobaciones)]\(escenario == "aplazada" ? aplazada : "")}
        """
    }

    private static let aplazada = """
    , "adelantada": false, "aplazada": {"codigo": "modelo_trabajando",
     "mensaje": "Hay un modelo trabajando. Brida hará la comprobación en cuanto termine."}
    """

    /// Campos globales y lista de comprobaciones, ya serializados.
    private static func cuerpo(_ escenario: String) -> (resumen: String, comprobaciones: String)? {
        // (id, categoría, estado, causa) por escenario; el resto va igual que en
        // `centro_salud`. La causa lleva el código del catálogo y su resumen, como en
        // la salida real.
        typealias Fila = (id: String, categoria: String, estado: String, codigo: String?, resumen: String?)
        let tablas: [String: (estado: String, puntuacion: Int, cobertura: Double, filas: [Fila])] = [
            "correcto": ("ok", 100, 1.0, [
                ("motores:servicio", "motores", "correcto", nil, nil),
                ("raiz:modelos", "almacenamiento", "correcto", nil, nil),
                ("espacio:1", "espacio", "correcto", nil, nil),
                ("backend:vigilante", "backend", "correcto", nil, nil)]),
            "problemas": ("critico", 71, 0.94, [
                ("espacio:1", "espacio", "critico", "espacio_critico", "El espacio libre no cubre la próxima operación."),
                ("raiz:modelos", "almacenamiento", "aviso", "volumen_inaccesible", "El almacenamiento no responde."),
                ("motores:servicio", "motores", "correcto", nil, nil),
                ("backend:vigilante", "backend", "correcto", nil, nil)]),
            "parcial": ("parcial", 86, 0.62, [
                ("raiz:modelos", "almacenamiento", "aviso", "volumen_inaccesible", "El almacenamiento no responde."),
                ("modelos:integridad", "modelos", "desconocido", "modelo_sin_verificar",
                 "El Centro de salud informa de una causa."),
                ("motores:servicio", "motores", "correcto", nil, nil)]),
        ]
        let clave = ["obsoleto", "aplazada"].contains(escenario) ? "problemas" : escenario
        guard let (estado, puntuacion, cobertura, filas) = tablas[clave] else { return nil }
        let comprobaciones = filas.map { fila -> String in
            let causa = fila.codigo.map {
                "{\"codigo\": \"\($0)\", \"resumen\": \"\(fila.resumen ?? "")\"}"
            } ?? "null"
            return "{\"id\": \"\(fila.id)\", \"categoria\": \"\(fila.categoria)\", \"estado\": \"\(fila.estado)\", "
                + "\"peso\": 10, \"causa\": \(causa), \"evidencias\": [], \"reparable\": false}"
        }.joined(separator: ",\n")
        return ("\"estado\": \"\(estado)\", \"puntuacion\": \(puntuacion), \"cobertura\": \(cobertura)",
                comprobaciones)
    }
}
#endif

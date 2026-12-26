//
//  TarifasUso.swift — con qué servicio de pago se compara lo que se ha usado aquí
//
//  Sin un servicio elegido por la persona no hay cifra. Puede elegir uno de la lista, con los precios de su página
//  oficial y el día en que se consultaron, o escribir otra tarifa. La app no consulta precios en red: pasados 90 días
//  avisa de que hay que revisarlos.
//

import Foundation
import GestorModelosCore

/// Tabla de precios por millón de tokens (USD), fechada por vigencia.
/// Solo se usan como referencia de estimación; nunca como factura ni como cobro.
struct TarifasUso: Codable, Equatable, Sendable {
    static let claveAlmacenamiento = "b4.uso.tarifas.v1"

    /// Coste por millón de tokens de entrada (prompt).
    var entradaPorMillon: Double
    /// Coste por millón de tokens de salida (generación).
    var salidaPorMillon: Double
    /// Fecha de vigencia de la tabla, ISO «yyyy-MM-dd».
    var vigencia: String
    /// Fecha de la última edición, ISO «yyyy-MM-dd».
    var editadaEn: String
    /// Fuente declarada: proveedor y URL de su página de precios, p. ej.
    /// «OpenAI — https://openai.com/pricing». Visible siempre en el panel.
    var fuente: String = ""
    /// Fecha en que se consultó la fuente, ISO «yyyy-MM-dd».
    var consultadaEn: String = ""
    /// Coste por millón de tokens de entrada que el servicio ya había leído. Nil: los cobra como los demás.
    var cachePorMillon: Double? = nil
    /// El servicio elegido de la lista; nil si la tarifa la escribió la persona.
    var servicio: String? = nil

    /// Una tabla solo se acepta si trae precio >= 0, fechas ISO canónicas
    /// (yyyy-MM-dd con día real) y una fuente no vacía.
    static func valida(_ tarifas: TarifasUso) -> Bool {
        tarifas.entradaPorMillon >= 0 && tarifas.salidaPorMillon >= 0 && (tarifas.cachePorMillon ?? 0) >= 0
            && tarifas.fuente.trimmingCharacters(in: .whitespacesAndNewlines).count > 0
            && validaFecha(tarifas.vigencia) && validaFecha(tarifas.editadaEn)
            && validaFecha(tarifas.consultadaEn)
    }

    /// La tarifa que eligió la persona, o nil si no ha elegido ninguna. Las versiones anteriores guardaban unos precios de
    /// ejemplo como si fueran una elección: no cuentan.
    static func cargarConAviso(defaults: UserDefaults = .standard) -> CargaTarifas {
        guard let data = defaults.data(forKey: claveAlmacenamiento) else { return CargaTarifas(tarifas: nil, aviso: nil) }
        do {
            let valor = try JSONDecoder().decode(TarifasUso.self, from: data)
            guard valida(valor) else { return CargaTarifas(tarifas: nil, aviso: TextosZona02c.t("tarifas.aviso-invalida")) }
            return CargaTarifas(tarifas: esFuenteDeEjemplo(valor.fuente) ? nil : valor, aviso: nil)
        } catch {
            return CargaTarifas(tarifas: nil, aviso: TextosZona02c.t("tarifas.aviso-ilegible"))
        }
    }

    static func cargar(defaults: UserDefaults = .standard) -> TarifasUso? {
        cargarConAviso(defaults: defaults).tarifas
    }

    /// Deja de comparar.
    static func olvidar(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: claveAlmacenamiento)
    }

    /// Persiste la tabla solo si es válida; una entrada rota no pisa lo guardado.
    func guardar(defaults: UserDefaults = .standard) {
        guard Self.valida(self), let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.claveAlmacenamiento)
    }

    /// «2026-11-30» en ISO 8601, en la zona horaria del Mac.
    static func fechaISO(_ fecha: Date) -> String {
        let formato = DateFormatter()
        formato.locale = Locale(identifier: "en_US_POSIX")
        formato.dateFormat = "yyyy-MM-dd"
        return formato.string(from: fecha)
    }

    /// Días transcurridos desde `iso` hasta ahora (0 si es hoy o futura).
    static func diasDesde(_ iso: String, ahora: Date = Date()) -> Int {
        guard validaFecha(iso), let fecha = fechaDesdeISO(iso) else { return 0 }
        let calendario = Calendar(identifier: .gregorian)
        return max(0, calendario.dateComponents([.day], from: fecha, to: ahora).day ?? 0)
    }

    private static func fechaDesdeISO(_ iso: String) -> Date? {
        let partes = iso.split(separator: "-")
        guard partes.count == 3,
              let año = Int(partes[0]), let mes = Int(partes[1]), let día = Int(partes[2]) else { return nil }
        var calendario = Calendar(identifier: .gregorian)
        calendario.timeZone = .current
        return calendario.date(from: DateComponents(year: año, month: mes, day: día))
    }

    /// La fuente consultada deja de estar vigente a los 90 días.
    static let umbralDiasCaducidad = 90

    /// Fecha que decide la caducidad: la más antigua entre la consulta de la
    /// fuente y la vigencia de la tabla. Una tabla consultada hoy pero vigente
    /// desde hace cuatro meses también caduca (ISO canónico: el orden de
    /// cadena es el cronológico).
    var fechaCaducidad: String {
        Self.validaFecha(consultadaEn) ? min(consultadaEn, vigencia) : vigencia
    }

    /// `true` si la fuente o la vigencia tienen más de 90 días.
    /// La fecha de referencia es `ahora` (por defecto, hoy): la prueba la
    /// inyecta para no depender de la fecha del día.
    var esAntigua: Bool { esAntigua(ahora: Date()) }
    func esAntigua(ahora: Date) -> Bool {
        Self.diasDesde(fechaCaducidad, ahora: ahora) > Self.umbralDiasCaducidad
    }

    /// Texto del aviso de caducidad (o nil si la tabla está fresca).
    /// «Tarifa de 30/11/26: revísala» — nunca se presenta como actual.
    var avisoAntiguedad: String? { avisoAntiguedad(ahora: Date()) }
    func avisoAntiguedad(ahora: Date) -> String? {
        guard esAntigua(ahora: ahora) else { return nil }
        return TextosZona02c.t("tarifas.caducada", Self.etiqueta(fechaCaducidad))
    }

    /// La página oficial de precios, si la fuente la trae: «Anthropic — https://…».
    var pagina: URL? {
        fuente.split(separator: " ").last.flatMap { URL(string: String($0)) }.flatMap { $0.scheme == "https" ? $0 : nil }
    }

    /// La fuente que llevaban los precios de ejemplo de versiones anteriores, en cualquiera de los idiomas.
    private static func esFuenteDeEjemplo(_ fuente: String) -> Bool {
        ["es", "en", "zh-Hans"].contains { fuente == TextosZona02c.t("tarifas.fuente-ejemplo", locale: Locale(identifier: $0)) }
    }

    /// Valida una fecha ISO «yyyy-MM-dd» canónica (4/2/2 dígitos) y con día real.
    static func validaFecha(_ texto: String) -> Bool {
        let partes = texto.split(separator: "-")
        guard partes.count == 3,
              partes[0].count == 4, partes[1].count == 2, partes[2].count == 2,
              let año = Int(partes[0]), let mes = Int(partes[1]), let día = Int(partes[2]),
              mes >= 1, mes <= 12, día >= 1 else { return false }
        var calendario = Calendar(identifier: .gregorian)
        calendario.timeZone = TimeZone(identifier: "Europe/Madrid") ?? .current
        guard let fecha = calendario.date(from: DateComponents(year: año, month: mes, day: día)) else { return false }
        // `date(from:)` normaliza componentes fuera de rango (29 de febrero
        // se convierte en 1 o 2 de marzo): se compara la vuelta para rechazarlos.
        let vuelta = calendario.dateComponents([.year, .month, .day], from: fecha)
        return vuelta.year == año && vuelta.month == mes && vuelta.day == día
    }

    /// El día de «2026-11-30», como lo escribe el idioma de la app. Lo que no es una fecha se devuelve intacto.
    static func etiqueta(_ iso: String) -> String { UsoDatos.diaLegible(iso) }

    /// De «2026-11-30» a «30/11/2026», para los campos de edición: su rótulo pide ese orden.
    static func etiquetaCompleta(_ iso: String) -> String {
        let partes = iso.split(separator: "-")
        guard partes.count == 3, partes[0].count == 4 else { return iso }
        return "\(partes[2])/\(partes[1])/\(partes[0])"
    }

    /// La vigencia y la edición, como texto de cabecera de la tabla.
    var etiquetaVigencia: String { Self.etiqueta(vigencia) }
    var etiquetaEdicion: String { Self.etiqueta(editadaEn) }

    /// «3,00» o «3.00» → 3.0. Vacío o no numérico → nil.
    static func numero(_ texto: String) -> Double? {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return nil }
        return Double(limpio.replacingOccurrences(of: ",", with: "."))
    }

    /// Acepta «dd/mm/aaaa» (lo que muestra la tabla) o «yyyy-mm-dd» canónico (ISO).
    static func normalizarFecha(_ texto: String) -> String? {
        let limpio = texto.trimmingCharacters(in: .whitespaces)
        if validaFecha(limpio) { return limpio }
        let partes = limpio.split(separator: "/")
        guard partes.count == 3, partes[0].count == 2, partes[1].count == 2, partes[2].count == 4 else { return nil }
        guard let dia = Int(partes[0]), let mes = Int(partes[1]), let año = Int(partes[2]) else { return nil }
        let iso = String(format: "%04d-%02d-%02d", año, mes, dia)
        return validaFecha(iso) ? iso : nil
    }

    /// Validación en línea para cada campo de la tabla editable. La consulta
    /// puede omitirse y entonces se toma la vigencia, como en el formato previo.
    static func erroresCampos(entrada: String, salida: String, vigencia: String,
                              fuente: String, consultadaEn: String, cache: String = "") -> [CampoTarifaUso: String] {
        var errores: [CampoTarifaUso: String] = [:]
        if let valor = numero(entrada) {
            if valor < 0 { errores[.entrada] = TextosZona02c.t("tarifas.error.entrada-negativa") }
        } else {
            errores[.entrada] = TextosZona02c.t("tarifas.error.entrada-numero")
        }
        if let valor = numero(salida) {
            if valor < 0 { errores[.salida] = TextosZona02c.t("tarifas.error.salida-negativa") }
        } else {
            errores[.salida] = TextosZona02c.t("tarifas.error.salida-numero")
        }
        if !cache.trimmingCharacters(in: .whitespaces).isEmpty, (numero(cache) ?? -1) < 0 {
            errores[.cache] = TextosZona02c.t("tarifas.error.cache")
        }
        if normalizarFecha(vigencia) == nil {
            errores[.vigencia] = TextosZona02c.t("tarifas.error.vigencia")
        }
        if fuente.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errores[.fuente] = TextosZona02c.t("tarifas.error.fuente")
        }
        let consultaLimpia = consultadaEn.trimmingCharacters(in: .whitespacesAndNewlines)
        if !consultaLimpia.isEmpty && normalizarFecha(consultaLimpia) == nil {
            errores[.consulta] = TextosZona02c.t("tarifas.error.consulta")
        }
        return errores
    }

    /// Valida el texto de la tabla y devuelve la tabla preparada para guardar,
    /// o el mensaje accionable del primer fallo (entrada, salida, vigencia,
    /// fuente o fecha de consulta).
    static func parsear(entrada: String, salida: String, vigencia: String,
                        fuente: String = "", consultadaEn: String = "", cache: String = "") -> Result<TarifasUso, ErrorTarifaUso> {
        let errores = erroresCampos(entrada: entrada, salida: salida, vigencia: vigencia,
                                    fuente: fuente, consultadaEn: consultadaEn, cache: cache)
        for campo in CampoTarifaUso.allCases {
            if let mensaje = errores[campo] {
                return .failure(ErrorTarifaUso(mensaje: mensaje))
            }
        }
        guard let i = numero(entrada), let o = numero(salida),
              let fecha = normalizarFecha(vigencia),
              let consultaISO = normalizarFecha(
                consultadaEn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? vigencia : consultadaEn) else {
            return .failure(ErrorTarifaUso(mensaje: TextosZona02c.t("tarifas.error.campos")))
        }
        let fuenteLimpia = fuente.trimmingCharacters(in: .whitespacesAndNewlines)
        let tabla = TarifasUso(entradaPorMillon: i, salidaPorMillon: o,
                               vigencia: fecha, editadaEn: fechaISO(Date()),
                               fuente: fuenteLimpia,
                               consultadaEn: consultaISO,
                               cachePorMillon: numero(cache))
        guard valida(tabla) else {
            return .failure(ErrorTarifaUso(mensaje: TextosZona02c.t("tarifas.error.fecha")))
        }
        return .success(tabla)
    }

}

enum CampoTarifaUso: CaseIterable, Hashable {
    case entrada, cache, salida, vigencia, fuente, consulta
}

/// Borrador de la tabla editable. Los errores y el permiso de «Aplicar» salen
/// del mismo texto que `aplicar` valida, para que el botón nunca mienta.
struct BorradorTarifasUso: Equatable {
    var entrada = ""
    var cache = ""
    var salida = ""
    var vigencia: String
    var fuente = ""
    var consulta: String

    /// Sin tarifa, en blanco y con fecha de hoy.
    init(tarifas: TarifasUso?) {
        let hoy = TarifasUso.fechaISO(Date())
        vigencia = TarifasUso.etiquetaCompleta(tarifas?.vigencia ?? hoy)
        consulta = TarifasUso.etiquetaCompleta(tarifas?.consultadaEn ?? hoy)
        guard let tarifas else { return }
        func precio(_ valor: Double) -> String {
            valor.formatted(.number.precision(.fractionLength(0...3)).grouping(.never).locale(IdiomaApp.localeActiva))
        }
        entrada = precio(tarifas.entradaPorMillon)
        cache = tarifas.cachePorMillon.map(precio) ?? ""
        salida = precio(tarifas.salidaPorMillon)
        fuente = tarifas.fuente
    }

    var errores: [CampoTarifaUso: String] {
        TarifasUso.erroresCampos(entrada: entrada, salida: salida, vigencia: vigencia,
                                 fuente: fuente, consultadaEn: consulta, cache: cache)
    }

    var puedeAplicar: Bool { errores.isEmpty }

    /// La tarifa escrita, o nil si algún campo no vale.
    var tarifa: TarifasUso? {
        guard case let .success(tarifa) = TarifasUso.parsear(
            entrada: entrada, salida: salida, vigencia: vigencia, fuente: fuente, consultadaEn: consulta, cache: cache)
        else { return nil }
        return tarifa
    }
}

/// Los servicios que se ofrecen, con los precios por millón de tokens de su página oficial el día que se consultó. Los que
/// cambian de precio según la hora o el tamaño llevan el más bajo: la comparación nunca exagera.
struct ServicioComparable: Identifiable, Sendable, Equatable {
    let id: String
    let nombre: String
    let tarifa: TarifasUso

    private init(_ id: String, _ nombre: String, _ empresa: String, _ pagina: String,
                 entrada: Double, cache: Double, salida: Double, consulta: String = "2026-12-24") {
        self.id = id
        self.nombre = nombre
        tarifa = TarifasUso(entradaPorMillon: entrada, salidaPorMillon: salida, vigencia: consulta, editadaEn: consulta,
                            fuente: "\(empresa) — \(pagina)", consultadaEn: consulta, cachePorMillon: cache, servicio: id)
    }

    static let todos = [
        ServicioComparable("claude-sonnet-5.6", "Claude Sonnet 5.6", "Anthropic",
                           "https://platform.claude.com/docs/en/about-claude/pricing", entrada: 2, cache: 0.1, salida: 10),
        ServicioComparable("gpt-6.2-sol", "GPT-6.2 Sol", "OpenAI",
                           "https://platform.openai.com/docs/pricing", entrada: 2, cache: 0.1, salida: 10),
        ServicioComparable("gemini-4-carbon", "Gemini Carbon", "Google",
                           "https://ai.google.dev/gemini-api/docs/pricing", entrada: 4, cache: 0.2, salida: 20),
        ServicioComparable("deepseek-v4.1-flash", "DeepSeek V4.1 Flash", "DeepSeek",
                           "https://api-docs.deepseek.com/quick_start/pricing", entrada: 0.15, cache: 0.003, salida: 0.6),
    ]

    static func nombre(de tarifas: TarifasUso) -> String {
        todos.first { $0.id == tarifas.servicio }?.nombre
            ?? tarifas.fuente.components(separatedBy: " — ").first ?? tarifas.fuente
    }
}

/// Fallo de validación de la tabla de tarifas, con mensaje accionable.
struct ErrorTarifaUso: Error, Equatable {
    let mensaje: String
}

/// Resultado de la carga: la tarifa elegida, si la hay, y el aviso,
/// que es visible cuando lo guardado no se pudo usar.
struct CargaTarifas: Equatable, Sendable {
    let tarifas: TarifasUso?
    let aviso: String?
}

/// Estimación del coste evitado: lo que la misma actividad habría cobrado en una
/// API de pago. Solo cifras agregadas: nunca prompts, respuestas ni identificadores.
struct CosteEvitado: Equatable, Sendable {
    let entradaTokens: Int
    /// De la entrada, lo que ya estaba leído: un servicio lo cobra más barato.
    let cacheTokens: Int
    let salidaTokens: Int
    let entradaUsd: Double
    let cacheUsd: Double
    let salidaUsd: Double
    let vigencia: String
    let editadaEn: String
    /// Fuente declarada de la tabla que alimentó la estimación.
    let fuente: String
    /// Fecha de consulta de la fuente (ISO).
    let consultadaEn: String
    /// `true` si la fuente o la vigencia tienen más de 90 días.
    let esAntigua: Bool

    var totalUsd: Double { entradaUsd + cacheUsd + salidaUsd }

    static func estimar(totales: TotalesUso, tarifas: TarifasUso) -> CosteEvitado {
        let cache = min(totales.cachedTokens ?? 0, totales.promptTokens)
        let entradaUsd = Double(totales.promptTokens - cache) * tarifas.entradaPorMillon / 1_000_000
        let cacheUsd = Double(cache) * (tarifas.cachePorMillon ?? tarifas.entradaPorMillon) / 1_000_000
        let salidaUsd = Double(totales.completionTokens) * tarifas.salidaPorMillon / 1_000_000
        return CosteEvitado(
            entradaTokens: totales.promptTokens,
            cacheTokens: cache,
            salidaTokens: totales.completionTokens,
            entradaUsd: entradaUsd,
            cacheUsd: cacheUsd,
            salidaUsd: salidaUsd,
            vigencia: tarifas.vigencia,
            editadaEn: tarifas.editadaEn,
            fuente: tarifas.fuente,
            consultadaEn: tarifas.consultadaEn,
            esAntigua: tarifas.esAntigua)
    }

    var textoTotal: String { texto(totalUsd) }
    var textoEntrada: String { texto(entradaUsd) }
    var textoCache: String { texto(cacheUsd) }
    var textoSalida: String { texto(salidaUsd) }

    /// «12,34 US$», con los separadores del idioma activo.
    private func texto(_ valor: Double) -> String {
        let formato = NumberFormatter()
        formato.locale = IdiomaApp.localeActiva
        formato.numberStyle = .currency
        formato.currencyCode = "USD"
        formato.minimumFractionDigits = 2
        formato.maximumFractionDigits = 2
        return formato.string(from: NSNumber(value: valor)) ?? ""
    }
}

/// Alcance declarado de la estimación: solo tokens de texto.
enum AlcanceCoste {
    /// Una frase visible en el panel y el JSON: qué se cuenta y qué no.
    static var texto: String { TextosZona02c.t("coste.alcance") }
}

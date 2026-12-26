//
//  PlanVoz.swift — lógica pura de la pestaña Voz
//
//  Todo lo que decide esta capa se prueba sin lanzar generaciones: plantillas
//  publicadas, modelos que las sirven, voces e idiomas del recurso, rangos y
//  claves exactas de la entrada, consentimiento, firma de archivos y forma de
//  onda calculada desde un WAV local. Ningún texto del usuario se registra.
//

import Foundation

public nonisolated enum PlanVoz {
    public static let maxTamanoAudio: Int64 = 64 * 1024 * 1024
    public static let maxTexto = 4000
    public static let maxInstrucciones = 500

    /// Modos de voz que el backend publica. La conversión aparece aquí en cuanto
    /// existe plantilla; si su motor no está instalado la vista lo explica y no
    /// envía nada (no se confunde «publicado» con «listo para generar»).
    public nonisolated static func modos(_ r: RespuestaRecursosVoz) -> [String] {
        let publicados = Set(r.plantillas.filter { $0.tipo == "audio_voz" }.map(\.modo))
        return ["tts", "clonacion", "stt", "conversion"].filter { publicados.contains($0) }
    }

    public nonisolated static func plantillas(_ r: RespuestaRecursosVoz, modo: String) -> [PlantillaVoz] {
        r.plantillas.filter { $0.tipo == "audio_voz" && $0.modo == modo }
            .sorted { $0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending }
    }

    /// Orden de preferencia de Transcripción. Sigue al registro (`modelos_recomendados.stt`):
    /// Cohere Transcribe 2, el que descarga Brida; Qwen3-ASR, Voxtral y Whisper MLX; Parakeet se ofrece junto a ellos, no delante.
    public static let preferenciaSTT = ["cohere-stt", "qwen3asr-stt", "voxtral-stt", "whisper-stt", "parakeet-stt"]

    /// Orden de preferencia de Texto a voz (`modelos_recomendados.tts`). La voz del Mac cierra la
    /// lista: siempre puede hablar, pero suena menos natural que un modelo.
    public static let preferenciaTTS = ["qwen3tts-tts", "phonon-tts", "kokoro-tts", VozDelMac.plantillaId]

    /// Plantilla con la que se abre un modo: la que usa el backend si puede ejecutarse. Sin ella, la primera con
    /// el motor y el modelo; si ninguna puede, la primera con el motor instalado; sin ningún motor, la primera,
    /// para ofrecer su instalación. Transcripción y Texto a voz siguen el orden de su lista.
    public nonisolated static func plantillaInicial(_ r: RespuestaRecursosVoz, modo: String) -> PlantillaVoz? {
        let publicadas = plantillas(r, modo: modo)
        if let elegida = publicadas.first(where: { $0.referencia == predeterminado(r, modo: modo)?.plantilla }),
           r.motores[elegida.motor]?.instalado == true { return elegida }
        let preferencia: [String]
        switch modo {
        case "stt": preferencia = preferenciaSTT
        case "tts": preferencia = preferenciaTTS
        default: preferencia = []
        }
        let ordenadas = preferencia.compactMap { id in publicadas.first { $0.id == id } }
            + publicadas.filter { !preferencia.contains($0.id) }
        let conMotor = ordenadas.filter { r.motores[$0.motor]?.instalado == true }
        return conMotor.first { !$0.requiereModelo || !modelos(r, plantilla: $0).isEmpty }
            ?? conMotor.first
            ?? ordenadas.first
    }

    /// El modelo con el que se empieza: el del backend o, si no es de esta plantilla, el primero.
    public nonisolated static func modeloInicial(_ r: RespuestaRecursosVoz, modo: String,
                                                 de modelos: [RecursoVoz]) -> RecursoVoz? {
        modelos.first { $0.id == predeterminado(r, modo: modo)?.modelo } ?? modelos.first
    }

    private nonisolated static func predeterminado(_ r: RespuestaRecursosVoz, modo: String) -> PredeterminadoGenerar? {
        r.predeterminados["audio_voz.\(modo)"]
    }

    /// Modelos instalados que declaran la plantilla y son de su familia.
    public nonisolated static func modelos(_ r: RespuestaRecursosVoz, plantilla: PlantillaVoz) -> [RecursoVoz] {
        r.recursos.filter { recurso in
            recurso.motor == plantilla.motor
                && !plantilla.familias.isEmpty
                && plantilla.familias.contains(recurso.familia ?? "")
                && recurso.plantillas.contains(plantilla.referencia)
        }.sorted { $0.titulo.localizedCaseInsensitiveCompare($1.titulo) == .orderedAscending }
    }

    /// Voces e idiomas: solo lo que publica el modelo elegido. Los preferidos
    /// de la plantilla se usan para escoger el inicial, nunca como lista.
    public nonisolated static func voces(plantilla: PlantillaVoz, modelo: RecursoVoz?) -> [String] {
        guard let modelo, let regla = plantilla.parametros["voz"], regla.lista == "voces" else {
            return plantilla.parametros["voz"]?.valores ?? []
        }
        let publicadas = modelo.voces
        var resultado: [String] = []
        for candidato in regla.preferidos where publicadas.contains(candidato) && !resultado.contains(candidato) {
            resultado.append(candidato)
        }
        for voz in publicadas where !resultado.contains(voz) { resultado.append(voz) }
        return resultado
    }

    public nonisolated static func idiomas(plantilla: PlantillaVoz, modelo: RecursoVoz?) -> [String] {
        guard let modelo, let regla = plantilla.parametros["idioma"], regla.lista == "idiomas" else {
            return plantilla.parametros["idioma"]?.valores ?? []
        }
        let publicados = modelo.idiomas
        var resultado: [String] = []
        for candidato in regla.preferidos where publicados.contains(candidato) && !resultado.contains(candidato) {
            resultado.append(candidato)
        }
        for idioma in publicados where !resultado.contains(idioma) { resultado.append(idioma) }
        return resultado
    }

    /// Valores iniciales: los `defecto` de la plantilla y el primero preferido
    /// de las listas del modelo. Nunca se inventa un valor ausente.
    public nonisolated static func inicial(plantilla: PlantillaVoz, modelo: RecursoVoz?) -> ParametrosVoz {
        var valores: [String: ValorReglaGenerar] = [:]
        for (clave, regla) in plantilla.parametros {
            switch regla.tipo {
            case "del_modelo":
                let lista = clave == "voz" ? voces(plantilla: plantilla, modelo: modelo)
                                           : idiomas(plantilla: plantilla, modelo: modelo)
                let elegido = regla.preferidos.first { lista.contains($0) } ?? lista.first
                if let elegido { valores[clave] = .texto(elegido) }
            case "real", "entero":
                if let defecto = regla.defecto { valores[clave] = defecto }
                else if let min = regla.min { valores[clave] = .numero(min) }
            case "lista":
                if let defecto = regla.defecto { valores[clave] = defecto }
                else if let primero = regla.valores.first { valores[clave] = .texto(primero) }
            default:
                break   // `semilla`: solo se envía si la persona la fija.
            }
        }
        return ParametrosVoz(valores: valores)
    }

    /// Ajusta un real a la regla declarada y lo redondea a dos decimales.
    public nonisolated static func ajustar(_ valor: Double, _ regla: ReglaParametroVoz?) -> Double? {
        guard let regla, valor.isFinite else { return nil }
        var v = valor
        if let min = regla.min { v = max(v, min) }
        if let max = regla.max { v = min(v, max) }
        return (v * 100).rounded() / 100
    }

    public nonisolated static func sanear(_ texto: String, limite: Int = maxTexto) -> String {
        let limpio = String(String.UnicodeScalarView(texto.unicodeScalars.filter { escalar in
            if escalar == "\n" || escalar == "\t" { return true }
            switch escalar.properties.generalCategory {
            case .control, .format: return false
            default: return true
            }
        }))
        return String(limpio.prefix(limite))
    }

    /// La casilla de la app por sí sola no habilita nada: el backend exige el
    /// valor exacto y la plantilla declara si lo necesita.
    public nonisolated static func consentimientoValido(_ valor: String?, plantilla: PlantillaVoz) -> Bool {
        guard plantilla.requiereConsentimiento else { return valor == nil }
        guard let valor else { return false }
        return plantilla.consentimientos.contains(valor) && ConsentimientoVoz(rawValue: valor) != nil
    }

    /// Formatos que el ejecutor acepta, con la firma real del archivo.
    public enum FormatoAudio: String, Sendable, Equatable {
        case wav, flac, mp3

        public var sufijo: String { rawValue }
        public var mime: String {
            switch self {
            case .wav: "audio/wav"
            case .flac: "audio/flac"
            case .mp3: "audio/mpeg"
            }
        }

        /// `nil` para Ogg, M4A y cualquier otro formato que el backend rechaza.
        public nonisolated static func detectar(_ datos: Data) -> FormatoAudio? {
            let cabecera = Data(datos.prefix(12))
            if cabecera.count >= 12,
               cabecera[0..<4] == Data("RIFF".utf8), cabecera[8..<12] == Data("WAVE".utf8) { return .wav }
            if cabecera.count >= 4, cabecera[0..<4] == Data("fLaC".utf8) { return .flac }
            if cabecera.count >= 3, cabecera[0..<3] == Data("ID3".utf8) { return .mp3 }
            if cabecera.count >= 2, cabecera[0] == 0xFF, (cabecera[1] & 0xE0) == 0xE0 { return .mp3 }
            return nil
        }

        public nonisolated static func desdeExtension(_ url: URL) -> FormatoAudio? {
            switch url.pathExtension.lowercased() {
            case "wav": .wav
            case "flac": .flac
            case "mp3": .mp3
            default: nil
            }
        }
    }

    public nonisolated static func motivoArchivo(_ url: URL, bytes: Int64, firma: FormatoAudio?,
                                                  limite: Int64,
                                                  locale: Locale = IdiomaApp.localeActiva) -> String? {
        guard let formato = FormatoAudio.desdeExtension(url) else {
            return TextosZona02e.t("core.voz.archivo.extension-no-admitida", locale: locale)
        }
        guard let firma else {
            return TextosZona02e.t("core.voz.archivo.firma-invalida", formato.rawValue.uppercased(), locale: locale)
        }
        guard firma == formato else {
            return TextosZona02e.t("core.voz.archivo.firma-extension-distintas", locale: locale)
        }
        guard bytes > 0 else { return TextosZona02e.t("core.voz.archivo.vacio", locale: locale) }
        let tope = min(max(0, limite), maxTamanoAudio)
        guard bytes <= tope else {
            return TextosZona02e.t(
                "core.voz.archivo.supera-limite", FormatoNumeros.bytes(Int(tope), locale: locale), locale: locale
            )
        }
        return nil
    }

    /// Texto de un archivo de transcripción: se lee para mostrarlo, nunca se
    /// escribe en el estado, los registros ni los nombres de archivo.
    public nonisolated static func textoTranscripcion(_ url: URL) -> String? {
        guard let datos = try? Data(contentsOf: url), datos.count < 4 * 1024 * 1024 else { return nil }
        if let objeto = try? JSONSerialization.jsonObject(with: datos) as? [String: Any],
           let texto = objeto["texto"] as? String {
            return String(texto.prefix(maxTexto))
        }
        return String((String(data: datos, encoding: .utf8) ?? "").prefix(maxTexto))
    }

    /// Un único lugar donde se construye la entrada: si la validación no pasa,
    /// no se devuelve nada y la vista no envía `generar`.
    public nonisolated static func entrada(plantilla: PlantillaVoz, modelo: RecursoVoz?,
                                           prompt: String, parametros: ParametrosVoz,
                                           archivos: [(rol: String, ruta: String)],
                                           textoReferencia: String?, instrucciones: String?,
                                           consentimiento: ConsentimientoVoz?, efimero: Bool = true) -> EntradaVozGenerar? {
        guard consentimientoValido(consentimiento?.rawValue, plantilla: plantilla) else { return nil }
        let promptFinal = plantilla.requierePrompt ? sanear(prompt) : ""
        if plantilla.requierePrompt && promptFinal.isEmpty { return nil }
        if textoReferencia != nil, !plantilla.requiereTextoReferencia { return nil }
        if plantilla.requiereTextoReferencia,
           sanear(textoReferencia ?? "").isEmpty { return nil }
        if let instrucciones, !instrucciones.isEmpty, !plantilla.admiteInstrucciones { return nil }
        let roles = Set(archivos.map(\.rol))
        guard roles == Set(plantilla.entradasRequeridas) else { return nil }
        var valores: [String: ValorReglaGenerar] = [:]
        for (clave, regla) in plantilla.parametros {
            guard let valor = parametros.valores[clave] else { continue }
            switch regla.tipo {
            case "real", "entero":
                guard let numero = valor.numero, let ajustado = ajustar(numero, regla) else { return nil }
                valores[clave] = .numero(ajustado)
            case "del_modelo":
                let lista = clave == "voz" ? voces(plantilla: plantilla, modelo: modelo)
                                           : idiomas(plantilla: plantilla, modelo: modelo)
                guard let texto = valor.texto, lista.contains(texto) else { return nil }
                valores[clave] = .texto(texto)
            case "lista":
                guard let texto = valor.texto, regla.valores.contains(texto) else { return nil }
                valores[clave] = .texto(texto)
            case "semilla":
                guard let numero = valor.numero, numero >= 0, numero < 9_007_199_254_740_992 else { return nil }
                valores[clave] = .numero(numero)
            default:
                continue
            }
        }
        let identidad: EntradaModeloVoz? = modelo.map {
            EntradaModeloVoz(id: $0.id, sha256: $0.sha256, revision: $0.revision)
        }
        return EntradaVozGenerar(
            modo: plantilla.modo, motorId: plantilla.motor,
            plantilla: EntradaPlantillaVoz(id: plantilla.id, version: plantilla.version),
            modelo: identidad, prompt: plantilla.requierePrompt ? promptFinal : nil,
            parametros: valores,
            entradas: archivos.map { EntradaArchivoVoz(rol: $0.rol, ruta: $0.ruta) },
            textoReferencia: plantilla.requiereTextoReferencia ? sanear(textoReferencia ?? "") : nil,
            instrucciones: plantilla.admiteInstrucciones ? sanear(instrucciones ?? "", limite: maxInstrucciones) : nil,
            consentimiento: plantilla.requiereConsentimiento ? consentimiento?.rawValue : nil,
            efimero: efimero
        )
    }
}

/// Parámetros editables de voz: solo claves que la plantilla declara.
public struct ParametrosVoz: Codable, Sendable, Equatable {
    public var valores: [String: ValorReglaGenerar]

    public init(valores: [String: ValorReglaGenerar] = [:]) { self.valores = valores }

    public func numero(_ clave: String) -> Double? { valores[clave]?.numero }
    public func texto(_ clave: String) -> String? { valores[clave]?.texto }
}

// MARK: - Subtipos de voz

/// Los cinco subtipos que exige, con su nombre visible.
public enum SubtipoVoz: String, Sendable, Equatable, CaseIterable, Identifiable {
    case tts
    case sttStream = "stt_stream"
    case tiempoReal = "realtime"
    case clonacion
    case conversion

    public var id: String { rawValue }

    public var titulo: String { titulo(locale: IdiomaApp.localeActiva) }

    public func titulo(locale: Locale) -> String {
        switch self {
        case .tts: TextosZona02e.t("core.voz.subtipo.texto-a-voz", locale: locale)
        case .sttStream: TextosZona02e.t("core.voz.subtipo.transcripcion-streaming", locale: locale)
        case .tiempoReal: TextosZona02e.t("core.voz.subtipo.tiempo-real", locale: locale)
        case .clonacion: TextosZona02e.t("core.voz.subtipo.clonacion", locale: locale)
        case .conversion: TextosZona02e.t("core.voz.subtipo.conversion", locale: locale)
        }
    }

    /// Modo del contrato `generar` que habilita cada subtipo.
    public var modoContrato: String {
        switch self {
        case .tts: "tts"
        case .sttStream: "stt"
        case .tiempoReal: "realtime"
        case .clonacion: "clonacion"
        case .conversion: "conversion"
        }
    }

    /// Los subtipos por lote se encolan en `trabajo`; el tiempo real usa su
    /// servicio.
    public var esPorLote: Bool { self != .tiempoReal }
}

/// Estado, acción y métrica de un subtipo. Todo sale del inventario y de las
/// medidas reales del trabajo; lo que falta se dice «sin dato».
public struct EstadoSubtipoVoz: Equatable, Sendable, Identifiable {
    public let subtipo: SubtipoVoz
    public let disponible: Bool
    public let motivo: String?
    public let accion: String
    public let metrica: String

    public var id: String { subtipo.rawValue }
}

extension PlanVoz {
    /// Resumen por subtipo: publicado por el backend, motor instalado, modelo
    /// presente y la métrica propia del último trabajo de ese mismo modo.
    public static func resumenSubtipos(
        _ r: RespuestaRecursosVoz,
        metricasPorModo: [String: MetricasVoz],
        locale: Locale = IdiomaApp.localeActiva
    ) -> [EstadoSubtipoVoz] {
        SubtipoVoz.allCases.map { subtipo in
            guard subtipo.esPorLote else {
                return EstadoSubtipoVoz(
                    subtipo: subtipo, disponible: true, motivo: nil,
                    accion: TextosZona02e.t("core.voz.accion.iniciar-panel", locale: locale),
                    metrica: TextosZona02e.t("core.voz.conversacion.sin-dato", locale: locale))
            }
            let plantillas = r.plantillas.filter { $0.tipo == "audio_voz" && $0.modo == subtipo.modoContrato }
            guard !plantillas.isEmpty else {
                return EstadoSubtipoVoz(
                    subtipo: subtipo, disponible: false,
                    motivo: TextosZona02e.t("core.voz.estado.sin-plantilla", locale: locale),
                    accion: TextosZona02e.t("core.voz.accion.sin-accion", locale: locale),
                    metrica: TextosZona02e.t("core.formato.sin-dato", locale: locale))
            }
            let conMotor = plantillas.contains { r.motores[$0.motor]?.instalado == true }
            guard conMotor else {
                return EstadoSubtipoVoz(
                    subtipo: subtipo, disponible: false,
                    motivo: TextosZona02e.t("core.voz.estado.motor-no-instalado", locale: locale),
                    accion: TextosZona02e.t("core.voz.accion.sin-accion", locale: locale),
                    metrica: TextosZona02e.t("core.formato.sin-dato", locale: locale))
            }
            let metrica = metricasPorModo[subtipo.modoContrato]
                .map { describirMetricaVoz($0, locale: locale) }
                ?? TextosZona02e.t("core.formato.sin-dato", locale: locale)
            return EstadoSubtipoVoz(subtipo: subtipo, disponible: true, motivo: nil,
                                    accion: TextosZona02e.t("core.voz.accion.preparar-generar", locale: locale),
                                    metrica: metrica)
        }
    }

    /// Texto de la métrica propia de un subtipo, con «sin dato» por campo.
    public static func describirMetricaVoz(
        _ m: MetricasVoz,
        locale: Locale = IdiomaApp.localeActiva
    ) -> String {
        var partes: [String] = []
        if let duracion = m.duracionAudioS {
            partes.append(TextosZona02e.t(
                "core.voz.metrica.audio",
                FormatoNumeros.segundos(duracion, decimales: 0...2, locale: locale),
                locale: locale
            ))
        }
        if let factor = m.factorTiempoReal {
            partes.append(TextosZona02e.t(
                "core.voz.metrica.factor-tiempo-real",
                FormatoNumeros.decimal(factor, fraccion: 0...1, locale: locale),
                locale: locale
            ))
        }
        if let hz = m.muestreoHz {
            partes.append(TextosZona02e.t(
                "core.voz.metrica.frecuencia-khz", FormatoNumeros.entero(hz / 1000, locale: locale), locale: locale
            ))
        }
        return partes.isEmpty
            ? TextosZona02e.t("core.formato.sin-dato", locale: locale)
            : partes.joined(separator: " · ")
    }
}

/// Métrica propia de la conversación en tiempo real. Se calcula solo con marcas
/// de tiempo reales; sin muestras no hay cifra.
public enum MetricasConversacionVoz {
    /// Media y peor latencia de ida y vuelta, en milisegundos.
    public static func resumen(latenciasMs: [Double]) -> (media: Double, peor: Double, muestras: Int)? {
        let validas = latenciasMs.filter { $0.isFinite && $0 >= 0 }
        guard !validas.isEmpty else { return nil }
        let media = validas.reduce(0, +) / Double(validas.count)
        return ((media * 10).rounded() / 10, validas.max() ?? 0, validas.count)
    }

    public static func texto(
        latenciasMs: [Double],
        locale: Locale = IdiomaApp.localeActiva
    ) -> String {
        guard let resumen = resumen(latenciasMs: latenciasMs) else {
            return TextosZona02e.t("core.voz.conversacion.sin-dato", locale: locale)
        }
        let claveRecuento = resumen.muestras == 1
            ? "core.voz.conversacion.recuento-uno"
            : "core.voz.conversacion.recuento-varios"
        let recuento = TextosZona02e.t(
            claveRecuento, FormatoNumeros.entero(resumen.muestras, locale: locale), locale: locale
        )
        return TextosZona02e.t(
            "core.voz.conversacion.resumen",
            FormatoNumeros.decimal(resumen.media, fraccion: 0...1, locale: locale),
            FormatoNumeros.decimal(resumen.peor, fraccion: 0...0, locale: locale),
            recuento,
            locale: locale
        )
    }
}

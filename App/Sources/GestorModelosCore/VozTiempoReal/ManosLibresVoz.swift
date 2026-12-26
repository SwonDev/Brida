//
//  ManosLibresVoz.swift · lógica pura de voz manos libres
//
//  Todo lo que decide esta capa se prueba sin micrófono, sin red y sin motor:
//  activación opcional por palabra, interrupción con histerésis, estado
//  accesible, construcción de la entrada TTS y los seams del sintetizador y
//  del reproductor. Ningún texto del usuario se escribe en registros.
//

import Foundation
import Synchronization

/// Palabra de activación. Desactivada por defecto: el micrófono sigue siendo
/// una decisión explícita de la persona y la voz no reacciona a cualquier frase.
public struct PalabraActivacionVoz: Sendable, Equatable {
    public var habilitada: Bool
    public var palabra: String

    public init(habilitada: Bool = false, palabra: String = "") {
        self.habilitada = habilitada
        self.palabra = palabra
    }

    public var activa: Bool { habilitada && !Self.normalizar(palabra).isEmpty }

    /// Compara sin tildes, sin mayúsculas y solo con palabra entera, para que
    /// «brida» no dispare con «bridesa» ni con «abrida».
    public func contienePalabra(en texto: String) -> Bool {
        guard activa else { return true }
        let fuente = Self.normalizar(texto)
        let clave = Self.normalizar(palabra)
        return fuente.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .contains { $0 == Substring(clave) }
    }

    /// Quita solo la primera aparición de la palabra y la puntuación que la
    /// acompaña. La frase resultante es lo que se sintetiza.
    public func retirar(de texto: String) -> String {
        guard activa, let rango = Self.rango(palabra, en: texto) else {
            return texto.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var resultado = texto
        resultado.removeSubrange(rango)
        return resultado.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ",:;·-"))
    }

    private static func normalizar(_ texto: String) -> String {
        let descompuesto = texto.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        return descompuesto.lowercased()
    }

    private static func rango(_ palabra: String, en texto: String) -> Range<String.Index>? {
        guard let encontrado = texto.range(of: palabra, options: [.caseInsensitive, .diacriticInsensitive])
        else { return nil }
        // Exige palabra entera: «brida» no debe disparar con «bridesa».
        if let anterior = texto.index(encontrado.lowerBound, offsetBy: -1, limitedBy: texto.startIndex),
           texto[anterior].isLetter || texto[anterior].isNumber { return nil }
        let finPalabra = encontrado.upperBound
        if finPalabra < texto.endIndex,
           texto[finPalabra].isLetter || texto[finPalabra].isNumber { return nil }
        var fin = finPalabra
        while fin < texto.endIndex, ",:;·- ".contains(texto[fin]) {
            fin = texto.index(after: fin)
        }
        return encontrado.lowerBound..<fin
    }
}

/// Decide cuándo la voz de la persona corta la respuesta en curso. Dos
/// subbloques seguidos por encima del umbral evitan cortar por un ruido
/// aislado; la histéresis evita oscilar alrededor del límite.
///
/// Mientras suena la respuesta el umbral es adaptativo, nunca anulado: el
/// procesado de voz del sistema ya resta el eco en la entrada, y lo que quede
/// (el residuo) se estima con una media móvil de los subbloques que no
/// superan el umbral. El umbral efectivo es `max(umbral, residuo × margen)`,
/// con un techo para que una voz normal siempre pueda cortar.
public struct DetectorBargeIn: Sendable {
    public let umbral: Float
    public let liberacion: Float
    public let confirmaciones: Int
    /// Cuántas veces el residuo de eco puede quedar por debajo del umbral.
    public let margenEco: Float
    /// Límite superior del umbral adaptativo: una voz a este nivel corta siempre.
    public let techo: Float
    /// Subbloques del arranque de cada reproducción que solo aprenden el residuo.
    public let bloquesAprendizaje: Int
    private let alfaEco: Float = 0.2
    private var seguidas = 0
    private var reproduciaAntes = false
    private var aprendidos = 0
    public private(set) var residuoEco: Float = 0

    public init(umbral: Float = 0.25, liberacion: Float = 0.12, confirmaciones: Int = 2,
                margenEco: Float = 2.5, techo: Float = 0.7, bloquesAprendizaje: Int = 3) {
        self.umbral = umbral
        self.liberacion = liberacion
        self.confirmaciones = max(1, confirmaciones)
        self.margenEco = margenEco
        self.techo = max(umbral, techo)
        self.bloquesAprendizaje = max(0, bloquesAprendizaje)
    }

    /// Umbral con el que se decide ahora. Sin reproducción es el fijo.
    public func umbralEfectivo(reproduciendo: Bool) -> Float {
        guard reproduciendo else { return umbral }
        return min(techo, max(umbral, residuoEco * margenEco))
    }

    public mutating func evaluar(nivel: Float, reproduciendo: Bool = false) -> Bool {
        if reproduciendo != reproduciaAntes {
            // Cada reproducción aprende su propio residuo: no se arrastra el
            // eco de otra frase ni de otro altavoz.
            reproduciaAntes = reproduciendo
            residuoEco = 0
            aprendidos = 0
            seguidas = 0
        }
        if reproduciendo, aprendidos < bloquesAprendizaje {
            residuoEco = aprendidos == 0 ? nivel : residuoEco + (nivel - residuoEco) * 0.5
            aprendidos += 1
            return false
        }
        let efectivo = umbralEfectivo(reproduciendo: reproduciendo)
        let liberacionEfectiva = liberacion * (efectivo / umbral)
        if reproduciendo, nivel < efectivo {
            // Solo lo que no parece voz alimenta la estimación del residuo.
            residuoEco += (nivel - residuoEco) * alfaEco
        }
        // Histéresis: por debajo de la liberación se rearma; entre liberación
        // y umbral se conserva el estado.
        if nivel < liberacionEfectiva {
            seguidas = 0
            return false
        }
        guard nivel >= efectivo else { return false }
        seguidas = min(seguidas + 1, confirmaciones)
        return seguidas >= confirmaciones
    }

    public mutating func reiniciar() {
        seguidas = 0
        reproduciaAntes = false
        residuoEco = 0
        aprendidos = 0
    }
}

/// Configuración de la cadena de entrada. El tap pide el mínimo que admite
/// `AVAudioNode` (100 ms, a la frecuencia real del nodo de entrada) y el
/// detector trabaja por subbloques de 10 ms dentro de cada buffer, así que la
/// decisión no espera a que acabe la frase.
public struct AjustesCapturaVoz: Sendable, Equatable {
    /// Duración pedida al tap. `AVAudioNode.h` admite de 100 a 400 ms.
    public let duracionTapS: Double
    /// Duración de cada subbloque que evalúa el detector.
    public let subbloqueS: Double
    public let voiceProcessing: Bool

    public init(duracionTapS: Double, subbloqueS: Double, voiceProcessing: Bool) {
        self.duracionTapS = min(0.4, max(0.1, duracionTapS))
        self.subbloqueS = max(0.002, min(subbloqueS, self.duracionTapS))
        self.voiceProcessing = voiceProcessing
    }

    public static let manosLibres = AjustesCapturaVoz(duracionTapS: 0.1, subbloqueS: 0.01, voiceProcessing: true)
    public static let conversacion = AjustesCapturaVoz(duracionTapS: 0.1, subbloqueS: 0.01, voiceProcessing: true)
    public static let dictado = AjustesCapturaVoz(duracionTapS: 0.1, subbloqueS: 0.01, voiceProcessing: false)

    /// Fotogramas que se piden al tap a la frecuencia real del nodo.
    public func fotogramasTap(frecuencia: Double) -> Int {
        Int((frecuencia * duracionTapS).rounded(.up))
    }

    public func fotogramasSubbloque(frecuencia: Double) -> Int {
        max(1, Int((frecuencia * subbloqueS).rounded()))
    }
}

/// Niveles RMS (0…1, con la misma ganancia ×3 del indicador) de cada
/// subbloque de un buffer. El último subbloque puede ser más corto.
public enum SubbloquesVoz {
    public static func niveles(_ muestras: UnsafeBufferPointer<Float>, tamano: Int) -> [Float] {
        guard tamano > 0, !muestras.isEmpty else { return [] }
        var resultado: [Float] = []
        resultado.reserveCapacity(muestras.count / tamano + 1)
        var inicio = 0
        while inicio < muestras.count {
            let fin = min(muestras.count, inicio + tamano)
            var suma: Float = 0
            for i in inicio..<fin {
                let valor = max(-1, min(1, muestras[i]))
                suma += valor * valor
            }
            resultado.append(min(1, (suma / Float(fin - inicio)).squareRoot() * 3))
            inicio = fin
        }
        return resultado
    }

    public static func niveles(_ muestras: [Float], tamano: Int) -> [Float] {
        muestras.withUnsafeBufferPointer { niveles($0, tamano: tamano) }
    }
}

/// Peor caso del corte, del inicio de la voz al silencio en la salida, con
/// los valores que publica el motor de audio en ejecución.
public struct CorteMaximoTeorico: Sendable, Equatable, Codable {
    public let latenciaEntradaS: Double
    public let periodoTapS: Double
    public let subbloqueS: Double
    public let confirmaciones: Int
    public let periodoRenderS: Double
    public let latenciaSalidaS: Double

    public init(latenciaEntradaS: Double, periodoTapS: Double, subbloqueS: Double, confirmaciones: Int,
                periodoRenderS: Double, latenciaSalidaS: Double) {
        self.latenciaEntradaS = latenciaEntradaS
        self.periodoTapS = periodoTapS
        self.subbloqueS = subbloqueS
        self.confirmaciones = confirmaciones
        self.periodoRenderS = periodoRenderS
        self.latenciaSalidaS = latenciaSalidaS
    }

    /// La voz puede empezar a mitad de un subbloque (uno más para confirmar);
    /// el último subbloque de la confirmación llega al acabar su buffer del
    /// tap (un periodo entero en el peor caso); la orden de silencio se ve en
    /// el siguiente ciclo de render y aún tiene que salir por el altavoz.
    public var totalMs: Double {
        (latenciaEntradaS + Double(confirmaciones + 1) * subbloqueS + periodoTapS
            + periodoRenderS + latenciaSalidaS) * 1000
    }
}

/// Marca el cierre del turno de la persona: el final del último subbloque con
/// voz antes de que llegue la respuesta. Mientras suena la respuesta no se
/// actualiza, porque lo que entra entonces es residuo o una interrupción.
public struct CierreTurnoVoz: Sendable {
    public let umbralVoz: Float
    public private(set) var ultimaVozNs: UInt64?

    public init(umbralVoz: Float = 0.12) { self.umbralVoz = umbralVoz }

    public mutating func registrar(nivel: Float, finNs: UInt64, reproduciendo: Bool) {
        guard !reproduciendo, nivel >= umbralVoz else { return }
        ultimaVozNs = finNs
    }

    /// `true` una sola vez, cuando tras la última voz pasa el silencio pedido.
    public mutating func cerrar(ahoraNs: UInt64, silencioNs: UInt64) -> Bool {
        guard let ultimaVozNs, ahoraNs >= ultimaVozNs, ahoraNs - ultimaVozNs >= silencioNs else { return false }
        reiniciar()
        return true
    }

    public mutating func reiniciar() { ultimaVozNs = nil }
}

/// Respuestas de Haru que llegan mientras otra todavía suena. Se dicen en
/// orden, nunca se descartan en silencio; una interrupción de la persona las
/// vacía y lo dice.
public struct ColaRespuestasVoz: Sendable, Equatable {
    public struct Respuesta: Sendable, Equatable {
        public let texto: String
        public let cierreTurnoNs: UInt64
    }

    public private(set) var pendientes: [Respuesta] = []
    public let capacidad: Int

    public init(capacidad: Int = 8) { self.capacidad = max(1, capacidad) }

    /// Devuelve `false` si la cola está llena: quien llama tiene que avisar.
    @discardableResult
    public mutating func encolar(_ texto: String, cierreTurnoNs: UInt64) -> Bool {
        guard pendientes.count < capacidad else { return false }
        pendientes.append(Respuesta(texto: texto, cierreTurnoNs: cierreTurnoNs))
        return true
    }

    public mutating func siguiente() -> Respuesta? {
        pendientes.isEmpty ? nil : pendientes.removeFirst()
    }

    /// Vacía la cola y devuelve cuántas respuestas se descartaron.
    public mutating func vaciar() -> Int {
        defer { pendientes.removeAll() }
        return pendientes.count
    }
}

/// Decide el corte en el hilo del tap. El reproductor registra aquí una
/// parada que solo cambia un atómico (la reproducción calla en el siguiente
/// ciclo de render); `evaluar` la invoca en cuanto se confirma la voz y
/// guarda el instante de la detección para medir el corte real.
public final class ControladorBargeIn: Sendable {
    private struct Estado {
        var detector: DetectorBargeIn
        var parar: (@Sendable () -> Void)?
        var deteccionNs: UInt64?
        var detecciones = 0
        var activo = true
    }

    private let estado: Mutex<Estado>
    public let confirmaciones: Int

    public init(umbral: Float = 0.25, liberacion: Float = 0.12, confirmaciones: Int = 2,
                margenEco: Float = 2.5, techo: Float = 0.7, bloquesAprendizaje: Int = 3) {
        self.estado = Mutex(Estado(detector: DetectorBargeIn(
            umbral: umbral, liberacion: liberacion, confirmaciones: confirmaciones,
            margenEco: margenEco, techo: techo, bloquesAprendizaje: bloquesAprendizaje)))
        self.confirmaciones = max(1, confirmaciones)
    }

    /// El reproductor registra la parada al empezar a sonar y la retira al
    /// acabar. Su presencia es la señal de «está sonando la respuesta».
    public func registrarParada(_ accion: @escaping @Sendable () -> Void) {
        estado.withLock { $0.parar = accion }
    }

    public func retirarParada() {
        estado.withLock { $0.parar = nil }
    }

    public func configurar(activo: Bool) {
        estado.withLock { $0.activo = activo }
    }

    public var reproduciendo: Bool { estado.withLock { $0.parar != nil } }

    /// Umbral con el que se está decidiendo ahora (fijo o adaptativo).
    public var umbralActual: Float {
        estado.withLock { $0.detector.umbralEfectivo(reproduciendo: $0.parar != nil) }
    }

    /// Único punto de decisión, en el hilo del tap. Solo corta mientras suena
    /// la respuesta: es lo que significa interrumpir. `instanteNs` es el final
    /// del subbloque en el reloj del host. Devuelve `true` si cortó.
    @discardableResult
    public func evaluar(nivel: Float, instanteNs: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Bool {
        let parar: (@Sendable () -> Void)? = estado.withLock { actual in
            guard actual.activo else { return nil }
            let sonando = actual.parar != nil
            guard actual.detector.evaluar(nivel: nivel, reproduciendo: sonando), let parar = actual.parar
            else { return nil }
            actual.deteccionNs = instanteNs
            actual.detecciones += 1
            actual.parar = nil
            actual.detector.reiniciar()
            return parar
        }
        guard let parar else { return false }
        // Fuera del candado: la parada solo cambia un atómico del reproductor.
        parar()
        return true
    }

    public func reiniciar() {
        estado.withLock {
            $0.detector.reiniciar()
            $0.deteccionNs = nil
        }
    }

    public func reiniciarSesion() {
        estado.withLock {
            $0.detector.reiniciar()
            $0.deteccionNs = nil
            $0.detecciones = 0
        }
    }

    /// Instante de la última detección, para medir el corte con el instante
    /// en que la salida quedó en silencio. Se consume al leerlo.
    public func tomarDeteccion() -> UInt64? {
        estado.withLock { actual in
            defer { actual.deteccionNs = nil }
            return actual.deteccionNs
        }
    }

    public var detecciones: Int { estado.withLock { $0.detecciones } }
}

/// Audio de una frase ya sintetizada, en memoria. Ni el reproductor ni el
/// almacén vuelven a tocar disco con él.
public struct AudioRespuestaVoz: Sendable, Equatable {
    public let muestras: [Float]
    public let frecuencia: Double

    public init(muestras: [Float], frecuencia: Double) {
        self.muestras = muestras
        self.frecuencia = frecuencia
    }

    public var duracionS: Double { frecuencia > 0 ? Double(muestras.count) / frecuencia : 0 }

    /// Nivel RMS (0…1, ganancia ×3) para el indicador de salida.
    public var nivel: Float { SubbloquesVoz.niveles(muestras, tamano: max(1, muestras.count)).first ?? 0 }
}

/// Mediciones de latencia de la respuesta hablada: una por respuesta, desde
/// el cierre del turno de la persona hasta el primer audio.
public struct MetricasRespuestaHablada: Sendable, Equatable {
    public private(set) var primerAudioMs: [Double] = []
    public private(set) var corteMs: [Double] = []

    public init() {}

    /// Solo para capturas: siembra cifras YA medidas (del JSON de evidencias
    /// que lee el script de captura), nunca valores inventados.
    public init(primerAudioMs: [Double], corteMs: [Double]) {
        self.primerAudioMs = primerAudioMs.filter { $0.isFinite && $0 >= 0 }
        self.corteMs = corteMs.filter { $0.isFinite && $0 >= 0 }
    }

    /// `voz-tiempo-real-medida-a<ms>-n<respuestas>-c<ms>` → cifras medidas.
    public static func desdeEscenario(_ escenario: String) -> MetricasRespuestaHablada? {
        let prefijo = "voz-tiempo-real-medida-"
        guard escenario.hasPrefix(prefijo) else { return nil }
        var audio: Double?, cuenta = 1, corte: Double?
        for parte in escenario.dropFirst(prefijo.count).split(separator: "-") {
            guard let letra = parte.first, let valor = Double(parte.dropFirst()) else { return nil }
            switch letra {
            case "a": audio = valor
            case "n": cuenta = max(1, min(100, Int(valor)))
            case "c": corte = valor
            default: return nil
            }
        }
        guard let audio else { return nil }
        return MetricasRespuestaHablada(primerAudioMs: Array(repeating: audio, count: cuenta),
                                        corteMs: corte.map { [$0] } ?? [])
    }

    public mutating func registrarPrimerAudio(desde cierreNs: UInt64, hasta ahoraNs: UInt64) {
        guard ahoraNs >= cierreNs else { return }
        primerAudioMs.append(Double(ahoraNs - cierreNs) / 1_000_000)
    }

    public mutating func registrarCorte(_ ms: Double) {
        guard ms.isFinite, ms >= 0 else { return }
        corteMs.append(ms)
    }

    public mutating func reiniciar() {
        primerAudioMs.removeAll()
        corteMs.removeAll()
    }

    public var texto: String {
        let audio: String
        if let ultimo = primerAudioMs.last {
            let n = primerAudioMs.count
            audio = TextosZona02e.t("core.manos-libres-voz.primer-audio-ms", FormatoNumeros.decimal(ultimo, fraccion: 0...0))
                + (n > 1 ? TextosZona02e.t("core.manos-libres-voz.ultima", FormatoNumeros.entero(n)) : "")
        } else {
            audio = TextosZona02e.t("core.manos-libres-voz.primer-audio-sin-dato")
        }
        guard let corte = corteMs.last else { return TextosZona02e.t("core.manos-libres-voz.interrupcion-sin-dato", audio) }
        return TextosZona02e.t("core.manos-libres-voz.interrupcion-ms", FormatoNumeros.decimal(corte, fraccion: 0...0), audio)
    }
}

/// Trocea la respuesta en frases para sintetizar y reproducir la primera
/// mientras se generan las siguientes. Nunca altera la puntuación ni deja
/// trozos vacíos; las frases muy largas se cortan en coma para empezar a hablar
/// antes.
public enum SegmentadorRespuestaVoz {
    public static func frases(_ texto: String) -> [String] {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return [] }
        var resultado: [String] = []
        var actual = ""
        for caracter in limpio {
            actual.append(caracter)
            if ".!?\n".contains(caracter) || (caracter == "," && actual.count >= 100) {
                añadir(actual, a: &resultado)
                actual = ""
            }
        }
        añadir(actual, a: &resultado)
        return resultado
    }

    private static func añadir(_ candidato: String, a resultado: inout [String]) {
        let trozo = candidato.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trozo.isEmpty { resultado.append(trozo) }
    }
}

/// Estado del indicador accesible. La fase y los niveles se dicen con palabras;
/// el color y el dibujo solo acompañan, nunca son la única señal.
public struct IndicadorAccesibleVoz: Sendable, Equatable {
    public let etiqueta: String
    public let valor: String

    public init(fase: String, nivelEntrada: Float, nivelSalida: Float,
                bargeIn: Bool, palabraActivacion: Bool, interrumpida: Bool = false) {
        let nombreFase = Self.nombre(fase)
        etiqueta = TextosZona02e.t("core.manos-libres-voz.voz-manos-libres", nombreFase) +
            (interrumpida ? TextosZona02e.t("core.manos-libres-voz.respuesta-interrumpida") : "") +
            (palabraActivacion ? TextosZona02e.t("core.manos-libres-voz.palabra-activacion-activa") : "")
        let entrada = Self.porcentaje(nivelEntrada)
        let salida = Self.porcentaje(nivelSalida)
        valor = TextosZona02e.t("core.manos-libres-voz.microfono-por-ciento-respuesta-por-ciento", entrada, salida) +
            (bargeIn ? TextosZona02e.t("core.manos-libres-voz.interrumpir-con-voz-o-escape") : "")
    }

    private static func nombre(_ fase: String) -> String {
        switch fase {
        case "parado": TextosZona02e.t("barra.motor.estado.parado")
        case "iniciando": TextosZona02e.t("core.manos-libres-voz.preparando-servicio-local")
        case "escuchando": TextosZona02e.t("core.manos-libres-voz.escuchando")
        case "procesando": TextosZona02e.t("core.manos-libres-voz.procesando")
        case "hablando": TextosZona02e.t("core.manos-libres-voz.hablando")
        case "aplazado": TextosZona02e.t("core.manos-libres-voz.aplazado-por-memoria")
        case "error": TextosZona02e.t("core.aceleracion-apple-silicon-contratos.error")
        default: fase
        }
    }

    private static func porcentaje(_ nivel: Float) -> Int {
        Int((min(1, max(0, nivel)) * 100).rounded())
    }
}

public enum ErrorRespuestaHablada: Error, Sendable, Equatable {
    case textoVacio
    case sinPlantilla
    case sinTrabajo
    case sinSalida
    case fueraDeRuta
    case cancelado
    case decodificacion
    case sinHuella
    /// No hay una confirmación firmada para `generar.descartar`; el trabajo
    /// queda pendiente de purga y el fallo se registra.
    case sinAutorizacionDescarte
}

/// Convierte el texto de la respuesta en un trabajo TTS efímero usando solo
/// plantillas y modelos que el backend publica e informa como instalados.
public enum PlanRespuestaHablada {
    public static func plantillaTTS(_ recursos: RespuestaRecursosVoz) -> PlantillaVoz? {
        let publicadas = recursos.plantillas.filter { plantilla in
            plantilla.tipo == "audio_voz"
                && plantilla.modo == "tts"
                && recursos.motores[plantilla.motor]?.instalado == true
                && !PlanVoz.modelos(recursos, plantilla: plantilla).isEmpty
        }
        // Kokoro es la reserva: solo habla si no hay otra voz instalada.
        return publicadas.first { $0.id.localizedCaseInsensitiveContains("qwen3tts") }
            ?? publicadas.first { !$0.id.localizedCaseInsensitiveContains("kokoro") }
            ?? publicadas.first
    }

    public static func entrada(_ recursos: RespuestaRecursosVoz, texto: String) throws -> EntradaVozGenerar {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { throw ErrorRespuestaHablada.textoVacio }
        guard let plantilla = plantillaTTS(recursos),
              let modelo = PlanVoz.modelos(recursos, plantilla: plantilla).first else {
            throw ErrorRespuestaHablada.sinPlantilla
        }
        var parametros = ParametrosVoz()
        for (clave, regla) in plantilla.parametros {
            if let valor = regla.defecto { parametros.valores[clave] = valor }
        }
        guard let entrada = PlanVoz.entrada(
            plantilla: plantilla, modelo: modelo,
            prompt: String(limpio.prefix(PlanVoz.maxTexto)), parametros: parametros,
            archivos: [], textoReferencia: nil, instrucciones: nil,
            consentimiento: nil, efimero: true
        ) else { throw ErrorRespuestaHablada.sinPlantilla }
        return entrada
    }
}

/// Seam del sintetizador: devuelve el audio de una frase en memoria. La
/// prueba entrega muestras sintéticas; la app usa el TTS local ya integrado.
/// El texto nunca se registra ni viaja fuera de loopback.
public protocol SintetizadorRespuestaVoz: Sendable {
    var modelo: String { get }
    func sintetizar(texto: String) async throws -> AudioRespuestaVoz
    /// Cancela lo que esté en vuelo. Un trabajo cancelado sigue rastreado
    /// hasta que se descarta.
    func cancelar() async
    /// Reintenta los descartes que fallaron. Se llama al parar y al iniciar.
    func purgar() async
}

extension SintetizadorRespuestaVoz {
    public func purgar() async {}
}

/// Seam del reproductor: `detener()` corta el audio en curso de inmediato.
/// El reproductor real registra su parada en el `ControladorBargeIn` mientras
/// suena, para que el hilo del tap pueda silenciarlo sin pasar por el actor.
@MainActor
public protocol ReproductorRespuestaVoz: AnyObject {
    var hablando: Bool { get }
    /// `alTerminar` se llama cuando el audio acaba o se corta, para devolver
    /// la fase a «escuchando» sin temporizadores ni sondeos del almacén.
    func reproducir(audio: AudioRespuestaVoz, alTerminar: @escaping @MainActor () -> Void) async
    func detener()
    /// Instante (reloj del host, ns) del primer ciclo de render en silencio
    /// tras el último corte, más la latencia de salida. `nil` si no se sabe.
    func instanteSilencioNs() async -> UInt64?
}

/// WAV en memoria (PCM16, PCM32 o float32, también WAVE_FORMAT_EXTENSIBLE):
/// canal 0 en float. El audio del TTS caliente nunca pasa por disco.
public enum DecodificadorWAVVoz {
    public static func audio(_ datos: Data) throws -> AudioRespuestaVoz {
        let bytes = [UInt8](datos)
        func u16(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        guard bytes.count >= 12, bytes[0..<4] == [0x52, 0x49, 0x46, 0x46], bytes[8..<12] == [0x57, 0x41, 0x56, 0x45]
        else { throw ErrorRespuestaHablada.decodificacion }
        var i = 12
        var formato = 0, canales = 0, frecuencia = 0, bits = 0
        var datosInicio = -1, datosLongitud = 0
        while i + 8 <= bytes.count {
            let id = String(decoding: bytes[i..<i + 4], as: UTF8.self)
            let tamano = u32(i + 4)
            let cuerpo = i + 8
            if id == "fmt ", cuerpo + 16 <= bytes.count {
                formato = u16(cuerpo); canales = u16(cuerpo + 2); frecuencia = u32(cuerpo + 4); bits = u16(cuerpo + 14)
                if formato == 0xFFFE, tamano >= 26, cuerpo + 26 <= bytes.count { formato = u16(cuerpo + 24) }
            } else if id == "data" {
                datosInicio = cuerpo
                // En streaming el tamaño puede venir a 0 o a 0xFFFFFFFF: se usa lo que hay.
                datosLongitud = (tamano == 0 || cuerpo + tamano > bytes.count) ? bytes.count - cuerpo : tamano
                break
            }
            i = cuerpo + tamano + (tamano & 1)
        }
        guard datosInicio >= 0, canales > 0, frecuencia > 0, [1, 3].contains(formato) else {
            throw ErrorRespuestaHablada.decodificacion
        }
        let ancho = bits / 8
        guard [2, 4].contains(ancho), !(formato == 3 && ancho != 4) else { throw ErrorRespuestaHablada.decodificacion }
        let paso = ancho * canales
        let cuenta = datosLongitud / paso
        var muestras = [Float](repeating: 0, count: cuenta)
        for n in 0..<cuenta {
            let o = datosInicio + n * paso
            switch (formato, ancho) {
            case (1, 2): muestras[n] = Float(Int16(bitPattern: UInt16(u16(o)))) / 32768
            case (1, 4): muestras[n] = Float(Int32(bitPattern: UInt32(u32(o)))) / 2_147_483_648
            default: muestras[n] = Float(bitPattern: UInt32(u32(o)))
            }
        }
        return AudioRespuestaVoz(muestras: muestras, frecuencia: Double(frecuencia))
    }
}

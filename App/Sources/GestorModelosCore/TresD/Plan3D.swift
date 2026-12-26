//
//  Plan3D.swift — lógica pura del Estudio 3D
//
//  Los controles salen de `plantillas[]`: sin prompt, sin LoRA y sin modelos
//  elegibles, porque el 3D de Brida es imagen a splat (IDOL) o imagen a malla
//  texturizada (TRELLIS.2-4B) con pesos fijos por motor.
//

import Foundation

public struct Parametros3D: Codable, Sendable, Equatable {
    public var valores: [String: ValorReglaGenerar]
    public init(valores: [String: ValorReglaGenerar] = [:]) { self.valores = valores }
    public func texto(_ clave: String) -> String? { valores[clave]?.texto }
    public func numero(_ clave: String) -> Double? { valores[clave]?.numero }
}

public struct Preajuste3D: Sendable, Equatable, Identifiable {
    public let id: String
    public let pasos: Int
    public let gaussianos: Int
    let aliasAnterior: String
    private let claveTitulo: String
    private let claveDetalle: String

    init(id: String, aliasAnterior: String, claveTitulo: String, pasos: Int,
         gaussianos: Int, claveDetalle: String) {
        self.id = id
        self.aliasAnterior = aliasAnterior
        self.claveTitulo = claveTitulo
        self.pasos = pasos
        self.gaussianos = gaussianos
        self.claveDetalle = claveDetalle
    }

    public var titulo: String { titulo(locale: IdiomaApp.localeActiva) }
    public var detalle: String { detalle(locale: IdiomaApp.localeActiva) }

    public func titulo(locale: Locale) -> String {
        TextosZona02e.t(claveTitulo, locale: locale)
    }

    public func detalle(locale: Locale) -> String {
        TextosZona02e.t(claveDetalle, locale: locale)
    }
}

public nonisolated enum Plan3D {
    public static let idPreajustePersonalizado = "personalizado"

    public static let preajustes: [Preajuste3D] = [
        Preajuste3D(id: "predeterminado", aliasAnterior: "Predeterminado",
                    claveTitulo: "core.tresd.preajuste.predeterminado", pasos: 50,
                    gaussianos: 262_144, claveDetalle: "core.tresd.preajuste.predeterminado-detalle"),
        Preajuste3D(id: "rapido", aliasAnterior: "Rápido",
                    claveTitulo: "core.tresd.preajuste.rapido", pasos: 10,
                    gaussianos: 65_536, claveDetalle: "core.tresd.preajuste.rapido-detalle"),
    ]

    /// Reconoce identificadores nuevos y nombres españoles guardados por versiones anteriores.
    public nonisolated static func identificadorPreajuste(_ valor: String) -> String? {
        preajustes.first {
            $0.id == valor || $0.aliasAnterior.caseInsensitiveCompare(valor) == .orderedSame
        }?.id
    }

    /// La malla va delante: es lo que admiten los editores y los motores de juego.
    public nonisolated static func plantillas(_ r: RespuestaRecursos3D) -> [Plantilla3D] {
        r.plantillas.filter { $0.tipo == "3d" && ($0.modo == "img2splat" || $0.modo == "img2mesh") }
            .sorted { ($0.modo == "img2mesh" ? 0 : 1, $0.id) < ($1.modo == "img2mesh" ? 0 : 1, $1.id) }
    }

    /// Con qué se empieza: la primera que ya tiene su motor o, si no hay ninguna, la primera.
    public nonisolated static func dePartida(_ r: RespuestaRecursos3D) -> Plantilla3D? {
        let todas = plantillas(r)
        return todas.first { r.motores[$0.motor]?.instalado == true } ?? todas.first
    }

    public nonisolated static func inicial(_ plantilla: Plantilla3D) -> Parametros3D {
        var valores: [String: ValorReglaGenerar] = [:]
        for (clave, regla) in plantilla.parametros {
            if regla.tipo == "semilla" { continue }
            if let defecto = regla.defecto { valores[clave] = defecto }
            else if let min = regla.min { valores[clave] = .numero(min) }
            else if let primero = regla.valores.first { valores[clave] = .texto(primero) }
        }
        return Parametros3D(valores: valores)
    }

    public nonisolated static func aplicar(_ preajuste: Preajuste3D,
                                           a parametros: inout Parametros3D,
                                           plantilla: Plantilla3D) {
        if let regla = plantilla.parametros["pasos"] {
            parametros.valores["pasos"] = .numero(Double(min(max(preajuste.pasos, Int(regla.min ?? 1)),
                                                             Int(regla.max ?? 100))))
        }
        if let regla = plantilla.parametros["gaussianos"] {
            let multiplo = max(1, regla.multiplo ?? 1)
            let gaussianos = min(max(preajuste.gaussianos, Int(regla.min ?? 32_768)),
                                 Int(regla.max ?? 1_048_576))
            parametros.valores["gaussianos"] = .numero(Double(gaussianos - gaussianos % multiplo))
        }
    }

    public nonisolated static func entero(_ valor: Double, regla: ReglaParametro3D?) -> Int? {
        guard let regla, valor.isFinite else { return nil }
        let multiplo = max(1, regla.multiplo ?? 1)
        var v = Int(valor.rounded())
        v -= v % multiplo
        if let min = regla.min { v = max(v, Int(min.rounded(.up))) }
        if let max = regla.max { v = min(v, Int(max.rounded(.down))) }
        v -= v % multiplo
        return v
    }

    public nonisolated static func real(_ valor: Double, regla: ReglaParametro3D?) -> Double? {
        guard let regla, valor.isFinite else { return nil }
        let limitado = min(max(valor, regla.min ?? 0), regla.max ?? Double(valor))
        return (limitado * 100).rounded() / 100
    }

    public enum FormatoImagen: String, Sendable, Equatable {
        case png, jpeg, webp

        public nonisolated static func detectar(_ datos: Data) -> FormatoImagen? {
            let c = Data(datos.prefix(12))
            if c.count >= 8, c[0..<8] == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .png }
            if c.count >= 3, c[0] == 0xFF, c[1] == 0xD8, c[2] == 0xFF { return .jpeg }
            if c.count >= 12, c[0..<4] == Data("RIFF".utf8), c[8..<12] == Data("WEBP".utf8) { return .webp }
            return nil
        }

        public nonisolated static func desdeExtension(_ url: URL) -> FormatoImagen? {
            switch url.pathExtension.lowercased() {
            case "png": .png
            case "jpg", "jpeg": .jpeg
            case "webp": .webp
            default: nil
            }
        }
    }

    public nonisolated static func motivoImagen(_ url: URL, bytes: Int64, firma: FormatoImagen?,
                                                 limite: Int64,
                                                 locale: Locale = IdiomaApp.localeActiva) -> String? {
        guard let formato = FormatoImagen.desdeExtension(url) else {
            return TextosZona02e.t("core.tresd.imagen.extension-no-admitida", locale: locale)
        }
        guard firma == formato else {
            return TextosZona02e.t("core.tresd.imagen.firma-extension-distintas", locale: locale)
        }
        return motivoTamañoImagen(bytes: bytes, limite: limite, locale: locale)
    }

    public nonisolated static let maximoImagen: Int64 = 32 * 1024 * 1024

    public nonisolated static func motivoTamañoImagen(
        bytes: Int64,
        limite: Int64,
        locale: Locale = IdiomaApp.localeActiva
    ) -> String? {
        guard bytes > 0 else { return TextosZona02e.t("core.tresd.imagen.vacia", locale: locale) }
        let tope = min(limite, maximoImagen)
        guard bytes <= tope else {
            return TextosZona02e.t("core.tresd.imagen.supera-limite", FormatoNumeros.bytes(tope, locale: locale), locale: locale)
        }
        return nil
    }

    public nonisolated static func entrada(plantilla: Plantilla3D, parametros: Parametros3D,
                                           rutaImagen: String, semilla: Int?, efimero: Bool = true) -> Entrada3DGenerar? {
        guard plantilla.tipo == "3d", plantilla.modo == "img2splat" || plantilla.modo == "img2mesh",
              plantilla.entradasRequeridas == ["imagen"] else { return nil }
        var valores: [String: ValorReglaGenerar] = [:]
        if let semilla, let regla = plantilla.parametros["seed"], regla.tipo == "semilla",
           semilla >= 0, semilla < 9_007_199_254_740_992 {
            valores["seed"] = .numero(Double(semilla))
        }
        for (clave, regla) in plantilla.parametros {
            guard let valor = valores[clave] ?? parametros.valores[clave] else { continue }
            switch regla.tipo {
            case "lista":
                guard let texto = valor.texto, regla.valores.contains(texto) else { return nil }
                valores[clave] = .texto(texto)
            case "entero":
                guard let numero = valor.numero, let ajustado = entero(numero, regla: regla) else { return nil }
                valores[clave] = .numero(Double(ajustado))
            case "real":
                guard let numero = valor.numero, let ajustado = real(numero, regla: regla) else { return nil }
                valores[clave] = .numero(ajustado)
            case "semilla":
                if let semilla, semilla >= 0, semilla < 9_007_199_254_740_992 {
                    valores[clave] = .numero(Double(semilla))
                }
            default:
                continue
            }
        }
        return Entrada3DGenerar(
            motorId: plantilla.motor,
            plantilla: EntradaPlantilla3D(id: plantilla.id, version: plantilla.version),
            modo: plantilla.modo,
            parametros: valores,
            entradas: [EntradaArchivo3D(rol: "imagen", ruta: rutaImagen)],
            efimero: efimero
        )
    }

    /// Orientación declarada por el propio backend (10 GiB + 16 GiB por cada
    /// 262.144 gaussianos), nunca presentada como medida real.
    public nonisolated static func estimacionMemoria(gaussianos: Int) -> String {
        let gib = 10.0 + 16.0 * Double(gaussianos) / 262_144
        return "≈ \(FormatoNumeros.gib(gib.rounded(.up)))"
    }

    public nonisolated static var ayudaEstimacion: String {
        ayudaEstimacion(locale: IdiomaApp.localeActiva)
    }

    public nonisolated static func ayudaEstimacion(locale: Locale) -> String {
        TextosZona02e.t("core.tresd.ayuda-estimacion", locale: locale)
    }

    /// Ficha de la modalidad 3D: pesos, formato, motor, licencia y estado de
    /// instalación. Cada campo sale del backend o dice «sin dato»; sin motor o
    /// formato confirmado no se planifica ninguna instalación.
    public struct Ficha3D: Equatable, Sendable {
        public let pesos: String
        public let formato: String
        public let motor: String
        public let licencia: String
        public let instalacion: String
        public let puedePlanificarInstalacion: Bool

        public init(pesos: String, formato: String, motor: String, licencia: String,
                    instalacion: String, puedePlanificarInstalacion: Bool) {
            self.pesos = pesos; self.formato = formato; self.motor = motor
            self.licencia = licencia; self.instalacion = instalacion
            self.puedePlanificarInstalacion = puedePlanificarInstalacion
        }
    }

    /// Nombre visible del motor 3D; nunca el identificador interno. Tabla única: `NombreModelo`.
    public nonisolated static func motorVisible(_ id: String) -> String {
        NombreModelo.motorPresentable(id) ?? id
    }

    /// Nombre del modelo que lleva dentro la plantilla.
    public nonisolated static func modeloVisible(_ plantilla: Plantilla3D) -> String {
        plantilla.modeloOficial?.nombre ?? motorVisible(plantilla.motor)
    }

    /// Formato de salida declarado por la plantilla. `img2splat` produce un PLY
    /// estándar 3DGS; `img2mesh` un GLB texturizado; cualquier
    /// otro modo no se presenta como 3D.
    public nonisolated static func formato(
        plantilla: Plantilla3D?,
        locale: Locale = IdiomaApp.localeActiva
    ) -> String {
        guard let plantilla else { return TextosZona02e.t("core.formato.sin-dato", locale: locale) }
        switch plantilla.modo {
        case "img2splat": return TextosZona02e.t("core.tresd.formato.ply", locale: locale)
        case "img2mesh": return TextosZona02e.t("core.tresd.formato.glb", locale: locale)
        default: return TextosZona02e.t("core.formato.sin-dato", locale: locale)
        }
    }

    /// Ficha completa a partir de la plantilla y del inventario de recursos. `pesosListos` es lo que
    /// dice su lote de descarga; `nil` si aún no se ha comprobado.
    public nonisolated static func ficha(plantilla: Plantilla3D?,
                                          recursos: [RecursoGenerar],
                                          motorInstalado: Bool,
                                          pesosListos: Bool? = nil,
                                          locale: Locale = IdiomaApp.localeActiva) -> Ficha3D {
        let peso = recursos.first { !$0.esLoRA && $0.motor == plantilla?.motor && $0.verificado != false }
        let sinDato = TextosZona02e.t("core.formato.sin-dato", locale: locale)
        let pesos = peso.map { Formato3D.bytes($0.bytes, locale: locale) } ?? sinDato
        // TRELLIS no publica sus pesos como recurso del catálogo; su licencia
        // sale del modelo fijo que declara la plantilla (MIT).
        let licencia = peso?.licencia.flatMap { $0.isEmpty ? nil : $0 }
            ?? plantilla?.modeloFijo?.licencia.flatMap { $0.isEmpty ? nil : $0 } ?? sinDato
        let instalacion: String
        if !motorInstalado {
            instalacion = TextosZona02e.t("core.tresd.estado.motor-no-instalado", locale: locale)
        } else if pesosListos == false {
            instalacion = TextosBrida.texto("tresd.ficha.faltan-pesos", respaldo: "Motor instalado · faltan los pesos")
        } else if peso == nil, pesosListos == nil {
            instalacion = TextosZona02e.t("core.tresd.estado.motor-instalado-pesos-sin-dato", locale: locale)
        } else {
            instalacion = TextosZona02e.t("core.tresd.estado.motor-pesos-instalados", locale: locale)
        }
        let formato = formato(plantilla: plantilla, locale: locale)
        let modoAdmitido = plantilla?.modo == "img2splat" || plantilla?.modo == "img2mesh"
        return Ficha3D(
            pesos: pesos,
            formato: formato,
            motor: plantilla.map { motorVisible($0.motor) } ?? sinDato,
            licencia: licencia,
            instalacion: instalacion,
            puedePlanificarInstalacion: modoAdmitido
        )
    }

    /// Formato de bytes tolerante para la capa Core (sin depender de la UI).
    public nonisolated enum Formato3D {
        public static func bytes(_ valor: Int?, locale: Locale = IdiomaApp.localeActiva) -> String {
            guard let valor, valor > 0 else { return TextosZona02e.t("core.formato.sin-dato", locale: locale) }
            return FormatoNumeros.bytes(valor, locale: locale)
        }
    }
}

/// Cámara inicial publicada por el ejecutor; tolera claves ausentes y nobody
/// inventa una cámara si el archivo no trae datos legibles.
public struct Camara3D: Decodable, Sendable, Equatable {
    public let posicion: [Double]?
    public let objetivo: [Double]?
    public let fov: Double?
    /// Forma real de `camara.json` de IDOL.
    public let yaw: Double?
    public let pitch: Double?
    public let radio: Double?
    public let roll: Double?

    private enum CodingKeys: String, CodingKey {
        case posicion = "position", objetivo = "target", fov, yaw, pitch
        case radio = "radius", roll
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func numeros(_ clave: CodingKeys) -> [Double]? {
            guard let valores = try? c.decodeIfPresent([Double].self, forKey: clave), valores.count >= 3 else { return nil }
            return valores
        }
        posicion = numeros(.posicion)
        objetivo = numeros(.objetivo)
        fov = try? c.decodeIfPresent(Double.self, forKey: .fov)
        yaw = try? c.decodeIfPresent(Double.self, forKey: .yaw)
        pitch = try? c.decodeIfPresent(Double.self, forKey: .pitch)
        radio = try? c.decodeIfPresent(Double.self, forKey: .radio)
        roll = try? c.decodeIfPresent(Double.self, forKey: .roll)
    }

    /// Aplica la misma base que LectorPLY: OpenCV Y abajo/Z hacia delante a
    /// Y arriba/-Z hacia la cámara del visor.
    public func convertidaDeOpenCV() -> Camara3D {
        func invertirBase(_ valores: [Double]?) -> [Double]? {
            guard var valores, valores.count >= 3 else { return valores }
            valores[1] = -valores[1]
            valores[2] = -valores[2]
            return valores
        }

        let posicionConvertida = invertirBase(posicion)
        let objetivoConvertido = invertirBase(objetivo)
        var yawConvertido = yaw.map { atan2(sin(.pi - $0), cos(.pi - $0)) }
        var pitchConvertido = pitch.map { -$0 }
        if let posicionConvertida, let objetivoConvertido,
           posicionConvertida.count >= 3, objetivoConvertido.count >= 3 {
            let dx = posicionConvertida[0] - objetivoConvertido[0]
            let dy = posicionConvertida[1] - objetivoConvertido[1]
            let dz = posicionConvertida[2] - objetivoConvertido[2]
            let distancia = sqrt(dx * dx + dy * dy + dz * dz)
            if distancia.isFinite, distancia > 1e-8 {
                yawConvertido = atan2(dx, dz)
                pitchConvertido = asin(min(1, max(-1, dy / distancia)))
            }
        }
        return Camara3D(posicion: posicionConvertida, objetivo: objetivoConvertido,
                        fov: fov, yaw: yawConvertido, pitch: pitchConvertido,
                        radio: radio, roll: roll)
    }

    private init(posicion: [Double]?, objetivo: [Double]?, fov: Double?,
                 yaw: Double?, pitch: Double?, radio: Double?, roll: Double?) {
        self.posicion = posicion
        self.objetivo = objetivo
        self.fov = fov
        self.yaw = yaw
        self.pitch = pitch
        self.radio = radio
        self.roll = roll
    }
}

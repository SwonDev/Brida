//
//  RazonRecomendacion.swift — razón y orden de los candidatos
//
//  Cada candidato de Recomendados lleva una razón estructurada (codigo, texto
//  y fuente) calculada solo con contexto local: inventario instalado y uso
//  registrado. No llama al backend ni inventa cifras: lo que no hay se dice
//  «sin dato». La lista va de lo que más conviene a este Mac a lo que menos, y se puede ordenar
//  por uso, velocidad o tamaño; los repos instalados se retiran de la lista. Lo que se haya usado
//  no cambia lo que Brida recomienda.
//

import Foundation

/// Una velocidad medida en este Mac y la memoria del modelo que la dio. Sin memoria conocida no sirve para comparar.
public struct MedidaMotorLocal: Sendable, Equatable {
    public let gib: Double?
    public let tokS: Double

    public init(gib: Double?, tokS: Double) {
        self.gib = gib
        self.tokS = tokS
    }
}

/// Contexto local de la pantalla Recomendados: qué hay instalado y qué se ha
/// usado. La vista lo inyecta; las pruebas lo simulan.
public struct ContextoRecomendados: Sendable, Equatable {
    /// Repos ya instalados en este Mac (la caché puede traerlos rezagados), o su nombre si el repo no consta.
    public var instalados: Set<String> {
        didSet { modelosInstalados = Set(instalados.map(IdentidadModeloRecomendados.modelo)) }
    }
    private var modelosInstalados: Set<String> = []
    /// Uso registrado por repo: `["org/modelo": 3]`.
    public var usoPorModelo: [String: Int]
    /// Uso registrado por modalidad: `["imagen": 4]`.
    public var usoPorModalidad: [String: Int]
    /// Lo que ha dado cada motor en este Mac, con el tamaño del modelo que lo dio: una estimación no promete más.
    public var medidas: [String: [MedidaMotorLocal]]

    /// Los repos de Hugging Face no distinguen mayúsculas: se guardan en minúsculas.
    public init(instalados: Set<String> = [], usoPorModelo: [String: Int] = [:],
                usoPorModalidad: [String: Int] = [:], medidas: [String: [MedidaMotorLocal]] = [:]) {
        self.medidas = medidas
        self.instalados = Set(instalados.map(IdentidadModeloRecomendados.clave))
        modelosInstalados = Set(instalados.map(IdentidadModeloRecomendados.modelo))
        self.usoPorModelo = Dictionary(
            usoPorModelo.map { (IdentidadModeloRecomendados.clave($0.key), $0.value) },
            uniquingKeysWith: +)
        self.usoPorModalidad = usoPorModalidad
    }

    /// La velocidad estimada del candidato, sin pasar de lo que su motor ha dado aquí con modelos de su tamaño o mayores.
    /// Es -1 (sin dato) si el motor solo se ha medido con modelos mucho más pequeños: lo que corre uno de 0,8B no dice
    /// nada de uno de 95B.
    public func velocidad(de candidato: CandidatoRecomendacion) -> Double {
        guard let medidas = medidas[candidato.motor], !medidas.isEmpty else { return candidato.tokS }
        let comparables = medidas.filter { ($0.gib ?? 0) >= candidato.memoriaGib / 2 }
        guard let techo = comparables.map(\.tokS).max() else { return -1 }
        return min(candidato.tokS, techo)
    }

    /// Lo medido en este Mac con cada motor, en pruebas o al usarlo.
    public static func medidas(de filas: [FilaModelo]) -> [String: [MedidaMotorLocal]] {
        var medidas: [String: [MedidaMotorLocal]] = [:]
        for fila in filas {
            let resumen = fila.resumen
            let cifras = ([resumen.publicado].compactMap { $0 } + resumen.otrosMotores).map { ($0.motor, $0.tokS) }
                + [resumen.usoReal].compactMap { $0 }.map { ($0.motor, $0.tokS) }
            for (motor, tokS) in cifras where tokS.isFinite {
                medidas[motor, default: []].append(MedidaMotorLocal(gib: fila.memoriaVisibleGib, tokS: tokS))
            }
        }
        return medidas
    }

    /// El modelo ya está aquí, aunque sea con otra precisión o de otro repositorio.
    public func estaInstalado(_ repo: String) -> Bool {
        modelosInstalados.contains(IdentidadModeloRecomendados.modelo(repo))
    }

    /// Lo mismo para un candidato, que además dice de qué modelo sale: el instalado puede llamarse de otra forma.
    public func estaInstalado(_ candidato: CandidatoRecomendacion) -> Bool {
        estaInstalado(candidato.repo) || candidato.origen.map(estaInstalado) == true
    }

    /// Veces que se usó el repo (sin distinguir mayúsculas).
    public func usos(de repo: String) -> Int {
        usoPorModelo[IdentidadModeloRecomendados.clave(repo)] ?? 0
    }

    /// Uso del candidato: su propio repo o, si no consta, la modalidad declarada.
    public func uso(de candidato: CandidatoRecomendacion, modalidad clave: String?) -> Int {
        let propio = usos(de: candidato.repo)
        if propio > 0 { return propio }
        if let clave, let modalidad = usoPorModalidad[clave], modalidad > 0 { return modalidad }
        return 0
    }
}

/// Razón estructurada de un candidato. El código es para la máquina, el texto
/// es para el usuario y la fuente dice de dónde sale.
public struct RazonRecomendacion: Codable, Sendable, Equatable {
    public let codigo: String
    public let texto: String
    public let fuente: String

    public init(codigo: String, texto: String, fuente: String) {
        self.codigo = codigo
        self.texto = texto
        self.fuente = fuente
    }
}

/// Criterio de orden de la lista de Recomendados.
public enum OrdenRecomendados: String, CaseIterable, Sendable, Identifiable {
    case conveniencia
    case uso
    case velocidad
    case tamano

    public var id: String { rawValue }

    public var titulo: String {
        switch self {
        case .conveniencia: return texto("recomendados.orden.conveniencia")
        case .uso: return texto("recomendados.orden.uso")
        case .velocidad: return texto("recomendados.orden.velocidad")
        case .tamano: return texto("recomendados.orden.tamano")
        }
    }

    private func texto(_ clave: String) -> String { FormatoNumeros.textoCatalogo(clave) }
}

/// Lo deprisa que contesta un modelo, en palabras. La cifra queda en los datos.
public enum RitmoRespuesta: String, Sendable, Equatable {
    case rapido, fluido, lento, sinDato = "sin-dato"

    /// Por debajo de 10 tok/s se espera a que escriba (es el objetivo del gestor); desde 30 va más deprisa de lo que se lee.
    public init(tokS: Double) {
        self = !tokS.isFinite || tokS <= 0 ? .sinDato : tokS >= 30 ? .rapido : tokS >= 10 ? .fluido : .lento
    }

    /// «Rápido». Sin medida, un guion.
    public var titulo: String { self == .sinDato ? "–" : FormatoNumeros.textoCatalogo("recomendados.ritmo.\(rawValue)") }

    var frase: String? {
        self == .sinDato ? nil : FormatoNumeros.textoCatalogo("recomendados.eleccion.ritmo.\(rawValue)")
    }
}

public enum RazonYOrdenRecomendados {
    /// Tamaño máximo que justifica la razón de tamaño compacto (4 GiB).
    public static let bytesRazonTamano = 4 * 1_073_741_824

    /// Razón de un candidato dado un contexto. Prioridad: uso del modelo, luego tamaño y, a falta de todo, que cabe. La
    /// velocidad ya va en su columna.
    public static func razon(candidato: CandidatoRecomendacion, contexto: ContextoRecomendados) -> RazonRecomendacion {
        let usoModelo = contexto.usos(de: candidato.repo)
        if usoModelo > 0 {
            let uso = usoModelo
            let texto = uso == 1 ? Self.texto("recomendados.razon.usado-uno") : Self.texto("recomendados.razon.usado-otros", String(uso))
            return RazonRecomendacion(
                codigo: "uso_registrado",
                texto: texto,
                fuente: TextosZona02e.t("core.razon-recomendacion.uso-registrado")
            )
        }
        if candidato.bytes <= bytesRazonTamano {
            return RazonRecomendacion(
                codigo: "tamano_pequeno",
                texto: Self.texto("recomendados.razon.compacto", FormatoNumeros.bytes(candidato.bytes)),
                fuente: "tamaño"
            )
        }
        return RazonRecomendacion(
            codigo: "cabe",
            texto: Self.texto("recomendados.razon.cabe"),
            fuente: TextosZona02e.t("core.razon-recomendacion.cache-recomendaciones")
        )
    }

    /// El que Brida elegiría: de los que contestan mejor en este Mac, el más valorado. No cambia al reordenar la lista ni
    /// con lo que se haya usado.
    public static func recomendado(entre visibles: [CandidatoRecomendacion]) -> CandidatoRecomendacion? {
        visibles.min(by: conviene)
    }

    /// El orden del gestor (`ajuste.NIVELES`): lo que llega a una velocidad cómoda va antes que lo lento, valore lo que
    /// valore. Un nivel que no se conoce va al final.
    private static func posicionNivel(_ candidato: CandidatoRecomendacion) -> Int {
        let niveles = ["objetivo", "usable", "lento", "sin_dato"]
        return candidato.nivel.flatMap(niveles.firstIndex(of:)) ?? niveles.count
    }

    /// Por qué ese: contra cuántos ganó, qué se ha mirado y qué le pedirá a este Mac.
    public static func porQueElegirlo(
        _ candidato: CandidatoRecomendacion, contexto: ContextoRecomendados, evaluados: Int
    ) -> String {
        let comparados = FormatoNumeros.entero(evaluados)
        let memoria = FormatoNumeros.gib(candidato.a32K?.memoriaGib ?? candidato.memoriaGib)
        return FormatoNumeros.unirFrases([texto("recomendados.eleccion.por-valoracion", comparados),
                texto("recomendados.eleccion.memoria", memoria),
                RitmoRespuesta(tokS: contexto.velocidad(de: candidato)).frase]
            .compactMap { $0 })
    }

    private static func texto(_ clave: String, _ valores: String...) -> String {
        String(format: FormatoNumeros.textoCatalogo(clave), arguments: valores.map { $0 as NSString })
    }

    /// Orden de la lista: conveniencia (el nivel de velocidad y la puntuación), uso (uso del modelo o de su modalidad, luego
    /// la conveniencia), velocidad (tokens por segundo, sin dato al final) y tamaño (menor primero).
    public static func ordenar(
        _ candidatos: [CandidatoRecomendacion],
        por orden: OrdenRecomendados,
        contexto: ContextoRecomendados
    ) -> [CandidatoRecomendacion] {
        let modalidades: [String: String?] = Dictionary(
            candidatos.map { ($0.repo, primeraModalidad($0)) },
            uniquingKeysWith: { primero, _ in primero }
        )
        func uso(_ candidato: CandidatoRecomendacion) -> Int {
            contexto.uso(de: candidato, modalidad: modalidades[candidato.repo] ?? nil)
        }
        func tok(_ candidato: CandidatoRecomendacion) -> Double {
            guard candidato.tokS > 0 else { return -1 }
            return contexto.velocidad(de: candidato)
        }
        return candidatos.sorted { izquierda, derecha in
            switch orden {
            case .conveniencia:
                return conviene(izquierda, antesQue: derecha)
            case .uso:
                let a = uso(izquierda), b = uso(derecha)
                return a == b ? conviene(izquierda, antesQue: derecha) : a > b
            case .velocidad:
                let a = tok(izquierda), b = tok(derecha)
                if a != b { return a > b }
                return izquierda.puntuacion > derecha.puntuacion
            case .tamano:
                if izquierda.bytes != derecha.bytes { return izquierda.bytes < derecha.bytes }
                return izquierda.puntuacion > derecha.puntuacion
            }
        }
    }

    /// Retira los repos ya instalados (las señales pueden mantenerlos rezagados)
    /// y los ocultos por el usuario. Es lo que hace que la lista cambie cuando
    /// un modelo se instala o se oculta a petición.
    public static func visibles(
        _ candidatos: [CandidatoRecomendacion],
        contexto: ContextoRecomendados,
        ocultos: Set<String>
    ) -> [CandidatoRecomendacion] {
        let ocultas = Set(ocultos.map(IdentidadModeloRecomendados.modelo))
        return unaPorModelo(candidatos.filter {
            !contexto.estaInstalado($0) && !ocultas.contains(IdentidadModeloRecomendados.modelo($0.repo))
        })
    }

    /// De qué modelo es versión un candidato.
    private static func modelo(_ candidato: CandidatoRecomendacion) -> String {
        IdentidadModeloRecomendados.modelo(candidato.origen ?? candidato.repo)
    }

    /// De cada modelo, la versión que conviene a este Mac: la que llega a una velocidad cómoda y, entre esas, la mejor
    /// valorada. Las demás se piden con `otrasVersiones`.
    static func unaPorModelo(_ candidatos: [CandidatoRecomendacion]) -> [CandidatoRecomendacion] {
        let elegidos = Dictionary(grouping: candidatos, by: modelo)
            .compactMapValues { versiones in versiones.min(by: conviene)?.repo }
        return candidatos.filter { elegidos[modelo($0)] == $0.repo }
    }

    /// Las otras precisiones del mismo modelo, de la que más conviene a la que menos.
    public static func otrasVersiones(
        de candidato: CandidatoRecomendacion, entre todos: [CandidatoRecomendacion]
    ) -> [CandidatoRecomendacion] {
        let suyo = modelo(candidato)
        return todos.filter { $0.repo != candidato.repo && modelo($0) == suyo }
            .sorted(by: conviene)
    }

    private static func conviene(_ a: CandidatoRecomendacion, antesQue b: CandidatoRecomendacion) -> Bool {
        (posicionNivel(a), -a.puntuacion) < (posicionNivel(b), -b.puntuacion)
    }

    /// Clave de modalidad declarada por las señales del candidato (nunca se
    /// deduce del nombre). Sin señales: sin dato, no inventado.
    public static func primeraModalidad(_ candidato: CandidatoRecomendacion) -> String? {
        (candidato.senales ?? []).compactMap(\.modalidad).first(where: { !$0.isEmpty })
    }

    /// Velocidad estimada, sin decimales que una estimación no tiene: «635 tok/s».
    public static func velocidad(_ tokS: Double, locale: Locale = IdiomaApp.localeActiva) -> String? {
        guard tokS.isFinite, tokS >= 0 else { return nil }
        return "\(FormatoNumeros.decimal(tokS, fraccion: 0...0, locale: locale)) tok/s"
    }
}

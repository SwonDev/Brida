//
//  AspectoBrida.swift — el estilo elegido: un tema y las piezas que la persona le cambia
//
//  Una pieza sin valor es la del tema. Se guarda en las preferencias de Brida, una clave por pieza, y de ahí lo
//  leen la app, la barra de menús y las órdenes del Asistente.
//

import Foundation

public struct AspectoBrida: Codable, Hashable, Sendable {
    public struct Piezas: Codable, Hashable, Sendable {
        public var cristal: Double?
        public var iconos: EstiloIconos?
        public var letra: LetraBrida?
        public var titulo: TituloBrida?
        public var densidad: DensidadBrida?
        public var dibujo: DibujoFondo?
        public var movimiento: CaracterMovimiento?
        /// Color del tema «Brida». Sin valor, el turquesa de la marca; los demás temas no lo usan.
        public var acento: AcentoBrida?

        public init(cristal: Double? = nil, iconos: EstiloIconos? = nil, letra: LetraBrida? = nil,
                    titulo: TituloBrida? = nil, densidad: DensidadBrida? = nil, dibujo: DibujoFondo? = nil,
                    movimiento: CaracterMovimiento? = nil, acento: AcentoBrida? = nil) {
            self.cristal = cristal
            self.iconos = iconos
            self.letra = letra
            self.titulo = titulo
            self.densidad = densidad
            self.dibujo = dibujo
            self.movimiento = movimiento
            self.acento = acento
        }
    }

    public var tema: TemaBrida
    public var piezas: Piezas

    public init(tema: TemaBrida, piezas: Piezas = Piezas()) {
        self.tema = tema
        self.piezas = piezas
    }

    /// El tema y el acento de `base`, con las demás piezas de `piezas`.
    public init(base: BaseEstilo, piezas: Piezas = Piezas()) {
        self.init(tema: base.tema, piezas: piezas)
        self.piezas.acento = base.acento
    }

    /// Lee también los estilos guardados cuando cada acento era un tema.
    public init(from decoder: any Decoder) throws {
        let caja = try decoder.container(keyedBy: CodingKeys.self)
        let nombre = try caja.decode(String.self, forKey: .tema)
        guard let base = BaseEstilo(rawValue: nombre) else {
            throw DecodingError.dataCorruptedError(forKey: .tema, in: caja, debugDescription: "Tema desconocido: \(nombre)")
        }
        tema = base.tema
        piezas = try caja.decodeIfPresent(Piezas.self, forKey: .piezas) ?? Piezas()
        if piezas.acento == nil { piezas.acento = base.acento }
    }

    public static let deFabrica = AspectoBrida(tema: .deFabrica)

    /// El tema con su acento, sin las demás piezas.
    public var base: BaseEstilo { BaseEstilo(tema, acento: piezas.acento) }

    /// El tema con las piezas cambiadas ya puestas.
    public var ficha: FichaTema {
        var ficha = tema.ficha
        if let acento = base.acento { ficha.paletas = acento.paletas }
        if let cristal = piezas.cristal { ficha.cristal = min(1, max(0, cristal)) }
        if let iconos = piezas.iconos { ficha.iconos = iconos }
        if let letra = piezas.letra { ficha.letra = letra }
        if let titulo = piezas.titulo { ficha.titulo = titulo }
        if let densidad = piezas.densidad { ficha.densidad = densidad }
        if let dibujo = piezas.dibujo { ficha.dibujo = dibujo }
        if let movimiento = piezas.movimiento { ficha.movimiento = movimiento }
        return ficha
    }

    /// Si la persona cambió alguna pieza del tema. El acento es parte de «Brida», no una pieza cambiada.
    public var tienePiezasPropias: Bool { piezas != sinPiezas.piezas }

    /// El mismo tema, con su acento y sin ninguna otra pieza cambiada.
    public var sinPiezas: AspectoBrida { AspectoBrida(base: base) }

    /// Otro estilo al azar cuyas piezas comparten voz con su tema; nunca repite el tema actual.
    public static func sorpresa<G: RandomNumberGenerator>(distintoDe actual: TemaBrida, con azar: inout G) -> AspectoBrida {
        let tema = TemaBrida.allCases.filter { $0 != actual }.randomElement(using: &azar) ?? .deFabrica
        let ficha = tema.ficha
        // La mitad de las veces la pieza es la del tema: así la sorpresa se sigue reconociendo.
        func pieza<P: CaseIterable & Equatable>(_ propia: P, _ voces: (P) -> Set<VozEstilo>) -> P? {
            guard Bool.random(using: &azar) else { return nil }
            let otra = P.allCases.filter { !voces($0).isDisjoint(with: ficha.voces) }.randomElement(using: &azar)
            return otra == propia ? nil : otra
        }
        return AspectoBrida(tema: tema, piezas: Piezas(
            cristal: ficha.cristal == 0 && Bool.random(using: &azar) ? 0.45 : nil,
            iconos: pieza(ficha.iconos, \.voces), letra: pieza(ficha.letra, \.voces),
            titulo: pieza(ficha.titulo, \.voces), dibujo: pieza(ficha.dibujo, \.voces),
            movimiento: pieza(ficha.movimiento, \.voces),
            acento: tema == .brida ? AcentoBrida.allCases.randomElement(using: &azar) : nil))
    }
}

/// Un estilo con nombre, guardado por la persona.
public struct EstiloGuardado: Codable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public var nombre: String
    public var aspecto: AspectoBrida

    public init(id: UUID = UUID(), nombre: String, aspecto: AspectoBrida) {
        self.id = id
        self.nombre = nombre
        self.aspecto = aspecto
    }
}

/// Dónde se guarda el estilo dentro de las preferencias de Brida.
public enum PreferenciasAspecto {
    public static let claveTema = "tema"
    public static let claveCristal = "aspecto.cristal"
    public static let claveIconos = "aspecto.iconos"
    public static let claveLetra = "aspecto.letra"
    public static let claveTitulo = "aspecto.titulo"
    public static let claveDensidad = "aspecto.densidad"
    public static let claveMovimiento = "aspecto.movimiento"
    public static let claveAcento = "aspecto.acento"
    public static let claveDibujo = "fondoEstilo"
    public static let claveGuardados = "aspecto.guardados"
    /// Ver el cristal en Brida aunque macOS reduzca la transparencia.
    public static let claveCristalSiempre = "aspecto.cristalSiempre"
    /// Avisa a la barra de menús, que es otro proceso, de que el estilo cambió.
    public static let avisoCambio = Notification.Name("\(IdentidadBrida.aplicacion).aspecto")

    public static func leer(_ defaults: UserDefaults) -> AspectoBrida {
        func pieza<P: RawRepresentable>(_ clave: String) -> P? where P.RawValue == String {
            defaults.string(forKey: clave).flatMap(P.init(rawValue:))
        }
        let base: BaseEstilo = pieza(claveTema) ?? BaseEstilo(.deFabrica)
        return AspectoBrida(tema: base.tema, piezas: AspectoBrida.Piezas(
            cristal: (defaults.object(forKey: claveCristal) as? NSNumber)?.doubleValue,
            iconos: pieza(claveIconos), letra: pieza(claveLetra), titulo: pieza(claveTitulo),
            densidad: pieza(claveDensidad), dibujo: pieza(claveDibujo),
            movimiento: pieza(claveMovimiento), acento: base.tema == .brida ? pieza(claveAcento) ?? base.acento : nil))
    }

    /// Escribe las piezas; el tema lo guarda quien lo cambia, que comprueba que quedó escrito. Si el guardado aún
    /// era un acento con nombre de tema, pasa a escribirse como «brida».
    public static func guardarPiezas(_ piezas: AspectoBrida.Piezas, en defaults: UserDefaults) {
        func fijar(_ valor: Any?, _ clave: String) {
            if let valor { defaults.set(valor, forKey: clave) } else { defaults.removeObject(forKey: clave) }
        }
        fijar(piezas.cristal, claveCristal)
        fijar(piezas.iconos?.rawValue, claveIconos)
        fijar(piezas.letra?.rawValue, claveLetra)
        fijar(piezas.titulo?.rawValue, claveTitulo)
        fijar(piezas.densidad?.rawValue, claveDensidad)
        fijar(piezas.movimiento?.rawValue, claveMovimiento)
        fijar(piezas.acento?.rawValue, claveAcento)
        if let guardado = defaults.string(forKey: claveTema), AcentoBrida(rawValue: guardado) != nil {
            defaults.set(TemaBrida.brida.rawValue, forKey: claveTema)
        }
        fijar(piezas.dibujo?.rawValue, claveDibujo)
    }

    public static func guardados(_ defaults: UserDefaults) -> [EstiloGuardado] {
        defaults.data(forKey: claveGuardados)
            .flatMap { try? JSONDecoder().decode([EstiloGuardado].self, from: $0) } ?? []
    }

    public static func guardar(_ estilos: [EstiloGuardado], en defaults: UserDefaults) {
        guard let datos = try? JSONEncoder().encode(estilos) else { return }
        defaults.set(datos, forKey: claveGuardados)
    }
}

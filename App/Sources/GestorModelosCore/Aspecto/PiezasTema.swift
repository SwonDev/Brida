//
//  PiezasTema.swift — las piezas que forman un estilo y que la persona puede combinar
//

/// Cómo dibuja el tema una caja con datos.
public enum EstiloPanel: String, Sendable {
    /// Superficie con borde fino.
    case caja
    /// Cristal: sin borde, con brillo en el canto y sombra larga.
    case cristal
    /// Sin caja: una regla doble encima, como las secciones de un periódico.
    case regla
    /// Borde grueso y sombra dura.
    case bloque
    /// Pieza moldeada, con luz arriba.
    case relieve
    /// Superficie lacada, con un brillo que baja.
    case laca
    /// Sin borde, sombra blanda.
    case suave
    /// Contorno a mano.
    case garabato
    /// Esquinas en escalera de píxeles.
    case escalon
    /// Regla gruesa encima y papel liso debajo.
    case tinta
    /// Doble filete y esquinas hacia dentro, como la orla de un azulejo.
    case cenefa
    /// Una esquina doblada, que enseña el reverso.
    case pliegue
}

/// Cómo señala el tema lo elegido.
public enum MarcaSeleccion: String, Sendable {
    /// Texto y fondo intercambiados.
    case invertida
    /// Acento diluido de fondo.
    case tinte
    /// Acento sólido de fondo.
    case bloque
    /// Texto en acento, subrayado.
    case subrayado
    /// Pasada de rotulador.
    case rotulador
    /// Tecla hundida con un piloto encendido.
    case piloto
}

/// Los juegos de iconos. Todos dibujan la lista completa de `IconoBrida`.
public enum EstiloIconos: String, CaseIterable, Codable, Sendable {
    case pixel, linea, solido, duotono, mano
}

/// Parejas de letra: rótulos y cifras, y texto de lectura.
public enum LetraBrida: String, CaseIterable, Codable, Sendable {
    case brida, hanken, prensa, archivo, consola, schibsted, cuaderno, atkinson, figtree, rubik, host, literata
}

/// La letra de los títulos de sección y de las cifras grandes.
public enum TituloBrida: String, CaseIterable, Codable, Sendable {
    case pixel, mono, grotesca, cartel, editorial, cursiva, laca, terminal, mano, redonda, fina, libro
}

/// Aire entre las piezas.
public enum DensidadBrida: String, CaseIterable, Codable, Sendable {
    case compacta, normal, amplia
}

/// Los dibujos del fondo de la ventana.
public enum DibujoFondo: String, CaseIterable, Codable, Sendable {
    case ondas, seda, corriente, trama, encofrado, barrido, isobatas, grafito, polvo, hojas, horizonte, altavoz,
         tramado, pixeles, azulejos, pliegues
}

/// Tono de voz de una pieza. «Sorpréndeme» solo junta piezas que comparten alguno con el tema.
public enum VozEstilo: Sendable {
    case tecnica, serena, editorial, rotunda, cercana
}

extension EstiloIconos {
    public var voces: Set<VozEstilo> {
        switch self {
        case .pixel: [.tecnica]
        case .linea: [.serena, .editorial, .tecnica]
        case .solido: [.rotunda, .serena]
        case .duotono: [.serena, .cercana, .rotunda]
        case .mano: [.cercana, .editorial]
        }
    }
}

extension LetraBrida {
    public var voces: Set<VozEstilo> {
        switch self {
        case .brida, .consola: [.tecnica]
        case .hanken, .figtree: [.serena, .cercana]
        case .schibsted: [.serena, .editorial]
        case .host: [.serena, .tecnica]
        case .prensa, .literata: [.editorial]
        case .archivo: [.rotunda]
        case .cuaderno, .rubik: [.cercana]
        case .atkinson: [.serena, .rotunda, .cercana]
        }
    }
}

extension TituloBrida {
    public var voces: Set<VozEstilo> {
        switch self {
        case .pixel, .mono, .terminal: [.tecnica]
        case .grotesca: [.serena, .cercana, .rotunda]
        case .cartel: [.rotunda]
        case .editorial, .cursiva, .libro: [.editorial]
        case .laca: [.editorial, .rotunda]
        case .mano, .redonda: [.cercana]
        case .fina: [.serena, .tecnica]
        }
    }
}

extension DibujoFondo {
    public var voces: Set<VozEstilo> {
        switch self {
        case .ondas, .barrido, .pixeles: [.tecnica]
        case .seda, .corriente, .horizonte: [.serena, .cercana]
        case .trama, .isobatas, .tramado: [.editorial, .tecnica]
        case .encofrado: [.rotunda]
        case .grafito, .hojas: [.cercana]
        case .azulejos: [.editorial, .cercana]
        case .pliegues: [.serena, .cercana]
        case .polvo: [.editorial, .rotunda, .serena]
        case .altavoz: [.serena, .tecnica, .rotunda]
        }
    }
}

extension CaracterMovimiento: Codable {
    public var voces: Set<VozEstilo> {
        switch self {
        case .sereno: [.serena, .tecnica]
        case .fluido: [.serena, .cercana]
        case .seco: [.rotunda, .tecnica]
        case .mecanico: [.tecnica, .rotunda]
        case .papel: [.editorial]
        case .organico: [.cercana]
        case .pixel: [.tecnica]
        }
    }
}

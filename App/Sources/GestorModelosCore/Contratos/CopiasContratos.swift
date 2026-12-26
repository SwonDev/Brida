//
//  CopiasContratos.swift — lo que contesta `brida agentes`
//
//  Los cambios de una carpeta o de una copia de trabajo, archivo a archivo, y la lista de copias. Un valor que esta
//  versión no conoce no estropea la respuesta: se enseña lo demás.
//

import Foundation

/// Qué le ha pasado a un archivo.
public enum TipoCambio: String, Decodable, Sendable, Equatable {
    case nuevo, cambiado, borrado, renombrado

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .cambiado
    }
}

public enum ClaseArchivo: String, Decodable, Sendable, Equatable {
    case texto, enlace, binario
    /// Otro repositorio dentro de este: solo se sabe en qué punto de su historial está.
    case repositorio

    /// Lo que no se conoce no se intenta leer como texto.
    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .binario
    }
}

/// Algo que conviene mirar antes de aceptar un cambio.
public struct AvisoCambio: Decodable, Sendable, Hashable {
    public let codigo: String
    /// La línea de ahora; `nil` si es por el archivo entero.
    public let linea: Int?

    public init(codigo: String, linea: Int? = nil) {
        self.codigo = codigo
        self.linea = linea
    }
}

public struct LineaCambio: Decodable, Sendable, Equatable {
    public enum Tipo: String, Decodable, Sendable { case igual, mas, menos }

    public let tipo: Tipo
    public let antes: Int?
    public let despues: Int?
    public let texto: String
    /// El archivo acaba en esta línea, sin un salto detrás.
    public let sinSalto: Bool

    enum CodingKeys: String, CodingKey {
        case tipo, antes, despues, texto
        case sinSalto = "sin_salto"
    }

    public init(tipo: Tipo, antes: Int?, despues: Int?, texto: String, sinSalto: Bool = false) {
        self.tipo = tipo
        self.antes = antes
        self.despues = despues
        self.texto = texto
        self.sinSalto = sinSalto
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tipo = try c.decode(Tipo.self, forKey: .tipo)
        antes = try c.decodeIfPresent(Int.self, forKey: .antes)
        despues = try c.decodeIfPresent(Int.self, forKey: .despues)
        texto = try c.decode(String.self, forKey: .texto)
        sinSalto = try c.decodeIfPresent(Bool.self, forKey: .sinSalto) ?? false
    }
}

/// Unas líneas seguidas que cambian, con las de alrededor.
public struct TrozoCambio: Decodable, Sendable, Equatable {
    /// La función o el apartado en el que está, si git lo reconoce.
    public let dentroDe: String
    public let lineas: [LineaCambio]

    enum CodingKeys: String, CodingKey {
        case lineas
        case dentroDe = "dentro_de"
    }

    public init(dentroDe: String = "", lineas: [LineaCambio]) {
        self.dentroDe = dentroDe
        self.lineas = lineas
    }
}

public struct ArchivoCambiado: Decodable, Sendable, Equatable, Identifiable {
    public var id: String { ruta }
    public let ruta: String
    /// El nombre que tenía, si ha cambiado.
    public let rutaAntes: String?
    public let tipo: TipoCambio
    public let clase: ClaseArchivo
    public let mas: Int
    public let menos: Int
    public let avisos: [AvisoCambio]
    /// `nil` si no han venido: un binario, o uno tan grande que se pide aparte.
    public let trozos: [TrozoCambio]?
    /// Hay más líneas de las que han venido.
    public let recortado: Bool
    /// De un binario: cada versión en un archivo suelto, y lo que ocupa.
    public let antesEn: String?
    public let ahoraEn: String?
    public let antesTamano: Int64?
    public let ahoraTamano: Int64?
    /// Cambia si cambia lo que tiene dentro, aunque las cuentas sean las mismas. Sin ella, no se sabe.
    public let huella: String?

    enum CodingKeys: String, CodingKey {
        case huella
        case ruta, tipo, clase, mas, menos, avisos, trozos, recortado
        case rutaAntes = "antes"
        case antesEn = "antes_en"
        case ahoraEn = "ahora_en"
        case antesTamano = "antes_tamano"
        case ahoraTamano = "ahora_tamano"
    }

    public init(ruta: String, rutaAntes: String? = nil, tipo: TipoCambio = .cambiado, clase: ClaseArchivo = .texto,
                mas: Int = 0, menos: Int = 0, avisos: [AvisoCambio] = [], trozos: [TrozoCambio]? = nil,
                recortado: Bool = false, antesEn: String? = nil, ahoraEn: String? = nil,
                antesTamano: Int64? = nil, ahoraTamano: Int64? = nil, huella: String? = nil) {
        self.ruta = ruta
        self.rutaAntes = rutaAntes
        self.tipo = tipo
        self.clase = clase
        self.mas = mas
        self.menos = menos
        self.avisos = avisos
        self.trozos = trozos
        self.recortado = recortado
        self.antesEn = antesEn
        self.ahoraEn = ahoraEn
        self.antesTamano = antesTamano
        self.ahoraTamano = ahoraTamano
        self.huella = huella
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ruta = try c.decode(String.self, forKey: .ruta)
        rutaAntes = try c.decodeIfPresent(String.self, forKey: .rutaAntes)
        tipo = try c.decode(TipoCambio.self, forKey: .tipo)
        clase = try c.decode(ClaseArchivo.self, forKey: .clase)
        mas = try c.decode(Int.self, forKey: .mas)
        menos = try c.decode(Int.self, forKey: .menos)
        avisos = try c.decodeIfPresent([AvisoCambio].self, forKey: .avisos) ?? []
        trozos = try c.decodeIfPresent([TrozoCambio].self, forKey: .trozos)
        recortado = try c.decodeIfPresent(Bool.self, forKey: .recortado) ?? false
        antesEn = try c.decodeIfPresent(String.self, forKey: .antesEn)
        ahoraEn = try c.decodeIfPresent(String.self, forKey: .ahoraEn)
        antesTamano = try c.decodeIfPresent(Int64.self, forKey: .antesTamano)
        ahoraTamano = try c.decodeIfPresent(Int64.self, forKey: .ahoraTamano)
        huella = try c.decodeIfPresent(String.self, forKey: .huella)
    }
}

/// Todo lo que cambia en una carpeta o en una copia.
public struct CambiosAgentes: Decodable, Sendable, Equatable {
    /// Solo al mirar una carpeta: la raíz de su repositorio, a la que se refieren las rutas.
    public let carpeta: String?
    public let conGit: Bool
    public let archivos: [ArchivoCambiado]
    public let mas: Int
    public let menos: Int
    /// Hay demasiado cambiado para buscar qué avisar: que no haya avisos no significa nada.
    public let sinMirar: Bool
    public let repositoriosDentro: [String]
    /// Los que una unión a medias ha dejado sin resolver. Puede haberlos que no estén entre los que cambian.
    public let sinUnir: [String]
    /// Qué se ha mirado exactamente: al llevar una copia se comprueba que siga así.
    public let foto: String?

    enum CodingKeys: String, CodingKey {
        case carpeta, archivos, mas, menos, foto
        case conGit = "con_git"
        case sinMirar = "sin_mirar"
        case repositoriosDentro = "repositorios_dentro"
        case sinUnir = "sin_unir"
    }

    public init(carpeta: String? = nil, conGit: Bool = true, archivos: [ArchivoCambiado], mas: Int? = nil,
                menos: Int? = nil, sinMirar: Bool = false, repositoriosDentro: [String] = [], sinUnir: [String] = [],
                foto: String? = nil) {
        self.carpeta = carpeta
        self.conGit = conGit
        self.archivos = archivos
        self.mas = mas ?? archivos.reduce(0) { $0 + $1.mas }
        self.menos = menos ?? archivos.reduce(0) { $0 + $1.menos }
        self.sinMirar = sinMirar
        self.repositoriosDentro = repositoriosDentro
        self.sinUnir = sinUnir
        self.foto = foto
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(carpeta: try c.decodeIfPresent(String.self, forKey: .carpeta),
                  conGit: try c.decodeIfPresent(Bool.self, forKey: .conGit) ?? true,
                  archivos: try c.decode([ArchivoCambiado].self, forKey: .archivos),
                  mas: try c.decodeIfPresent(Int.self, forKey: .mas),
                  menos: try c.decodeIfPresent(Int.self, forKey: .menos),
                  sinMirar: try c.decodeIfPresent(Bool.self, forKey: .sinMirar) ?? false,
                  repositoriosDentro: try c.decodeIfPresent([String].self, forKey: .repositoriosDentro) ?? [],
                  sinUnir: try c.decodeIfPresent([String].self, forKey: .sinUnir) ?? [],
                  foto: try c.decodeIfPresent(String.self, forKey: .foto))
    }
}

public struct GuardadoCopia: Decodable, Sendable, Equatable {
    public let n: Int
    /// Cómo estaba la copia: la misma que da `ver` si no ha cambiado nada desde entonces.
    public let foto: String?
    public let titulo: String?
    public let cuando: Date
    /// Por qué se hizo: `inicio`, `terminado`, `reposo`, `antes_de_llevar`…
    public let motivo: String
    /// Lo que git no admite por su nombre: no está en el guardado y se perdería al volver a él.
    public let sinGuardar: [String]

    enum CodingKeys: String, CodingKey {
        case n, foto, titulo, cuando, motivo
        case sinGuardar = "sin_guardar"
    }

    public init(n: Int, foto: String? = nil, titulo: String? = nil, cuando: Date = .distantPast, motivo: String = "", sinGuardar: [String] = []) {
        self.n = n
        self.foto = foto
        self.titulo = titulo
        self.cuando = cuando
        self.motivo = motivo
        self.sinGuardar = sinGuardar
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(n: try c.decode(Int.self, forKey: .n), foto: try c.decodeIfPresent(String.self, forKey: .foto), titulo: try c.decodeIfPresent(String.self, forKey: .titulo),
                  cuando: try c.decodeIfPresent(Double.self, forKey: .cuando).map { Date(timeIntervalSince1970: $0) } ?? .distantPast,
                  motivo: try c.decodeIfPresent(String.self, forKey: .motivo) ?? "",
                  sinGuardar: try c.decodeIfPresent([String].self, forKey: .sinGuardar) ?? [])
    }
}

/// Qué pasaría al llevar una copia a la carpeta de la persona, sin hacerlo.
public struct PruebaLlevar: Decodable, Sendable, Equatable {
    public enum Resultado: String, Decodable, Sendable {
        case lista, nada, choca, rechazada
        /// Tiene archivos con las dos versiones dentro.
        case sinUnir = "sin_unir"
        /// Se cortó mientras se llevaba o se deshacía.
        case aMedias = "a_medias"
    }

    public struct Archivo: Decodable, Sendable, Equatable {
        public let ruta: String
        /// Solo si se rechaza.
        public let motivo: String?

        enum CodingKeys: String, CodingKey { case ruta, motivo }

        public init(ruta: String, motivo: String? = nil) {
            self.ruta = ruta
            self.motivo = motivo
        }

        /// Los rechazados llegan con su motivo; los demás, solo con su ruta.
        public init(from decoder: Decoder) throws {
            do {
                self.init(ruta: try decoder.singleValueContainer().decode(String.self))
            } catch DecodingError.typeMismatch {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                self.init(ruta: try c.decode(String.self, forKey: .ruta), motivo: try c.decodeIfPresent(String.self, forKey: .motivo))
            }
        }
    }

    public let resultado: Resultado
    public let archivos: [Archivo]
    /// Por qué no quedaría confirmado en git; `nil` si quedaría.
    public let motivo: String?

    enum CodingKeys: String, CodingKey { case resultado, archivos, motivo }

    public init(resultado: Resultado, archivos: [Archivo] = [], motivo: String? = nil) {
        self.resultado = resultado
        self.archivos = archivos
        self.motivo = motivo
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(resultado: try c.decode(Resultado.self, forKey: .resultado),
                  archivos: try c.decodeIfPresent([Archivo].self, forKey: .archivos) ?? [],
                  motivo: try c.decodeIfPresent(String.self, forKey: .motivo))
    }
}

/// Una copia de trabajo: la carpeta aparte en la que trabaja una tarea.
public struct CopiaTrabajo: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let titulo: String
    /// `activa` o `descartada`.
    public let estado: String
    public let carpeta: String
    public let rama: String?
    public let arbol: String
    public let creada: Date
    public let guardados: [GuardadoCopia]
    public let enUso: Bool

    public var activa: Bool { estado == "activa" }

    enum CodingKeys: String, CodingKey {
        case id, titulo, estado, carpeta, rama, arbol, creada, guardados
        case enUso = "en_uso"
    }

    public init(id: String, titulo: String, estado: String = "activa", carpeta: String, rama: String? = nil,
                arbol: String = "", creada: Date = .distantPast, guardados: [GuardadoCopia] = [], enUso: Bool = false) {
        self.id = id
        self.titulo = titulo
        self.estado = estado
        self.carpeta = carpeta
        self.rama = rama
        self.arbol = arbol
        self.creada = creada
        self.guardados = guardados
        self.enUso = enUso
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id),
                  titulo: try c.decodeIfPresent(String.self, forKey: .titulo) ?? "",
                  estado: try c.decode(String.self, forKey: .estado),
                  carpeta: try c.decode(String.self, forKey: .carpeta),
                  rama: try c.decodeIfPresent(String.self, forKey: .rama),
                  arbol: try c.decode(String.self, forKey: .arbol),
                  creada: Date(timeIntervalSince1970: try c.decode(TimeInterval.self, forKey: .creada)),
                  guardados: try c.decodeIfPresent([GuardadoCopia].self, forKey: .guardados) ?? [],
                  enUso: try c.decodeIfPresent(Bool.self, forKey: .enUso) ?? false)
    }
}

public struct ListaCopias: Decodable, Sendable, Equatable {
    public let copias: [CopiaTrabajo]

    public init(copias: [CopiaTrabajo]) { self.copias = copias }
}

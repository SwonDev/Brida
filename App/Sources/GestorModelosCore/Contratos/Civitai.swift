//
//  Civitai.swift — campos de Civitai en los ítems de `explorar`
//
//  Todo es opcional: una clave ausente (`explorar` anterior), un `null` (HF) o
//  un valor con otra forma nunca invalidan la página. La receta de una muestra
//  se lee campo a campo y tolera números como texto y al revés: Civitai no es
//  uniforme (semillas enormes, CFG entero o decimal).
//

import Foundation

/// Texto que acepta cadena, entero, decimal o booleano y lo guarda como texto.
public struct TextoFlexible: Codable, Sendable, Equatable, CustomStringConvertible {
    public let texto: String

    public init(_ texto: String) { self.texto = texto }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(String.self) { texto = v; return }
        if let v = try? c.decode(Int64.self) { texto = String(v); return }
        if let v = try? c.decode(UInt64.self) { texto = String(v); return }
        if let v = try? c.decode(Double.self) {
            texto = v.rounded() == v && abs(v) < 1e15 ? String(Int64(v)) : String(v)
            return
        }
        if let v = try? c.decode(Bool.self) { texto = v ? "sí" : "no"; return }
        throw DecodingError.dataCorruptedError(in: c, debugDescription: "valor no textual")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(texto)
    }

    public var description: String { texto }
}

extension KeyedDecodingContainer {
    /// Decodifica sin lanzar: ausente, `null` o con otra forma → `nil`.
    func tolerante<T: Decodable>(_ tipo: T.Type, _ clave: Key) -> T? {
        (try? decodeIfPresent(tipo, forKey: clave)) ?? nil
    }

    /// Lista que descarta solo los elementos que no se pueden leer.
    func listaTolerante<T: Decodable>(_ tipo: T.Type, _ clave: Key) -> [T]? {
        guard contains(clave), (try? decodeNil(forKey: clave)) == false,
              var lista = try? nestedUnkeyedContainer(forKey: clave) else { return nil }
        var salida: [T] = []
        while !lista.isAtEnd {
            if let valor = try? lista.decode(T.self) {
                salida.append(valor)
            } else if (try? lista.decode(DescartarValor.self)) == nil {
                break
            }
        }
        return salida
    }
}

/// Consume un elemento cualquiera de una lista para poder saltarlo.
private struct DescartarValor: Decodable {
    init(from decoder: Decoder) throws {}
}

/// Receta pública de una muestra. Cada campo se pinta como texto plano.
public struct RecetaMuestra: Codable, Sendable, Equatable {
    public let prompt: String?
    public let negativo: String?
    public let seed: TextoFlexible?
    public let sampler: String?
    public let scheduler: String?
    public let pasos: TextoFlexible?
    public let cfg: TextoFlexible?
    public let tamano: TamanoRecetaMuestra?
    public let modelo: String?
    public let clipSkip: TextoFlexible?
    public let recursos: [RecursoRecetaMuestra]

    public init(prompt: String?, negativo: String?, seed: TextoFlexible?,
                sampler: String?, pasos: TextoFlexible?, cfg: TextoFlexible?,
                scheduler: String? = nil, tamano: TamanoRecetaMuestra? = nil,
                modelo: String? = nil, clipSkip: TextoFlexible? = nil,
                recursos: [RecursoRecetaMuestra] = []) {
        self.prompt = prompt
        self.negativo = negativo
        self.seed = seed
        self.sampler = sampler
        self.pasos = pasos
        self.cfg = cfg
        self.scheduler = scheduler
        self.tamano = tamano
        self.modelo = modelo
        self.clipSkip = clipSkip
        self.recursos = recursos
    }

    public enum CodingKeys: String, CodingKey {
        case prompt, negativo, seed, sampler, scheduler, pasos, cfg, tamano, modelo, recursos
        case clipSkip = "clip_skip"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        prompt = c.tolerante(TextoFlexible.self, .prompt)?.texto
        negativo = c.tolerante(TextoFlexible.self, .negativo)?.texto
        seed = c.tolerante(TextoFlexible.self, .seed)
        sampler = c.tolerante(TextoFlexible.self, .sampler)?.texto
        scheduler = c.tolerante(TextoFlexible.self, .scheduler)?.texto
        pasos = c.tolerante(TextoFlexible.self, .pasos)
        cfg = c.tolerante(TextoFlexible.self, .cfg)
        tamano = c.tolerante(TamanoRecetaMuestra.self, .tamano)
        modelo = c.tolerante(TextoFlexible.self, .modelo)?.texto
        clipSkip = c.tolerante(TextoFlexible.self, .clipSkip)
        recursos = c.listaTolerante(RecursoRecetaMuestra.self, .recursos) ?? []
    }

    /// `true` si no hay ningún campo con texto.
    public var vacia: Bool {
        [prompt, negativo, seed?.texto, sampler, scheduler, pasos?.texto, cfg?.texto,
         tamano?.descripcion, modelo, clipSkip?.texto]
            .allSatisfy { ($0 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            && recursos.isEmpty
    }
}

public struct TamanoRecetaMuestra: Codable, Sendable, Equatable {
    public let ancho: Int?
    public let alto: Int?

    public var descripcion: String? {
        guard let ancho, let alto, ancho > 0, alto > 0 else { return nil }
        return "\(ancho) × \(alto)"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ancho = c.tolerante(Int.self, .ancho)
        alto = c.tolerante(Int.self, .alto)
    }

    private enum CodingKeys: String, CodingKey { case ancho, alto }
}

public struct RecursoRecetaMuestra: Codable, Sendable, Equatable, Identifiable {
    public let nombre: String?
    public let tipo: String?
    public let peso: TextoFlexible?
    public let hash: String?
    public let versionId: String?

    public var id: String {
        [tipo, nombre, hash, versionId].compactMap { $0 }.joined(separator: "|")
    }

    private enum CodingKeys: String, CodingKey {
        case nombre, tipo, peso, hash
        case versionId = "version_id"
    }

    public init(nombre: String?, tipo: String?, peso: TextoFlexible?, hash: String?, versionId: String?) {
        self.nombre = nombre
        self.tipo = tipo
        self.peso = peso
        self.hash = hash
        self.versionId = versionId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nombre = c.tolerante(String.self, .nombre)
        tipo = c.tolerante(String.self, .tipo)
        peso = c.tolerante(TextoFlexible.self, .peso)
        hash = c.tolerante(String.self, .hash)
        versionId = c.tolerante(TextoFlexible.self, .versionId)?.texto
    }
}

public struct EnlaceDescripcionCivitai: Codable, Sendable, Equatable, Identifiable {
    public let texto: String?
    public let url: String?
    public var id: String { "\(texto ?? "")|\(url ?? "")" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        texto = c.tolerante(String.self, .texto)
        url = c.tolerante(String.self, .url)
    }

    private enum CodingKeys: String, CodingKey { case texto, url }
}

/// Muestra de la galería: miniatura (width=450) para listas y grande (width=1280) para el visor.
public struct MuestraGaleria: Codable, Sendable, Equatable, Identifiable {
    public let miniatura: String?
    public let grande: String?
    /// Solo en muestras de vídeo: mp4 transcodificado (width=450). `miniatura` es su póster.
    public let video: String?
    public let ancho: Int?
    public let alto: Int?
    public let nsfwLevel: Int?
    public let tipo: String?
    public let meta: RecetaMuestra?
    public let tieneMeta: Bool?

    public enum CodingKeys: String, CodingKey {
        case miniatura, grande, video, ancho, alto, tipo, meta
        case tieneMeta = "tiene_meta"
        case nsfwLevel = "nsfw_level"
    }

    public init(miniatura: String?, grande: String?, video: String?, ancho: Int?, alto: Int?,
                nsfwLevel: Int?, tipo: String?, meta: RecetaMuestra?, tieneMeta: Bool?) {
        self.miniatura = miniatura
        self.grande = grande
        self.video = video
        self.ancho = ancho
        self.alto = alto
        self.nsfwLevel = nsfwLevel
        self.tipo = tipo
        self.meta = meta
        self.tieneMeta = tieneMeta
    }

    /// Identidad estable: la URL de la muestra (no su posición).
    public var id: String { video ?? miniatura ?? grande ?? "muestra" }

    /// Vídeo con URL reproducible.
    public var esVideo: Bool { tipo == "video" && video != nil }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        miniatura = c.tolerante(String.self, .miniatura)
        grande = c.tolerante(String.self, .grande)
        video = c.tolerante(String.self, .video)
        ancho = c.tolerante(Int.self, .ancho)
        alto = c.tolerante(Int.self, .alto)
        nsfwLevel = c.tolerante(Int.self, .nsfwLevel)
        tipo = c.tolerante(String.self, .tipo)
        meta = c.tolerante(RecetaMuestra.self, .meta)
        tieneMeta = c.tolerante(Bool.self, .tieneMeta)
    }

    /// Solo nivel 1 (PG) se muestra; sin nivel declarado no se muestra.
    public var apta: Bool { (nsfwLevel ?? Int.max) <= 1 && miniatura != nil }

    /// Nivel declarado por encima de PG (2 PG-13, 4 R, 8 X, 16 XXX, 32). Sin nivel no se
    /// deduce nada: no lleva «+18» ni se difumina (aunque con adultos desactivado no se muestra).
    public var paraAdultos: Bool { (nsfwLevel ?? 0) > 1 }

    /// Visible con la preferencia dada: con adultos activado, toda muestra con miniatura.
    public func visible(adultos: Bool) -> Bool { adultos ? miniatura != nil : apta }

    /// Proporción ancho/alto declarada; `nil` si falta o es inválida.
    public var proporcion: Double? {
        guard let ancho, let alto, ancho > 0, alto > 0 else { return nil }
        return Double(ancho) / Double(alto)
    }
}

public struct ArchivoVersionCivitai: Codable, Sendable, Equatable, Identifiable {
    public let idArchivo: String?
    public let nombre: String?
    public let formato: String?
    public let fp: String?
    public let tamano: String?
    public let bytes: Int?
    public let sha256: String?
    public let pickleScan: String?
    public let virusScan: String?
    public let principal: Bool?
    /// principal, draft, mmproj o auxiliar; ausente en respuestas anteriores.
    public let rol: String?
    /// El archivo ya está instalado en este equipo; `nil` si no consta.
    public let instalado: Bool?

    public var id: String { idArchivo ?? nombre ?? sha256 ?? "archivo" }

    /// Borrador, proyector multimodal o auxiliar: nunca se ofrece como principal.
    public var esAuxiliar: Bool {
        guard let rol = rol?.lowercased(), !rol.isEmpty else { return false }
        return rol != "principal"
    }

    /// Nombre visible del rol, o `nil` si es el archivo principal o no consta.
    public var rolVisible: String? {
        switch rol?.lowercased() {
        case "draft": return TextosZona02e.t("core.recuperacion.registro.borrador")
        case "mmproj": return TextosZona02e.t("core.b13-civitai.proyector-multimodal")
        case "auxiliar": return TextosZona02e.t("core.b13-civitai.auxiliar")
        case nil, "", "principal": return nil
        default: return rol
        }
    }

    public enum CodingKeys: String, CodingKey {
        case idArchivo = "id"
        case nombre, formato, fp, tamano, bytes, sha256, principal, rol, instalado
        case pickleScan = "pickle_scan"
        case virusScan = "virus_scan"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        idArchivo = c.tolerante(TextoFlexible.self, .idArchivo)?.texto
        nombre = c.tolerante(String.self, .nombre)
        formato = c.tolerante(String.self, .formato)
        fp = c.tolerante(String.self, .fp)
        tamano = c.tolerante(String.self, .tamano)
        bytes = c.tolerante(Int.self, .bytes)
        sha256 = c.tolerante(String.self, .sha256)
        pickleScan = c.tolerante(String.self, .pickleScan)
        virusScan = c.tolerante(String.self, .virusScan)
        principal = c.tolerante(Bool.self, .principal)
        rol = c.tolerante(String.self, .rol)
        instalado = c.tolerante(Bool.self, .instalado)
    }

    /// Ambos escaneos «Success». Cualquier otro valor (o ninguno) no es limpio.
    public var escaneoLimpio: Bool {
        pickleScan?.lowercased() == "success" && virusScan?.lowercased() == "success"
    }
}

public struct VersionCivitai: Codable, Sendable, Equatable, Identifiable {
    public let idVersion: String?
    public let nombre: String?
    public let baseModel: String?
    public let publicada: String?
    /// Texto publicado para la versión; puede no venir en respuestas antiguas.
    public let descripcion: String?
    public let availability: String?
    public let accesoAnticipado: Bool?
    public let accesoAnticipadoHasta: String?
    public let palabrasEntrenadas: [String]
    public let archivos: [ArchivoVersionCivitai]
    public private(set) var galeria: [MuestraGaleria]
    public let descripcionEnlaces: [EnlaceDescripcionCivitai]
    /// La versión ya está instalada en este equipo; `nil` si no consta.
    public let instalado: Bool?

    public var id: String { idVersion ?? nombre ?? "version" }

    /// La misma versión, sin sus imágenes.
    public func sinMuestras() -> VersionCivitai {
        var copia = self
        copia.galeria = []
        return copia
    }

    public enum CodingKeys: String, CodingKey {
        case idVersion = "id"
        case nombre, publicada, descripcion, archivos, instalado, availability, galeria
        case baseModel = "base_model"
        case palabrasEntrenadas = "palabras_entrenadas"
        case accesoAnticipado = "acceso_anticipado"
        case accesoAnticipadoHasta = "acceso_anticipado_hasta"
        case descripcionEnlaces = "descripcion_enlaces"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        idVersion = c.tolerante(TextoFlexible.self, .idVersion)?.texto
        nombre = c.tolerante(String.self, .nombre)
        baseModel = c.tolerante(String.self, .baseModel)
        publicada = c.tolerante(String.self, .publicada)
        descripcion = c.tolerante(String.self, .descripcion)
        availability = c.tolerante(String.self, .availability)
        accesoAnticipado = c.tolerante(Bool.self, .accesoAnticipado)
        accesoAnticipadoHasta = c.tolerante(String.self, .accesoAnticipadoHasta)
        palabrasEntrenadas = c.listaTolerante(String.self, .palabrasEntrenadas) ?? []
        archivos = c.listaTolerante(ArchivoVersionCivitai.self, .archivos) ?? []
        galeria = c.listaTolerante(MuestraGaleria.self, .galeria) ?? []
        descripcionEnlaces = c.listaTolerante(EnlaceDescripcionCivitai.self, .descripcionEnlaces) ?? []
        instalado = c.tolerante(Bool.self, .instalado)
    }

    /// Archivo principal: marcado como tal y sin rol auxiliar; si no hay, el
    /// primero que no sea auxiliar. Nunca un borrador, mmproj o auxiliar.
    public var archivoPrincipal: ArchivoVersionCivitai? {
        archivos.first { $0.principal == true && !$0.esAuxiliar } ?? archivos.first { !$0.esAuxiliar }
    }
}

public struct EstadisticasCivitai: Codable, Sendable, Equatable {
    public let descargas: Int?
    public let meGusta: Int?
    public let noMeGusta: Int?
    public let comentarios: Int?
    public let propinas: Int?
    public let favoritos: Int?
    public let valoracion: Double?

    public enum CodingKeys: String, CodingKey {
        case descargas, comentarios, propinas, favoritos, valoracion
        case meGusta = "me_gusta"
        case noMeGusta = "no_me_gusta"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        descargas = c.tolerante(Int.self, .descargas)
        meGusta = c.tolerante(Int.self, .meGusta)
        noMeGusta = c.tolerante(Int.self, .noMeGusta)
        comentarios = c.tolerante(Int.self, .comentarios)
        propinas = c.tolerante(Int.self, .propinas)
        favoritos = c.tolerante(Int.self, .favoritos)
        valoracion = c.tolerante(Double.self, .valoracion)
    }
}

public struct CreadorCivitai: Codable, Sendable, Equatable {
    public let nombre: String?
    public let avatar: String?

    public enum CodingKeys: String, CodingKey { case nombre, avatar }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nombre = c.tolerante(String.self, .nombre)
        avatar = c.tolerante(String.self, .avatar)
    }
}

/// Campo de `explorar` tolerante: ausente, `null` o con otra forma → `nil`.
@propertyWrapper
public struct Tolerante<Valor: Codable & Sendable & Equatable>: Codable, Sendable, Equatable {
    public var wrappedValue: Valor?
    public init(wrappedValue: Valor?) { self.wrappedValue = wrappedValue }
    public init(from decoder: Decoder) throws {
        wrappedValue = try? decoder.singleValueContainer().decode(Valor.self)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(wrappedValue)
    }
}

/// Lista `explorar` tolerante: descarta solo los elementos ilegibles.
@propertyWrapper
public struct ListaTolerante<Elemento: Codable & Sendable & Equatable>: Codable, Sendable, Equatable {
    public var wrappedValue: [Elemento]?
    public init(wrappedValue: [Elemento]?) { self.wrappedValue = wrappedValue }
    public init(from decoder: Decoder) throws {
        guard var lista = try? decoder.unkeyedContainer() else { wrappedValue = nil; return }
        var salida: [Elemento] = []
        while !lista.isAtEnd {
            if let valor = try? lista.decode(Elemento.self) {
                salida.append(valor)
            } else if (try? lista.decode(DescartarValor.self)) == nil {
                break
            }
        }
        wrappedValue = salida
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(wrappedValue)
    }
}

extension KeyedDecodingContainer {
    // Más específicas que `decode<T: Decodable>`: la síntesis de `Decodable`
    // las elige y así una clave ausente no lanza (`explorar` anterior).
    public func decode<V>(_ tipo: Tolerante<V>.Type, forKey clave: Key) throws -> Tolerante<V> {
        guard contains(clave), (try? decodeNil(forKey: clave)) == false else { return Tolerante(wrappedValue: nil) }
        return (try? decodeIfPresent(tipo, forKey: clave)) ?? Tolerante(wrappedValue: nil)
    }

    public func decode<E>(_ tipo: ListaTolerante<E>.Type, forKey clave: Key) throws -> ListaTolerante<E> {
        guard contains(clave), (try? decodeNil(forKey: clave)) == false else { return ListaTolerante(wrappedValue: nil) }
        return (try? decodeIfPresent(tipo, forKey: clave)) ?? ListaTolerante(wrappedValue: nil)
    }
}

extension ItemCatalogo {
    /// Muestras aptas (nivel 1) en el orden del backend.
    public var muestrasAptas: [MuestraGaleria] { muestras(adultos: false) }

    /// Muestras visibles según «Contenido para adultos».
    public func muestras(adultos: Bool) -> [MuestraGaleria] {
        (galeria ?? []).filter { $0.visible(adultos: adultos) }
    }

    /// Galería de la versión elegida; conserva compatibilidad con respuestas sin galería por versión.
    public func muestras(versionId: String?, adultos: Bool) -> [MuestraGaleria] {
        let deVersion = versionesCivitai.first { $0.id == versionId }?.galeria ?? []
        let generales = galeria ?? []
        let recetas = Dictionary(generales.compactMap { muestra in
            muestra.meta.map { (muestra.id, $0) }
        }, uniquingKeysWith: { primera, _ in primera })
        let seleccionadas = deVersion.isEmpty ? generales : deVersion.map { muestra in
            guard muestra.meta == nil, let receta = recetas[muestra.id] else { return muestra }
            return MuestraGaleria(miniatura: muestra.miniatura, grande: muestra.grande,
                                  video: muestra.video, ancho: muestra.ancho, alto: muestra.alto,
                                  nsfwLevel: muestra.nsfwLevel, tipo: muestra.tipo,
                                  meta: receta, tieneMeta: muestra.tieneMeta)
        }
        return seleccionadas.filter { $0.visible(adultos: adultos) }
    }

    /// El modelo o alguna de sus muestras visibles es para adultos.
    public func esParaAdultos(adultos: Bool) -> Bool {
        nsfw == true || muestras(adultos: adultos).contains(where: \.paraAdultos)
    }
    public var versionesCivitai: [VersionCivitai] { versiones ?? [] }

    /// Versión descrita por `revision` o, si no consta, la primera.
    public var versionActual: VersionCivitai? {
        versionesCivitai.first { $0.idVersion == revision } ?? versionesCivitai.first
    }
}

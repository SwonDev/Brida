//
//  Descargas.swift — ampliación aditiva de `modelos-control descargas`
//

import Foundation

public enum Transferencia: String, Codable, Sendable, Equatable {
    case rangos, xet, civitaiRange = "civitai-range"
}

public struct ArchivoDescarga: Codable, Sendable, Equatable {
    /// El productor real puede informar `nombre:null` cuando solo conoce el blob.
    @Requerido public var nombre: String?
    @Requerido public var bytesTotal: Int?
    public let bytesHechos: Int
    @Requerido public var sha256Esperado: String?
    public let sha256Verificado: Bool
    public let reanudable: Bool
    @Requerido public var trozoBytes: Int?
    @Requerido public var transferencia: Transferencia?

    public enum CodingKeys: String, CodingKey {
        case nombre, reanudable, transferencia
        case bytesTotal = "bytes_total"
        case bytesHechos = "bytes_hechos"
        case sha256Esperado = "sha256_esperado"
        case sha256Verificado = "sha256_verificado"
        case trozoBytes = "trozo_bytes"
    }

    public init(nombre: String?, bytesTotal: Int?, bytesHechos: Int, sha256Esperado: String?,
                sha256Verificado: Bool, reanudable: Bool = false, trozoBytes: Int? = nil,
                transferencia: Transferencia? = nil) {
        _nombre = Requerido(wrappedValue: nombre)
        _bytesTotal = Requerido(wrappedValue: bytesTotal)
        self.bytesHechos = bytesHechos
        _sha256Esperado = Requerido(wrappedValue: sha256Esperado)
        self.sha256Verificado = sha256Verificado
        self.reanudable = reanudable
        _trozoBytes = Requerido(wrappedValue: trozoBytes)
        _transferencia = Requerido(wrappedValue: transferencia)
    }
}

/// Una cola real de `modelos-control descargas` llega con `entrada` y `resumen`
/// como objetos (`{"origen","repo",…}` y `{"que","bytes","destino"}`), con
/// `creado`/`actualizado` en segundos desde 1970 y, en tareas anteriores, sin
/// `archivos`. Se aceptan ambas formas (texto u objeto) y se entregan ya como
/// texto legible; las fechas, en el formato único de la app.
public struct Descarga: Codable, Sendable, Equatable {
    public let id: String
    @Requerido public var entrada: String?
    @Requerido public var resumen: String?
    public let estado: String
    @Requerido public var mensaje: String?
    @Requerido public var bytesTotal: Int?
    @Requerido public var bytesHechos: Int?
    @Requerido public var creado: String?
    @Requerido public var actualizado: String?
    @Requerido public var ident: String?
    /// Ruta del archivo guardado; solo la traen las descargas de Civitai ya hechas.
    public let archivoDestino: String?
    public let archivos: [ArchivoDescarga]
    /// Si la cola admite pausa ahora. Ausente en colas anteriores: `false`.
    public let pausable: Bool
    /// Motivo de no pausar. La cola actual no lo envía; si llega, se muestra tal cual.
    public let motivoNoPausable: String?
    /// Datos tipados del artefacto seleccionado, conservados del plan de descarga.
    /// Evita confundir archivos distintos cuando comparten el mismo repositorio.
    public let elementoDescargado: ElementoDescargado?

    public enum CodingKeys: String, CodingKey {
        case id, entrada, resumen, estado, mensaje, ident, archivos, pausable, plan
        case archivoDestino = "archivo_destino"
        case bytesTotal = "bytes_total"
        case bytesHechos = "bytes_hechos"
        case creado, actualizado
        case motivoNoPausable = "motivo_no_pausable"
    }

    /// Adaptador tipado para otras fuentes de progreso que reutilizan la fila
    /// de descargas (por ejemplo, los trabajos `plan ejecutar` de
    /// `componentes`).
    public init(id: String, entrada: String? = nil, resumen: String?, estado: String, mensaje: String? = nil,
                bytesTotal: Int? = nil, bytesHechos: Int? = nil, creado: String? = nil,
                actualizado: String? = nil, ident: String? = nil, archivoDestino: String? = nil,
                archivos: [ArchivoDescarga] = [], pausable: Bool = false, motivoNoPausable: String? = nil) {
        self.id = id
        _entrada = Requerido(wrappedValue: entrada)
        _resumen = Requerido(wrappedValue: resumen)
        self.estado = estado
        _mensaje = Requerido(wrappedValue: mensaje)
        _bytesTotal = Requerido(wrappedValue: bytesTotal)
        _bytesHechos = Requerido(wrappedValue: bytesHechos)
        _creado = Requerido(wrappedValue: creado)
        _actualizado = Requerido(wrappedValue: actualizado)
        _ident = Requerido(wrappedValue: ident)
        self.archivoDestino = archivoDestino
        self.archivos = archivos
        self.pausable = pausable
        self.motivoNoPausable = motivoNoPausable
        self.elementoDescargado = nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        estado = try c.decode(String.self, forKey: .estado)
        let entradaLibre = try? c.decodeIfPresent(ValorLibre.self, forKey: .entrada)
        let plan = try? c.decodeIfPresent(ValorLibre.self, forKey: .plan)
        _entrada = Requerido(wrappedValue: Self.textoEntrada(entradaLibre ?? nil))
        _resumen = Requerido(wrappedValue: Self.textoResumen(try? c.decodeIfPresent(ValorLibre.self, forKey: .resumen)))
        _mensaje = Requerido(wrappedValue: try c.decodeIfPresent(String.self, forKey: .mensaje))
        _bytesTotal = Requerido(wrappedValue: try c.decodeIfPresent(Int.self, forKey: .bytesTotal))
        _bytesHechos = Requerido(wrappedValue: try c.decodeIfPresent(Int.self, forKey: .bytesHechos))
        _creado = Requerido(wrappedValue: Self.fecha(try? c.decodeIfPresent(ValorLibre.self, forKey: .creado)))
        _actualizado = Requerido(wrappedValue: Self.fecha(try? c.decodeIfPresent(ValorLibre.self, forKey: .actualizado)))
        _ident = Requerido(wrappedValue: try c.decodeIfPresent(String.self, forKey: .ident))
        archivoDestino = try? c.decodeIfPresent(String.self, forKey: .archivoDestino)
        archivos = try c.decodeIfPresent([ArchivoDescarga].self, forKey: .archivos) ?? []
        pausable = try c.decodeIfPresent(Bool.self, forKey: .pausable) ?? false
        motivoNoPausable = try? c.decodeIfPresent(String.self, forKey: .motivoNoPausable)
        elementoDescargado = ElementoDescargado(entrada: entradaLibre ?? nil, plan: plan ?? nil)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(estado, forKey: .estado)
        try c.encodeIfPresent(entrada, forKey: .entrada)
        try c.encodeIfPresent(resumen, forKey: .resumen)
        try c.encodeIfPresent(mensaje, forKey: .mensaje)
        try c.encodeIfPresent(bytesTotal, forKey: .bytesTotal)
        try c.encodeIfPresent(bytesHechos, forKey: .bytesHechos)
        try c.encodeIfPresent(creado, forKey: .creado)
        try c.encodeIfPresent(actualizado, forKey: .actualizado)
        try c.encodeIfPresent(ident, forKey: .ident)
        try c.encodeIfPresent(archivoDestino, forKey: .archivoDestino)
        try c.encode(archivos, forKey: .archivos)
        try c.encode(pausable, forKey: .pausable)
        try c.encodeIfPresent(motivoNoPausable, forKey: .motivoNoPausable)
    }

    /// Repositorio de Hugging Face que se pidió; nil si la entrada no lo nombra.
    public var repositorio: String? {
        guard origen == .hf, let destino = entrada?.dropFirst("hf:".count), destino.split(separator: "/").count == 2 else {
            return nil
        }
        return String(destino)
    }

    /// Origen de la descarga, leído del prefijo de `entrada` (`hf:` o `civitai:`).
    public var origen: OrigenDescarga? {
        let texto = (entrada ?? "").lowercased()
        if texto.hasPrefix("civitai:") { return .civitai }
        if texto.hasPrefix("hf:") { return .hf }
        return nil
    }

    /// Motivo por el que no se puede pausar, tal como lo envía el backend (ya en español).
    /// Si la cola no lo trae, un texto neutro: la app no inventa reglas propias.
    /// `nil` cuando sí admite pausa.
    public var motivoPausa: String? {
        if pausable { return nil }
        if let motivoNoPausable, !motivoNoPausable.isEmpty { return motivoNoPausable }
        return TextosZona02e.t("core.b5-descargas.servicio-local-no-indica-motivo-no")
    }

    /// Texto de `entrada`: la cadena tal cual o `origen:repo` del objeto.
    private static func textoEntrada(_ valor: ValorLibre?) -> String? {
        switch valor {
        case let .texto(texto): return texto
        case let .objeto(objeto):
            let destino = objeto["repo"]?.comoTexto ?? objeto["valor"]?.comoTexto
                ?? objeto["archivo"]?.comoTexto ?? objeto["ruta"]?.comoTexto
            guard let destino else { return objeto["origen"]?.comoTexto }
            return [objeto["origen"]?.comoTexto, destino].compactMap { $0 }.joined(separator: ":")
        default: return nil
        }
    }

    /// Texto de `resumen`: la cadena o el campo `que` del objeto.
    private static func textoResumen(_ valor: ValorLibre?) -> String? {
        switch valor {
        case let .texto(texto): return texto
        case let .objeto(objeto): return objeto["que"]?.comoTexto
        default: return nil
        }
    }

    /// La fecha tal como la da el gestor, en texto. Se escribe en el idioma de la app una sola vez, al pintarla.
    private static func fecha(_ valor: ValorLibre?) -> String? {
        switch valor {
        case let .texto(texto): return texto
        case let .numero(segundos): return String(segundos)
        default: return nil
        }
    }
}

public enum TipoElementoDescargado: String, Codable, Sendable, Equatable {
    case modelo
    case lora
}

/// Identidad de un archivo del plan. El hash/archivo son del artefacto, no de la
/// ruta donde el gestor lo guarda; las relaciones nunca comparan rutas parciales.
public struct ElementoDescargado: Codable, Sendable, Equatable {
    public let tipo: TipoElementoDescargado
    public let origen: OrigenDescarga?
    public let repositorio: String
    public let revision: String?
    public let archivo: String
    public let sha256: String?
    public let carpetaComfyUI: String
    public let formato: String?

    public var nombreVisible: String {
        let base = archivo.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? archivo
        return base.replacingOccurrences(of: ".safetensors", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ".gguf", with: "", options: .caseInsensitive)
    }

    /// Identidad instalada que publica ComfyUI para este origen, cuando puede
    /// derivarse sin usar la ruta de caché del equipo.
    public var referenciaComfyUI: String? {
        guard let origen else { return nil }
        let proveedor = origen == .hf ? "huggingface" : "civitai"
        let componentes = archivo.split(separator: "/", omittingEmptySubsequences: true)
        guard !componentes.isEmpty,
              componentes.allSatisfy({ $0 != "." && $0 != ".." }),
              !archivo.contains("\\"),
              !archivo.hasPrefix("/") else { return nil }
        return ([carpetaComfyUI, proveedor] + componentes.map(String.init)).joined(separator: "/")
    }

    fileprivate init?(entrada: ValorLibre?, plan: ValorLibre?) {
        guard case let .objeto(entradaObj)? = entrada,
              case let .objeto(planObj)? = plan,
              case let .objeto(clasificacion)? = planObj["clasificacion"],
              let repositorio = entradaObj["repo"]?.comoTexto,
              let carpeta = clasificacion["carpeta_comfyui"]?.comoTexto,
              let archivoEntrada = entradaObj["archivo"]?.comoTexto else { return nil }

        let carpetaNormalizada = carpeta.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tipo: TipoElementoDescargado
        switch carpetaNormalizada {
        case "loras": tipo = .lora
        case "checkpoints", "diffusion_models": tipo = .modelo
        default: return nil
        }

        let informacion: [ValorLibre]
        if case let .lista(lista)? = planObj["archivos_info"] {
            informacion = lista
        } else {
            informacion = []
        }
        let coincidencia = informacion.first { valor in
            guard case let .objeto(objeto) = valor else { return false }
            return objeto["ruta"]?.comoTexto == archivoEntrada
        }
        let hash = coincidencia.flatMap { valor -> String? in
            guard case let .objeto(objeto) = valor else { return nil }
            return objeto["sha256"]?.comoTexto
        }

        self.tipo = tipo
        self.origen = entradaObj["origen"]?.comoTexto.flatMap {
            OrigenDescarga(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
        self.repositorio = repositorio
        self.revision = entradaObj["revision"]?.comoTexto
        self.archivo = archivoEntrada
        self.sha256 = hash
        self.carpetaComfyUI = carpetaNormalizada
        self.formato = clasificacion["formato"]?.comoTexto
    }
}

/// Proveedor de una descarga, según el prefijo de su entrada.
public enum OrigenDescarga: String, Codable, Sendable, Equatable, CaseIterable {
    case hf, civitai
}

/// Valor JSON mínimo para leer campos cuya forma varía entre productores.
enum ValorLibre: Decodable, Sendable, Equatable {
    case texto(String)
    case numero(Double)
    case booleano(Bool)
    case objeto([String: ValorLibre])
    case lista([ValorLibre])
    case nulo

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .nulo }
        else if let v = try? c.decode(Bool.self) { self = .booleano(v) }
        else if let v = try? c.decode(Double.self) { self = .numero(v) }
        else if let v = try? c.decode(String.self) { self = .texto(v) }
        else if let v = try? c.decode([String: ValorLibre].self) { self = .objeto(v) }
        else { self = .lista(try c.decode([ValorLibre].self)) }
    }

    var comoTexto: String? {
        switch self {
        case let .texto(texto): return texto.isEmpty ? nil : texto
        case let .numero(numero): return FormatoNumeros.decimal(numero)
        default: return nil
        }
    }
}

//
//  PresentacionMapa.swift — capa pura del mapa de almacenamiento
//
//  Convierte las entradas reales de `almacenamiento --json` en bloques, reparte
//  el área con un treemap propio y decide qué etiquetas caben. Nada de esto
//  consulta red ni escribe: solo presenta lo que el backend ya informó.
//

import Foundation

/// Eje de agrupación del mapa. Los tres salen de los datos del backend; la
/// modalidad se infiere solo cuando hay evidencia en el nombre o el motor.
public enum EjeMapa: String, Sendable, CaseIterable, Identifiable {
    case modalidad, proveedor, motor

    public var id: String { rawValue }

    public var titulo: String {
        switch self {
        case .modalidad: return texto("mapa.eje.modalidad")
        case .proveedor: return texto("mapa.eje.proveedor")
        case .motor: return texto("mapa.eje.motor")
        }
    }

    private func texto(_ clave: String) -> String { FormatoNumeros.textoCatalogo(clave) }
}

/// Una entrada del backend ya interpretada para el mapa.
public struct EntradaMapa: Sendable, Equatable, Identifiable {
    public let id: String
    public let titulo: String
    public let bytes: Int64
    /// Carpeta, HF, modelo, pack, Ollama o huérfano: procedencia literal.
    public let origen: String
    public let proveedor: String
    public let motor: String?
    public let modalidad: String
    public let modelos: [String]
    /// Un único token para filtrar el Inventario (modelo si hay uno solo, motor si no).
    public let consultaInventario: String?
    /// La modalidad como la publica el servicio, para filtrar por ella.
    public let claveModalidad: String?
    /// De lo que no tiene tipo, qué es.
    public let queEs: String?

    public init(
        id: String, titulo: String, bytes: Int64, origen: String, proveedor: String,
        motor: String?, modalidad: String, modelos: [String], consultaInventario: String?,
        claveModalidad: String? = nil, queEs: String? = nil
    ) {
        self.id = id
        self.titulo = titulo
        self.bytes = bytes
        self.origen = origen
        self.proveedor = proveedor
        self.motor = motor
        self.modalidad = modalidad
        self.modelos = modelos
        self.consultaInventario = consultaInventario
        self.claveModalidad = claveModalidad
        self.queEs = queEs
    }

    func con(bytes: Int64) -> EntradaMapa {
        EntradaMapa(id: id, titulo: titulo, bytes: bytes, origen: origen, proveedor: proveedor, motor: motor,
                    modalidad: modalidad, modelos: modelos, consultaInventario: consultaInventario,
                    claveModalidad: claveModalidad, queEs: queEs)
    }
}

/// Grupo del treemap: su área es la suma exacta de sus entradas.
public struct BloqueMapa: Sendable, Equatable, Identifiable {
    public let id: String
    public let titulo: String
    public let bytes: Int64
    public let entradas: [String]
    public let motores: [String]
    public let modelos: [String]
    public let consultaInventario: String?

    public init(
        id: String, titulo: String, bytes: Int64, entradas: [String],
        motores: [String], modelos: [String], consultaInventario: String?
    ) {
        self.id = id
        self.titulo = titulo
        self.bytes = bytes
        self.entradas = entradas
        self.motores = motores
        self.modelos = modelos
        self.consultaInventario = consultaInventario
    }

    public var hijos: Int { entradas.count }
}

/// Rectángulo en puntos, con origen arriba a la izquierda.
public struct RectMapa: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var ancho: Double
    public var alto: Double

    public init(x: Double, y: Double, ancho: Double, alto: Double) {
        self.x = x
        self.y = y
        self.ancho = ancho
        self.alto = alto
    }
}

public enum PresentacionMapa {
    /// Ayuda visible en el tooltip: la modalidad nunca se inventa.
    public static var notaModalidad: String { texto("mapa.nota-modalidad") }

    private static func texto(_ clave: String) -> String { FormatoNumeros.textoCatalogo(clave) }

    // MARK: Interpretación

    /// `modalidades` dice de qué tipo es cada modelo del Inventario, por su identificador o repositorio en minúsculas, y `titulo`,
    /// cómo se llama en pantalla la modalidad que publica el servicio.
    public static func entradas(_ respuesta: RespuestaAlmacenamiento, modalidades: [String: String] = [:],
                                titulo: (String) -> String? = { _ in nil }) -> [EntradaMapa] {
        func entrada(_ dato: EntradaAlmacenamiento, origen: String) -> EntradaMapa {
            Self.entrada(dato, origen: origen, modalidades: modalidades, titulo: titulo)
        }
        // Lo que una carpeta lleva dentro y ya va en otra lista se cuenta allí: ella solo ocupa el resto.
        let listadas = (respuesta.huggingface + respuesta.modelos + respuesta.packs + respuesta.ollama).map { ($0.ruta, $0.bytes) }
        let yaListadas = Set(listadas.map(\.0))
        // Uno sin uso ya está en su lista: contarlo otra vez como huérfano doblaría su tamaño.
        let huerfanos = respuesta.huerfanos.filter { !yaListadas.contains($0.ruta) }
        let contenidas = listadas + huerfanos.map { ($0.ruta, $0.bytes) }
        var salida: [EntradaMapa] = []
        salida.append(contentsOf: respuesta.carpetas.map { carpeta in
            let dentro = contenidas.filter { $0.0 == carpeta.ruta || $0.0.hasPrefix(carpeta.ruta + "/") }.map(\.1).reduce(0, +)
            return entrada(carpeta, origen: "carpetas").con(bytes: max(0, carpeta.bytes - dentro))
        })
        salida.append(contentsOf: respuesta.huggingface.map { entrada($0, origen: "huggingface") })
        salida.append(contentsOf: respuesta.modelos.map { entrada($0, origen: "modelos") })
        salida.append(contentsOf: respuesta.packs.map { entrada($0, origen: "packs") })
        salida.append(contentsOf: respuesta.ollama.map { entrada($0, origen: "ollama") })
        salida.append(contentsOf: huerfanos.map { huerfano in
            EntradaMapa(
                id: id(huerfano.ruta, origen: "huerfanos"), titulo: huerfano.tipo, bytes: huerfano.bytes,
                origen: "huerfanos", proveedor: proveedor(origen: "huerfanos"), motor: nil,
                modalidad: texto("mapa.sin-clasificar"), modelos: [], consultaInventario: nil)
        })
        return salida
    }

    private static func entrada(_ entrada: EntradaAlmacenamiento, origen: String, modalidades: [String: String],
                                titulo nombre: (String) -> String?) -> EntradaMapa {
        let motor = entrada.usadoPor.first { $0.motor?.isEmpty == false }?.motor
        let modelos = entrada.usadoPor.compactMap { $0.modelo }
        let titulo = entrada.titulo
        let consulta: String?
        if modelos.count == 1 { consulta = modelos[0] }
        else if let motor { consulta = motor }
        else { consulta = nil }
        return EntradaMapa(
            id: id(entrada.ruta, origen: origen), titulo: titulo, bytes: entrada.bytes, origen: origen,
            proveedor: proveedor(origen: entrada.esHuerfano ? "huerfanos" : origen), motor: motor,
            modalidad: entrada.modalidad.flatMap { nombre($0) ?? propia($0) }
                ?? (entrada.clase == "datos" ? texto("mapa.datos") : nil)
                ?? ([titulo] + modelos).lazy.compactMap { modalidades[$0.lowercased()] }.first
                // Si el servicio ya ha mirado y dice qué es, no se adivina por el nombre.
                ?? (entrada.queEs == nil ? modalidad(titulo: titulo, motor: motor) : texto("mapa.sin-clasificar")),
            modelos: modelos, consultaInventario: consulta, claveModalidad: entrada.modalidad, queEs: entrada.queEs)
    }

    /// Las modalidades que nombra el propio mapa.
    private static func propia(_ clave: String) -> String? {
        switch clave {
        case "texto": texto("mapa.texto")
        case "imagen": texto("mapa.imagen")
        case "embeddings": texto("mapa.embeddings")
        case "decision": texto("mapa.decision")
        default: nil
        }
    }

    /// Una misma ruta puede venir en dos listas: la carpeta de Ollama y sus modelos.
    public static func id(_ ruta: String, origen: String) -> String { "\(origen):\(ruta)" }

    public static func proveedor(origen: String) -> String {
        switch origen {
        case "carpetas": return texto("mapa.carpetas")
        case "huggingface": return "Hugging Face"
        case "modelos": return texto("mapa.modelos-locales")
        case "packs": return "Packs"
        case "ollama": return "Ollama"
        case "huerfanos": return texto("mapa.sin-uso")
        default: return texto("mapa.otro")
        }
    }

    /// Solo clasifica con evidencia: palabras del nombre o un motor conocido.
    public static func modalidad(titulo: String, motor: String?) -> String {
        let indicios = [titulo, motor].compactMap { $0 }.joined(separator: " ").lowercased()
        if indicios.contains("embedding") || indicios.contains("reranker") { return texto("mapa.embeddings") }
        if indicios.contains("laya") || indicios.contains("decision") || indicios.contains("clasific") { return texto("mapa.decision") }
        if indicios.contains("imagen") || indicios.contains("image") { return texto("mapa.imagen") }
        let motoresDeTexto = ["llamacpp", "mlx", "mtplx", "omlx", "atomic", "strata", "ollama"]
        if let motor, motoresDeTexto.contains(where: { motor.lowercased().contains($0) }) { return texto("mapa.texto") }
        return texto("mapa.sin-clasificar")
    }

    // MARK: Agrupación

    public static func valor(_ entrada: EntradaMapa, eje: EjeMapa) -> String {
        switch eje {
        case .modalidad: return entrada.modalidad
        case .proveedor: return entrada.proveedor
        case .motor: return entrada.motor ?? texto("mapa.sin-motor")
        }
    }

    public static func bloques(_ entradas: [EntradaMapa], eje: EjeMapa) -> [BloqueMapa] {
        var grupos: [String: [EntradaMapa]] = [:]
        for entrada in entradas {
            grupos[valor(entrada, eje: eje), default: []].append(entrada)
        }
        return grupos.map { clave, miembros in
            let bytes = miembros.map(\.bytes).reduce(0, +)
            let motores = Array(Set(miembros.compactMap(\.motor))).sorted()
            let modelos = Array(Set(miembros.flatMap(\.modelos))).sorted()
            let consulta = miembros.count == 1 ? miembros[0].consultaInventario
                : (modelos.count == 1 ? modelos[0] : (motores.count == 1 ? motores[0] : nil))
            return BloqueMapa(
                id: "\(eje.rawValue)|\(clave)", titulo: clave, bytes: bytes,
                entradas: miembros.map(\.id).sorted(), motores: motores, modelos: modelos,
                consultaInventario: consulta)
        }
        .sorted { $0.bytes == $1.bytes ? $0.titulo < $1.titulo : $0.bytes > $1.bytes }
    }

    public static func total(_ bloques: [BloqueMapa]) -> Int64 {
        bloques.map(\.bytes).reduce(0, +)
    }

    // MARK: Treemap

    /// Reparto squarified: cada rectángulo cabe en el lienzo, ninguno se solapa
    /// y el área es proporcional a los bytes. Los bloques de 0 bytes no se dibujan.
    public static func layout(
        _ bloques: [BloqueMapa], ancho: Double, alto: Double
    ) -> [(bloque: BloqueMapa, rect: RectMapa)] {
        guard ancho > 0, alto > 0 else { return [] }
        let utiles = bloques.filter { $0.bytes > 0 }
            .sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
        guard !utiles.isEmpty else { return [] }

        var pendientes = utiles
        var libre = RectMapa(x: 0, y: 0, ancho: ancho, alto: alto)
        var resultado: [(bloque: BloqueMapa, rect: RectMapa)] = []

        while !pendientes.isEmpty, libre.ancho > 0, libre.alto > 0 {
            let areaLibre = libre.ancho * libre.alto
            // La escala se recalcula con los bytes QUE QUEDAN. Usar el total
            // inicial dejaba el último tercio del lienzo vacío: los bloques
            // pequeños se dibujaban con el tamaño que les tocaba en el conjunto
            // completo, no en el área libre donde se colocan.
            let bytesPendientes = Double(pendientes.map(\.bytes).reduce(0, +))
            guard bytesPendientes > 0 else { break }
            let escala = areaLibre / bytesPendientes   // puntos² por byte
            let lado = min(libre.ancho, libre.alto)
            var fila: [BloqueMapa] = [pendientes.removeFirst()]
            while let siguiente = pendientes.first {
                let actual = peorAspecto(fila, escala: escala, lado: lado)
                var candidata = fila
                candidata.append(siguiente)
                let nuevo = peorAspecto(candidata, escala: escala, lado: lado)
                if nuevo > actual { break }
                fila = candidata
                pendientes.removeFirst()
            }
            let areaFila = Double(fila.map(\.bytes).reduce(0, +)) * escala
            if libre.ancho >= libre.alto {
                let grosor = min(libre.ancho, areaFila / libre.alto)
                var y = libre.y
                for bloque in fila {
                    let altoBloque = Double(bloque.bytes) * escala / max(grosor, .ulpOfOne)
                    resultado.append((bloque, RectMapa(x: libre.x, y: y, ancho: grosor, alto: altoBloque)))
                    y += altoBloque
                }
                libre.x += grosor
                libre.ancho -= grosor
            } else {
                let grosor = min(libre.alto, areaFila / libre.ancho)
                var x = libre.x
                for bloque in fila {
                    let anchoBloque = Double(bloque.bytes) * escala / max(grosor, .ulpOfOne)
                    resultado.append((bloque, RectMapa(x: x, y: libre.y, ancho: anchoBloque, alto: grosor)))
                    x += anchoBloque
                }
                libre.y += grosor
                libre.alto -= grosor
            }
        }
        return resultado
    }

    /// Peor relación de aspecto de una fila; cuanto menor, más cuadrados.
    private static func peorAspecto(_ fila: [BloqueMapa], escala: Double, lado: Double) -> Double {
        guard !fila.isEmpty, escala > 0, lado > 0 else { return .infinity }
        let areas = fila.map { Double($0.bytes) * escala }
        let areaFila = areas.reduce(0, +)
        guard areaFila > 0, let menor = areas.min(), let mayor = areas.max(), menor > 0 else {
            return .infinity
        }
        let cuadrado = lado * lado
        return max(cuadrado * mayor / (areaFila * areaFila),
                   (areaFila * areaFila) / (cuadrado * menor))
    }
}

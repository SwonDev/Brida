//
//  InspectorComfyUI.swift — inspector estático de solo lectura para workflows de ComfyUI
//
//  Analiza archivos JSON exportados de ComfyUI (formato UI y formato API) sin
//  ejecutar código, sin red, sin descargas ni escrituras sobre el archivo original.
//  Impone topes de tamaño, profundidad JSON, nodos y conexiones, y redacta rutas
//  locales y posibles secretos antes de construir el informe.
//

import Foundation
import Synchronization

// MARK: - Tipos públicos del informe

/// Formato estructural detectado en el JSON del workflow.
public enum FormatoWorkflowComfyUI: String, Sendable, Codable, Equatable {
    case ui
    case api
    case desconocido

    public var etiqueta: String {
        switch self {
        case .ui: return "Workflow UI"
        case .api: return "Workflow API"
        case .desconocido: return TextosZona02e.t("core.inspector-comfy-ui.formato-desconocido")
        }
    }
}

/// Estado de lectura del esquema. Un esquema no reconocido o con nodos desconocidos
/// se etiqueta siempre como «Parcial», nunca como «Compatible».
public enum EstadoEsquemaComfyUI: String, Sendable, Codable, Equatable {
    case reconocido
    case parcial

    public var etiqueta: String {
        switch self {
        case .reconocido: return TextosZona02e.t("core.inspector-comfy-ui.esquema-reconocido")
        case .parcial: return TextosZona02e.t("core.inspector-comfy-ui.parcial")
        }
    }
}

/// Entrada ligera del inventario local de Brida usada para contrastar modelos nombrados.
public struct EntradaInventarioComfyUI: Sendable, Equatable, Hashable {
    public let id: String
    public let nombre: String
    public let nombreArchivo: String?

    public init(id: String, nombre: String, nombreArchivo: String? = nil) {
        self.id = id
        self.nombre = nombre
        self.nombreArchivo = nombreArchivo
    }
}

/// Resultado de contrastar un modelo nombrado en el workflow contra el inventario local.
/// Solo el nombre de archivo exacto autoriza «Presente»; una coincidencia por raíz
/// (por ejemplo, distinta extensión) se etiqueta como «Posible coincidencia».
public enum EstadoModeloComfyUI: Sendable, Codable, Equatable {
    case presente(coincidencia: String)
    case posibleCoincidencia(coincidencia: String)
    case ausente

    public var estaPresente: Bool {
        if case .presente = self { return true }
        return false
    }

    public var etiqueta: String {
        switch self {
        case .presente: return TextosZona02e.t("core.inspector-comfy-ui.presente")
        case .posibleCoincidencia: return TextosZona02e.t("core.inspector-comfy-ui.posible-coincidencia")
        case .ausente: return TextosZona02e.t("core.inspector-comfy-ui.ausente")
        }
    }

    public var coincidencia: String? {
        switch self {
        case .presente(let texto), .posibleCoincidencia(let texto): return texto
        case .ausente: return nil
        }
    }
}

/// Modelo referenciado por un nodo del workflow.
public struct ModeloNombradoComfyUI: Identifiable, Sendable, Codable, Equatable {
    public let id: String
    public let nombre: String
    public let rol: String
    public let nodoId: String
    public let nodoTipo: String
    public let estado: EstadoModeloComfyUI

    public init(id: String, nombre: String, rol: String, nodoId: String, nodoTipo: String, estado: EstadoModeloComfyUI) {
        self.id = id
        self.nombre = nombre
        self.rol = rol
        self.nodoId = nodoId
        self.nodoTipo = nodoTipo
        self.estado = estado
    }
}

extension ModeloNombradoComfyUI {
    /// Texto para «Buscar»: nombre de archivo sin carpetas ni extensión.
    public var terminoBusqueda: String {
        let base = (nombre as NSString).lastPathComponent
        let sinExtension = (base as NSString).deletingPathExtension
        return sinExtension.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Parámetro extraído de un nodo, ya redactado y acotado en longitud.
public struct ParametroComfyUI: Identifiable, Sendable, Codable, Equatable {
    public let id: String
    public let nodoId: String
    public let nodoTipo: String
    public let nombre: String
    public let valor: String
    public let reconocido: Bool

    public init(id: String, nodoId: String, nodoTipo: String, nombre: String, valor: String, reconocido: Bool) {
        self.id = id
        self.nodoId = nodoId
        self.nodoTipo = nodoTipo
        self.nombre = nombre
        self.valor = valor
        self.reconocido = reconocido
    }
}

/// Nodo individual del grafo de ComfyUI.
public struct NodoComfyUI: Identifiable, Sendable, Codable, Equatable {
    public let id: String
    public let tipo: String
    public let titulo: String?
    public let categoria: String
    public let conocido: Bool
    /// El tipo figura en la lista curada del backend (plantillas curadas de ComfyUI).
    public let enListaCurada: Bool
    public let entradas: Int
    public let salidas: Int

    public init(
        id: String,
        tipo: String,
        titulo: String?,
        categoria: String,
        conocido: Bool,
        enListaCurada: Bool = false,
        entradas: Int,
        salidas: Int
    ) {
        self.id = id
        self.tipo = tipo
        self.titulo = titulo
        self.categoria = categoria
        self.conocido = conocido
        self.enListaCurada = enListaCurada
        self.entradas = entradas
        self.salidas = salidas
    }

    /// Un nodo sin definición nativa solo queda resuelto si la lista curada lo cubre.
    public var sinResolver: Bool { !conocido && !enListaCurada }
}

/// Arista dirigida entre dos nodos del grafo.
public struct ConexionComfyUI: Identifiable, Sendable, Codable, Equatable {
    public let id: String
    public let origenNodoId: String
    public let origenTipo: String
    public let origenSlot: Int
    public let destinoNodoId: String
    public let destinoTipo: String
    public let destinoSlot: Int
    public let tipoDato: String

    public init(
        id: String,
        origenNodoId: String,
        origenTipo: String,
        origenSlot: Int,
        destinoNodoId: String,
        destinoTipo: String,
        destinoSlot: Int,
        tipoDato: String
    ) {
        self.id = id
        self.origenNodoId = origenNodoId
        self.origenTipo = origenTipo
        self.origenSlot = origenSlot
        self.destinoNodoId = destinoNodoId
        self.destinoTipo = destinoTipo
        self.destinoSlot = destinoSlot
        self.tipoDato = tipoDato
    }

    public var resumenLegible: String {
        "\(origenTipo) (#\(origenNodoId)) → \(destinoTipo) (#\(destinoNodoId)) [\(tipoDato)]"
    }
}

/// Recurso faltante o limitación detectada durante la inspección estática.
public struct RecursoAusenteComfyUI: Identifiable, Sendable, Codable, Equatable {
    public enum Tipo: String, Sendable, Codable, Equatable {
        case modeloAusente
        case nodoDesconocido
        case archivoEntrada
        case esquemaNoReconocido

        public var etiqueta: String {
            switch self {
            case .modeloAusente: return TextosZona02e.t("core.inspector-comfy-ui.modelo-ausente")
            case .nodoDesconocido: return TextosZona02e.t("core.inspector-comfy-ui.nodo-desconocido")
            case .archivoEntrada: return TextosZona02e.t("core.inspector-comfy-ui.archivo-entrada")
            case .esquemaNoReconocido: return TextosZona02e.t("core.inspector-comfy-ui.esquema-no-reconocido")
            }
        }
    }

    public let id: String
    public let tipo: Tipo
    public let nombre: String
    public let detalle: String

    public init(id: String, tipo: Tipo, nombre: String, detalle: String) {
        self.id = id
        self.tipo = tipo
        self.nombre = nombre
        self.detalle = detalle
    }
}

/// Informe completo de solo lectura generado por el inspector estático.
public struct InformeWorkflowComfyUI: Sendable, Codable, Equatable {
    public let nombreArchivo: String
    public let formato: FormatoWorkflowComfyUI
    public let versionDeclarada: String?
    public let estadoEsquema: EstadoEsquemaComfyUI
    public let motivosParcial: [String]
    public let nodos: [NodoComfyUI]
    public let conexiones: [ConexionComfyUI]
    public let nodosDesconocidos: [String]
    public let modelos: [ModeloNombradoComfyUI]
    public let parametrosReconocidos: [ParametroComfyUI]
    public let parametrosNoReconocidos: [ParametroComfyUI]
    public let recursosAusentes: [RecursoAusenteComfyUI]
    public let cadenasRedactadas: Int
    public let bytesAnalizados: Int

    public init(
        nombreArchivo: String,
        formato: FormatoWorkflowComfyUI,
        versionDeclarada: String?,
        estadoEsquema: EstadoEsquemaComfyUI,
        motivosParcial: [String],
        nodos: [NodoComfyUI],
        conexiones: [ConexionComfyUI],
        nodosDesconocidos: [String],
        modelos: [ModeloNombradoComfyUI],
        parametrosReconocidos: [ParametroComfyUI],
        parametrosNoReconocidos: [ParametroComfyUI],
        recursosAusentes: [RecursoAusenteComfyUI],
        cadenasRedactadas: Int,
        bytesAnalizados: Int
    ) {
        self.nombreArchivo = nombreArchivo
        self.formato = formato
        self.versionDeclarada = versionDeclarada
        self.estadoEsquema = estadoEsquema
        self.motivosParcial = motivosParcial
        self.nodos = nodos
        self.conexiones = conexiones
        self.nodosDesconocidos = nodosDesconocidos
        self.modelos = modelos
        self.parametrosReconocidos = parametrosReconocidos
        self.parametrosNoReconocidos = parametrosNoReconocidos
        self.recursosAusentes = recursosAusentes
        self.cadenasRedactadas = cadenasRedactadas
        self.bytesAnalizados = bytesAnalizados
    }
}

extension InformeWorkflowComfyUI {
    /// Nodos que ni el motor nativo ni la lista curada reconocen.
    public var nodosSinResolver: [NodoComfyUI] { nodos.filter(\.sinResolver) }

    /// Un workflow se puede guardar como plantilla solo si está listo para ejecutarse: esquema
    /// reconocido, todos los nodos resueltos, ningún modelo ausente y sin datos redactados (una
    /// ruta o clave redactada impediría reutilizarlo tal cual).
    public var validado: Bool {
        formato != .desconocido
            && estadoEsquema == .reconocido
            && nodosSinResolver.isEmpty
            && !modelos.contains { $0.estado == .ausente }
            && cadenasRedactadas == 0
    }
}

/// Límites defensivos contra archivos hostiles o desproporcionados.
public struct LimitesInspectorComfyUI: Sendable, Equatable {
    public let maxBytes: Int
    public let maxProfundidad: Int
    public let maxNodos: Int
    public let maxConexiones: Int
    public let maxLongitudCadena: Int

    public static let estandar = LimitesInspectorComfyUI(
        maxBytes: 4 * 1024 * 1024,
        maxProfundidad: 32,
        maxNodos: 500,
        maxConexiones: 2_000,
        maxLongitudCadena: 2_000
    )

    public init(
        maxBytes: Int,
        maxProfundidad: Int,
        maxNodos: Int,
        maxConexiones: Int,
        maxLongitudCadena: Int
    ) {
        self.maxBytes = maxBytes
        self.maxProfundidad = maxProfundidad
        self.maxNodos = maxNodos
        self.maxConexiones = maxConexiones
        self.maxLongitudCadena = maxLongitudCadena
    }
}

/// Errores tipados del inspector estático.
public enum ErrorInspectorComfyUI: Error, Sendable, Equatable, LocalizedError {
    case archivoNoLegible(String)
    case archivoNoRegular
    case archivoDemasiadoGrande(bytes: Int, maximo: Int)
    case jsonDemasiadoProfundo(maximo: Int)
    case jsonInvalido(String)
    case estructuraNoReconocida
    case demasiadosNodos(cantidad: Int, maximo: Int)
    case demasiadasConexiones(cantidad: Int, maximo: Int)

    public var errorDescription: String? {
        switch self {
        case .archivoNoLegible(let detalle):
            return TextosZona02e.t("core.inspector-comfy-ui.no-pudo-leer-archivo-seleccionado", detalle)
        case .archivoNoRegular:
            return TextosZona02e.t("core.inspector-comfy-ui.elemento-seleccionado-no-es-archivo-regular")
        case .archivoDemasiadoGrande(let bytes, let maximo):
            return TextosZona02e.t("core.inspector-comfy-ui.archivo-supera-limite-permitido-bytes-bytes", bytes, maximo)
        case .jsonDemasiadoProfundo(let maximo):
            return TextosZona02e.t("core.inspector-comfy-ui.archivo-supera-profundidad-maxima-segura-niveles", maximo)
        case .jsonInvalido(let detalle):
            return TextosZona02e.t("core.inspector-comfy-ui.brida-no-puede-leer-este-archivo", detalle)
        case .estructuraNoReconocida:
            return TextosZona02e.t("core.inspector-comfy-ui.archivo-no-corresponde-flujo-exportado-comfyui")
        case .demasiadosNodos(let cantidad, let maximo):
            return TextosZona02e.t("core.inspector-comfy-ui.workflow-contiene-demasiados-nodos", cantidad, maximo)
        case .demasiadasConexiones(let cantidad, let maximo):
            return TextosZona02e.t("core.inspector-comfy-ui.workflow-contiene-demasiadas-conexiones", cantidad, maximo)
        }
    }
}

// MARK: - Motor estático

public enum InspectorComfyUI {
    /// Lee un archivo local elegido por el usuario en modo estrictamente solo lectura,
    /// verificando tipo y tamaño antes de cargar los bytes en memoria.
    public static func inspeccionarArchivo(
        en url: URL,
        inventario: [EntradaInventarioComfyUI] = [],
        limites: LimitesInspectorComfyUI = .estandar
    ) -> Result<InformeWorkflowComfyUI, ErrorInspectorComfyUI> {
        do {
            let valores = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard valores.isRegularFile == true, valores.isSymbolicLink != true else {
                return .failure(.archivoNoRegular)
            }
            if let tamano = valores.fileSize, tamano > limites.maxBytes {
                return .failure(.archivoDemasiadoGrande(bytes: tamano, maximo: limites.maxBytes))
            }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let datos = try handle.read(upToCount: limites.maxBytes + 1) ?? Data()
            if datos.count > limites.maxBytes {
                return .failure(.archivoDemasiadoGrande(bytes: datos.count, maximo: limites.maxBytes))
            }
            return inspeccionar(
                datos: datos,
                nombreArchivo: url.lastPathComponent,
                inventario: inventario,
                limites: limites
            )
        } catch {
            return .failure(.archivoNoLegible(error.localizedDescription))
        }
    }

    /// Inspecciona estáticamente un buffer JSON de ComfyUI.
    public static func inspeccionar(
        datos: Data,
        nombreArchivo: String,
        inventario: [EntradaInventarioComfyUI] = [],
        limites: LimitesInspectorComfyUI = .estandar
    ) -> Result<InformeWorkflowComfyUI, ErrorInspectorComfyUI> {
        guard datos.count <= limites.maxBytes else {
            return .failure(.archivoDemasiadoGrande(bytes: datos.count, maximo: limites.maxBytes))
        }
        guard !datos.isEmpty else {
            return .failure(.jsonInvalido(TextosZona02e.t("core.inspector-comfy-ui.esta-vacio")))
        }
        if !validarProfundidadJSON(datos, maximo: limites.maxProfundidad) {
            return .failure(.jsonDemasiadoProfundo(maximo: limites.maxProfundidad))
        }

        let objetoRaiz: Any
        do {
            objetoRaiz = try JSONSerialization.jsonObject(with: datos, options: [])
        } catch {
            return .failure(.jsonInvalido(TextosZona02e.t("core.inspector-comfy-ui.datos-estan-incompletos-o-mal-formados")))
        }

        guard let diccionarioCrudo = objetoRaiz as? [String: Any] else {
            return .failure(.estructuraNoReconocida)
        }

        // Redacción central: ninguna cadena del JSON (en cualquier nivel) llega sin
        // redactar a la vista ni al informe exportado, incluidos campos no estándar.
        var redaccionesArbol = 0
        let diccionario = redactarArbol(
            diccionarioCrudo,
            profundidad: 0,
            limites: limites,
            redacciones: &redaccionesArbol
        ) as? [String: Any] ?? [:]
        var camposNoEstandar: [ParametroComfyUI] = []
        recopilarCamposNoEstandar(
            diccionarioCrudo,
            prefijo: "",
            profundidad: 0,
            limites: limites,
            parametros: &camposNoEstandar
        )

        let nombreLimpio = sanitizarNombreArchivo(nombreArchivo, limites: limites)
        if let nodosCrudos = diccionario["nodes"] as? [[String: Any]] {
            return inspeccionarFormatoUI(
                raiz: diccionario,
                nodosCrudos: nodosCrudos,
                nombreArchivo: nombreLimpio,
                bytesAnalizados: datos.count,
                inventario: inventario,
                limites: limites,
                redaccionesArbol: redaccionesArbol,
                camposNoEstandar: camposNoEstandar
            )
        }

        if esFormatoAPI(diccionario) {
            return inspeccionarFormatoAPI(
                raiz: diccionario,
                nombreArchivo: nombreLimpio,
                bytesAnalizados: datos.count,
                inventario: inventario,
                limites: limites,
                redaccionesArbol: redaccionesArbol,
                camposNoEstandar: camposNoEstandar
            )
        }

        return .failure(.estructuraNoReconocida)
    }

    /// Marca los nodos cuyo tipo figura en la lista curada del backend y explica en el recurso ausente
    /// si existe o no. Solo cambia la clasificación; el informe sigue siendo el mismo.
    public static func marcarListaCurada(
        _ informe: InformeWorkflowComfyUI,
        listaCurada: Set<String>
    ) -> InformeWorkflowComfyUI {
        let nodos = informe.nodos.map { nodo -> NodoComfyUI in
            NodoComfyUI(
                id: nodo.id,
                tipo: nodo.tipo,
                titulo: nodo.titulo,
                categoria: nodo.categoria,
                conocido: nodo.conocido,
                enListaCurada: listaCurada.contains(nodo.tipo),
                entradas: nodo.entradas,
                salidas: nodo.salidas
            )
        }
        let recursos = informe.recursosAusentes.map { recurso -> RecursoAusenteComfyUI in
            guard recurso.tipo == .nodoDesconocido else { return recurso }
            let enLista = listaCurada.contains(recurso.nombre)
            let detalle = enLista
                ? TextosZona02e.t("core.inspector-comfy-ui.figura-lista-curada-brida-sus-plantillas")
                : TextosZona02e.t("core.inspector-comfy-ui.no-figura-lista-curada-brida-no")
            return RecursoAusenteComfyUI(id: recurso.id, tipo: recurso.tipo, nombre: recurso.nombre, detalle: detalle)
        }
        return InformeWorkflowComfyUI(
            nombreArchivo: informe.nombreArchivo,
            formato: informe.formato,
            versionDeclarada: informe.versionDeclarada,
            estadoEsquema: informe.estadoEsquema,
            motivosParcial: informe.motivosParcial,
            nodos: nodos,
            conexiones: informe.conexiones,
            nodosDesconocidos: informe.nodosDesconocidos,
            modelos: informe.modelos,
            parametrosReconocidos: informe.parametrosReconocidos,
            parametrosNoReconocidos: informe.parametrosNoReconocidos,
            recursosAusentes: recursos,
            cadenasRedactadas: informe.cadenasRedactadas,
            bytesAnalizados: informe.bytesAnalizados
        )
    }

    /// Serializa el informe (ya redactado) a JSON legible para exportación explícita.
    public static func exportarJSON(_ informe: InformeWorkflowComfyUI) throws -> Data {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try codificador.encode(informe)
    }

    /// Redacta rutas locales, credenciales en URL y patrones de secretos o claves.
    public static func redactarCadena(_ texto: String, clave: String? = nil) -> (texto: String, redactada: Bool) {
        if texto == marcaSecreto || texto == marcaRuta { return (texto, false) }
        if let clave, esClaveSensible(clave) {
            return (marcaSecreto, true)
        }
        let recortado = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !recortado.isEmpty else { return (texto, false) }

        if contieneSecreto(recortado) {
            return (marcaSecreto, true)
        }
        if pareceRutaLocal(recortado) {
            return (marcaRuta, true)
        }
        return (texto, false)
    }

    // MARK: - Escaneo defensivo O(n) de profundidad JSON

    private static func validarProfundidadJSON(_ datos: Data, maximo: Int) -> Bool {
        var profundidad = 0
        var enCadena = false
        var escapado = false

        for byte in datos {
            if enCadena {
                if escapado {
                    escapado = false
                } else if byte == UInt8(ascii: "\\") {
                    escapado = true
                } else if byte == UInt8(ascii: "\"") {
                    enCadena = false
                }
                continue
            }

            switch byte {
            case UInt8(ascii: "\""):
                enCadena = true
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                profundidad += 1
                if profundidad > maximo { return false }
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                profundidad = max(0, profundidad - 1)
            default:
                break
            }
        }
        return true
    }

    // MARK: - Formato UI

    private static let versionesUIConocidas: Set<String> = ["0.4", "1", "1.0"]
    private static let clavesRaizUIConocidas: Set<String> = [
        "id", "revision", "last_node_id", "last_link_id", "nodes", "links",
        "groups", "config", "extra", "version", "definitions", "state", "reroutes",
    ]

    private static func inspeccionarFormatoUI(
        raiz: [String: Any],
        nodosCrudos: [[String: Any]],
        nombreArchivo: String,
        bytesAnalizados: Int,
        inventario: [EntradaInventarioComfyUI],
        limites: LimitesInspectorComfyUI,
        redaccionesArbol: Int,
        camposNoEstandar: [ParametroComfyUI]
    ) -> Result<InformeWorkflowComfyUI, ErrorInspectorComfyUI> {
        guard nodosCrudos.count <= limites.maxNodos else {
            return .failure(.demasiadosNodos(cantidad: nodosCrudos.count, maximo: limites.maxNodos))
        }

        let linksCrudos = raiz["links"] as? [Any] ?? []
        guard linksCrudos.count <= limites.maxConexiones else {
            return .failure(.demasiadasConexiones(cantidad: linksCrudos.count, maximo: limites.maxConexiones))
        }

        let versionDeclarada = extraerVersion(raiz["version"], limites: limites)
        var motivosParcial: [String] = []
        var recursosAusentes: [RecursoAusenteComfyUI] = []

        if let version = versionDeclarada {
            if !versionesUIConocidas.contains(version) {
                motivosParcial.append(TextosZona02e.t("core.inspector-comfy-ui.version-esquema-ui-no-reconocida", version))
                recursosAusentes.append(RecursoAusenteComfyUI(
                    id: "esquema-version-\(version)",
                    tipo: .esquemaNoReconocido,
                    nombre: TextosZona02e.t("core.inspector-comfy-ui.version", version),
                    detalle: TextosZona02e.t("core.inspector-comfy-ui.inspector-solo-reconoce-versiones-esquema-ui")
                ))
            }
        } else {
            motivosParcial.append(TextosZona02e.t("core.inspector-comfy-ui.archivo-ui-no-declara-version-esquema"))
            recursosAusentes.append(RecursoAusenteComfyUI(
                id: "esquema-sin-version",
                tipo: .esquemaNoReconocido,
                nombre: TextosZona02e.t("core.inspector-comfy-ui.version-no-declarada"),
                detalle: TextosZona02e.t("core.inspector-comfy-ui.falta-campo-version-raiz-workflow-ui")
            ))
        }

        let clavesDesconocidas = raiz.keys.filter { !clavesRaizUIConocidas.contains($0) }.sorted()
        if !clavesDesconocidas.isEmpty {
            let lista = clavesDesconocidas
                .map { redactarYAcotar($0, clave: nil, maxLongitud: limites.maxLongitudCadena).texto }
                .joined(separator: ", ")
            motivosParcial.append(TextosZona02e.t("core.inspector-comfy-ui.campos-raiz-no-reconocidos", lista))
            recursosAusentes.append(RecursoAusenteComfyUI(
                id: "esquema-claves-\(lista)",
                tipo: .esquemaNoReconocido,
                nombre: TextosZona02e.t("core.inspector-comfy-ui.campos-esquema-desconocidos"),
                detalle: lista
            ))
        }

        var nodos: [NodoComfyUI] = []
        var tiposPorId: [String: String] = [:]
        var desconocidosSet: Set<String> = []
        var modelos: [ModeloNombradoComfyUI] = []
        var parametrosReconocidos: [ParametroComfyUI] = []
        var parametrosNoReconocidos: [ParametroComfyUI] = []
        var cadenasRedactadas = redaccionesArbol

        for (indice, nodoDict) in nodosCrudos.enumerated() {
            let idCrudo = cadenaDeId(nodoDict["id"]) ?? "nodo-\(indice + 1)"
            let (id, idRedactada) = redactarYAcotar(idCrudo, clave: "id", maxLongitud: limites.maxLongitudCadena)
            if idRedactada { cadenasRedactadas += 1 }
            let tipoCrudo = (nodoDict["type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? TextosZona02e.t("core.inspector-comfy-ui.desconocido")
            let (tipo, tipoRedactado) = redactarYAcotar(tipoCrudo, clave: "type", maxLongitud: limites.maxLongitudCadena)
            if tipoRedactado { cadenasRedactadas += 1 }
            let tituloCrudo = (nodoDict["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            var tituloLimpio: String?
            if let tituloCrudo, !tituloCrudo.isEmpty {
                let (texto, redactada) = redactarYAcotar(tituloCrudo, clave: "title", maxLongitud: limites.maxLongitudCadena)
                if redactada { cadenasRedactadas += 1 }
                tituloLimpio = texto
            }

            let definicion = catalogoNodos[tipo]
            let conocido = definicion != nil
            if !conocido {
                desconocidosSet.insert(tipo)
            }

            let entradas = (nodoDict["inputs"] as? [Any])?.count ?? 0
            let salidas = (nodoDict["outputs"] as? [Any])?.count ?? 0

            nodos.append(NodoComfyUI(
                id: id,
                tipo: tipo,
                titulo: tituloLimpio,
                categoria: definicion?.categoria ?? TextosZona02e.t("core.inspector-comfy-ui.personalizado-desconocido"),
                conocido: conocido,
                entradas: entradas,
                salidas: salidas
            ))
            tiposPorId[id] = tipo

            if let widgets = nodoDict["widgets_values"] as? [Any] {
                procesarWidgetsUI(
                    widgets: widgets,
                    nodoId: id,
                    nodoTipo: tipo,
                    definicion: definicion,
                    inventario: inventario,
                    limites: limites,
                    modelos: &modelos,
                    reconocidos: &parametrosReconocidos,
                    noReconocidos: &parametrosNoReconocidos,
                    recursosAusentes: &recursosAusentes,
                    cadenasRedactadas: &cadenasRedactadas
                )
            }
        }

        var conexiones: [ConexionComfyUI] = []
        for (indice, linkAny) in linksCrudos.enumerated() {
            guard let link = linkAny as? [Any], link.count >= 5 else { continue }
            let linkId = redactarYAcotar(
                cadenaDeId(link[0]) ?? "\(indice + 1)", clave: "id", maxLongitud: limites.maxLongitudCadena
            ).texto
            let origenId = redactarYAcotar(
                cadenaDeId(link[1]) ?? "?", clave: "id", maxLongitud: limites.maxLongitudCadena
            ).texto
            let origenSlot = enteroDe(link[2]) ?? 0
            let destinoId = redactarYAcotar(
                cadenaDeId(link[3]) ?? "?", clave: "id", maxLongitud: limites.maxLongitudCadena
            ).texto
            let destinoSlot = enteroDe(link[4]) ?? 0
            let tipoDatoCrudo = (link.count >= 6 ? (link[5] as? String) : nil) ?? "DATO"
            let tipoDato = redactarYAcotar(
                tipoDatoCrudo, clave: nil, maxLongitud: limites.maxLongitudCadena
            ).texto

            conexiones.append(ConexionComfyUI(
                id: linkId,
                origenNodoId: origenId,
                origenTipo: tiposPorId[origenId] ?? TextosZona02e.t("core.inspector-comfy-ui.nodo", origenId),
                origenSlot: origenSlot,
                destinoNodoId: destinoId,
                destinoTipo: tiposPorId[destinoId] ?? TextosZona02e.t("core.inspector-comfy-ui.nodo", destinoId),
                destinoSlot: destinoSlot,
                tipoDato: tipoDato
            ))
        }

        return .success(ensamblarInforme(
            nombreArchivo: nombreArchivo,
            formato: .ui,
            versionDeclarada: versionDeclarada,
            motivosParcialIniciales: motivosParcial,
            nodos: nodos,
            conexiones: conexiones,
            desconocidosSet: desconocidosSet,
            modelos: modelos,
            parametrosReconocidos: parametrosReconocidos,
            parametrosNoReconocidos: parametrosNoReconocidos,
            recursosAusentesIniciales: recursosAusentes,
            camposNoEstandar: camposNoEstandar,
            cadenasRedactadas: cadenasRedactadas,
            bytesAnalizados: bytesAnalizados
        ))
    }

    // MARK: - Formato API

    private static func esFormatoAPI(_ raiz: [String: Any]) -> Bool {
        guard !raiz.isEmpty else { return false }
        var nodosValidos = 0
        for valor in raiz.values {
            guard let entrada = valor as? [String: Any] else { return false }
            guard let classType = entrada["class_type"] as? String, !classType.isEmpty else { return false }
            guard entrada["inputs"] is [String: Any] else { return false }
            nodosValidos += 1
        }
        return nodosValidos > 0
    }

    private static func inspeccionarFormatoAPI(
        raiz: [String: Any],
        nombreArchivo: String,
        bytesAnalizados: Int,
        inventario: [EntradaInventarioComfyUI],
        limites: LimitesInspectorComfyUI,
        redaccionesArbol: Int,
        camposNoEstandar: [ParametroComfyUI]
    ) -> Result<InformeWorkflowComfyUI, ErrorInspectorComfyUI> {
        guard raiz.count <= limites.maxNodos else {
            return .failure(.demasiadosNodos(cantidad: raiz.count, maximo: limites.maxNodos))
        }

        let entradasOrdenadas = raiz.keys.sorted { lhs, rhs in
            if let a = Int(lhs), let b = Int(rhs) { return a < b }
            return lhs < rhs
        }

        var tiposPorId: [String: String] = [:]
        for clave in entradasOrdenadas {
            if let dict = raiz[clave] as? [String: Any], let tipo = dict["class_type"] as? String {
                let idLimpio = redactarYAcotar(clave, clave: "id", maxLongitud: limites.maxLongitudCadena).texto
                let tipoLimpio = redactarYAcotar(tipo, clave: "type", maxLongitud: limites.maxLongitudCadena).texto
                tiposPorId[idLimpio] = tipoLimpio
            }
        }

        var nodos: [NodoComfyUI] = []
        var conexiones: [ConexionComfyUI] = []
        var desconocidosSet: Set<String> = []
        var modelos: [ModeloNombradoComfyUI] = []
        var parametrosReconocidos: [ParametroComfyUI] = []
        var parametrosNoReconocidos: [ParametroComfyUI] = []
        var recursosAusentes: [RecursoAusenteComfyUI] = []
        var cadenasRedactadas = redaccionesArbol
        var conexionesPorOrigen: [String: Int] = [:]

        for nodoIdCrudo in entradasOrdenadas {
            guard let dict = raiz[nodoIdCrudo] as? [String: Any] else { continue }
            let nodoId = redactarYAcotar(nodoIdCrudo, clave: "id", maxLongitud: limites.maxLongitudCadena).texto
            let tipoCrudo = (dict["class_type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? TextosZona02e.t("core.inspector-comfy-ui.desconocido")
            let tipo = redactarYAcotar(tipoCrudo, clave: "type", maxLongitud: limites.maxLongitudCadena).texto
            let meta = dict["_meta"] as? [String: Any]
            let tituloCrudo = (meta?["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            var tituloLimpio: String?
            if let tituloCrudo, !tituloCrudo.isEmpty {
                let (texto, redactada) = redactarYAcotar(tituloCrudo, clave: "title", maxLongitud: limites.maxLongitudCadena)
                if redactada { cadenasRedactadas += 1 }
                tituloLimpio = texto
            }

            let definicion = catalogoNodos[tipo]
            let conocido = definicion != nil
            if !conocido {
                desconocidosSet.insert(tipo)
            }

            let inputs = dict["inputs"] as? [String: Any] ?? [:]
            var conteoEntradas = 0

            for clave in inputs.keys.sorted() {
                guard let valor = inputs[clave] else { continue }
                let claveLimpia = redactarYAcotar(clave, clave: nil, maxLongitud: limites.maxLongitudCadena).texto

                // En formato API, una conexión es un array de dos elementos: [nodoOrigenId, slotOrigen].
                if let referencia = valor as? [Any],
                   referencia.count == 2,
                   let origenIdCrudo = cadenaDeId(referencia[0]),
                   let origenSlot = enteroDe(referencia[1]),
                   tiposPorId[redactarYAcotar(origenIdCrudo, clave: "id", maxLongitud: limites.maxLongitudCadena).texto] != nil
                {
                    let origenId = redactarYAcotar(origenIdCrudo, clave: "id", maxLongitud: limites.maxLongitudCadena).texto
                    conteoEntradas += 1
                    conexionesPorOrigen[origenId, default: 0] += 1
                    let conexionId = "\(origenId):\(origenSlot)->\(nodoId):\(claveLimpia)"
                    conexiones.append(ConexionComfyUI(
                        id: conexionId,
                        origenNodoId: origenId,
                        origenTipo: tiposPorId[origenId] ?? TextosZona02e.t("core.inspector-comfy-ui.nodo", origenId),
                        origenSlot: origenSlot,
                        destinoNodoId: nodoId,
                        destinoTipo: tipo,
                        destinoSlot: conteoEntradas - 1,
                        tipoDato: claveLimpia.uppercased()
                    ))
                    if conexiones.count > limites.maxConexiones {
                        return .failure(.demasiadasConexiones(cantidad: conexiones.count, maximo: limites.maxConexiones))
                    }
                    continue
                }

                // Modelo nombrado por clave conocida o extensión de pesos.
                if let textoValor = valor as? String,
                   let rol = rolDeModeloParaClave(clave, nodoTipo: tipo, valor: textoValor)
                {
                    let (nombreModelo, teniaRuta) = extraerNombreModeloSeguro(textoValor)
                    if teniaRuta { cadenasRedactadas += 1 }
                    let estado = contrastarModelo(nombreModelo, inventario: inventario)
                    modelos.append(ModeloNombradoComfyUI(
                        id: "\(nodoId):\(clave):\(nombreModelo)",
                        nombre: nombreModelo,
                        rol: rol,
                        nodoId: nodoId,
                        nodoTipo: tipo,
                        estado: estado
                    ))
                    continue
                }

                // Archivo de entrada externo (p. ej. LoadImage).
                if tipo == "LoadImage", clave == "image", let textoValor = valor as? String {
                    let (redactado, fueRedactado) = redactarYAcotar(textoValor, clave: clave, maxLongitud: limites.maxLongitudCadena)
                    if fueRedactado { cadenasRedactadas += 1 }
                    recursosAusentes.append(RecursoAusenteComfyUI(
                        id: "entrada-\(nodoId)-\(clave)",
                        tipo: .archivoEntrada,
                        nombre: redactado,
                        detalle: TextosZona02e.t("core.inspector-comfy-ui.imagen-referenciada-por-no-esta-incrustada", tipo, nodoId)
                    ))
                }

                let cadenaCruda = formatearValorParametro(valor)
                let (valorLimpio, fueRedactado) = redactarYAcotar(cadenaCruda, clave: clave, maxLongitud: limites.maxLongitudCadena)
                if fueRedactado { cadenasRedactadas += 1 }

                let esReconocido = parametrosConocidosGlobales.contains(clave)
                    || (definicion?.widgets.contains(clave) ?? false)
                let parametro = ParametroComfyUI(
                    id: "\(nodoId):\(claveLimpia)",
                    nodoId: nodoId,
                    nodoTipo: tipo,
                    nombre: claveLimpia,
                    valor: valorLimpio,
                    reconocido: esReconocido
                )
                if esReconocido {
                    parametrosReconocidos.append(parametro)
                } else {
                    parametrosNoReconocidos.append(parametro)
                }
            }

            nodos.append(NodoComfyUI(
                id: nodoId,
                tipo: tipo,
                titulo: tituloLimpio,
                categoria: definicion?.categoria ?? TextosZona02e.t("core.inspector-comfy-ui.personalizado-desconocido"),
                conocido: conocido,
                entradas: conteoEntradas,
                salidas: 0
            ))
        }

        // Actualiza el conteo de salidas conocidas por nodo.
        nodos = nodos.map { nodo in
            NodoComfyUI(
                id: nodo.id,
                tipo: nodo.tipo,
                titulo: nodo.titulo,
                categoria: nodo.categoria,
                conocido: nodo.conocido,
                entradas: nodo.entradas,
                salidas: conexionesPorOrigen[nodo.id] ?? 0
            )
        }

        return .success(ensamblarInforme(
            nombreArchivo: nombreArchivo,
            formato: .api,
            versionDeclarada: nil,
            motivosParcialIniciales: [],
            nodos: nodos,
            conexiones: conexiones,
            desconocidosSet: desconocidosSet,
            modelos: modelos,
            parametrosReconocidos: parametrosReconocidos,
            parametrosNoReconocidos: parametrosNoReconocidos,
            recursosAusentesIniciales: recursosAusentes,
            camposNoEstandar: camposNoEstandar,
            cadenasRedactadas: cadenasRedactadas,
            bytesAnalizados: bytesAnalizados
        ))
    }

    // MARK: - Ensamblado común

    private static func ensamblarInforme(
        nombreArchivo: String,
        formato: FormatoWorkflowComfyUI,
        versionDeclarada: String?,
        motivosParcialIniciales: [String],
        nodos: [NodoComfyUI],
        conexiones: [ConexionComfyUI],
        desconocidosSet: Set<String>,
        modelos: [ModeloNombradoComfyUI],
        parametrosReconocidos: [ParametroComfyUI],
        parametrosNoReconocidos: [ParametroComfyUI],
        recursosAusentesIniciales: [RecursoAusenteComfyUI],
        camposNoEstandar: [ParametroComfyUI],
        cadenasRedactadas: Int,
        bytesAnalizados: Int
    ) -> InformeWorkflowComfyUI {
        var motivosParcial = motivosParcialIniciales
        var recursosAusentes = recursosAusentesIniciales
        var noReconocidos = parametrosNoReconocidos

        // Los campos raros detectados en cualquier nivel se exponen ya redactados.
        for campo in camposNoEstandar where !noReconocidos.contains(where: { $0.nombre == campo.nombre }) {
            noReconocidos.append(campo)
        }
        let nodosDesconocidos = desconocidosSet.sorted()

        for tipoDesconocido in nodosDesconocidos {
            recursosAusentes.append(RecursoAusenteComfyUI(
                id: "nodo-\(tipoDesconocido)",
                tipo: .nodoDesconocido,
                nombre: tipoDesconocido,
                detalle: TextosZona02e.t("core.inspector-comfy-ui.nodo-personalizado-o-externo-fuera-catalogo")
            ))
        }
        if !nodosDesconocidos.isEmpty {
            motivosParcial.append(TextosZona02e.t("core.inspector-comfy-ui.contiene", FormatoNumeros.plural(nodosDesconocidos.count, TextosZona02e.t("core.inspector-comfy-ui.tipo-nodo-desconocido"), TextosZona02e.t("core.inspector-comfy-ui.tipos-nodo-desconocidos"))))
        }

        for modelo in modelos where !modelo.estado.estaPresente {
            let detalle: String
            if case .posibleCoincidencia(let coincidencia) = modelo.estado {
                detalle = TextosZona02e.t("core.inspector-comfy-ui.requerido-por-coincide-raiz-con-pero", modelo.rol, modelo.nodoTipo, modelo.nodoId, coincidencia)
            } else {
                detalle = TextosZona02e.t("core.inspector-comfy-ui.requerido-por-ausente-inventario-brida", modelo.rol, modelo.nodoTipo, modelo.nodoId)
            }
            recursosAusentes.append(RecursoAusenteComfyUI(
                id: "modelo-\(modelo.nodoId)-\(modelo.nombre)",
                tipo: .modeloAusente,
                nombre: modelo.nombre,
                detalle: detalle
            ))
        }

        let estadoEsquema: EstadoEsquemaComfyUI = motivosParcial.isEmpty ? .reconocido : .parcial

        return InformeWorkflowComfyUI(
            nombreArchivo: nombreArchivo,
            formato: formato,
            versionDeclarada: versionDeclarada,
            estadoEsquema: estadoEsquema,
            motivosParcial: motivosParcial,
            nodos: nodos,
            conexiones: conexiones,
            nodosDesconocidos: nodosDesconocidos,
            modelos: modelos,
            parametrosReconocidos: parametrosReconocidos,
            parametrosNoReconocidos: noReconocidos,
            recursosAusentes: recursosAusentes,
            cadenasRedactadas: cadenasRedactadas,
            bytesAnalizados: bytesAnalizados
        )
    }

    // MARK: - Procesamiento de widgets UI

    private static func procesarWidgetsUI(
        widgets: [Any],
        nodoId: String,
        nodoTipo: String,
        definicion: DefinicionNodoComfyUI?,
        inventario: [EntradaInventarioComfyUI],
        limites: LimitesInspectorComfyUI,
        modelos: inout [ModeloNombradoComfyUI],
        reconocidos: inout [ParametroComfyUI],
        noReconocidos: inout [ParametroComfyUI],
        recursosAusentes: inout [RecursoAusenteComfyUI],
        cadenasRedactadas: inout Int
    ) {
        let nombresEsperados = definicion?.widgets ?? []

        for (indice, valor) in widgets.enumerated() {
            let nombreParametro = indice < nombresEsperados.count ? nombresEsperados[indice] : "widget_\(indice)"
            let esEsperado = indice < nombresEsperados.count

            // Modelos declarados en el widget.
            if let texto = valor as? String,
               let rol = definicion?.rolesModeloPorIndice[indice]
                   ?? (pareceArchivoModelo(texto) ? TextosZona02e.t("core.civitai.tipo-modelo") : nil)
            {
                let (nombreModelo, teniaRuta) = extraerNombreModeloSeguro(texto)
                if teniaRuta { cadenasRedactadas += 1 }
                let estado = contrastarModelo(nombreModelo, inventario: inventario)
                modelos.append(ModeloNombradoComfyUI(
                    id: "\(nodoId):\(indice):\(nombreModelo)",
                    nombre: nombreModelo,
                    rol: rol,
                    nodoId: nodoId,
                    nodoTipo: nodoTipo,
                    estado: estado
                ))
                continue
            }

            // Archivo de entrada externo (p. ej. LoadImage).
            if nodoTipo == "LoadImage", indice == 0, let texto = valor as? String {
                let (redactado, fueRedactado) = redactarYAcotar(texto, clave: "image", maxLongitud: limites.maxLongitudCadena)
                if fueRedactado { cadenasRedactadas += 1 }
                recursosAusentes.append(RecursoAusenteComfyUI(
                    id: "entrada-\(nodoId)-image",
                    tipo: .archivoEntrada,
                    nombre: redactado,
                    detalle: TextosZona02e.t("core.inspector-comfy-ui.imagen-referenciada-por-loadimage-no-esta", nodoId)
                ))
            }

            let cadenaCruda = formatearValorParametro(valor)
            let (valorLimpio, fueRedactado) = redactarYAcotar(cadenaCruda, clave: nombreParametro, maxLongitud: limites.maxLongitudCadena)
            if fueRedactado { cadenasRedactadas += 1 }

            let parametro = ParametroComfyUI(
                id: "\(nodoId):\(nombreParametro):\(indice)",
                nodoId: nodoId,
                nodoTipo: nodoTipo,
                nombre: nombreParametro,
                valor: valorLimpio,
                reconocido: esEsperado
            )
            if esEsperado {
                reconocidos.append(parametro)
            } else {
                noReconocidos.append(parametro)
            }
        }
    }

    // MARK: - Catálogo estático de nodos estándar de ComfyUI

    private struct DefinicionNodoComfyUI: Sendable {
        let categoria: String
        let widgets: [String]
        let rolesModeloPorIndice: [Int: String]

        init(_ categoria: String, widgets: [String] = [], modelos: [Int: String] = [:]) {
            self.categoria = categoria
            self.widgets = widgets
            self.rolesModeloPorIndice = modelos
        }
    }

    /// Las categorías van traducidas: el catálogo se compone una vez por idioma.
    private static let catalogoPorIdioma = Mutex<[String: [String: DefinicionNodoComfyUI]]>([:])

    private static var catalogoNodos: [String: DefinicionNodoComfyUI] {
        let idioma = IdiomaApp.codigoCatalogo(for: IdiomaApp.localeActiva)
        return catalogoPorIdioma.withLock { compuestos in
            if let compuesto = compuestos[idioma] { return compuesto }
            let nuevo = componerCatalogoNodos()
            compuestos[idioma] = nuevo
            return nuevo
        }
    }

    private static func componerCatalogoNodos() -> [String: DefinicionNodoComfyUI] { [
        // Cargadores de modelos
        "CheckpointLoaderSimple": .init(TextosZona02e.t("core.inspector-comfy-ui.cargador"), widgets: ["ckpt_name"], modelos: [0: "Checkpoint"]),
        "CheckpointLoader": .init(TextosZona02e.t("core.inspector-comfy-ui.cargador"), widgets: ["config_name", "ckpt_name"], modelos: [1: "Checkpoint"]),
        "UNETLoader": .init(TextosZona02e.t("core.inspector-comfy-ui.cargador"), widgets: ["unet_name", "weight_dtype"], modelos: [0: "UNet"]),
        "DiffusionModelLoader": .init(TextosZona02e.t("core.inspector-comfy-ui.cargador"), widgets: ["unet_name"], modelos: [0: "UNet"]),
        "LoraLoader": .init(TextosZona02e.t("core.inspector-comfy-ui.cargador"), widgets: ["lora_name", "strength_model", "strength_clip"], modelos: [0: "LoRA"]),
        "LoraLoaderModelOnly": .init(TextosZona02e.t("core.inspector-comfy-ui.cargador"), widgets: ["lora_name", "strength_model"], modelos: [0: "LoRA"]),
        "VAELoader": .init(TextosZona02e.t("core.inspector-comfy-ui.cargador"), widgets: ["vae_name"], modelos: [0: "VAE"]),
        "CLIPLoader": .init(TextosZona02e.t("core.inspector-comfy-ui.cargador"), widgets: ["clip_name", "type"], modelos: [0: "CLIP"]),
        "DualCLIPLoader": .init(TextosZona02e.t("core.inspector-comfy-ui.cargador"), widgets: ["clip_name1", "clip_name2", "type"], modelos: [0: "CLIP", 1: "CLIP"]),
        "ControlNetLoader": .init(TextosZona02e.t("core.inspector-comfy-ui.cargador"), widgets: ["control_net_name"], modelos: [0: "ControlNet"]),
        "UpscaleModelLoader": .init(TextosZona02e.t("core.inspector-comfy-ui.cargador"), widgets: ["model_name"], modelos: [0: TextosZona02e.t("core.inspector-comfy-ui.escalador")]),
        "CLIPVisionLoader": .init(TextosZona02e.t("core.inspector-comfy-ui.cargador"), widgets: ["clip_name"], modelos: [0: "CLIP Vision"]),
        "StyleModelLoader": .init(TextosZona02e.t("core.inspector-comfy-ui.cargador"), widgets: ["style_model_name"], modelos: [0: TextosZona02e.t("estudio.musica.estilo")]),
        "GLIGENLoader": .init(TextosZona02e.t("core.inspector-comfy-ui.cargador"), widgets: ["gligen_name"], modelos: [0: "GLIGEN"]),
        "HypernetworkLoader": .init(TextosZona02e.t("core.inspector-comfy-ui.cargador"), widgets: ["hypernetwork_name", "strength"], modelos: [0: "Hypernetwork"]),
        "DiffusersLoader": .init(TextosZona02e.t("core.inspector-comfy-ui.cargador"), widgets: ["model_path"], modelos: [0: "Diffusers"]),
        "AudioEncoderLoader": .init(TextosZona02e.t("core.inspector-comfy-ui.cargador"), widgets: ["audio_encoder_name"], modelos: [0: "Audio"]),

        // Muestreo
        "KSampler": .init(TextosZona02e.t("core.inspector-comfy-ui.muestreo"), widgets: ["seed", "control_after_generate", "steps", "cfg", "sampler_name", "scheduler", "denoise"]),
        "KSamplerAdvanced": .init(TextosZona02e.t("core.inspector-comfy-ui.muestreo"), widgets: ["add_noise", "noise_seed", "control_after_generate", "steps", "cfg", "sampler_name", "scheduler", "start_at_step", "end_at_step", "return_with_leftover_noise"]),
        "SamplerCustom": .init(TextosZona02e.t("core.inspector-comfy-ui.muestreo"), widgets: ["add_noise", "noise_seed", "control_after_generate", "cfg"]),
        "SamplerCustomAdvanced": .init(TextosZona02e.t("core.inspector-comfy-ui.muestreo")),
        "BasicScheduler": .init(TextosZona02e.t("core.inspector-comfy-ui.muestreo"), widgets: ["scheduler", "steps", "denoise"]),
        "KSamplerSelect": .init(TextosZona02e.t("core.inspector-comfy-ui.muestreo"), widgets: ["sampler_name"]),
        "RandomNoise": .init(TextosZona02e.t("core.inspector-comfy-ui.muestreo"), widgets: ["noise_seed", "control_after_generate"]),
        "BasicGuider": .init(TextosZona02e.t("core.inspector-comfy-ui.muestreo")),
        "CFGGuider": .init(TextosZona02e.t("core.inspector-comfy-ui.muestreo"), widgets: ["cfg"]),

        // Condicionamiento
        "CLIPTextEncode": .init(TextosZona02e.t("core.inspector-comfy-ui.condicionamiento"), widgets: ["text"]),
        "CLIPTextEncodeSDXL": .init(TextosZona02e.t("core.inspector-comfy-ui.condicionamiento"), widgets: ["width", "height", "crop_w", "crop_h", "target_width", "target_height", "text_g", "text_l"]),
        "CLIPSetLastLayer": .init(TextosZona02e.t("core.inspector-comfy-ui.condicionamiento"), widgets: ["stop_at_clip_layer"]),
        "ConditioningCombine": .init(TextosZona02e.t("core.inspector-comfy-ui.condicionamiento")),
        "ConditioningConcat": .init(TextosZona02e.t("core.inspector-comfy-ui.condicionamiento")),
        "ConditioningAverage": .init(TextosZona02e.t("core.inspector-comfy-ui.condicionamiento"), widgets: ["conditioning_to_strength"]),
        "ConditioningSetArea": .init(TextosZona02e.t("core.inspector-comfy-ui.condicionamiento"), widgets: ["width", "height", "x", "y", "strength"]),
        "ConditioningZeroOut": .init(TextosZona02e.t("core.inspector-comfy-ui.condicionamiento")),
        "ControlNetApply": .init(TextosZona02e.t("core.inspector-comfy-ui.condicionamiento"), widgets: ["strength"]),
        "ControlNetApplyAdvanced": .init(TextosZona02e.t("core.inspector-comfy-ui.condicionamiento"), widgets: ["strength", "start_percent", "end_percent"]),
        "InpaintModelConditioning": .init(TextosZona02e.t("core.inspector-comfy-ui.condicionamiento"), widgets: ["noise_mask"]),
        "FluxGuidance": .init(TextosZona02e.t("core.inspector-comfy-ui.condicionamiento"), widgets: ["guidance"]),

        // Latente
        "EmptyLatentImage": .init(TextosZona02e.t("core.inspector-comfy-ui.latente"), widgets: ["width", "height", "batch_size"]),
        "EmptySD3LatentImage": .init(TextosZona02e.t("core.inspector-comfy-ui.latente"), widgets: ["width", "height", "batch_size"]),
        "VAEDecode": .init(TextosZona02e.t("core.inspector-comfy-ui.latente")),
        "VAEEncode": .init(TextosZona02e.t("core.inspector-comfy-ui.latente")),
        "VAEEncodeForInpaint": .init(TextosZona02e.t("core.inspector-comfy-ui.latente"), widgets: ["grow_mask_by"]),
        "VAEDecodeTiled": .init(TextosZona02e.t("core.inspector-comfy-ui.latente"), widgets: ["tile_size"]),
        "VAEEncodeTiled": .init(TextosZona02e.t("core.inspector-comfy-ui.latente"), widgets: ["tile_size"]),
        "LatentUpscale": .init(TextosZona02e.t("core.inspector-comfy-ui.latente"), widgets: ["upscale_method", "width", "height", "crop"]),
        "LatentUpscaleBy": .init(TextosZona02e.t("core.inspector-comfy-ui.latente"), widgets: ["upscale_method", "scale_by"]),
        "SetLatentNoiseMask": .init(TextosZona02e.t("core.inspector-comfy-ui.latente")),
        "LatentComposite": .init(TextosZona02e.t("core.inspector-comfy-ui.latente"), widgets: ["x", "y", "feather"]),

        // Imagen y salida
        "LoadImage": .init(TextosZona02e.t("core.presentacion-artefacto.imagen"), widgets: ["image", "upload"]),
        "LoadImageMask": .init(TextosZona02e.t("core.presentacion-artefacto.imagen"), widgets: ["image", "channel", "upload"]),
        "SaveImage": .init(TextosZona02e.t("core.inspector-comfy-ui.salida"), widgets: ["filename_prefix"]),
        "PreviewImage": .init(TextosZona02e.t("core.inspector-comfy-ui.salida")),
        "ImageScale": .init(TextosZona02e.t("core.presentacion-artefacto.imagen"), widgets: ["upscale_method", "width", "height", "crop"]),
        "ImageScaleBy": .init(TextosZona02e.t("core.presentacion-artefacto.imagen"), widgets: ["upscale_method", "scale_by"]),
        "ImageUpscaleWithModel": .init(TextosZona02e.t("core.presentacion-artefacto.imagen")),
        "ImageInvert": .init(TextosZona02e.t("core.presentacion-artefacto.imagen")),
        "ImageBatch": .init(TextosZona02e.t("core.presentacion-artefacto.imagen")),

        // Utilidades del grafo
        "Note": .init(TextosZona02e.t("core.inspector-comfy-ui.utilidad"), widgets: ["text"]),
        "Reroute": .init(TextosZona02e.t("core.inspector-comfy-ui.utilidad")),
        "PrimitiveNode": .init(TextosZona02e.t("core.inspector-comfy-ui.utilidad")),
        "ModelSamplingDiscrete": .init(TextosZona02e.t("core.inspector-comfy-ui.utilidad"), widgets: ["sampling", "zsnr"]),
        "ModelSamplingFlux": .init(TextosZona02e.t("core.inspector-comfy-ui.utilidad"), widgets: ["max_shift", "base_shift", "width", "height"]),
    ] }

    private static let parametrosConocidosGlobales: Set<String> = [
        "seed", "noise_seed", "control_after_generate", "steps", "cfg", "guidance",
        "sampler_name", "scheduler", "denoise", "width", "height", "batch_size",
        "text", "text_g", "text_l", "strength", "strength_model", "strength_clip",
        "filename_prefix", "upscale_method", "scale_by", "crop", "tile_size",
        "stop_at_clip_layer", "start_at_step", "end_at_step", "add_noise",
        "return_with_leftover_noise", "weight_dtype", "type", "image", "upload",
    ]

    private static var clavesModeloConRol: [String: String] { [
        "ckpt_name": "Checkpoint",
        "unet_name": "UNet",
        "lora_name": "LoRA",
        "vae_name": "VAE",
        "clip_name": "CLIP",
        "clip_name1": "CLIP",
        "clip_name2": "CLIP",
        "control_net_name": "ControlNet",
        "model_name": TextosZona02e.t("core.civitai.tipo-modelo"),
        "style_model_name": TextosZona02e.t("estudio.musica.estilo"),
        "gligen_name": "GLIGEN",
        "hypernetwork_name": "Hypernetwork",
        "audio_encoder_name": "Audio",
    ] }

    private static let extensionesModelo: Set<String> = [
        "safetensors", "ckpt", "gguf", "pt", "pth", "bin", "onnx", "sft",
    ]

    // MARK: - Contraste con el inventario de Brida

    private static func contrastarModelo(_ nombreModelo: String, inventario: [EntradaInventarioComfyUI]) -> EstadoModeloComfyUI {
        guard let objetivo = nombreArchivoNormalizado(nombreModelo), !objetivo.isEmpty else {
            return .ausente
        }
        let objetivoRaiz = raizNormalizada(objetivo)

        // «Presente» exige el nombre de archivo exacto; nunca coincidencias por sufijo.
        for entrada in inventario {
            if candidatosArchivo(entrada).contains(where: { $0 == objetivo }) {
                return .presente(coincidencia: entrada.nombre)
            }
        }

        // La estimación usa solo la raíz normalizada, comparada por igualdad exacta.
        for entrada in inventario {
            if candidatosArchivo(entrada).contains(where: { raizNormalizada($0) == objetivoRaiz }) {
                return .posibleCoincidencia(coincidencia: entrada.nombre)
            }
        }
        return .ausente
    }

    private static func candidatosArchivo(_ entrada: EntradaInventarioComfyUI) -> [String] {
        [entrada.nombreArchivo, entrada.id, entrada.nombre]
            .compactMap { $0 }
            .compactMap(nombreArchivoNormalizado)
    }

    private static func nombreArchivoNormalizado(_ valor: String) -> String? {
        let ultimaPieza = valor.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? valor
        let limpio = ultimaPieza.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return limpio.isEmpty ? nil : limpio
    }

    private static func raizNormalizada(_ nombreArchivo: String) -> String {
        for ext in extensionesModelo {
            let sufijo = ".\(ext)"
            if nombreArchivo.hasSuffix(sufijo) {
                return String(nombreArchivo.dropLast(sufijo.count))
            }
        }
        return nombreArchivo
    }

    private static func rolDeModeloParaClave(_ clave: String, nodoTipo: String, valor: String) -> String? {
        if let rol = clavesModeloConRol[clave] {
            if clave == "model_name" && nodoTipo == "UpscaleModelLoader" { return TextosZona02e.t("core.inspector-comfy-ui.escalador") }
            return rol
        }
        if pareceArchivoModelo(valor) {
            return TextosZona02e.t("core.civitai.tipo-modelo")
        }
        return nil
    }

    private static func pareceArchivoModelo(_ texto: String) -> Bool {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return extensionesModelo.contains { limpio.hasSuffix(".\($0)") }
    }

    private static func extraerNombreModeloSeguro(_ valor: String) -> (nombre: String, teniaRuta: Bool) {
        let recortado = valor.trimmingCharacters(in: .whitespacesAndNewlines)
        let tieneSeparador = recortado.contains("/") || recortado.contains("\\")
        let base = recortado.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? recortado
        let (redactado, fueSecreto) = redactarCadena(base)
        if fueSecreto {
            return (redactado, true)
        }
        return (base.isEmpty ? "[ruta redactada]" : base, tieneSeparador)
    }

    // MARK: - Redacción de rutas y secretos

    private static let marcaSecreto = "[secreto redactado]"
    private static let marcaRuta = "[ruta redactada]"

    private static let fragmentosClaveSensible = [
        "secret", "token", "password", "passwd", "api_key", "apikey",
        "auth", "credential", "private_key", "cookie", "bearer", "webhook",
        "clave", "contraseña", "authorization", "jwt", "session",
    ]

    private static func esClaveSensible(_ clave: String) -> Bool {
        let minuscula = clave.lowercased()
        return fragmentosClaveSensible.contains { minuscula.contains($0) }
    }

    private static func contieneSecreto(_ texto: String) -> Bool {
        if texto.contains("-----BEGIN ") && texto.contains("KEY-----") {
            return true
        }
        // Se lee el texto entero antes de recortarlo: ningún patrón vuelve a recorrer una tira larga desde cada carácter.
        let patrones = [
            #"(?i)\b(bearer|basic)\s+[A-Za-z0-9\-._~+/=]{4,}"#,
            #"sk-[A-Za-z0-9_\-]{6,}"#,
            #"hf_[A-Za-z0-9]{6,}"#,
            #"\bgh[pousr]_[A-Za-z0-9]{8,}"#,
            #"\bgithub_pat_[A-Za-z0-9_]{12,}"#,
            #"\bxox[baprs]-[A-Za-z0-9\-]{8,}"#,
            #"\bAIza[0-9A-Za-z\-_]{16,}"#,
            #"\bAKIA[0-9A-Z]{16}\b"#,
            #"(?<![A-Za-z0-9_\-])(?=[A-Za-z0-9_\-]{1,262144}+\.[A-Za-z0-9_\-]{6,262144}+\.[A-Za-z0-9_\-]{4})(?:[A-Za-z0-9_\-]*-)?eyJ[A-Za-z0-9_\-]{6}"#,
            #"(?i)(api_key|apikey|token|password|secret|clave)\s*[:=]\s*\S{4,}"#,
            #"(?i)[a-z][a-z0-9+.\-]{0,31}://[^/\s:@]+:[^/\s@]+@"#,
        ]
        for patron in patrones {
            if texto.range(of: patron, options: .regularExpression) != nil {
                return true
            }
        }
        return false
    }

    private static func pareceRutaLocal(_ texto: String) -> Bool {
        // Absolutas Unix/macOS y de contenedor, con o sin prefijos conocidos.
        if texto.range(of: #"^/(?:[A-Za-z0-9._~+\-]+/?)+"#, options: .regularExpression) != nil {
            return true
        }
        if texto.contains("~/") || texto.hasPrefix("~\\") { return true }
        if texto.contains("../") || texto.hasPrefix("..\\") { return true }
        if texto.range(of: #"[A-Za-z]:[\\/][^\s]+"#, options: .regularExpression) != nil {
            return true
        }
        if texto.hasPrefix("\\\\") && texto.dropFirst(2).contains("\\") {
            return true
        }
        return false
    }

    /// Copia del árbol JSON con todas las cadenas redactadas y acotadas, sin ejecutar nada.
    private static func redactarArbol(
        _ valor: Any,
        clave: String? = nil,
        profundidad: Int,
        limites: LimitesInspectorComfyUI,
        redacciones: inout Int
    ) -> Any {
        guard profundidad <= limites.maxProfundidad else { return "[ruta redactada]" }
        if let texto = valor as? String {
            // En rutas de modelos se conserva solo el nombre base: se elimina la ruta
            // pero el inspector puede seguir contrastando el archivo con el inventario.
            if pareceRutaLocal(texto), pareceArchivoModelo(texto) {
                let base = texto.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? texto
                let (limpio, _) = redactarYAcotar(base, clave: clave, maxLongitud: limites.maxLongitudCadena)
                redacciones += 1
                return limpio
            }
            let (limpio, cambio) = redactarYAcotar(texto, clave: clave, maxLongitud: limites.maxLongitudCadena)
            if cambio { redacciones += 1 }
            return limpio
        }
        if let diccionario = valor as? [String: Any] {
            var salida: [String: Any] = [:]
            for (claveHija, valorHijo) in diccionario {
                salida[claveHija] = redactarArbol(
                    valorHijo,
                    clave: claveHija,
                    profundidad: profundidad + 1,
                    limites: limites,
                    redacciones: &redacciones
                )
            }
            return salida
        }
        if let arreglo = valor as? [Any] {
            return arreglo.map {
                redactarArbol($0, clave: clave, profundidad: profundidad + 1, limites: limites, redacciones: &redacciones)
            }
        }
        return valor
    }

    /// Registra como campos no reconocidos los valores sensibles de campos raros,
    /// en cualquier nivel del JSON, con su ruta punteada ya redactada.
    private static func recopilarCamposNoEstandar(
        _ valor: Any,
        prefijo: String,
        profundidad: Int,
        limites: LimitesInspectorComfyUI,
        parametros: inout [ParametroComfyUI]
    ) {
        guard profundidad <= limites.maxProfundidad, parametros.count < 200 else { return }
        let componentes = prefijo.split(separator: ".").map(String.init)
        let estandar: Set<String> = [
            "widgets_values", "links", "version", "title", "type", "id",
            "class_type", "name", "link", "last_node_id", "last_link_id",
        ]
        if let ultimo = componentes.last, estandar.contains(ultimo) { return }
        if componentes.contains(where: { $0 == "widgets_values" || $0 == "links" }) { return }

        if let texto = valor as? String {
            let (limpio, cambio) = redactarCadena(texto)
            guard cambio, !prefijo.isEmpty else { return }
            parametros.append(ParametroComfyUI(
                id: "campo:\(prefijo)",
                nodoId: "campo",
                nodoTipo: TextosZona02e.t("core.inspector-comfy-ui.campos-no-estandar"),
                nombre: prefijo,
                valor: String(limpio.prefix(limites.maxLongitudCadena)),
                reconocido: false
            ))
            return
        }
        if let diccionario = valor as? [String: Any] {
            for clave in diccionario.keys.sorted() {
                let claveLimpia = redactarYAcotar(clave, clave: nil, maxLongitud: limites.maxLongitudCadena).texto
                recopilarCamposNoEstandar(
                    diccionario[clave] as Any,
                    prefijo: prefijo.isEmpty ? claveLimpia : "\(prefijo).\(claveLimpia)",
                    profundidad: profundidad + 1,
                    limites: limites,
                    parametros: &parametros
                )
            }
            return
        }
        if let arreglo = valor as? [Any] {
            for (indice, hijo) in arreglo.enumerated() {
                recopilarCamposNoEstandar(
                    hijo,
                    prefijo: prefijo.isEmpty ? "[\(indice)]" : "\(prefijo)[\(indice)]",
                    profundidad: profundidad + 1,
                    limites: limites,
                    parametros: &parametros
                )
            }
        }
    }

    private static func redactarYAcotar(_ texto: String, clave: String?, maxLongitud: Int) -> (texto: String, redactada: Bool) {
        let (redactado, fueRedactado) = redactarCadena(texto, clave: clave)
        if redactado.count > maxLongitud {
            let prefijo = redactado.prefix(maxLongitud)
            return ("\(prefijo)…", fueRedactado)
        }
        return (redactado, fueRedactado)
    }

    // MARK: - Helpers de conversión

    private static func formatearNumero(_ numero: NSNumber) -> String {
        if !CFNumberIsFloatType(numero) {
            return String(numero.int64Value)
        }
        return String(format: "%g", numero.doubleValue)
    }

    private static func extraerVersion(_ valor: Any?, limites: LimitesInspectorComfyUI) -> String? {
        let cruda: String?
        if let numero = valor as? NSNumber {
            if CFGetTypeID(numero) == CFBooleanGetTypeID() { return nil }
            cruda = formatearNumero(numero)
        } else if let cadena = valor as? String {
            cruda = cadena
        } else {
            return nil
        }
        guard let cruda else { return nil }
        let (limpia, _) = redactarYAcotar(cruda, clave: "version", maxLongitud: limites.maxLongitudCadena)
        return limpia.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : limpia
    }

    private static func cadenaDeId(_ valor: Any?) -> String? {
        if let s = valor as? String, !s.isEmpty { return s }
        if let n = valor as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.stringValue }
        return nil
    }

    private static func enteroDe(_ valor: Any?) -> Int? {
        if let n = valor as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.intValue }
        if let s = valor as? String { return Int(s) }
        return nil
    }

    private static func formatearValorParametro(_ valor: Any) -> String {
        if let s = valor as? String { return s }
        if let n = valor as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                return n.boolValue ? "true" : "false"
            }
            return formatearNumero(n)
        }
        if let arr = valor as? [Any] {
            return "[\(arr.count) elementos]"
        }
        if let dict = valor as? [String: Any] {
            return "{\(dict.count) campos}"
        }
        if valor is NSNull {
            return "null"
        }
        return String(describing: valor)
    }

    private static func sanitizarNombreArchivo(_ nombre: String, limites: LimitesInspectorComfyUI) -> String {
        let base = nombre.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? nombre
        let (limpio, _) = redactarYAcotar(base, clave: nil, maxLongitud: limites.maxLongitudCadena)
        return limpio.isEmpty ? "workflow.json" : limpio
    }
}

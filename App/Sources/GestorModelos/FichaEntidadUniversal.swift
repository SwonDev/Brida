//
//  FichaEntidadUniversal.swift — ficha transversal y matriz de navegación.
//

import GestorModelosCore
import Observation
import SwiftUI

enum TipoEntidadFicha: String, CaseIterable, Codable, Sendable, Identifiable {
    case modelo, motor, lora, generacion, receta, chat, proyecto, descarga, actualizacion, grafo

    var id: String { rawValue }

    var titulo: String {
        switch self {
        case .modelo: TextosZona02a.t("zona02a.fichaentidaduniversalswift.001")
        case .motor: TextosZona02a.t("zona02a.fichaentidaduniversalswift.064")
        case .lora: "LoRA"
        case .generacion: TextosZona02a.t("zona02a.fichaentidaduniversalswift.002")
        case .receta: TextosZona02a.t("zona02a.fichaentidaduniversalswift.065")
        case .chat: TextosZona02a.t("zona02a.fichaentidaduniversalswift.066")
        case .proyecto: TextosZona02a.t("zona02a.fichaentidaduniversalswift.067")
        case .descarga: TextosZona02a.t("zona02a.fichaentidaduniversalswift.013")
        case .actualizacion: TextosZona02a.t("zona02a.fichaentidaduniversalswift.003")
        case .grafo: TextosZona02a.t("ficha.grafo.entidad")
        }
    }

    var seccion: String {
        switch self {
        case .modelo: "inventario"
        case .motor, .actualizacion: "motores"
        case .lora: "civitai"
        case .generacion, .receta: "galeria"
        case .chat: "asistente"
        case .proyecto: "proyectos"
        case .descarga: "descargas"
        case .grafo: "inventario"
        }
    }
}

enum PresentacionFichaUniversal {
    static func muestraRelacionesEnContenedor(tipo: TipoEntidadFicha) -> Bool {
        tipo != .grafo
    }
}

/// Valor seguro para `WindowGroup`: solo conserva identidad y datos de etiqueta.
struct IdFichaUniversal: Hashable, Codable, Sendable, Identifiable {
    let tipo: TipoEntidadFicha
    let referencia: String
    let titulo: String?
    let pestanaGaleria: String?
    let consultaCivitai: String?

    var id: String { "\(tipo.rawValue)://\(referencia)" }
    var valido: Bool {
        (1...512).contains(referencia.utf8.count)
            && !referencia.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    var seccion: String {
        if tipo == .actualizacion, categoriaActualizacion == .modelo { return "inventario" }
        return tipo.seccion
    }

    var consultaSeccion: String {
        switch tipo {
        case .grafo: return ""
        case .generacion, .receta: return ReferenciaControlGaleria.consulta(jobId: referencia)
        case .actualizacion: return referenciaActualizacion
        case .lora:
            let consulta = consultaCivitai.flatMap { ResolucionRelacionesFicha.consultaLoRASegura($0) }
                ?? ResolucionRelacionesFicha.consultaLoRA(nombre: titulo, sha256: nil,
                                                          referencia: referencia)
            return consulta ?? ""
        default: return referencia
        }
    }

    var pestanaSeccion: String? {
        switch tipo {
        case .generacion, .receta: pestanaGaleria ?? PestanaGaleria.imagen.rawValue
        case .actualizacion:
            switch categoriaActualizacion {
            case .motor, nil: "lista"
            case .runtime: ModoVistaMotores.runtimes.rawValue
            case .nodo: ModoVistaMotores.nodos.rawValue
            case .modelo: nil
            }
        default: nil
        }
    }

    var categoriaActualizacion: CategoriaElementoActualizable? {
        guard tipo == .actualizacion,
              let prefijo = referencia.split(separator: ":", maxSplits: 1).first else { return nil }
        return CategoriaElementoActualizable(rawValue: String(prefijo))
    }

    var referenciaActualizacion: String {
        guard let categoriaActualizacion,
              referencia.hasPrefix("\(categoriaActualizacion.rawValue):") else { return referencia }
        return String(referencia.dropFirst(categoriaActualizacion.rawValue.count + 1))
    }

    #if DEBUG
    /// Solo capturas: `tipo:referencia` para abrir una ficha real sin tocar
    /// el estado de la app. La referencia puede contener `:` (actualizaciones).
    init?(captura: String) {
        guard let separador = captura.firstIndex(of: ":") else { return nil }
        let tipoTexto = String(captura[..<separador])
        let referencia = String(captura[captura.index(after: separador)...])
        guard let tipo = TipoEntidadFicha(rawValue: tipoTexto),
              !referencia.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.init(tipo: tipo, referencia: referencia)
        guard valido else { return nil }
    }
    #endif

    init(tipo: TipoEntidadFicha, referencia: String, titulo: String? = nil, pestanaGaleria: String? = nil,
         consultaCivitai: String? = nil) {
        self.tipo = tipo
        self.referencia = referencia
        self.titulo = titulo
        self.pestanaGaleria = pestanaGaleria
        self.consultaCivitai = consultaCivitai
    }

    static func == (lhs: IdFichaUniversal, rhs: IdFichaUniversal) -> Bool {
        lhs.tipo == rhs.tipo && lhs.referencia == rhs.referencia
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(tipo)
        hasher.combine(referencia)
    }
}

struct RelacionFichaUniversal: Identifiable, Hashable {
    let destino: IdFichaUniversal
    let titulo: String
    let detalle: String?
    let navegable: Bool

    init(destino: IdFichaUniversal, titulo: String, detalle: String?, navegable: Bool = true) {
        self.destino = destino
        self.titulo = titulo
        self.detalle = detalle
        self.navegable = navegable
    }

    var id: String { destino.id }
}

enum IdentidadGeneracionesFicha: Hashable, Sendable {
    case modelo(String)
    case lora(String)
}

enum RelacionModeloFichaUniversal {
    /// El motor elegido abre primero; después se muestran el motor activo y los
    /// demás motores publicados por `estado-app`, sin repetir destinos.
    static func motoresDelModelo(_ modelo: ModeloSnapshot) -> [String] {
        var vistos = Set<String>()
        return ([modelo.motorElegido, modelo.motor].compactMap { $0 } + modelo.motores)
            .filter { !$0.isEmpty && vistos.insert($0).inserted }
    }
}

enum ResolucionRelacionesFicha {
    static func identidadGeneraciones(para ficha: IdFichaUniversal,
                                      descargas: [Descarga]) -> IdentidadGeneracionesFicha? {
        switch ficha.tipo {
        case .modelo:
            return .modelo(ficha.referencia)
        case .actualizacion where ficha.categoriaActualizacion == .modelo:
            return .modelo(ficha.referenciaActualizacion)
        case .lora:
            if let elemento = descargas.lazy.compactMap(\.elementoDescargado).first(where: {
                $0.tipo == .lora && ($0.referenciaComfyUI == ficha.referencia
                    || $0.archivo == ficha.referencia || $0.sha256 == ficha.referencia)
            }), let consulta = consultaLoRADeElemento(elemento) {
                return .lora(consulta)
            }
            if let consulta = ficha.consultaCivitai.flatMap(consultaLoRASegura) {
                return .lora(consulta)
            }
            return consultaLoRA(nombre: ficha.titulo, sha256: nil, referencia: ficha.referencia)
                .map(IdentidadGeneracionesFicha.lora)
        case .descarga:
            guard let elemento = descargas.first(where: { $0.id == ficha.referencia })?.elementoDescargado else {
                return nil
            }
            switch elemento.tipo {
            case .lora:
                return consultaLoRADeElemento(elemento).map(IdentidadGeneracionesFicha.lora)
            case .modelo:
                guard let referencia = elemento.referenciaComfyUI ?? nonempty(elemento.archivo) else { return nil }
                return .modelo(referencia)
            }
        default:
            return nil
        }
    }

    static func usaConsultaDedicadaDeGeneraciones(_ ficha: IdFichaUniversal) -> Bool {
        [.modelo, .lora, .descarga].contains(ficha.tipo)
            || (ficha.tipo == .actualizacion && ficha.categoriaActualizacion == .modelo)
    }

    static func coincideIdentidadGeneracion(_ generacion: ElementoGaleria,
                                            identidad: IdentidadGeneracionesFicha) -> Bool {
        switch identidad {
        case let .modelo(id):
            return generacion.modelo?.id == id
        case let .lora(consulta):
            if hashValido(consulta) {
                return generacion.loras.contains {
                    $0.sha256?.caseInsensitiveCompare(consulta) == .orderedSame
                }
            }
            let clave = consultaLoRASegura(consulta) ?? consulta
            return generacion.loras.contains { lora in
                lora.id == consulta || lora.nombre == consulta
                    || tituloLoRA(lora.nombre) == clave
            }
        }
    }

    static func tituloFichaDescarga(_ descarga: Descarga) -> String {
        guard let elemento = descarga.elementoDescargado else { return PresentacionDescargas.titulo(descarga) }
        let archivo = elemento.archivo.split(whereSeparator: { $0 == "/" || $0 == "\\" })
            .last.map(String.init) ?? elemento.nombreVisible
        guard !archivo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return PresentacionDescargas.titulo(descarga)
        }
        let tipo = elemento.tipo == .lora ? "LoRA" : TextosZona02a.t("zona02a.fichaentidaduniversalswift.068")
        return TextosZona02a.t("zona02a.fichaentidaduniversalswift.004", String(describing: (archivo)), String(describing: (tipo)))
    }

    static func tituloModeloBase(id: String, familia: String?, modelos: [FilaModelo]) -> (titulo: String, navegable: Bool) {
        if let modelo = modelos.first(where: { $0.id == id }) {
            return (modelo.modelo.nombreVisible, true)
        }
        let clave = id.lowercased()
        if familia?.lowercased().contains("h3") == true || clave.contains("minimax_h3") {
            return ("MiniMax H3", false)
        }
        return (TextosZona02a.t("zona02a.fichaentidaduniversalswift.014"), false)
    }

    private static func consultaLoRADeElemento(_ elemento: ElementoDescargado) -> String? {
        if let hash = elemento.sha256, hashValido(hash) { return hash.lowercased() }
        return consultaLoRA(nombre: elemento.archivo, sha256: nil,
                            referencia: elemento.referenciaComfyUI ?? elemento.archivo)
    }

    private static func nonempty(_ value: String) -> String? {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
    }

    static func modeloCoincidente(conIDActualizacion id: String, modeloIDs: [String]) -> String? {
        let referencia = claveModelo(id)
        guard !referencia.isEmpty else { return nil }
        return modeloIDs.first { claveModelo($0) == referencia }
    }

    static func actualizacionID(_ actualizacionID: String,
                                categoria: CategoriaElementoActualizable, modeloID: String) -> Bool {
        guard categoria == .modelo else { return false }
        return modeloCoincidente(conIDActualizacion: actualizacionID, modeloIDs: [modeloID]) != nil
    }

    static func descargaCoincide(_ referencia: String, modeloID: String, nombreModelo: String) -> Bool {
        guard let clave = claveDescarga(referencia) else { return false }
        let id = claveIdentidad(modeloID)
        let nombre = claveIdentidad(nombreModelo)
        guard !clave.isEmpty else { return false }
        if clave == id || clave == nombre { return true }
        return nombreRepo(clave) == nombre
    }

    static func consultaLoRA(nombre: String?, sha256: String?, referencia: String) -> String? {
        if let nombre = consultaLoRASegura(nombre), !hashValido(nombre) { return nombre }
        if let hash = sha256, hashValido(hash) { return hash.lowercased() }
        if let nombreArchivo = nombreArchivoLoRAParaConsulta(nombre) { return nombreArchivo }
        if hashValido(referencia) { return referencia.lowercased() }
        return nil
    }

    static func consultaLoRASegura(_ valor: String?) -> String? {
        guard let valor else { return nil }
        let limpio = valor.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty, !esRutaLoRA(limpio) else { return nil }
        if hashValido(limpio) { return limpio.lowercased() }
        return limpio
    }

    private static func nombreArchivoLoRAParaConsulta(_ nombre: String?) -> String? {
        guard let nombre else { return nil }
        let limpio = nombre.trimmingCharacters(in: .whitespacesAndNewlines)
        let minuscula = limpio.lowercased()
        guard !limpio.isEmpty, !limpio.hasPrefix("/"), !limpio.hasPrefix("~/"),
              !minuscula.hasPrefix("file:"), !minuscula.hasPrefix("http://"),
              !minuscula.hasPrefix("https://"), !limpio.contains("/"), !limpio.contains("\\") else { return nil }
        let componentes = limpio.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        guard !componentes.isEmpty, !componentes.contains("."), !componentes.contains(".."),
              let ultimo = componentes.last else { return nil }
        let archivo = String(ultimo)
        let extensiones = [".safetensors", ".ckpt", ".pt", ".pth", ".bin", ".gguf"]
        let base = extensiones.first(where: { archivo.lowercased().hasSuffix($0) }).map {
            String(archivo.dropLast($0.count))
        } ?? archivo
        let limpioBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return limpioBase.isEmpty ? nil : limpioBase
    }

    static func tituloLoRA(_ nombre: String?) -> String? {
        guard let nombre else { return nil }
        let limpio = nombre.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return nil }
        let minuscula = limpio.lowercased()
        guard !minuscula.hasPrefix("http://"), !minuscula.hasPrefix("https://") else { return nil }
        let archivo = limpio.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? limpio
        let extensiones = [".safetensors", ".ckpt", ".pt", ".pth", ".bin", ".gguf"]
        let base = extensiones.first(where: { archivo.lowercased().hasSuffix($0) }).map {
            String(archivo.dropLast($0.count))
        } ?? archivo
        let titulo = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return titulo.isEmpty ? nil : titulo
    }

    static func relacionLoRA(_ lora: LoRaGeneracion) -> RelacionFichaUniversal? {
        guard let referencia = lora.id ?? lora.sha256 ?? lora.nombre else { return nil }
        let nombre = tituloLoRA(lora.nombre)
        let consulta = consultaLoRA(nombre: lora.nombre, sha256: lora.sha256, referencia: referencia)
        let destino = IdFichaUniversal(tipo: .lora, referencia: referencia, titulo: nombre,
                                       consultaCivitai: consulta)
        guard destino.valido else { return nil }
        return RelacionFichaUniversal(destino: destino, titulo: nombre ?? "LoRA", detalle: nil)
    }

    private static func hashValido(_ valor: String) -> Bool {
        valor.utf8.count == 64 && valor.unicodeScalars.allSatisfy {
            CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0)
        }
    }

    private static func claveModelo(_ valor: String) -> String {
        claveIdentidad(valor)
    }

    private static func claveIdentidad(_ valor: String) -> String {
        let limpia = valor.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefijos = ["modelo:", "hf:", "civitai:"]
        let sinPrefijo = prefijos.first(where: { limpia.lowercased().hasPrefix($0) }).map {
            String(limpia.dropFirst($0.count))
        } ?? limpia
        return sinPrefijo.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func claveDescarga(_ valor: String) -> String? {
        var limpia = valor.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpia.isEmpty, !limpia.hasPrefix("/"), !limpia.hasPrefix("~/"),
              !limpia.contains("\\"), !limpia.lowercased().hasPrefix("file:") else { return nil }
        if let componente = limpia.range(of: " (componente-", options: .caseInsensitive) {
            limpia = String(limpia[..<componente.lowerBound])
        }
        let clave = claveIdentidad(limpia)
        return clave.isEmpty ? nil : clave
    }

    private static func nombreRepo(_ clave: String) -> String? {
        let partes = clave.split(separator: "/", omittingEmptySubsequences: false)
        guard partes.count == 2, !partes[0].isEmpty, !partes[1].isEmpty else { return nil }
        let nombre = String(partes[1])
        let extensionesArchivo = [".safetensors", ".ckpt", ".pt", ".pth", ".bin", ".gguf"]
        guard !extensionesArchivo.contains(where: nombre.hasSuffix) else { return nil }
        return nombre
    }

    private static func esRutaLoRA(_ valor: String) -> Bool {
        let ruta = valor.trimmingCharacters(in: .whitespacesAndNewlines)
        let minuscula = ruta.lowercased()
        let extensiones = [".safetensors", ".ckpt", ".pt", ".pth", ".bin", ".gguf"]
        let prefijos = ["loras/", "lora/", "checkpoints/", "models/", "embeddings/", "~/", "/"]
        return ruta.contains("/") || ruta.contains("\\") || prefijos.contains(where: { minuscula.hasPrefix($0) })
            || extensiones.contains(where: { minuscula.hasSuffix($0) })
    }

    static func modeloDeDescarga(_ descarga: Descarga, modelos: [FilaModelo]) -> FilaModelo? {
        if let elemento = descarga.elementoDescargado {
            let referenciasExactas = [elemento.referenciaComfyUI, elemento.archivo].compactMap { $0 }
            let coincidencias = modelos.filter { referenciasExactas.contains($0.id) }
            return coincidencias.count == 1 ? coincidencias[0] : nil
        }
        let claves = [descarga.ident, descarga.entrada, descarga.resumen].compactMap { $0 }
        let exactos = modelos.filter { fila in
            claves.contains { referencia in
                guard let clave = claveDescarga(referencia) else { return false }
                return clave == claveIdentidad(fila.id)
            }
        }
        if exactos.count == 1 { return exactos[0] }
        guard exactos.isEmpty else { return nil }
        let porNombre = modelos.filter { fila in
            claves.contains { descargaCoincide($0, modeloID: fila.id, nombreModelo: fila.modelo.nombre) }
        }
        let identidades = Dictionary(grouping: porNombre, by: \.id)
        guard identidades.count == 1, let fila = porNombre.first else { return nil }
        return fila
    }

    /// Construye relaciones a partir del artefacto exacto de la descarga. Las
    /// generaciones y motores se derivan de sus IDs o hashes, nunca del nombre
    /// parcial del repositorio.
    static func relacionesDeDescarga(_ descarga: Descarga, modelos: [FilaModelo],
                                     generaciones: [ElementoGaleria],
                                     actualizaciones: [ElementoActualizable] = []) -> [RelacionFichaUniversal] {
        var relaciones: [RelacionFichaUniversal] = []

        func anadir(_ tipo: TipoEntidadFicha, referencia: String, titulo: String,
                    detalle: String? = nil, pestana: String? = nil, navegable: Bool = true) {
            let destino = IdFichaUniversal(tipo: tipo, referencia: referencia, titulo: titulo,
                                           pestanaGaleria: pestana)
            guard destino.valido, !relaciones.contains(where: { $0.id == destino.id }) else { return }
            relaciones.append(RelacionFichaUniversal(destino: destino, titulo: titulo, detalle: detalle,
                                                       navegable: navegable))
        }

        guard let elemento = descarga.elementoDescargado else {
            guard let modelo = modeloDeDescarga(descarga, modelos: modelos) else { return [] }
            anadir(.modelo, referencia: modelo.id, titulo: modelo.modelo.nombreVisible)
            let usos = generaciones.filter { $0.modelo?.id == modelo.id }
            for item in usos {
                anadir(.generacion, referencia: item.jobId, titulo: TextosZona02a.t("zona02a.fichaentidaduniversalswift.015", String(describing: (item.tipo))),
                       detalle: item.estado, pestana: PestanaGaleria.deTipoDeReferencia(item.tipo)?.rawValue)
                if let motorID = item.motorId {
                    anadir(.motor, referencia: motorID, titulo: motorID, detalle: TextosZona02a.t("zona02a.fichaentidaduniversalswift.043"))
                }
            }
            let actualizacion = actualizaciones.first {
                actualizacionID($0.id, categoria: $0.categoria, modeloID: modelo.id)
            }
            let estado = estadoActualizacionDescarga(actualizacion?.estado)
            anadir(.actualizacion,
                   referencia: actualizacion.map(referenciaActualizacion) ?? "modelo:descarga/\(descarga.id)",
                   titulo: actualizacion?.nombre ?? TextosZona02a.t("zona02a.fichaentidaduniversalswift.016", String(describing: (modelo.modelo.nombreVisible))),
                   detalle: estado)
            for motorID in RelacionModeloFichaUniversal.motoresDelModelo(modelo.modelo) {
                anadir(.motor, referencia: motorID, titulo: motorID, detalle: TextosZona02a.t("zona02a.fichaentidaduniversalswift.043"))
            }
            return relaciones
        }

        let modelo: FilaModelo?
        let usos: [ElementoGaleria]
        switch elemento.tipo {
        case .modelo:
            modelo = modeloDeDescarga(descarga, modelos: modelos)
            if let modelo {
                anadir(.modelo, referencia: modelo.id, titulo: modelo.modelo.nombreVisible)
            } else {
                anadir(.modelo, referencia: elemento.referenciaComfyUI ?? elemento.archivo,
                       titulo: elemento.nombreVisible)
            }
            usos = generaciones.filter { generacion in
                if let referenciaExacta = elemento.referenciaComfyUI,
                   generacion.modelo?.id == referenciaExacta { return true }
                guard let hash = elemento.sha256, let hashGenerado = generacion.modelo?.sha256 else { return false }
                return hashGenerado.caseInsensitiveCompare(hash) == .orderedSame
            }
        case .lora:
            modelo = nil
            usos = generaciones.filter { generacion in
                generacion.loras.contains { lora in
                    guard let hash = elemento.sha256, let hashUsado = lora.sha256 else { return false }
                    return hashUsado.caseInsensitiveCompare(hash) == .orderedSame
                }
            }
            let loraUsada = usos.lazy.flatMap(\.loras).first { lora in
                guard let hash = elemento.sha256 else { return false }
                return lora.sha256?.caseInsensitiveCompare(hash) == .orderedSame
            }
            let relacion = loraUsada.flatMap(relacionLoRA) ?? relacionLoRA(
                LoRaGeneracion(id: elemento.referenciaComfyUI ?? elemento.archivo,
                               nombre: elemento.archivo, sha256: elemento.sha256))
            if let relacion, relacion.destino.valido,
               !relaciones.contains(where: { $0.id == relacion.id }) {
                relaciones.append(relacion)
            }
        }

        for item in usos {
            let pestana = PestanaGaleria.deTipoDeReferencia(item.tipo)?.rawValue
            anadir(.generacion, referencia: item.jobId, titulo: TextosZona02a.t("zona02a.fichaentidaduniversalswift.044", String(describing: (item.tipo))),
                   detalle: item.estado, pestana: pestana)
            if elemento.tipo == .lora, let modeloID = item.modelo?.id {
                let base = tituloModeloBase(id: modeloID, familia: item.modelo?.familia, modelos: modelos)
                anadir(.modelo, referencia: modeloID, titulo: base.titulo,
                       detalle: TextosZona02a.t("zona02a.fichaentidaduniversalswift.045"), navegable: base.navegable)
            }
            if let motorID = item.motorId {
                anadir(.motor, referencia: motorID, titulo: motorID, detalle: TextosZona02a.t("zona02a.fichaentidaduniversalswift.043"))
            }
        }

        let actualizacion = actualizacionDeDescarga(descarga, elemento: elemento,
                                                    modelo: modelo, actualizaciones: actualizaciones)
        let estadoActualizacion = estadoActualizacionDescarga(actualizacion?.estado)
        let referenciaActualizacion: String
        let tituloActualizacion: String
        if let actualizacion {
            referenciaActualizacion = Self.referenciaActualizacion(actualizacion)
            tituloActualizacion = actualizacion.nombre
        } else {
            referenciaActualizacion = "modelo:descarga/\(descarga.id)"
            tituloActualizacion = TextosZona02a.t("zona02a.fichaentidaduniversalswift.017", String(describing: (elemento.nombreVisible)))
        }
        anadir(.actualizacion, referencia: referenciaActualizacion, titulo: tituloActualizacion,
               detalle: estadoActualizacion)

        if let modelo {
            for motorID in RelacionModeloFichaUniversal.motoresDelModelo(modelo.modelo) {
                anadir(.motor, referencia: motorID, titulo: motorID, detalle: TextosZona02a.t("zona02a.fichaentidaduniversalswift.057"))
            }
        }
        return relaciones
    }

    static func estadoActualizacionDescarga(_ estado: String?) -> String {
        estado?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "actualizacion"
            ? TextosZona02a.t("zona02a.fichaentidaduniversalswift.005") : TextosZona02a.t("zona02a.fichaentidaduniversalswift.006")
    }

    private static func actualizacionDeDescarga(_ descarga: Descarga, elemento: ElementoDescargado,
                                                 modelo: FilaModelo?,
                                                 actualizaciones: [ElementoActualizable]) -> ElementoActualizable? {
        actualizaciones.first { actualizacion in
            guard actualizacion.categoria == .modelo else { return false }
            if let modelo, modelo.id == elemento.referenciaComfyUI,
               actualizacionID(actualizacion.id, categoria: actualizacion.categoria,
                               modeloID: modelo.id) { return true }
            let id = actualizacion.id.hasPrefix("modelo:")
                ? String(actualizacion.id.dropFirst("modelo:".count)) : actualizacion.id
            if let hash = elemento.sha256, hash.caseInsensitiveCompare(id) == .orderedSame { return true }
            return elemento.archivo == id || elemento.referenciaComfyUI == id
        }
    }

    private static func referenciaActualizacion(_ actualizacion: ElementoActualizable) -> String {
        let prefijo = "\(actualizacion.categoria.rawValue):"
        return actualizacion.id.hasPrefix(prefijo) ? actualizacion.id : prefijo + actualizacion.id
    }
}

/// Una única instancia lee las relaciones locales y conserva la lectura entre fichas.
@Observable
@MainActor
final class ContextoFichasUniversal {
    static let compartido = ContextoFichasUniversal()

    @ObservationIgnored
    private let fabricarAlmacenActualizaciones: (CategoriaElementoActualizable) -> AlmacenActualizacionesElemento
    @ObservationIgnored
    private let clienteGeneracionesFicha: BackendCliente

    let galeria = AlmacenGaleria()
    let grafo = EstadoGrafoFicha()
    let chat = AlmacenChatVLM.paraEsteMac()
    let proyectos = AlmacenProyectos.compartido
    private(set) var almacenesActualizaciones: [CategoriaElementoActualizable: AlmacenActualizacionesElemento] = [:]
    private(set) var generacionesPorIdentidad: [IdentidadGeneracionesFicha: [ElementoGaleria]] = [:]
    /// Una generación pedida por su job: la ficha no depende de la pestaña
    /// que la Galería tuviera abierta antes.
    private(set) var generacionesPorJob: [String: ElementoGaleria] = [:]
    /// Motivo visible cuando la fuente no devolvió la generación pedida: la
    /// ficha no oculta el fallo tras «Sin datos».
    private(set) var errorGeneraciones: [String: String] = [:]

    private var galeriaPreparada = false
    private var galeriaCargada = false
    private var chatCargado = false
    private var categoriasActualizacionesCargadas = Set<CategoriaElementoActualizable>()
    private var cargasActualizaciones: [CategoriaElementoActualizable: Task<Void, Never>] = [:]
    @ObservationIgnored private var identidadesGeneracionesCargadas = Set<IdentidadGeneracionesFicha>()
    @ObservationIgnored private var cargasGeneraciones: [IdentidadGeneracionesFicha: Task<Void, Never>] = [:]
    @ObservationIgnored private var jobsGeneracionCargados = Set<String>()
    @ObservationIgnored private var cargasGeneracion: [String: Task<Void, Never>] = [:]

    init(clienteGeneracionesFicha: BackendCliente = BackendCliente(),
         fabricarAlmacenActualizaciones: @escaping (CategoriaElementoActualizable) -> AlmacenActualizacionesElemento = { _ in
             AlmacenActualizacionesElemento()
         }) {
        self.clienteGeneracionesFicha = clienteGeneracionesFicha
        self.fabricarAlmacenActualizaciones = fabricarAlmacenActualizaciones
    }

    var elementosActualizaciones: [ElementoActualizable] {
        [CategoriaElementoActualizable.modelo, .motor, .runtime, .nodo]
            .flatMap { almacenesActualizaciones[$0]?.elementos ?? [] }
    }

    func generacionesParaFicha(_ ficha: IdFichaUniversal, descargas: [Descarga]) -> [ElementoGaleria] {
        if [.generacion, .receta].contains(ficha.tipo) {
            return generacionesPorJob[ficha.referencia].map { [$0] } ?? []
        }
        guard ResolucionRelacionesFicha.usaConsultaDedicadaDeGeneraciones(ficha) else {
            return galeria.elementos
        }
        guard let identidad = ResolucionRelacionesFicha.identidadGeneraciones(para: ficha, descargas: descargas) else {
            return []
        }
        return generacionesPorIdentidad[identidad] ?? []
    }

    /// Lee una generación por job, con sus textos, sin depender de la pestaña
    /// de la Galería. Un job inexistente no se inventa.
    func cargarGeneracion(_ jobId: String) async {
        guard !jobsGeneracionCargados.contains(jobId) else { return }
        if let carga = cargasGeneracion[jobId] {
            await carga.value
            return
        }
        let carga = Task { [weak self] in
            guard let self else { return }
            await self.leerGeneracion(jobId)
        }
        cargasGeneracion[jobId] = carga
        await carga.value
        cargasGeneracion[jobId] = nil
    }

    /// Vuelve a pedir la generación aunque una lectura anterior fallara.
    func reintentarGeneracion(_ jobId: String) async {
        jobsGeneracionCargados.remove(jobId)
        errorGeneraciones[jobId] = nil
        await cargarGeneracion(jobId)
    }

    private func leerGeneracion(_ jobId: String) async {
        do {
            let respuesta = try await clienteGeneracionesFicha.generacionesListar(
                ambito: "galeria", jobId: jobId, limite: 1, textos: true)
            if let error = respuesta.error {
                errorGeneraciones[jobId] = error.mensaje
                return
            }
            guard let elemento = respuesta.elementos.first else {
                errorGeneraciones[jobId] = TextosZona02a.t("zona02a.fichaentidaduniversalswift.018")
                return
            }
            generacionesPorJob[jobId] = elemento
            errorGeneraciones[jobId] = nil
            jobsGeneracionCargados.insert(jobId)
        } catch {
            errorGeneraciones[jobId] = ErrorLegible.causaEnFrase(error)
        }
    }

    func cargarGeneracionesRelacionadas(para ficha: IdFichaUniversal, descargas: [Descarga]) async {
        guard let identidad = ResolucionRelacionesFicha.identidadGeneraciones(para: ficha, descargas: descargas) else {
            return
        }
        await cargarGeneraciones(identidad)
    }

    private func cargarGeneraciones(_ identidad: IdentidadGeneracionesFicha) async {
        guard !identidadesGeneracionesCargadas.contains(identidad) else { return }
        if let carga = cargasGeneraciones[identidad] {
            await carga.value
            return
        }
        // Esta lectura pertenece al contexto compartido y no al ciclo de vida
        // de la ventana que pidió la ficha.
        let carga = Task { [weak self] in
            guard let self else { return }
            await self.leerGeneraciones(identidad)
        }
        cargasGeneraciones[identidad] = carga
        await carga.value
        cargasGeneraciones[identidad] = nil
    }

    private func leerGeneraciones(_ identidad: IdentidadGeneracionesFicha) async {
        var cursor: String?
        var cursoresSolicitados = Set<String>()
        var elementos: [ElementoGaleria] = []
        var jobsIncluidos = Set<String>()

        do {
            while true {
                let respuesta: RespuestaListarGeneraciones
                switch identidad {
                case let .modelo(id):
                    respuesta = try await clienteGeneracionesFicha.generacionesListar(
                        ambito: "galeria", modelo: id, cursor: cursor)
                case let .lora(id):
                    respuesta = try await clienteGeneracionesFicha.generacionesListar(
                        ambito: "galeria", lora: id, cursor: cursor)
                }
                guard respuesta.error == nil else { return }
                for elemento in respuesta.elementos
                where ResolucionRelacionesFicha.coincideIdentidadGeneracion(elemento, identidad: identidad) {
                    if jobsIncluidos.insert(elemento.jobId).inserted { elementos.append(elemento) }
                }
                guard let siguiente = respuesta.siguienteCursor, !siguiente.isEmpty,
                      cursoresSolicitados.insert(siguiente).inserted else { break }
                cursor = siguiente
            }
            generacionesPorIdentidad[identidad] = elementos
            identidadesGeneracionesCargadas.insert(identidad)
        } catch {
            // No se marca como completada; al volver a abrir la ficha se reintenta.
        }
    }

    func preparar(_ id: IdFichaUniversal, descargas: [Descarga], app: AlmacenApp) async {
        if id.tipo == .grafo {
            await grafo.refrescar(id.referencia)
            return
        }
        if [.generacion, .receta].contains(id.tipo) {
            await cargarGeneracion(id.referencia)
        } else if id.idGrafo == nil, ResolucionRelacionesFicha.usaConsultaDedicadaDeGeneraciones(id) {
            await cargarGeneracionesRelacionadas(para: id, descargas: descargas)
        } else if id.idGrafo == nil {
            if !galeriaPreparada {
                galeriaPreparada = true
                await galeria.preparar()
            }
            if !galeriaCargada {
                await galeria.recargar()
                galeriaCargada = true
            }
        }
        if !chatCargado && (
            [.modelo, .chat, .proyecto].contains(id.tipo)
                || (id.tipo == .actualizacion && id.categoriaActualizacion == .modelo)
        ) {
            await chat.cargar()
            chatCargado = true
        }
        if id.tipo != .actualizacion || id.categoriaActualizacion == .modelo || id.categoriaActualizacion == .motor {
            await app.cargarSiHaceFalta(.inventario)
        }
        if [.modelo, .motor, .generacion, .receta, .descarga].contains(id.tipo)
            || (id.tipo == .actualizacion && id.categoriaActualizacion == .motor) {
            if let motores = Seccion.todasPorId["motores"] { await app.cargarSiHaceFalta(motores) }
        }
        if id.tipo == .chat || id.tipo == .proyecto {
            proyectos.cargar()
        }
        if id.tipo == .actualizacion {
            await cargarActualizaciones(id.categoriaActualizacion)
        } else if id.tipo == .modelo || id.tipo == .descarga {
            await cargarActualizaciones(.modelo)
        } else if id.tipo == .motor {
            await cargarActualizaciones(.motor)
        }
        if let idGrafo = id.idGrafo { await grafo.refrescar(idGrafo) }
    }

    func cargarActualizaciones(_ categoria: CategoriaElementoActualizable?) async {
        guard let categoria, !categoriasActualizacionesCargadas.contains(categoria) else { return }
        let almacen: AlmacenActualizacionesElemento
        if let existente = almacenesActualizaciones[categoria] {
            almacen = existente
        } else {
            almacen = fabricarAlmacenActualizaciones(categoria)
            almacenesActualizaciones[categoria] = almacen
        }
        if let carga = cargasActualizaciones[categoria] {
            await carga.value
            if Self.lecturaCompletada(almacen) { categoriasActualizacionesCargadas.insert(categoria) }
            return
        }
        // La lectura pertenece al contexto compartido, no al ciclo de vida de una
        // ventana. Si se cierra la ficha, la carga acaba y queda en caché aquí.
        let carga = Task { await almacen.cargar(categoria) }
        cargasActualizaciones[categoria] = carga
        await carga.value
        cargasActualizaciones[categoria] = nil
        if Self.lecturaCompletada(almacen) { categoriasActualizacionesCargadas.insert(categoria) }
    }

    private static func lecturaCompletada(_ almacen: AlmacenActualizacionesElemento) -> Bool {
        almacen.fase == .listo || almacen.fase == .vacio
    }
}

struct BotonFichaUniversal: View {
    let entidad: IdFichaUniversal
    var titulo = TextosZona02a.t("zona02a.fichaentidaduniversalswift.019")
    var compacto = false

    @Environment(\.openWindow) private var openWindow
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?

    var body: some View {
        Button(action: abrir) {
            if compacto {
                IconoPixel(.abrirFuera)
            } else {
                HStack(spacing: Estilo.espacioMicro) {
                    IconoPixel(.abrirFuera)
                    Text(titulo)
                }
            }
        }
            .buttonStyle(.bridaSecundario)
            .accessibilityLabel(TextosZona02a.t("entidad.abrir-ficha", entidad.titulo ?? entidad.tipo.titulo))
        .tooltipBrida(TextosZona02a.t("entidad.abrir-ficha", entidad.titulo ?? entidad.tipo.titulo))
            .disabled(!entidad.valido)
    }

    private func abrir() {
        guard entidad.valido else { return }
        secciones?.solicitarFicha(entidad)
        openWindow(id: VentanaFichaUniversalScene.id, value: entidad)
    }
}

struct VentanaFichaUniversal: View {
    let id: IdFichaUniversal

    @Environment(AlmacenApp.self) private var app
    @Environment(AlmacenDescargas.self) private var descargas
    @Environment(EstadoSecciones.self) private var secciones
    @Environment(\.dismiss) private var dismiss
    @State private var contexto = ContextoFichasUniversal.compartido
    @State private var actualizacionesModelo = AlmacenActualizaciones()
    @State private var servicios = AlmacenServicios()
    @State private var gestion: AlmacenGestion?
    @State private var ruta: [IdFichaUniversal] = []
    /// Audio local de una generación de voz: habilita «Clonación de voz» solo
    /// cuando el archivo existe de verdad.
    @State private var entradaVoz: EntradaVozGaleria?

    private var actual: IdFichaUniversal { ruta.last ?? id }
    private var modelo: FilaModelo? { app.inventario.valor?.first { $0.id == actual.referencia } }
    private var motor: MotorCatalogo? { app.motoresCatalogo.valor?.motores.first { $0.id == actual.referencia } }
    private var generacionesFicha: [ElementoGaleria] {
        contexto.generacionesParaFicha(actual, descargas: descargas.cola)
    }
    private var generacion: ElementoGaleria? { generacionesFicha.first { $0.jobId == actual.referencia } }
    /// Destinos válidos para esta ficha. Se recalcula con el estado real: un
    /// proyecto que ya tiene el resultado no vuelve a ofrecerse.
    private var envios: [DestinoEnvio] {
        ReglasEnvioA.destinos(entidad: actual, modelo: modelo, generacion: generacion,
                              proyectos: contexto.proyectos.proyectos,
                              hayMuestraVoz: entradaVoz != nil)
    }
    private var conversacion: ConversacionVLM? {
        guard let uuid = UUID(uuidString: actual.referencia) else { return nil }
        return contexto.chat.conversaciones.first { $0.id == uuid }
    }
    private var proyecto: ProyectoLocal? {
        guard let uuid = UUID(uuidString: actual.referencia) else { return nil }
        return contexto.proyectos.proyecto(id: uuid)
    }
    private var descarga: Descarga? { descargas.cola.first { $0.id == actual.referencia } }
    private var actualizacion: ElementoActualizable? {
        contexto.elementosActualizaciones.first { Self.referenciaFicha($0) == actual.referencia }
    }

    private static func referenciaFicha(_ elemento: ElementoActualizable) -> String {
        let prefijo = "\(elemento.categoria.rawValue):"
        return elemento.id.hasPrefix(prefijo) ? elemento.id : prefijo + elemento.id
    }

    var body: some View {
        Group {
            if actual.tipo == .modelo, let modelo {
                fichaModelo(modelo)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
                        identidad
                        if PresentacionFichaUniversal.muestraRelacionesEnContenedor(tipo: actual.tipo),
                           actual.idGrafo == nil {
                            RelacionesAgrupadasFicha(relaciones: relacionesDisponibles, origen: actual)
                        }
                        // El fallo de carga de una generación debe verse sin desplegar «Detalles».
                        if !esGeneracionOreceta || estadoGeneracion != .datos { datosEntidad }
                        // Una generación no necesita dos pliegues: prompt y
                        // procedencia comparten «Detalles».
                        DesplegableBrida(esGeneracionOreceta ? TextosZona02a.t("zona02a.fichaentidaduniversalswift.020") : TextosZona02a.t("zona02a.fichaentidaduniversalswift.069")) {
                            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                                if esGeneracionOreceta, let generacion {
                                    // Los mismos datos y el mismo reproductor que el detalle de Galería
                                    // (tipo, estado, modelo, parámetros, métricas, prompt): a un clic.
                                    if generacion.esAudio, let ruta = generacion.salidas.first?.ruta, !ruta.isEmpty {
                                        ReproductorOndaAudio(url: URL(fileURLWithPath: ruta),
                                                             etiqueta: generacion.etiquetaTipo, onda: nil)
                                    }
                                    GaleriaDetalle.RecetaDetalle(elemento: generacion, textos: generacion.textos,
                                                                 cargandoTextos: false, errorTextos: nil)
                                }
                                Text(actual.referencia)
                                    .font(Estilo.procedencia)
                                    .foregroundStyle(Estilo.textoSecundario)
                            }
                            .padding(.top, Estilo.espacioControl)
                        }
                        if PresentacionFichaUniversal.muestraRelacionesEnContenedor(tipo: actual.tipo),
                           let idGrafo = actual.idGrafo {
                            RelacionesGrafoFicha(id: idGrafo, origen: actual, estado: contexto.grafo)
                        }
                    }
                    .padding(Estilo.espacioMargen)
                    .frame(maxWidth: 900, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .barrasBrida()
            }
        }
        .ventanaDeFicha(titulo: actual.titulo ?? tituloResuelto, cerrar: { dismiss() }) { navegacion }
        .frame(minWidth: 720, minHeight: 560)
        .overlay(alignment: .bottomTrailing) {
            AvisoEnvioVista().padding(Estilo.espacioTarjeta)
        }
        .task(id: actual.id) {
            if ruta.isEmpty { ruta = [id] }
            await contexto.preparar(actual, descargas: descargas.cola, app: app)
            if actual.tipo == .generacion {
                if contexto.proyectos.proyectos.isEmpty { contexto.proyectos.cargar() }
                if let generacion, generacion.tipo == "audio_voz" {
                    entradaVoz = GaleriaGeneracionesVoz.leer().first {
                        $0.id == generacion.jobId
                            || $0.carpeta.lastPathComponent == generacion.jobId
                    }
                } else {
                    entradaVoz = nil
                }
            } else {
                entradaVoz = nil
            }
            if actual.tipo == .modelo, actualizacionesModelo.fase == .inicial {
                await actualizacionesModelo.cargar()
            }
            if actual.tipo == .modelo, gestion == nil {
                let nuevo = AlmacenGestion.para(app)
                gestion = nuevo
                await nuevo.cargarInventario()
            }
        }
    }

    private func fichaModelo(_ fila: FilaModelo) -> some View {
        FichaModelo(fila: fila, marca: app.inventario.marca,
                    sha256Descarga: descargaDeModelo?.elementoDescargado?.sha256,
                    estadoGrafo: contexto.grafo)
            .environment(actualizacionesModelo)
            .environment(servicios)
            .environment(\.fichaUniversalActiva, true)
            .environment(\.relacionesFichaUniversal, relacionesDisponibles)
            .environment(\.origenFichaUniversal, actual)
            .gestionModelos(gestion)
    }

    private var navegacion: some View {
        HStack(spacing: Estilo.espacioControl) {
            if ruta.count > 1 {
                Button(TextosZona02a.t("comun.atras")) { ruta.removeLast() }
                    .buttonStyle(.bridaSecundario)
                HStack(spacing: 4) {
                    ForEach(Array(ruta.enumerated()), id: \.element.id) { index, entidad in
                        if index > 0 { IconoPixel(.desplegableCerrado).foregroundStyle(Estilo.textoSecundario).accessibilityHidden(true) }
                        Button(entidad.titulo ?? entidad.tipo.titulo) {
                            ruta = Array(ruta.prefix(index + 1))
                        }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02a.t("entidad.ir-ficha", entidad.titulo ?? entidad.tipo.titulo))
                        .tooltipBrida(TextosZona02a.t("entidad.volver-a", entidad.titulo ?? entidad.tipo.titulo))
                        .disabled(index == ruta.count - 1)
                    }
                }
                .lineLimit(1)
                .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if !envios.isEmpty {
                // El icono conserva la acción; el rótulo vive en tooltip y
                // etiqueta accesible, sin gastar una línea de la ficha.
                MenuAccionesBrida(TextosZona02a.t("zona02a.fichaentidaduniversalswift.021"), acciones: AccionesMenuEnvioA.crear(destinos: envios) { destino in
                    Task {
                        await ServicioEnvioA.ejecutar(
                            destino, modelo: modelo, generacion: generacion,
                            entradaVoz: entradaVoz, estado: secciones)
                    }
                }, alinearMenuDerecha: true, anchoMenuMinimo: 260, icono: .abrirFuera)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var identidad: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(esGeneracionOreceta ? tituloGeneracionVisible
                     : (actual.tipo == .lora || actual.tipo == .grafo ? tituloResuelto : (actual.titulo ?? tituloResuelto)))
                    .font(Estilo.tituloVista)
                    .foregroundStyle(Estilo.texto)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if esGeneracionOreceta {
                    // El tipo lo dice la ficha y el estado basta con su icono:
                    // la lectura principal no repite dos rótulos de contexto.
                    IconoPixel(iconoEstadoGeneracion)
                        .foregroundStyle(colorEstadoGeneracion)
                        .tooltipBrida(TextosZona02a.t("entidad.estado", estadoResuelto))
                        .accessibilityLabel(TextosZona02a.t("entidad.estado", estadoResuelto))
                }
            }
            if !esGeneracionOreceta {
                HStack(spacing: Estilo.espacioControl) {
                    Text(actual.tipo.titulo)
                    Text("·")
                    Text(estadoResuelto)
                }
                .font(Estilo.descripcion)
                .foregroundStyle(Estilo.textoSecundario)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var esGeneracionOreceta: Bool {
        actual.tipo == .generacion || actual.tipo == .receta
    }

    /// La ficha mantiene la identificación breve arriba y deja el prompt
    /// completo en «Detalles», donde se puede leer sin truncarlo.
    private var tituloGeneracionVisible: String {
        guard let tipo = generacion?.tipo else { return TextosZona02a.t("zona02a.fichaentidaduniversalswift.046") }
        return switch tipo {
        case "imagen": TextosZona02a.t("zona02a.fichaentidaduniversalswift.022")
        case "video": TextosZona02a.t("zona02a.fichaentidaduniversalswift.023")
        case "audio_voz": TextosZona02a.t("zona02a.fichaentidaduniversalswift.047")
        case "audio_musica": TextosZona02a.t("zona02a.fichaentidaduniversalswift.024")
        case "modelo_3d": TextosZona02a.t("zona02a.fichaentidaduniversalswift.025")
        default: TextosZona02a.t("zona02a.fichaentidaduniversalswift.046")
        }
    }

    private var iconoEstadoGeneracion: IconoBrida {
        EstadoFichaGeneracion.icono(paraEstado: estadoResuelto)
    }

    private var estadoGeneracion: EstadoFichaGeneracion {
        EstadoFichaGeneracion.resolver(hayGeneracion: generacion != nil,
                                       motivoError: contexto.errorGeneraciones[referenciaActual])
    }

    private var colorEstadoGeneracion: Color {
        switch estadoResuelto.lowercased() {
        case "completado", "completada", "listo", "lista": Estilo.estadoActivo
        case "fallo", "error", "cancelado", "cancelada": Estilo.estadoError
        default: Estilo.estadoTrabajando
        }
    }

    /// Identificador de la entidad actual para las lecturas internas. La
    /// referencia visible sigue viviendo solo en «Procedencia»/«Detalles».
    private var referenciaActual: String { actual.referencia }

    @ViewBuilder
    private var datosEntidad: some View {
        switch actual.tipo {
        case .motor:
            if let motor {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    if let aviso = motor.avisoMemoria, !aviso.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                            IconoPixel(.aviso)
                                .foregroundStyle(Estilo.estadoTrabajando)
                                .accessibilityHidden(true)
                            Text(aviso)
                                .font(Estilo.ayuda)
                                .foregroundStyle(Estilo.textoCuerpo)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(aviso)
                    }
                    pares([
                        (TextosZona02a.t("zona02a.fichaentidaduniversalswift.007"), motor.versionInstalada ?? TextosZona02a.t("zona02a.fichaentidaduniversalswift.008")),
                        (TextosZona02a.t("zona02a.fichaentidaduniversalswift.026"), motor.modelosCompatibles.joined(separator: ", "))
                    ])
                }
            } else { noDisponible }
        case .generacion, .receta:
            if let generacion {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    HStack(spacing: Estilo.espacioControl) {
                        IconoPixel(.motores)
                            .foregroundStyle(Estilo.iconoTerciario)
                            .accessibilityLabel(TextosZona02a.t("zona02a.fichaentidaduniversalswift.027"))
                        Text(PresentacionEvento.motorPresentado(generacion.motorId) ?? TextosZona02a.t("zona02a.fichaentidaduniversalswift.048"))
                            .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                    }
                    HStack(spacing: Estilo.espacioControl) {
                        IconoPixel(.galeriaGeneraciones)
                            .foregroundStyle(Estilo.iconoTerciario)
                            .accessibilityLabel(TextosZona02a.t("zona02a.fichaentidaduniversalswift.028"))
                        Text(String(generacion.salidas.count))
                            .font(Estilo.cuerpo).monospacedDigit().foregroundStyle(Estilo.texto)
                    }
                }
            } else if let motivo = contexto.errorGeneraciones[referenciaActual] {
                EstadoSinDatos(titulo: TextosZona02a.t("zona02a.fichaentidaduniversalswift.029"), causa: motivo, esError: true) {
                    Task { await contexto.reintentarGeneracion(referenciaActual) }
                }
            } else { noDisponible }
        case .lora:
            pares([
                (TextosZona02a.t("zona02a.fichaentidaduniversalswift.070"), generacionLoRA.isEmpty ? TextosZona02a.t("zona02a.fichaentidaduniversalswift.030") : TextosZona02a.t("zona02a.fichaentidaduniversalswift.071", String(describing: (generacionLoRA.count))))
            ])
        case .chat:
            if let conversacion {
                pares([
                    (TextosZona02a.t("zona02a.fichaentidaduniversalswift.072"), conversacion.modelo),
                    (TextosZona02a.t("zona02a.fichaentidaduniversalswift.073"), String(conversacion.mensajes.count))
                ])
            } else { noDisponible }
        case .proyecto:
            if let proyecto {
                pares([
                    (TextosZona02a.t("zona02a.fichaentidaduniversalswift.074"), String(proyecto.conversaciones.count)),
                    (TextosZona02a.t("zona02a.fichaentidaduniversalswift.075"), String(proyecto.recetas.count))
                ])
            } else { noDisponible }
        case .descarga:
            if let descarga {
                pares([
                    (TextosZona02a.t("zona02a.fichaentidaduniversalswift.076"), ResolucionRelacionesFicha.tituloFichaDescarga(descarga)),
                    (TextosZona02e.t("barra.componente.progreso"), progreso(descarga))
                ])
            } else { noDisponible }
        case .actualizacion:
            if let actualizacion {
                pares([
                    (TextosZona02a.t("zona02a.fichaentidaduniversalswift.009"), actualizacion.versionInstalada ?? TextosZona02a.t("zona02a.fichaentidaduniversalswift.048")),
                    (TextosZona02a.t("zona02a.fichaentidaduniversalswift.049"), actualizacion.versionDisponible ?? TextosZona02a.t("zona02a.fichaentidaduniversalswift.048"))
                ])
            } else if let descarga = descargaDeActualizacion {
                pares([
                    (TextosZona02a.t("zona02a.fichaentidaduniversalswift.031"), estadoActualizacionDeDescarga(descarga)),
                    (TextosZona02a.t("zona02a.fichaentidaduniversalswift.077"), descarga.elementoDescargado?.nombreVisible ?? PresentacionDescargas.titulo(descarga))
                ])
            } else { noDisponible }
        case .modelo:
            if let descarga = descargaDeModelo, let elemento = descarga.elementoDescargado {
                // El hash es un dato de integridad: no se borra, se pliega.
                DesplegableBrida(TextosZona02a.t("zona02a.fichaentidaduniversalswift.032")) {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        pares([
                            (TextosZona02a.t("zona02a.fichaentidaduniversalswift.010"), elemento.archivo),
                            (TextosZona02a.t("zona02a.fichaentidaduniversalswift.078"), elemento.repositorio),
                            ("SHA-256", elemento.sha256 ?? TextosZona02a.t("zona02a.fichaentidaduniversalswift.048"))
                        ])
                    }
                    .padding(.top, Estilo.espacioControl)
                }
            } else { noDisponible }
        case .grafo:
            RelacionesGrafoFicha(id: referenciaActual, origen: actual, estado: contexto.grafo)
        }
    }

    private var noDisponible: some View {
        Text(TextosZona02a.t("entidad.sin-datos"))
            .font(Estilo.descripcion)
            .foregroundStyle(Estilo.textoSecundario)
    }

    private func pares(_ filas: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ForEach(filas, id: \.0) { fila in
                if !fila.1.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioTarjeta) {
                        Text(fila.0).font(Estilo.etiqueta).foregroundStyle(Estilo.textoSecundario)
                            .frame(width: 120, alignment: .leading)
                        Text(fila.1).font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// El título de una generación es su prompt, no su job_id: el identificador
    /// crudo vive en «Procedencia», plegado.
    private func tituloDeGeneracion(_ reserva: String) -> String {
        guard let texto = generacion?.textos?.prompt?
            .trimmingCharacters(in: .whitespacesAndNewlines), !texto.isEmpty else { return reserva }
        let palabras = texto.split(whereSeparator: \.isWhitespace)
        let corto = palabras.prefix(2).joined(separator: " ")
        return palabras.count > 2 ? corto + "…" : corto
    }

    private var tituloResuelto: String {
        switch actual.tipo {
        case .modelo: modelo?.modelo.nombreVisible ?? actual.referencia
        case .motor: PresentacionEvento.motorPresentado(motor?.id) ?? motor?.id ?? TextosZona02a.t("zona02a.fichaentidaduniversalswift.079")
        case .lora: ResolucionRelacionesFicha.tituloLoRA(loraEncontrada?.nombre)
            ?? ResolucionRelacionesFicha.tituloLoRA(actual.titulo) ?? TextosZona02a.t("zona02a.fichaentidaduniversalswift.033")
        case .generacion: tituloDeGeneracion(TextosZona02a.t("zona02a.fichaentidaduniversalswift.058"))
        case .receta: tituloDeGeneracion(TextosZona02a.t("zona02a.fichaentidaduniversalswift.080"))
        case .chat: conversacion?.titulo ?? actual.referencia
        case .proyecto: proyecto?.nombre ?? actual.referencia
        case .descarga:
            descarga.map(ResolucionRelacionesFicha.tituloFichaDescarga)
                ?? PresentacionDescargas.titulo(Descarga(id: actual.referencia, resumen: nil, estado: TextosZona02a.t("zona02a.fichaentidaduniversalswift.059")))
        case .actualizacion:
            actualizacion?.nombre ?? descargaDeActualizacion.map {
                TextosZona02a.t("zona02a.fichaentidaduniversalswift.034", String(describing: ($0.elementoDescargado?.nombreVisible ?? PresentacionDescargas.titulo($0))))
            } ?? actual.referencia
        case .grafo:
            PresentacionGrafoFicha.etiquetaNodo(actual.titulo, id: actual.referencia,
                                                reserva: TextosZona02a.t("ficha.grafo.entidad"))
        }
    }

    private var estadoResuelto: String {
        switch actual.tipo {
        case .modelo:
            guard let modelo else { return descargaDeModelo == nil ? TextosZona02a.t("zona02a.fichaentidaduniversalswift.035") : TextosZona02a.t("zona02a.fichaentidaduniversalswift.081") }
            return modelo.modelo.trabajando ? TextosZona02a.t("zona02a.fichaentidaduniversalswift.036") : (modelo.modelo.activo ? TextosZona02a.t("zona02a.fichaentidaduniversalswift.060") : TextosZona02a.t("zona02a.fichaentidaduniversalswift.061"))
        case .motor: return motor?.estado ?? TextosZona02a.t("zona02a.fichaentidaduniversalswift.048")
        case .lora: return generacionLoRA.isEmpty ? TextosZona02a.t("zona02a.fichaentidaduniversalswift.037") : TextosZona02a.t("zona02a.fichaentidaduniversalswift.050")
        case .generacion:
            return EstadoFichaGeneracion.etiqueta(estado: generacion?.estado,
                                                  motivoError: generacion == nil ? contexto.errorGeneraciones[referenciaActual] : nil)
        case .receta: return generacion?.receta == nil ? TextosZona02a.t("zona02a.fichaentidaduniversalswift.038") : TextosZona02a.t("zona02a.fichaentidaduniversalswift.082")
        case .chat: return conversacion == nil ? TextosZona02a.t("zona02a.fichaentidaduniversalswift.051") : TextosZona02a.t("zona02a.fichaentidaduniversalswift.039")
        case .proyecto: return proyecto.map { $0.archivado ? TextosZona02a.t("zona02a.fichaentidaduniversalswift.052") : TextosZona02a.t("zona02a.fichaentidaduniversalswift.053") } ?? TextosZona02a.t("zona02a.fichaentidaduniversalswift.051")
        case .descarga: return descarga?.estado ?? TextosZona02a.t("zona02a.fichaentidaduniversalswift.051")
        case .actualizacion:
            return actualizacion?.estadoVisible ?? descargaDeActualizacion.map(estadoActualizacionDeDescarga) ?? TextosZona02a.t("zona02a.fichaentidaduniversalswift.051")
        case .grafo: return contexto.grafo.faseVisible(referenciaActual).etiqueta()
        }
    }

    private var descargaDeActualizacion: Descarga? {
        guard actual.tipo == .actualizacion else { return nil }
        let prefijo = "descarga/"
        let referencia = actual.referenciaActualizacion
        guard referencia.hasPrefix(prefijo) else { return nil }
        let idDescarga = String(referencia.dropFirst(prefijo.count))
        return descargas.cola.first { $0.id == idDescarga }
    }

    private var descargaDeModelo: Descarga? {
        guard actual.tipo == .modelo else { return nil }
        return descargas.cola.first { descarga in
            guard let elemento = descarga.elementoDescargado else { return false }
            return elemento.tipo == .modelo
                && (elemento.referenciaComfyUI == actual.referencia || elemento.archivo == actual.referencia)
        }
    }

    private func estadoActualizacionDeDescarga(_ descarga: Descarga) -> String {
        ResolucionRelacionesFicha.relacionesDeDescarga(
            descarga, modelos: app.inventario.valor ?? [],
            generaciones: contexto.generacionesParaFicha(
                IdFichaUniversal(tipo: .descarga, referencia: descarga.id), descargas: descargas.cola),
            actualizaciones: contexto.elementosActualizaciones)
            .first(where: { $0.destino.tipo == .actualizacion })?.detalle ?? TextosZona02a.t("zona02a.fichaentidaduniversalswift.054")
    }

    private var generacionLoRA: [ElementoGaleria] {
        generacionesFicha.filter { elemento in
            elemento.loras.contains {
                if $0.id == actual.referencia || $0.nombre == actual.referencia || $0.sha256 == actual.referencia {
                    return true
                }
                guard let hashDescargado = elementoLoRAFicha?.sha256,
                      let hashUsado = $0.sha256 else { return false }
                return hashUsado.caseInsensitiveCompare(hashDescargado) == .orderedSame
            }
        }
    }

    private var elementoLoRAFicha: ElementoDescargado? {
        guard actual.tipo == .lora else { return nil }
        return descargas.cola.lazy.compactMap(\.elementoDescargado).first { elemento in
            elemento.tipo == .lora && (elemento.referenciaComfyUI == actual.referencia
                || elemento.archivo == actual.referencia || elemento.sha256 == actual.referencia)
        }
    }

    private var loraEncontrada: LoRaGeneracion? {
        generacionesFicha.lazy.flatMap(\.loras).first {
            if $0.id == actual.referencia || $0.nombre == actual.referencia || $0.sha256 == actual.referencia {
                return true
            }
            guard let hashDescargado = elementoLoRAFicha?.sha256, let hashUsado = $0.sha256 else { return false }
            return hashUsado.caseInsensitiveCompare(hashDescargado) == .orderedSame
        }
    }

    private var relacionesDisponibles: [RelacionFichaUniversal] {
        var resultado: [RelacionFichaUniversal] = []
        let generaciones = generacionesFicha
        let modelos = app.inventario.valor ?? []
        let chats = contexto.chat.conversaciones
        let updates = contexto.elementosActualizaciones

        func referenciaActualizacion(_ elemento: ElementoActualizable) -> String {
            Self.referenciaFicha(elemento)
        }

        func existeDestino(_ tipo: TipoEntidadFicha, _ referencia: String,
                           generaciones: [ElementoGaleria], modelos: [FilaModelo],
                           chats: [ConversacionVLM], updates: [ElementoActualizable]) -> Bool {
            switch tipo {
            case .modelo:
                modelos.contains { $0.id == referencia }
                    || generaciones.contains { $0.modelo?.id == referencia }
                    || descargas.cola.contains { descarga in
                        guard let artefacto = descarga.elementoDescargado,
                              artefacto.tipo == .modelo,
                              artefacto.referenciaComfyUI == referencia || artefacto.archivo == referencia else { return false }
                        guard let hash = artefacto.sha256 else { return true }
                        return generaciones.contains { $0.modelo?.sha256?.caseInsensitiveCompare(hash) == .orderedSame }
                    }
            case .motor: app.motoresCatalogo.valor?.motores.contains { $0.id == referencia } == true
            case .lora: generaciones.contains { item in
                item.loras.contains { $0.id == referencia || $0.nombre == referencia || $0.sha256 == referencia }
            } || descargas.cola.contains { descarga in
                guard let artefacto = descarga.elementoDescargado else { return false }
                return artefacto.tipo == .lora && (artefacto.referenciaComfyUI == referencia
                    || artefacto.archivo == referencia || artefacto.sha256 == referencia)
            }
            case .generacion: generaciones.contains { $0.jobId == referencia }
            case .receta: generaciones.contains { $0.jobId == referencia && $0.receta != nil }
            case .chat: UUID(uuidString: referencia).map { id in chats.contains { $0.id == id } } ?? false
            case .proyecto: UUID(uuidString: referencia).map { contexto.proyectos.proyecto(id: $0) != nil } ?? false
            case .descarga: descargas.cola.contains { $0.id == referencia }
            case .actualizacion:
                updates.contains { referenciaActualizacion($0) == referencia }
                    || descargas.cola.contains { "modelo:descarga/\($0.id)" == referencia }
            case .grafo: true
            }
        }

        func anadir(_ relacion: RelacionFichaUniversal) {
            let destino = relacion.destino
            guard destino.valido, destino.id != actual.id,
                  !resultado.contains(where: { $0.id == destino.id }),
                  (!relacion.navegable || existeDestino(destino.tipo, destino.referencia,
                                                        generaciones: generaciones, modelos: modelos,
                                                        chats: chats, updates: updates)) else { return }
            resultado.append(relacion)
        }

        func anadir(_ tipo: TipoEntidadFicha, _ referencia: String?, _ titulo: String?,
                    _ detalle: String? = nil, pestana: String? = nil, consultaCivitai: String? = nil) {
            guard let referencia, !referencia.isEmpty else { return }
            let destino = IdFichaUniversal(tipo: tipo, referencia: referencia, titulo: titulo,
                                           pestanaGaleria: pestana, consultaCivitai: consultaCivitai)
            anadir(RelacionFichaUniversal(destino: destino,
                                          titulo: titulo ?? "\(tipo.titulo) · \(referencia)",
                                          detalle: detalle))
        }

        switch actual.tipo {
        case .modelo:
            if let modelo {
                for motor in RelacionModeloFichaUniversal.motoresDelModelo(modelo.modelo) {
                    anadir(.motor, motor, motor)
                }
            }
            for item in generaciones where item.modelo?.id == actual.referencia {
                let pestana = PestanaGaleria.deTipoDeReferencia(item.tipo)?.rawValue
                anadir(.generacion, item.jobId, TextosZona02a.t("zona02a.fichaentidaduniversalswift.062", String(describing: (item.tipo))), item.estado, pestana: pestana)
                if item.receta != nil { anadir(.receta, item.jobId, TextosZona02a.t("zona02a.fichaentidaduniversalswift.063", String(describing: (item.tipo))), pestana: pestana) }
                for lora in item.loras {
                    if let relacion = ResolucionRelacionesFicha.relacionLoRA(lora) { anadir(relacion) }
                }
            }
            for chat in chats where chat.modelo == actual.referencia {
                anadir(.chat, chat.id.uuidString, chat.titulo, TextosZona02a.t("zona02a.fichaentidaduniversalswift.083"))
            }
            if let modelo {
                for descarga in descargas.cola where ResolucionRelacionesFicha.modeloDeDescarga(
                    descarga, modelos: [modelo]) != nil {
                    anadir(.descarga, descarga.id, ResolucionRelacionesFicha.tituloFichaDescarga(descarga),
                           descarga.estado)
                }
            }
            for update in updates where modelo.map({ ResolucionRelacionesFicha.actualizacionID(
                update.id, categoria: update.categoria, modeloID: $0.id) }) == true {
                anadir(.actualizacion, referenciaActualizacion(update), update.nombre, update.estadoVisible)
            }
        case .motor:
            if let motor {
                for id in Set(motor.modelosCompatibles + (motor.modelos ?? []).map(\.id)) {
                    let fila = modelos.first { $0.id == id }
                    if let fila { anadir(.modelo, id, fila.modelo.nombreVisible) }
                }
            }
            for item in generaciones where item.motorId == actual.referencia {
                anadir(.generacion, item.jobId, TextosZona02a.t("zona02a.fichaentidaduniversalswift.062", String(describing: (item.tipo))), item.estado,
                       pestana: PestanaGaleria.deTipoDeReferencia(item.tipo)?.rawValue)
            }
            for update in updates where update.categoria == .motor && (update.id == actual.referencia || update.nombre == actual.referencia) {
                anadir(.actualizacion, referenciaActualizacion(update), update.nombre, update.estadoVisible)
            }
            for descarga in descargas.cola where [descarga.ident, descarga.entrada, descarga.resumen]
                .compactMap({ $0 }).contains(where: {
                    ResolucionRelacionesFicha.descargaCoincide(
                        $0, modeloID: actual.referencia, nombreModelo: motor?.id ?? actual.titulo ?? "")
                }) {
                anadir(.descarga, descarga.id, PresentacionDescargas.titulo(descarga), descarga.estado)
            }
        case .lora:
            for item in generacionLoRA {
                let pestana = PestanaGaleria.deTipoDeReferencia(item.tipo)?.rawValue
                anadir(.generacion, item.jobId, TextosZona02a.t("zona02a.fichaentidaduniversalswift.062", String(describing: (item.tipo))), item.estado, pestana: pestana)
                if item.receta != nil { anadir(.receta, item.jobId, TextosZona02a.t("zona02a.fichaentidaduniversalswift.063", String(describing: (item.tipo))), pestana: pestana) }
                if let modelo = item.modelo?.id, let fila = modelos.first(where: { $0.id == modelo }) {
                    anadir(.modelo, modelo, fila.modelo.nombreVisible)
                }
            }
        case .generacion, .receta:
            guard let item = generaciones.first(where: { $0.jobId == actual.referencia }) else { return resultado }
            if actual.tipo == .generacion, item.receta != nil {
                anadir(.receta, item.jobId, TextosZona02a.t("zona02a.fichaentidaduniversalswift.040"),
                       pestana: PestanaGaleria.deTipoDeReferencia(item.tipo)?.rawValue)
            } else if actual.tipo == .receta {
                anadir(.generacion, item.jobId, TextosZona02a.t("zona02a.fichaentidaduniversalswift.044", String(describing: (item.tipo))), item.estado,
                       pestana: PestanaGaleria.deTipoDeReferencia(item.tipo)?.rawValue)
            }
            if let motorID = item.motorId,
               app.motoresCatalogo.valor?.motores.contains(where: { $0.id == motorID }) == true {
                anadir(.motor, motorID, motorID)
            }
            if let modeloID = item.modelo?.id, let fila = modelos.first(where: { $0.id == modeloID }) {
                anadir(.modelo, modeloID, fila.modelo.nombreVisible)
            }
            for lora in item.loras {
                if let relacion = ResolucionRelacionesFicha.relacionLoRA(lora) { anadir(relacion) }
            }
        case .chat:
            if let conversacion {
                anadir(.modelo, conversacion.modelo, modelos.first { $0.id == conversacion.modelo }?.modelo.nombreVisible ?? conversacion.modelo)
                for proyecto in contexto.proyectos.proyectos where proyecto.conversaciones.contains(where: { $0.conversacionID == conversacion.id }) {
                    anadir(.proyecto, proyecto.id.uuidString, proyecto.nombre, TextosZona02a.t("zona02a.fichaentidaduniversalswift.084"))
                }
                for relacionada in chats where relacionada.id != conversacion.id && relacionada.modelo == conversacion.modelo {
                    anadir(.chat, relacionada.id.uuidString, relacionada.titulo, TextosZona02a.t("zona02a.fichaentidaduniversalswift.041"))
                }
                for item in generaciones where item.modelo?.id == conversacion.modelo {
                    anadir(.generacion, item.jobId, TextosZona02a.t("zona02a.fichaentidaduniversalswift.044", String(describing: (item.tipo))), item.estado,
                           pestana: PestanaGaleria.deTipoDeReferencia(item.tipo)?.rawValue)
                }
            }
        case .proyecto:
            if let proyecto {
                for asociado in proyecto.conversaciones {
                    if let chat = chats.first(where: { $0.id == asociado.conversacionID }) {
                        anadir(.chat, chat.id.uuidString, chat.titulo, TextosZona02a.t("zona02a.fichaentidaduniversalswift.055"))
                    }
                }
                for referencia in proyecto.trabajos {
                    if let item = generaciones.first(where: { $0.jobId == referencia }) {
                        anadir(.generacion, item.jobId, TextosZona02a.t("zona02a.fichaentidaduniversalswift.044", String(describing: (item.tipo))), item.estado,
                               pestana: PestanaGaleria.deTipoDeReferencia(item.tipo)?.rawValue)
                        if let modeloID = item.modelo?.id, let fila = modelos.first(where: { $0.id == modeloID }) {
                            anadir(.modelo, modeloID, fila.modelo.nombreVisible)
                        }
                    }
                }
                for referencia in proyecto.recetas {
                    let job = String(referencia.split(separator: "/", maxSplits: 1).last ?? "")
                    if generaciones.contains(where: { $0.jobId == job && $0.receta != nil }) {
                        let item = generaciones.first { $0.jobId == job }
                        anadir(.receta, job, TextosZona02a.t("zona02a.fichaentidaduniversalswift.056", String(describing: (referencia))),
                               pestana: item.flatMap { PestanaGaleria.deTipoDeReferencia($0.tipo)?.rawValue })
                    }
                }
            }
        case .descarga:
            if let descarga {
                for relacion in ResolucionRelacionesFicha.relacionesDeDescarga(
                    descarga, modelos: modelos, generaciones: generaciones, actualizaciones: updates) {
                    anadir(relacion)
                }
            }
        case .actualizacion:
            if let actualizacion {
                switch actualizacion.categoria {
                case .modelo:
                    guard let modeloID = ResolucionRelacionesFicha.modeloCoincidente(
                        conIDActualizacion: actualizacion.id, modeloIDs: modelos.map(\.id)),
                          let coincidencia = modelos.first(where: { $0.id == modeloID }) else { break }
                    anadir(.modelo, coincidencia.id, coincidencia.modelo.nombreVisible)
                    for item in generaciones where item.modelo?.id == coincidencia.id {
                        anadir(.generacion, item.jobId, TextosZona02a.t("zona02a.fichaentidaduniversalswift.044", String(describing: (item.tipo))))
                    }
                    for chat in chats where chat.modelo == coincidencia.id {
                        anadir(.chat, chat.id.uuidString, chat.titulo)
                    }
                case .motor:
                    let motorID = actualizacion.id.hasPrefix("motor:") ? String(actualizacion.id.dropFirst(6)) : actualizacion.id
                    if app.motoresCatalogo.valor?.motores.contains(where: { $0.id == motorID }) == true {
                        anadir(.motor, motorID, actualizacion.nombre)
                        for item in generaciones where item.motorId == motorID {
                            anadir(.generacion, item.jobId, TextosZona02a.t("zona02a.fichaentidaduniversalswift.044", String(describing: (item.tipo))), item.estado,
                                   pestana: PestanaGaleria.deTipoDeReferencia(item.tipo)?.rawValue)
                        }
                        for modelo in modelos where modelo.modelo.motor == motorID || modelo.modelo.motorElegido == motorID {
                            anadir(.modelo, modelo.id, modelo.modelo.nombreVisible)
                        }
                    }
                case .runtime, .nodo:
                    break
                }
            }
        case .grafo: break
        }
        return resultado
    }

    private func progreso(_ descarga: Descarga) -> String {
        guard let total = descarga.bytesTotal, total > 0, let hechos = descarga.bytesHechos else { return TextosZona02a.t("zona02a.fichaentidaduniversalswift.048") }
        return FormatoNumeros.porCiento("\(Int(Double(hechos) / Double(total) * 100))")
    }
}

enum VentanaFichaUniversalScene {
    static let id = "ficha-entidad-universal"
}

private struct FichaUniversalActivaKey: EnvironmentKey {
    static let defaultValue = false
}

private struct RelacionesFichaUniversalKey: EnvironmentKey {
    static let defaultValue: [RelacionFichaUniversal] = []
}

private struct OrigenFichaUniversalKey: EnvironmentKey {
    static let defaultValue: IdFichaUniversal? = nil
}

extension EnvironmentValues {
    var fichaUniversalActiva: Bool {
        get { self[FichaUniversalActivaKey.self] }
        set { self[FichaUniversalActivaKey.self] = newValue }
    }

    var relacionesFichaUniversal: [RelacionFichaUniversal] {
        get { self[RelacionesFichaUniversalKey.self] }
        set { self[RelacionesFichaUniversalKey.self] = newValue }
    }

    var origenFichaUniversal: IdFichaUniversal? {
        get { self[OrigenFichaUniversalKey.self] }
        set { self[OrigenFichaUniversalKey.self] = newValue }
    }
}

struct RelacionesAgrupadasFicha: View {
    let relaciones: [RelacionFichaUniversal]
    let origen: IdFichaUniversal
    @Environment(EstadoSecciones.self) private var secciones
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if !relaciones.isEmpty {
            DesplegableBrida(TextosZona02a.t("zona02a.fichaentidaduniversalswift.042", String(describing: (relaciones.count)))) {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    ForEach(TipoEntidadFicha.allCases) { tipo in
                        let items = relaciones.filter { $0.destino.tipo == tipo }
                        if !items.isEmpty {
                            DesplegableBrida(TextosZona02a.t("zona02a.fichaentidaduniversalswift.011", String(describing: (tipo.titulo)), String(describing: (items.count)))) {
                                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                                    ForEach(items) { relacion in
                                        if relacion.navegable {
                                            Button {
                                                secciones.solicitarFicha(relacion.destino, desde: origen)
                                                openWindow(id: VentanaFichaUniversalScene.id, value: relacion.destino)
                                            } label: {
                                                contenidoRelacion(relacion, tipo: tipo)
                                            }
                                            .buttonStyle(.bridaSecundario)
                                            .tooltipBrida(TextosZona02a.t("entidad.relacion.abrir-pista", tipo.titulo.lowercased()))
                                            .accessibilityHint(TextosZona02a.t("entidad.relacion.pista"))
                                        } else {
                                            contenidoRelacion(relacion, tipo: tipo)
                                                .accessibilityElement(children: .combine)
                                                .accessibilityLabel(TextosZona02a.t("zona02a.fichaentidaduniversalswift.012", String(describing: (relacion.titulo)), String(describing: (relacion.detalle ?? tipo.titulo))))
                                        }
                                    }
                                }
                                .padding(.top, Estilo.espacioControl)
                            }
                        }
                    }
                }
                .padding(.top, Estilo.espacioControl)
            }
            .padding(.top, Estilo.espacioControl)
        }
    }

    private func contenidoRelacion(_ relacion: RelacionFichaUniversal, tipo: TipoEntidadFicha) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            VStack(alignment: .leading, spacing: 2) {
                Text(relacion.titulo).font(Estilo.cuerpo)
                    .lineLimit(1).truncationMode(.middle)
                if let detalle = relacion.detalle {
                    Text(detalle).font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoSecundario)
                        .lineLimit(1).truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // El tipo ya lo dice la cabecera del grupo: aquí basta su icono.
            IconoPixel(IconoBrida.seccion(tipo.seccion))
                .foregroundStyle(Estilo.iconoTerciario)
                .accessibilityLabel(tipo.titulo)
        }
    }
}

/// Lo que el mapa de un modelo no trae: los chats en los que se usa, sus descargas, sus recetas. Con las mismas filas.
struct OtrasRelacionesFicha: View {
    let relaciones: [RelacionFichaUniversal]
    let origen: IdFichaUniversal
    let yaEnElMapa: [RelacionGrafoConsulta]
    @State private var desplegados: Set<TipoEntidadFicha> = []
    @Environment(EstadoSecciones.self) private var secciones
    @Environment(\.openWindow) private var openWindow

    /// Los tipos que ya enseña el mapa: repetirlos sería contar lo mismo dos veces.
    static func tiposDelMapa(_ relaciones: [RelacionGrafoConsulta]) -> Set<TipoEntidadFicha> {
        Set(relaciones.compactMap(PresentacionHechosModelo.grupo).compactMap { grupo in
            switch grupo {
            case .motores: TipoEntidadFicha.motor
            case .generaciones: .generacion
            case .mejoras: .actualizacion
            case .modelos: .modelo
            default: nil
            }
        })
    }

    var body: some View {
        let omitidos = Self.tiposDelMapa(yaEnElMapa)
        ForEach(TipoEntidadFicha.allCases.filter { !omitidos.contains($0) }) { tipo in
            let suyas = relaciones.filter { $0.destino.tipo == tipo }
            if !suyas.isEmpty { rama(tipo, suyas) }
        }
    }

    private func rama(_ tipo: TipoEntidadFicha, _ suyas: [RelacionFichaUniversal]) -> some View {
        let abierta = desplegados.contains(tipo), sobran = suyas.count - PresentacionMapaModelo.visibles
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ReglaBrida()
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(IconoBrida.seccion(tipo.seccion)).foregroundStyle(Estilo.iconoTerciario).accessibilityHidden(true)
                EtiquetaBrida(tipo.titulo)
                Text(FormatoNumeros.entero(suyas.count)).font(Estilo.etiqueta).foregroundStyle(Estilo.textoEnfasis).monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(abierta ? suyas : Array(suyas.prefix(PresentacionMapaModelo.visibles))) { relacion in
                HStack(spacing: Estilo.espacioGrupo) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(relacion.titulo).font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                            .lineLimit(2).tooltipBrida(relacion.titulo)
                        if let detalle = relacion.detalle, !detalle.isEmpty {
                            Text(PalabrasServicio.texto(detalle)).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if relacion.navegable {
                        Button(TextosZona02a.t("comun.abrir")) {
                            secciones.solicitarFicha(relacion.destino, desde: origen)
                            openWindow(id: VentanaFichaUniversalScene.id, value: relacion.destino)
                        }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02a.t("entidad.abrir-ficha", relacion.titulo))
                    }
                }
            }
            if sobran > 0 {
                Button(abierta ? TextosZona02a.t("ficha.mapa.ver-menos")
                       : TextosZona02a.t("ficha.mapa.ver-mas", FormatoNumeros.entero(sobran))) {
                    if abierta { desplegados.remove(tipo) } else { desplegados.insert(tipo) }
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(abierta ? TextosZona02a.t("ficha.mapa.ver-menos-de", tipo.titulo)
                                    : TextosZona02a.t("ficha.mapa.ver-mas-de", FormatoNumeros.entero(sobran), tipo.titulo))
            }
        }
    }
}

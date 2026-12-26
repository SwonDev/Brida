//
//  AlmacenGestion.swift — tamaño en disco, eliminar, respaldar, restaurar y mover
//
//  Un solo almacén por Inventario (lo comparten la lista, el menú contextual y la
//  ficha): el espacio del volumen, una solicitud de confirmación a la vez y la
//  operación en curso con su progreso. El backend decide todo lo que toca disco;
//  aquí solo se presenta el impacto, se pide la confirmación y, en la Papelera,
//  se reciclan con `NSWorkspace` las rutas exactas que el backend entrega.
//

import AppKit
import Foundation
import GestorModelosCore
import Observation

/// Lo que la hoja de confirmación necesita: el impacto con su token.
struct SolicitudGestionModelo: Identifiable, Equatable {
    /// Estable por operación y objetivo: al cambiar de modo la hoja se actualiza sin cerrarse.
    var id: String { "\(operacion.rawValue)-\(modeloId ?? paquete ?? "")" }
    let operacion: OperacionGestion
    let modeloId: String?
    let nombre: String
    let modo: ModoEliminarGestion?
    let destino: String?
    let paquete: String?
    let impacto: ImpactoGestion
}

/// Desenlace visible junto a la acción que lo provocó.
struct ResultadoGestionModelo: Equatable {
    let correcto: Bool
    let titulo: String
    let detalle: String
}

@MainActor
@Observable
final class AlmacenGestion {
    enum EstadoInventario: Equatable {
        case cargando
        case listo(InventarioGestion)
        case error(String)
    }

    enum Fase: Equatable {
        case inactiva
        /// Calculando el impacto o aplicando una operación corta.
        case ocupada(String)
        /// Trabajo en curso (respaldar, restaurar, mover).
        case trabajo(EstadoTrabajoGestion, nombre: String)
    }

    typealias Reciclar = @Sendable ([URL]) async throws -> Void
    /// Muestra archivos en Finder. Las pruebas inyectan el suyo y nunca abren Finder de verdad.
    typealias AbridorFinder = @MainActor ([URL]) -> Void

    private(set) var inventario: EstadoInventario = .cargando
    private(set) var fase: Fase = .inactiva
    /// Cerrojo de otra unidad (un lote del Inventario). Mientras esté puesto,
    /// `ocupado` es true para todo el mundo: la ficha, el menú, la tarjeta y
    /// `preparar` consultan esa única fuente.
    private(set) var bloqueoLote: String?
    private(set) var resultado: ResultadoGestionModelo?
    var solicitud: SolicitudGestionModelo?
    /// Modelo al que pertenece el resultado o el trabajo: la ficha solo muestra el suyo.
    private(set) var modeloActivo: String?

    private let cliente: BackendCliente
    private let reciclar: Reciclar
    private let abrirEnFinder: AbridorFinder
    private let alCambiarCatalogo: @MainActor () async -> Void
    private var cancelando = false
    /// Pila compartida para «mover modelo»; las eliminaciones van a la papelera.
    @ObservationIgnored private let deshacer: PilaDeshacer

    init(cliente: BackendCliente,
         reciclar: @escaping Reciclar = AlmacenGestion.reciclarConWorkspace,
         alCambiarCatalogo: @escaping @MainActor () async -> Void = {},
         deshacer: PilaDeshacer = .compartida,
         abrirEnFinder: @escaping AbridorFinder = { NSWorkspace.shared.activateFileViewerSelecting($0) }) {
        self.cliente = cliente
        self.abrirEnFinder = abrirEnFinder
        self.reciclar = reciclar
        self.alCambiarCatalogo = alCambiarCatalogo
        self.deshacer = deshacer
    }

    /// Papelera del sistema (con «Devolver» en el Finder). Falla si alguna ruta no se recicló.
    nonisolated static let reciclarConWorkspace: Reciclar = { urls in
        let hechas = try await NSWorkspace.shared.recycle(urls)
        guard hechas.count == urls.count else {
            throw ErrorReciclaje.incompleto(urls.count - hechas.count)
        }
    }

    enum ErrorReciclaje: LocalizedError {
        case incompleto(Int)
        case rutasNoValidas
        var errorDescription: String? {
            switch self {
            case let .incompleto(n): return TextosZona02a.t("zona02a.almacengestionswift.001", String(describing: (FormatoNumeros.archivos(n))))
            case .rutasNoValidas: return TextosZona02a.t("zona02a.almacengestionswift.002")
            }
        }
    }

    var ocupado: Bool { fase != .inactiva || bloqueoLote != nil }

    /// Lo pone el lote antes de preparar y lo quita al terminar o al cerrar la
    /// preparación. Es idempotente: repetirlo no cambia nada.
    func bloquearPorLote(_ motivo: String = TextosZona02a.t("zona02a.almacengestionswift.003")) {
        bloqueoLote = motivo
    }

    func desbloquearPorLote() {
        bloqueoLote = nil
    }

    /// Cliente para lecturas sin estado (el tamaño de la ficha).
    var clienteLectura: BackendCliente { cliente }

    /// Raíz del volumen de modelos según el backend: abre allí el panel de «Mover».
    var raizModelos: String? {
        if case let .listo(inv) = inventario { return inv.volumen.ruta }
        return nil
    }

    var trabajo: EstadoTrabajoGestion? {
        if case let .trabajo(estado, _) = fase { return estado }
        return nil
    }

    func bytes(de id: String) -> Int64? {
        modelo(id)?.bytesTotal
    }

    /// Lectura de disco del modelo: tamaño, carpeta y por qué falta el dato si falta.
    func modelo(_ id: String) -> ModeloInventarioGestion? {
        if case let .listo(inv) = inventario { return inv.modelo(id) }
        return nil
    }

    func sinMedir(de id: String) -> MotivoSinMedir? { modelo(id)?.sinMedir }

    /// Abre en Finder el peso local de un modelo. Las rutas se reconstruyen desde
    /// el desglose validado por el backend y se limitan a la raíz de la biblioteca.
    func mostrarEnFinder(id: String, nombre: String) async {
        guard !ocupado else { return }
        modeloActivo = id
        resultado = nil
        fase = .ocupada(TextosZona02a.t("zona02a.almacengestionswift.004"))
        defer { fase = .inactiva }
        do {
            let sobre = try await cliente.gestionTamano(id)
            guard let tamano = sobre.datos, sobre.correcto else {
                resultado = ResultadoGestionModelo(
                    correcto: false, titulo: TextosZona02a.t("zona02a.almacengestionswift.005", String(describing: (nombre))),
                    detalle: sobre.fallo?.mensaje ?? TextosZona02a.t("zona02a.almacengestionswift.006"))
                return
            }

            // Fuera de la biblioteca solo se señala su carpeta: Brida no toca nada de ahí.
            if tamano.externo == true, let ruta = tamano.ruta {
                let carpeta = URL(fileURLWithPath: (ruta as NSString).expandingTildeInPath).standardizedFileURL
                let existe = FileManager.default.fileExists(atPath: carpeta.path)
                if existe { abrirEnFinder([carpeta]) }
                resultado = ResultadoGestionModelo(
                    correcto: existe, titulo: TextosZona02a.t("zona02a.almacengestionswift.042", nombre),
                    detalle: existe ? carpeta.path.abreviandoCarpetaPersonal
                                    : TextosZona02b.texto("zona02b.gestion.sinmedirausente"))
                return
            }

            let raiz: String
            if case let .listo(inv) = inventario {
                raiz = inv.volumen.ruta
            } else {
                let lectura = try await cliente.gestionInventario()
                guard let inv = lectura.datos, lectura.correcto else {
                    resultado = ResultadoGestionModelo(
                        correcto: false, titulo: TextosZona02a.t("zona02a.almacengestionswift.042", String(describing: (nombre))),
                        detalle: lectura.fallo?.mensaje ?? TextosZona02a.t("zona02a.almacengestionswift.007"))
                    return
                }
                inventario = .listo(inv)
                raiz = inv.volumen.ruta
            }

            let extensiones = Set([".safetensors", ".ckpt", ".pt", ".pth", ".bin", ".gguf", ".onnx"])
            var rutas = [String]()
            for (indice, unidad) in tamano.unidades.enumerated() {
                var base = URL(fileURLWithPath: unidad.ruta, isDirectory: true)
                if unidad.tipo == "hf" {
                    guard let revision = unidad.revision, !revision.isEmpty else { continue }
                    base.append(path: "snapshots/\(revision)")
                }
                for archivo in tamano.archivos where archivo.unidad == indice {
                    guard !archivo.ruta.hasPrefix("/"),
                          !archivo.ruta.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
                        continue
                    }
                    let url = base.appending(path: archivo.ruta).standardizedFileURL
                    let extensionArchivo = "." + url.pathExtension.lowercased()
                    guard extensiones.contains(extensionArchivo),
                          FileManager.default.fileExists(atPath: url.path) else { continue }
                    rutas.append(url.path)
                }
            }
            guard let urls = ReciclajeGestion.rutasValidas(rutas, raiz: raiz), !urls.isEmpty else {
                resultado = ResultadoGestionModelo(
                    correcto: false, titulo: TextosZona02a.t("zona02a.almacengestionswift.042", String(describing: (nombre))),
                    detalle: TextosZona02a.t("zona02a.almacengestionswift.008"))
                return
            }
            abrirEnFinder(urls)
            resultado = ResultadoGestionModelo(correcto: true, titulo: TextosZona02a.t("zona02a.almacengestionswift.042", String(describing: (nombre))),
                                               detalle: TextosZona02a.t("zona02a.almacengestionswift.009", String(describing: (FormatoNumeros.archivos(urls.count)))))
        } catch {
            resultado = ResultadoGestionModelo(correcto: false, titulo: TextosZona02a.t("zona02a.almacengestionswift.042", String(describing: (nombre))),
                                               detalle: ErrorLegible.causaEnFrase(error))
        }
    }

    /// Verifica la integridad local del modelo y muestra el resultado en su ficha.
    func verificar(id: String, nombre: String) async {
        guard !ocupado else { return }
        modeloActivo = id
        resultado = nil
        fase = .ocupada(TextosZona02a.t("zona02a.almacengestionswift.043"))
        defer { fase = .inactiva }
        do {
            let sobre = try await cliente.gestionVerificar(id)
            guard let datos = sobre.datos, sobre.correcto else {
                resultado = ResultadoGestionModelo(
                    correcto: false, titulo: Self.titulo(.verificar, nombre: nombre),
                    detalle: sobre.fallo?.mensaje ?? TextosZona02a.t("zona02a.almacengestionswift.010"))
                return
            }
            let correcto = datos.estadoIntegridad == "correcto"
            let detalle = correcto
                ? TextosZona02a.t("zona02a.almacengestionswift.011", String(describing: (FormatoNumeros.archivos(datos.archivosN))))
                : (datos.problemas.isEmpty
                    ? TextosZona02a.t("zona02a.almacengestionswift.012")
                    : TextosZona02a.t("zona02a.almacengestionswift.044") + datos.problemas.joined(separator: " · "))
            resultado = ResultadoGestionModelo(correcto: correcto,
                                               titulo: Self.titulo(.verificar, nombre: nombre), detalle: detalle)
        } catch {
            resultado = ResultadoGestionModelo(correcto: false, titulo: Self.titulo(.verificar, nombre: nombre),
                                               detalle: ErrorLegible.causaEnFrase(error))
        }
    }

    // MARK: Lecturas

    func cargarInventario() async {
        if case .listo = inventario {} else { inventario = .cargando }
        do {
            let sobre = try await cliente.gestionInventario()
            if let datos = sobre.datos, sobre.correcto {
                inventario = .listo(datos)
            } else {
                inventario = .error(sobre.fallo?.mensaje ?? TextosZona02a.t("zona02a.almacengestionswift.013"))
            }
        } catch {
            inventario = .error(ErrorLegible.causaEnFrase(error))
        }
    }

    // MARK: Preparar (impacto)

    /// Calcula el impacto y abre la hoja. Con bloqueos la hoja se abre igualmente:
    /// explica qué lo impide y no ofrece confirmar.
    func preparar(_ operacion: OperacionGestion, id: String?, nombre: String,
                  modo: ModoEliminarGestion? = nil, destino: String? = nil, paquete: String? = nil) async {
        guard !ocupado else { return }
        resultado = nil
        modeloActivo = id
        fase = .ocupada(TextosZona02a.t("zona02a.almacengestionswift.045"))
        defer { if case .ocupada = fase { fase = .inactiva } }
        do {
            let sobre = try await cliente.gestionImpacto(operacion, id: id, modo: modo, destino: destino,
                                                         paquete: paquete)
            guard let impacto = sobre.datos, sobre.correcto else {
                resultado = ResultadoGestionModelo(
                    correcto: false, titulo: Self.titulo(operacion, nombre: nombre),
                    detalle: sobre.fallo?.mensaje ?? TextosZona02a.t("zona02a.almacengestionswift.014"))
                return
            }
            solicitud = SolicitudGestionModelo(
                operacion: operacion, modeloId: id ?? impacto.id, nombre: nombre, modo: modo,
                destino: impacto.destino?.ruta ?? destino, paquete: impacto.paquete ?? paquete, impacto: impacto)
        } catch {
            resultado = ResultadoGestionModelo(correcto: false, titulo: Self.titulo(operacion, nombre: nombre),
                                               detalle: ErrorLegible.causaEnFrase(error))
        }
    }

    /// Cambiar de Papelera a borrado definitivo emite otro token: el anterior era de otro modo.
    func cambiarModo(_ modo: ModoEliminarGestion) async {
        guard let actual = solicitud, actual.operacion == .eliminar, actual.modo != modo else { return }
        await preparar(.eliminar, id: actual.modeloId, nombre: actual.nombre, modo: modo)
    }

    // MARK: Confirmar

    func confirmar(_ solicitud: SolicitudGestionModelo, nombreEscrito: String = "") async {
        guard !ocupado, let token = solicitud.impacto.token, solicitud.impacto.bloqueos.isEmpty else { return }
        let modeloId = solicitud.modeloId
        let nombreModelo = solicitud.nombre
        let destino = solicitud.destino
        let origenes = solicitud.impacto.unidades?.map(\.ruta) ?? []
        self.solicitud = nil
        let titulo = Self.titulo(solicitud.operacion, nombre: solicitud.nombre)
        var movido = false
        do {
            switch solicitud.operacion {
            case .eliminar where solicitud.modo == .definitivo:
                guard let id = solicitud.modeloId else { return }
                fase = .ocupada(TextosZona02a.t("zona02a.almacengestionswift.046"))
                let sobre = try await cliente.gestionEliminarDefinitivo(id, token: token, nombreConfirmado: nombreEscrito)
                fase = .inactiva
                terminar(sobre, titulo: titulo) { datos in
                    TextosZona02a.t("gestion.liberado", FormatoNumeros.bytes(siSeSabe: datos.bytesLiberados), FormatoNumeros.archivos(datos.borradosN ?? 0), Self.textoConservados(datos.conservados?.count ?? 0))
                }
            case .eliminar:
                guard let id = solicitud.modeloId else { return }
                try await enviarAPapelera(id: id, token: token, titulo: titulo)
            case .mover:
                movido = try await lanzarTrabajo(solicitud, token: token, titulo: titulo)
            case .respaldar, .restaurar:
                _ = try await lanzarTrabajo(solicitud, token: token, titulo: titulo)
            default:
                return
            }
        } catch {
            fase = .inactiva
            resultado = ResultadoGestionModelo(correcto: false, titulo: titulo, detalle: ErrorLegible.causaEnFrase(error))
        }
        await refrescarTrasCambio()
        // Solo un movimiento completado en el disco entra en la pila: un fallo no tiene nada que revertir.
        if movido, let modeloId, let destino {
            registrarMovimiento(id: modeloId, nombre: nombreModelo, origenes: origenes, destino: destino)
        }
    }

    /// Mover se deshace en el disco con el mismo trabajo verificado del backend,
    /// en sentido contrario. Borrar pasa por la papelera y no entra en la pila.
    private func registrarMovimiento(id: String, nombre: String, origenes: [String], destino: String) {
        // Las rutas llegan del backend ya canónicas (realpath). `standardizedFileURL` las
        // colapsaría (/private/var → /var cuando la carpeta existe) y la guarda de
        // `moverModeloVerificado` compara contra las rutas canónicas del backend.
        let padresOrigen = Set(origenes.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path })
        guard !origenes.isEmpty, padresOrigen.count == 1,
              let origen = padresOrigen.first,
              Set(origenes.map { URL(fileURLWithPath: $0).lastPathComponent }).count == origenes.count else {
            deshacer.mostrarAviso(TextosZona02a.t("zona02a.almacengestionswift.015"))
            return
        }
        let destinos = origenes.map {
            URL(fileURLWithPath: destino, isDirectory: true)
                .appendingPathComponent(URL(fileURLWithPath: $0).lastPathComponent, isDirectory: true).path
        }
        guard origenes != destinos else { return }
        deshacer.registrarAccion(
            titulo: TextosZona02a.t("zona02a.almacengestionswift.016"), tipo: .mover,
            deshacer: { [weak self] in
                guard let self else { return false }
                return await self.moverModeloVerificado(id: id, nombre: nombre, desde: destinos, hacia: origen)
            },
            rehacer: { [weak self] in
                guard let self else { return false }
                return await self.rehacerMovimiento(id: id, nombre: nombre, desde: origenes, destino: destino)
            })
    }

    /// El backend puede retirar la carpeta de destino al deshacer el movimiento.
    /// Para rehacer, se recrea solo esa carpeta previamente elegida, dentro del
    /// volumen de modelos y con su padre ya existente; si el paso falla, se limpia.
    private func rehacerMovimiento(id: String, nombre: String, desde: [String], destino: String) async -> Bool {
        // Las rutas vienen del backend ya canónicas (realpath); `standardizedFileURL`
        // colapsaría /private/var → /var solo en las carpetas existentes y mezclaría formas.
        let destinoURL = URL(fileURLWithPath: destino, isDirectory: true)
        let raiz = raizModelos.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let raizReal = raiz?.resolvingSymlinksInPath().path
        let padreReal = destinoURL.deletingLastPathComponent().resolvingSymlinksInPath().path
        guard let raiz,
              destinoURL.path.hasPrefix(raiz.path + "/"),
              let raizReal,
              (padreReal == raizReal || padreReal.hasPrefix(raizReal + "/")),
              FileManager.default.fileExists(atPath: destinoURL.deletingLastPathComponent().path) else {
            // En previsualizaciones sin un sistema de archivos local (p. ej. tests
            // de contrato), el backend sigue siendo quien valida la ruta.
            return await moverModeloVerificado(id: id, nombre: nombre, desde: desde, hacia: destino)
        }
        var creada = false
        if !FileManager.default.fileExists(atPath: destinoURL.path) {
            do {
                try FileManager.default.createDirectory(at: destinoURL, withIntermediateDirectories: false)
                creada = true
            } catch {
                resultado = ResultadoGestionModelo(correcto: false, titulo: TextosZona02a.t("zona02a.almacengestionswift.017", String(describing: (nombre))),
                    detalle: ErrorLegible.causaEnFrase(error))
                return false
            }
        }
        let correcto = await moverModeloVerificado(id: id, nombre: nombre, desde: desde, hacia: destinoURL.path)
        if !correcto, creada { try? FileManager.default.removeItem(at: destinoURL) }
        return correcto
    }

    /// Mueve el modelo a `hacia` en el disco, comprobando antes que el backend
    /// confirma que sigue en `desde`. Devuelve true solo si el trabajo terminó
    /// bien: un fallo no cambia la pila ni el catálogo.
    func moverModeloVerificado(id: String, nombre: String, desde: [String], hacia: String) async -> Bool {
        let titulo = TextosZona02a.t("zona02a.almacengestionswift.047", String(describing: (nombre)))
        guard !ocupado else {
            resultado = ResultadoGestionModelo(correcto: false, titulo: titulo,
                                               detalle: TextosZona02a.t("zona02a.almacengestionswift.018"))
            return false
        }
        do {
            let sobre = try await cliente.gestionImpacto(.mover, id: id, destino: hacia)
            guard let impacto = sobre.datos, sobre.correcto else {
                resultado = ResultadoGestionModelo(correcto: false, titulo: titulo,
                    detalle: sobre.fallo?.mensaje ?? TextosZona02a.t("zona02a.almacengestionswift.019"))
                return false
            }
            guard impacto.bloqueos.isEmpty else {
                resultado = ResultadoGestionModelo(correcto: false, titulo: titulo,
                    detalle: impacto.bloqueos.compactMap(\.mensaje).joined(separator: " · "))
                return false
            }
            guard let token = impacto.token else {
                resultado = ResultadoGestionModelo(correcto: false, titulo: titulo,
                    detalle: TextosZona02a.t("zona02a.almacengestionswift.020"))
                return false
            }
            let ubicacionesActuales = Set(impacto.unidades?.map(\.ruta) ?? [])
            guard !desde.isEmpty, ubicacionesActuales == Set(desde) else {
                resultado = ResultadoGestionModelo(correcto: false, titulo: titulo,
                    detalle: TextosZona02a.t("zona02a.almacengestionswift.021"))
                return false
            }
            let inicio = try await cliente.gestionIniciar(.mover, id: id, token: token, destino: hacia)
            guard let iniciado = inicio.datos, inicio.correcto else {
                resultado = ResultadoGestionModelo(correcto: false, titulo: titulo,
                    detalle: inicio.fallo?.mensaje ?? TextosZona02a.t("zona02a.almacengestionswift.022"))
                return false
            }
            fase = .ocupada(TextosZona02a.t("zona02a.almacengestionswift.023"))
            defer { fase = .inactiva }
            var estado = try await cliente.gestionTrabajo(iniciado.jobId)
            while !estado.terminal {
                try await Task.sleep(for: .milliseconds(200))
                estado = try await cliente.gestionTrabajo(iniciado.jobId)
            }
            guard estado.estado == "completado" else {
                resultado = Self.resultadoTrabajo(estado, operacion: .mover, titulo: titulo)
                return false
            }
            await refrescarTrasCambio()
            resultado = ResultadoGestionModelo(correcto: true, titulo: titulo,
                                               detalle: TextosZona02a.t("zona02a.almacengestionswift.024"))
            return true
        } catch {
            resultado = ResultadoGestionModelo(correcto: false, titulo: titulo,
                                               detalle: ErrorLegible.causaEnFrase(error))
            return false
        }
    }

    /// Desenlace de la papelera en dos fases: rechazada antes de tocar disco, o retirada del catálogo.
    enum DesenlacePapelera {
        case rechazada(String)
        case retirada(reciclados: Int, liberable: Int64, cierre: SobreGestion<EliminarGestion>)
    }

    /// Papelera en dos fases, compartida por la hoja y el lote: el backend entrega las rutas
    /// exactas, se reciclan con `reciclar` y se da de baja el catálogo. `avance` recibe el paso.
    static func ejecutarPapelera(cliente: BackendCliente, id: String, token: String, reciclar: Reciclar,
                                 avance: (String) -> Void) async throws -> DesenlacePapelera {
        avance(TextosZona02a.t("zona02a.almacengestionswift.025"))
        let preparado = try await cliente.gestionPapelera(id, token: token, confirmar: false)
        guard let datos = preparado.datos, preparado.correcto else {
            return .rechazada(preparado.fallo?.mensaje ?? TextosZona02a.t("zona02a.almacengestionswift.026"))
        }
        guard let raiz = datos.raiz, let urls = ReciclajeGestion.rutasValidas(datos.reciclar ?? [], raiz: raiz) else {
            throw ErrorReciclaje.rutasNoValidas
        }
        if !urls.isEmpty {
            avance(TextosZona02a.t("zona02a.almacengestionswift.027"))
            try await reciclar(urls)
        }
        avance(TextosZona02a.t("zona02a.almacengestionswift.028"))
        let cierre = try await cliente.gestionPapelera(id, token: token, confirmar: true)
        return .retirada(reciclados: urls.count, liberable: datos.bytesLiberables ?? 0, cierre: cierre)
    }

    private func enviarAPapelera(id: String, token: String, titulo: String) async throws {
        let desenlace = try await Self.ejecutarPapelera(cliente: cliente, id: id, token: token,
                                                        reciclar: reciclar) { texto in fase = .ocupada(texto) }
        fase = .inactiva
        switch desenlace {
        case let .rechazada(motivo):
            resultado = ResultadoGestionModelo(correcto: false, titulo: titulo, detalle: motivo)
        case let .retirada(reciclados, liberable, cierre):
            terminar(cierre, titulo: titulo) { _ in
                reciclados == 0
                    ? TextosZona02a.t("gestion.papelera.solo-catalogo")
                    : TextosZona02a.t("gestion.papelera.enviados", FormatoNumeros.archivos(reciclados), FormatoNumeros.bytes(liberable))
            }
        }
    }

    /// Devuelve true solo si el trabajo del backend terminó completado.
    private func lanzarTrabajo(_ solicitud: SolicitudGestionModelo, token: String, titulo: String) async throws -> Bool {
        fase = .ocupada(TextosZona02a.t("zona02a.almacengestionswift.048"))
        let sobre = try await cliente.gestionIniciar(solicitud.operacion, id: solicitud.modeloId, token: token,
                                                     destino: solicitud.destino, paquete: solicitud.paquete)
        guard let iniciado = sobre.datos, sobre.correcto else {
            fase = .inactiva
            resultado = ResultadoGestionModelo(correcto: false, titulo: titulo,
                                               detalle: sobre.fallo?.mensaje ?? TextosZona02a.t("zona02a.almacengestionswift.029"))
            return false
        }
        modeloActivo = solicitud.modeloId ?? iniciado.id
        cancelando = false
        var estado = try await cliente.gestionTrabajo(iniciado.jobId)
        fase = .trabajo(estado, nombre: solicitud.nombre)
        while !estado.terminal {
            try await Task.sleep(for: .milliseconds(500))
            estado = try await cliente.gestionTrabajo(iniciado.jobId)
            fase = .trabajo(estado, nombre: solicitud.nombre)
        }
        fase = .inactiva
        resultado = Self.resultadoTrabajo(estado, operacion: solicitud.operacion, titulo: titulo)
        return estado.estado == "completado"
    }

    /// Cancela el trabajo en curso: el backend lo detiene entre trozos.
    func cancelarTrabajo() async {
        guard let trabajo, trabajo.cancelable, !cancelando else { return }
        cancelando = true
        _ = try? await cliente.gestionCancelar(trabajo.jobId)
    }

    var cancelacionPedida: Bool { cancelando }

    func descartarResultado() { resultado = nil }

    private func terminar<T>(_ sobre: SobreGestion<T>, titulo: String, detalle: (T) -> String) {
        if let datos = sobre.datos, sobre.correcto {
            resultado = ResultadoGestionModelo(correcto: true, titulo: titulo, detalle: detalle(datos))
        } else {
            resultado = ResultadoGestionModelo(correcto: false, titulo: titulo,
                                               detalle: sobre.fallo?.mensaje ?? TextosZona02a.t("zona02a.almacengestionswift.030"))
        }
    }

    private func refrescarTrasCambio() async {
        await cargarInventario()
        await alCambiarCatalogo()
    }

    // MARK: Textos

    static func titulo(_ operacion: OperacionGestion, nombre: String) -> String {
        switch operacion {
        case .eliminar: return TextosZona02a.t("zona02a.almacengestionswift.031", String(describing: (nombre)))
        case .respaldar: return TextosZona02a.t("zona02a.almacengestionswift.032", String(describing: (nombre)))
        case .restaurar: return TextosZona02a.t("zona02a.almacengestionswift.033")
        case .mover: return TextosZona02a.t("zona02a.almacengestionswift.034", String(describing: (nombre)))
        case .verificar: return TextosZona02a.t("zona02a.almacengestionswift.035", String(describing: (nombre)))
        case .tamano, .inventario, .impacto: return TextosZona02a.t("zona02a.almacengestionswift.036", String(describing: (nombre)))
        }
    }

    static func textoConservados(_ n: Int) -> String {
        n == 0 ? "" : TextosZona02a.t("gestion.conservados", FormatoNumeros.archivos(n))
    }

    static func resultadoTrabajo(_ estado: EstadoTrabajoGestion, operacion: OperacionGestion,
                                 titulo: String) -> ResultadoGestionModelo {
        switch estado.estado {
        case "completado":
            let total = estado.progreso?.total.map { FormatoNumeros.bytes(Int64($0)) } ?? ""
            let hecho: String
            switch operacion {
            case .respaldar: hecho = TextosZona02a.t("zona02a.almacengestionswift.037", String(describing: (total)))
            case .restaurar: hecho = TextosZona02a.t("zona02a.almacengestionswift.038", String(describing: (total)))
            default: hecho = TextosZona02a.t("zona02a.almacengestionswift.039", String(describing: (total)))
            }
            return ResultadoGestionModelo(correcto: true, titulo: titulo, detalle: hecho)
        case "cancelado":
            return ResultadoGestionModelo(correcto: false, titulo: titulo,
                                          detalle: estado.paso ?? TextosZona02a.t("zona02a.almacengestionswift.040"))
        default:
            let motivo: String
            if case let .fallo(_, mensaje) = estado.error { motivo = mensaje } else { motivo = estado.paso ?? TextosZona02a.t("zona02a.almacengestionswift.041") }
            return ResultadoGestionModelo(correcto: false, titulo: titulo, detalle: motivo)
        }
    }
}

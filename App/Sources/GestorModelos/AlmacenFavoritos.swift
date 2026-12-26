//
//  AlmacenFavoritos.swift — persistencia local de favoritos
//
//  Un único archivo JSON versionado dentro de Application Support/Brida.
//  La carpeta se crea solo al guardar; la lectura nunca escribe. Las capturas
//  siembran datos en memoria y jamás tocan el archivo de la persona. El Asistente
//  cambia el mismo archivo: cada cambio parte de lo que hay en el disco (`ArchivoCompartido`).
//

import Foundation
import GestorModelosCore
import Observation

enum ErrorImportarFavoritos: LocalizedError {
    case codificacion
    case copiaAnterior
    case guardar

    var errorDescription: String? {
        switch self {
        case .codificacion: return TextosZona02a.t("zona02a.almacenfavoritosswift.001")
        case .copiaAnterior: return TextosZona02a.t("zona02a.almacenfavoritosswift.002")
        case .guardar: return TextosZona02a.t("zona02a.almacenfavoritosswift.003")
        }
    }
}

@Observable
@MainActor
final class AlmacenFavoritos {
    typealias GuardarDatos = @MainActor (Data, URL) throws -> Void

    private(set) var estado: EstadoFavoritos
    /// Recuento de recargas explícitas (⌘R); permite verificar el refresco sin tocar disco en capturas.
    private(set) var recargas = 0
    /// Semilla de captura: se ve en pantalla, pero nunca se escribe en disco.
    private let soloMemoria: Bool
    @ObservationIgnored @RutaDeBrida private var archivo: URL
    /// Pila compartida con el menú. Los cambios se registran con el estado
    /// exacto anterior y posterior para que ⌘Z vuelva a él sin cálculos.
    @ObservationIgnored private let deshacer: PilaDeshacer
    @ObservationIgnored private let guardarDatos: GuardarDatos
    @ObservationIgnored private let compartido: ArchivoCompartido
    /// El archivo existe y no se entiende: se aparta antes de escribir otro en su sitio.
    private(set) var ilegible = false
    @ObservationIgnored private var copiaApartada: URL?

    var soloMemoriaParaCaptura: Bool { soloMemoria }

    init(directorio: URL? = nil, semillaCaptura: Bool = false,
         deshacer: PilaDeshacer = .compartida,
         guardarDatos: @escaping GuardarDatos = { datos, destino in
             try FileManager.default.createDirectory(
                 at: destino.deletingLastPathComponent(), withIntermediateDirectories: true)
             try datos.write(to: destino, options: .atomic)
         }) {
        self.deshacer = deshacer
        self.guardarDatos = guardarDatos
        let destino = directorio ?? Self.directorioPorOmision
        let ruta = RutaDeBrida(destino.appendingPathComponent("favoritos.json", isDirectory: false))
        _archivo = ruta
        let modo = ArgumentosCaptura.valor("favoritos")
        let captura = semillaCaptura || modo == "semilla" || modo == "semilla-crudo"
        let soloMemoria = ArgumentosCaptura.esCaptura && captura
        self.soloMemoria = soloMemoria
        compartido = ArchivoCompartido { soloMemoria ? nil : ruta.wrappedValue }
        estado = soloMemoria ? Self.semilla(conIdCrudo: modo == "semilla-crudo") : .vacio
        leerDelDisco()
        MedicionArranque.registrar("datos-listos", seccion: "favoritos", origen: "disco")
    }

    /// Relee el archivo local de favoritos desde disco (⌘R). En modo captura solo memoria
    /// conserva la semilla sin tocar el disco del usuario.
    func recargar() {
        recargas += 1
        leerDelDisco()
    }

    /// Lo que haya cambiado el Asistente, sin esperar a su aviso.
    func ponerseAlDia() {
        compartido.editar(releer: leerDelDisco) {}
    }

    /// Un archivo que no se entiende no borra lo que ya se veía.
    private func leerDelDisco() {
        guard !soloMemoria else { return }
        do {
            estado = try compartido.leer {
                guard FileManager.default.fileExists(atPath: archivo.path) else { return .vacio }
                let datos = try Data(contentsOf: archivo)
                guard EstadoFavoritos.seEntiende(datos) else { throw CocoaError(.fileReadCorruptFile) }
                return EstadoFavoritos.decodificar(datos)
            }
            ilegible = false
        } catch { ilegible = true }
    }

    static var directorioPorOmision: URL {
        // La ranura de captura puede pedir su propio contenedor con --almacen.
        AlmacenBrida.base()
    }

    func esFavorito(proveedor: ProveedorFavorito, modeloId: String) -> Bool {
        estado.contiene(proveedor: proveedor, modeloId: modeloId)
    }

    @discardableResult
    func agregar(_ favorito: FavoritoBrida) -> Bool {
        cambiar(titulo: TextosZona02a.t("zona02a.almacenfavoritosswift.004"), tipo: .favoritos) { $0.agregar(favorito) }
    }

    @discardableResult
    func actualizar(
        proveedor: ProveedorFavorito,
        modeloId: String,
        titulo: String,
        modalidad: String?,
        coleccionId: String?
    ) -> Bool {
        cambiar(titulo: TextosZona02a.t("zona02a.almacenfavoritosswift.014"), tipo: .renombrar) {
            $0.actualizar(proveedor: proveedor, modeloId: modeloId, titulo: titulo, modalidad: modalidad,
                          coleccionId: coleccionId)
        }
    }

    /// Guarda lo que la persona ha tocado en el formulario. Devuelve lo que han cambiado los dos, sin guardar nada.
    func guardarEdicion(_ formulario: FavoritoBrida, alAbrir: FavoritoBrida) -> (guardado: Bool, chocan: [String]) {
        ponerseAlDia()
        guard let ahora = estado.favoritos.first(where: { $0.id == alAbrir.id }) else { return (false, []) }
        let (favorito, chocan) = EdicionCompartida.reunir(alAbrir: alAbrir, formulario: formulario, ahora: ahora,
                                                          campos: FavoritoBrida.editables)
        guard chocan.isEmpty else { return (false, chocan) }
        return (favorito == ahora || actualizar(proveedor: favorito.proveedor, modeloId: favorito.modeloId,
                                                titulo: favorito.titulo, modalidad: favorito.modalidad,
                                                coleccionId: favorito.coleccionId), [])
    }

    func alternar(_ favorito: FavoritoBrida) {
        cambiar(titulo: TextosZona02a.t("zona02a.almacenfavoritosswift.005"), tipo: .favoritos) { $0.alternar(favorito) }
    }

    @discardableResult
    func quitar(proveedor: ProveedorFavorito, modeloId: String) -> Bool {
        cambiar(titulo: TextosZona02a.t("zona02a.almacenfavoritosswift.006"), tipo: .favoritos) {
            $0.quitar(proveedor: proveedor, modeloId: modeloId)
        }
    }

    @discardableResult
    func crearColeccion(_ nombre: String) -> Bool {
        cambiar(titulo: TextosZona02a.t("zona02a.almacenfavoritosswift.007"), tipo: .colecciones) {
            $0.crearColeccion(nombre: nombre)
        }
    }

    @discardableResult
    func renombrarColeccion(_ id: String, nombre: String) -> Bool {
        cambiar(titulo: TextosZona02a.t("zona02a.almacenfavoritosswift.008"), tipo: .renombrar) {
            $0.renombrarColeccion(id, nombre: nombre)
        }
    }

    @discardableResult
    func eliminarColeccion(_ id: String) -> Bool {
        cambiar(titulo: TextosZona02a.t("zona02a.almacenfavoritosswift.009"), tipo: .colecciones) {
            $0.eliminarColeccion(id)
        }
    }

    @discardableResult
    func asignar(coleccionId: String?, proveedor: ProveedorFavorito, modeloId: String) -> Bool {
        cambiar(titulo: TextosZona02a.t("zona02a.almacenfavoritosswift.010"), tipo: .colecciones) {
            $0.asignar(coleccionId: coleccionId, proveedor: proveedor, modeloId: modeloId)
        }
    }

    /// Aplica el cambio a lo que hay ahora en el disco y lo registra con su estado exacto previo.
    @discardableResult
    private func cambiar(titulo: String, tipo: TipoAccionDeshacer,
                         _ cambio: (EstadoFavoritos) -> EstadoFavoritos) -> Bool {
        compartido.editar(releer: leerDelDisco) {
            let antes = estado, nuevo = cambio(antes)
            guard antes != nuevo, persistir(nuevo) else { return false }
            registrarCambio(antes: antes, despues: nuevo, titulo: titulo, tipo: tipo)
            anunciarCopia()
            return true
        }
    }

    /// Deshacer solo repone `antes` si el estado sigue siendo el que dejó esta acción.
    private func registrarCambio(antes: EstadoFavoritos, despues: EstadoFavoritos,
                                 titulo: String, tipo: TipoAccionDeshacer) {
        deshacer.registrarVerificado(
            titulo: titulo, tipo: tipo, antes: antes, despues: despues,
            actual: { [weak self] in
                self?.ponerseAlDia()
                return self?.estado
            },
            aplicar: { [weak self] valor in
                guard let self else { return false }
                return compartido.editar(releer: leerDelDisco) { self.persistir(valor) }
            })
    }

    /// La persistencia precede al cambio observable y a la pila. Si falla, la
    /// interfaz, el archivo y la historia conservan el mismo estado.
    @discardableResult
    private func persistir(_ nuevo: EstadoFavoritos) -> Bool {
        guard !soloMemoria else {
            estado = nuevo
            return true
        }
        guard let datos = nuevo.codificada() else {
            deshacer.mostrarAviso(TextosZona02a.t("zona02a.almacenfavoritosswift.011"))
            return false
        }
        do {
            try apartarSiNoSeEntiende()
            try guardarDatos(datos, archivo)
            estado = nuevo
            return true
        } catch {
            deshacer.mostrarAviso(TextosZona02a.t("zona02a.almacenfavoritosswift.012", String(describing: (ErrorLegible.causaEnFrase(error)))))
            return false
        }
    }

    private func apartarSiNoSeEntiende() throws {
        guard ilegible else { return }
        guard let copia = AlmacenBrida.apartarDanado(archivo) else { throw CocoaError(.fileWriteNoPermission) }
        ilegible = false
        copiaApartada = copia
    }

    /// Después de registrar el cambio: una acción nueva en la pila retira el aviso que hubiera.
    private func anunciarCopia() {
        guard let copia = copiaApartada else { return }
        copiaApartada = nil
        deshacer.mostrarAviso(ArchivoApartado.aviso(copia))
    }

    /// Importa solo después de conservar atómicamente el archivo anterior.
    /// Si falla la copia o la escritura, el estado observable no cambia.
    func importarConRespaldo(_ nuevo: EstadoFavoritos) throws {
        try compartido.editar(releer: leerDelDisco) { try importar(nuevo) }
    }

    private func importar(_ nuevo: EstadoFavoritos) throws {
        let antes = estado
        guard let datosNuevos = nuevo.codificada() else { throw ErrorImportarFavoritos.codificacion }
        let normalizado = EstadoFavoritos.decodificar(datosNuevos)
        guard let datosNormalizados = normalizado.codificada() else { throw ErrorImportarFavoritos.codificacion }
        guard !soloMemoria else {
            registrarImportacion(antes: antes, despues: normalizado)
            estado = normalizado
            return
        }

        let fileManager = FileManager.default
        let directorio = archivo.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(at: directorio, withIntermediateDirectories: true)
        } catch {
            throw ErrorImportarFavoritos.copiaAnterior
        }

        let datosAnteriores: Data
        if fileManager.fileExists(atPath: archivo.path) {
            do {
                datosAnteriores = try Data(contentsOf: archivo)
            } catch {
                throw ErrorImportarFavoritos.copiaAnterior
            }
        } else if let codificados = estado.codificada() {
            datosAnteriores = codificados
        } else {
            throw ErrorImportarFavoritos.codificacion
        }

        let respaldo = directorio.appendingPathComponent("favoritos.antes-importar.json", isDirectory: false)
        do {
            try datosAnteriores.write(to: respaldo, options: .atomic)
        } catch {
            throw ErrorImportarFavoritos.copiaAnterior
        }
        do {
            try datosNormalizados.write(to: archivo, options: .atomic)
        } catch {
            throw ErrorImportarFavoritos.guardar
        }
        ilegible = false
        registrarImportacion(antes: antes, despues: normalizado)
        estado = normalizado
    }

    /// La importación conserva su respaldo propio y además entra en la pila:
    /// así deshacer no reaplica una instantánea anterior a la importación.
    private func registrarImportacion(antes: EstadoFavoritos, despues: EstadoFavoritos) {
        registrarCambio(antes: antes, despues: despues, titulo: TextosZona02a.t("zona02a.almacenfavoritosswift.015"), tipo: .favoritos)
    }

    /// Datos de ejemplo para evidencia visual: no se guardan nunca.
    /// `conIdCrudo`: añade un favorito guardado antes con el id como título, para ver que se humaniza.
    static func semilla(conIdCrudo: Bool = false) -> EstadoFavoritos {
        let fecha = "2026-11-20T10:00:00Z"
        return EstadoFavoritos(
            favoritos: [
                FavoritoBrida(proveedor: .hf, modeloId: "Qwen/Qwen4-35B-A3B",
                              titulo: "Qwen4 35B A3B", modalidad: "texto",
                              coleccionId: "col-trabajo", anadido: fecha),
                FavoritoBrida(proveedor: .hf, modeloId: "krea/Krea-2-Turbo",
                              titulo: "Krea 2 Turbo", modalidad: "imagen",
                              coleccionId: "col-trabajo", anadido: fecha),
                FavoritoBrida(proveedor: .hf, modeloId: "Qwen/Qwen3-ASR-1.7B-hf",
                              titulo: "Qwen3 ASR 1.7B", modalidad: "audio",
                              anadido: fecha),
            ] + (conIdCrudo ? [FavoritoBrida(proveedor: .hf, modeloId: "Qwen/Qwen3-TTS-12Hz-1.7B-Base",
                                             titulo: "Qwen/Qwen3-TTS-12Hz-1.7B-Base", modalidad: "audio",
                                             anadido: fecha)] : []),
            colecciones: [
                ColeccionBrida(id: "col-trabajo", nombre: "Trabajo"),
                ColeccionBrida(id: "col-pruebas", nombre: TextosZona02a.t("zona02a.almacenfavoritosswift.013")),
            ]
        )
    }
}

extension FavoritoBrida {
    static let editables: [CampoEditable<FavoritoBrida>] = [
        CampoEditable(\.titulo) { OrdenPersonal.t("campo.nombre") },
        CampoEditable(\.modalidad) { OrdenPersonal.t("campo.modalidad") },
        CampoEditable(\.coleccionId) { OrdenPersonal.t("campo.coleccion") },
    ]
}

/// Lo que se dice de un archivo que no se entendía: dónde ha quedado, para poder recuperarlo.
enum ArchivoApartado {
    static func aviso(_ copia: URL) -> String {
        TextosZona02a.t("datos-persona.apartado", visible(copia))
    }

    /// Varios a la vez, o uno que no deja un archivo nuevo en su sitio. Si son muchos, se nombran sus carpetas.
    static func aviso(_ copias: [URL]) -> String {
        let rutas = copias.count <= 3 ? copias.map(visible) : Set(copias.map { visible($0.deletingLastPathComponent()) }).sorted()
        return TextosZona02a.t("datos-persona.apartados", rutas.joined(separator: ", "))
    }

    private static func visible(_ archivo: URL) -> String { (archivo.path as NSString).abbreviatingWithTildeInPath }
}

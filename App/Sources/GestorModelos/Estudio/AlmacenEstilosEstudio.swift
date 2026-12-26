//
//  AlmacenEstilosEstudio.swift — estado observable y persistencia de estilos
//  por modalidad e historial de los últimos 50 prompts del Estudio
//

import Foundation
import GestorModelosCore
import Observation

nonisolated enum ModoImportacionEstilos: String, CaseIterable, Sendable {
    case fusionar
    case reemplazar
}

nonisolated struct ResumenImportacionEstilos: Equatable, Sendable {
    let estilosImportados: Int
    let entradasHistorialImportadas: Int

    var texto: String {
        let e = FormatoNumeros.plural(estilosImportados, TextosZona02a.t("zona02a.estudioalmacenestilosestudioswif.012"), TextosZona02a.t("zona02a.estudioalmacenestilosestudioswif.013"))
        let h = FormatoNumeros.plural(entradasHistorialImportadas, TextosZona02a.t("zona02a.estudioalmacenestilosestudioswif.001"), TextosZona02a.t("zona02a.estudioalmacenestilosestudioswif.002"))
        return TextosZona02a.t("zona02a.estudioalmacenestilosestudioswif.003", String(describing: (e)), String(describing: (h)))
    }
}

@Observable
@MainActor
final class AlmacenEstilosEstudio {
    static let compartido = AlmacenEstilosEstudio()

    private(set) var estilos: [EstiloEstudio] = []
    private(set) var historial: [EntradaHistorialEstudio] = []
    var estiloActivoPorModalidad: [ModalidadEstudio: UUID] = [:]
    var ultimoError: String?
    var avisoEstado: String?
    /// El archivo existe y no se entiende: se aparta antes de escribir otro en su sitio.
    private(set) var ilegible = false
    /// Dónde ha quedado, si se ha apartado.
    private(set) var rutaCopiaDanada: URL?
    /// Se recuerda hasta decirlo, aunque el guardado que la apartó falle.
    @ObservationIgnored private var copiaSinAnunciar: URL?
    @ObservationIgnored private var avisoCopia: String?
    private(set) var escrituraBloqueadaPorCorrupcion = false

    @ObservationIgnored private let repositorio: any RepositorioEstilosEstudioProtocolo
    @ObservationIgnored private var soloMemoria: Bool
    @ObservationIgnored private let compartido: ArchivoCompartido
    /// Dice dónde ha quedado un archivo que no se entendía.
    @ObservationIgnored private let anunciar: @MainActor (String) -> Void

    init(repositorio: any RepositorioEstilosEstudioProtocolo = RepositorioEstilosEstudio(),
         soloMemoria: Bool = false,
         anunciar: @escaping @MainActor (String) -> Void = { PilaDeshacer.compartida.mostrarAviso($0) }) {
        self.repositorio = repositorio
        self.anunciar = anunciar
        self.soloMemoria = soloMemoria
        self.compartido = ArchivoCompartido { soloMemoria ? nil : repositorio.archivoCompartido }
        if soloMemoria {
            self.estilos = CatalogoEstilosInicialesEstudio.predeterminados
            self.historial = []
        } else {
            estilos = CatalogoEstilosInicialesEstudio.predeterminados
            cargarDesdeDisco()
        }
    }

    /// Relee estilos e historial desde disco: tras un reinicio o cuando los ha cambiado el Asistente.
    func recargar() {
        guard !soloMemoria else { return }
        cargarDesdeDisco()
    }

    private func cargarDesdeDisco() {
        do {
            if let doc = try compartido.leer({ try repositorio.cargar() }) {
                estilos = doc.estilos
                historial = Array(doc.historial
                    .sorted { $0.fecha > $1.fecha }
                    .prefix(EntradaHistorialEstudio.limite))
                var activos: [ModalidadEstudio: UUID] = [:]
                for (clave, id) in doc.estilosActivos ?? [:] {
                    if let mod = ModalidadEstudio(rawValue: clave),
                       estilos.contains(where: { $0.id == id && $0.modalidad == mod }) {
                        activos[mod] = id
                    }
                }
                estiloActivoPorModalidad = activos
                ilegible = false
                escrituraBloqueadaPorCorrupcion = false
                ultimoError = nil
            } else {
                estilos = CatalogoEstilosInicialesEstudio.predeterminados
                historial = []
                estiloActivoPorModalidad = [:]
                ilegible = false
                escrituraBloqueadaPorCorrupcion = false
                ultimoError = nil
            }
        } catch {
            // Lo que no se entiende no borra lo que ya se veía. El archivo se aparta al guardar, no al leer: puede ser un
            // fallo del disco y volver a leerse bien.
            ilegible = true
            ultimoError = TextosZona02a.t("datos-persona.estilos-ilegibles")
        }
    }

    // MARK: - Consultas

    func estilos(para modalidad: ModalidadEstudio) -> [EstiloEstudio] {
        estilos
            .filter { $0.modalidad == modalidad }
            .sorted { $0.nombre.localizedStandardCompare($1.nombre) == .orderedAscending }
    }

    func estilo(id: UUID) -> EstiloEstudio? {
        estilos.first { $0.id == id }
    }

    func estiloActivo(para modalidad: ModalidadEstudio) -> EstiloEstudio? {
        guard let id = estiloActivoPorModalidad[modalidad] else { return nil }
        return estilos.first { $0.id == id && $0.modalidad == modalidad }
    }

    func historial(para modalidad: ModalidadEstudio?, filtroTexto: String = "") -> [EntradaHistorialEstudio] {
        let consulta = filtroTexto.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        return historial.filter { entrada in
            if let modalidad, entrada.modalidad != modalidad { return false }
            guard !consulta.isEmpty else { return true }
            let campos = [entrada.prompt, entrada.negativo, entrada.estiloNombre ?? "",
                          entrada.relacionAspecto?.etiqueta ?? ""]
            return campos.contains {
                $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                    .contains(consulta)
            }
        }
    }

    // MARK: - CRUD de estilos

    @discardableResult
    func crearEstilo(_ borrador: EstiloEstudio) -> Result<EstiloEstudio, ErrorEstiloEstudio> {
        compartido.editar(releer: recargar) {
            let limpio = EstiloEstudio(
                id: borrador.id,
                nombre: borrador.nombre,
                modalidad: borrador.modalidad,
                modificadorPrompt: borrador.modificadorPrompt,
                negativo: borrador.negativo,
                relacionAspecto: borrador.relacionAspecto,
                modoSemilla: borrador.modoSemilla,
                semilla: borrador.semilla
            )
            guard !limpio.nombre.isEmpty else {
                ultimoError = ErrorEstiloEstudio.nombreVacio.localizedDescription
                return .failure(.nombreVacio)
            }
            guard limpio.esValido else {
                ultimoError = ErrorEstiloEstudio.datosInvalidos.localizedDescription
                return .failure(.datosInvalidos)
            }
            guard estilos.count < EstiloEstudio.limiteTotal else {
                ultimoError = ErrorEstiloEstudio.limiteAlcanzado.localizedDescription
                return .failure(.limiteAlcanzado)
            }
            guard !estilos.contains(where: { $0.claveUnica == limpio.claveUnica }) else {
                ultimoError = ErrorEstiloEstudio.nombreDuplicado.localizedDescription
                return .failure(.nombreDuplicado)
            }
            let anteriores = estilos
            estilos.append(limpio)
            if let error = persistir() {
                estilos = anteriores
                return .failure(error)
            }
            ultimoError = avisoCopia
            avisoEstado = TextosZona02a.t("zona02a.estudioalmacenestilosestudioswif.006", String(describing: (limpio.nombre)))
            return .success(limpio)
        }
    }

    @discardableResult
    func actualizarEstilo(_ formulario: EstiloEstudio, alAbrir: EstiloEstudio) -> Result<EstiloEstudio, ErrorEstiloEstudio> {
        compartido.editar(releer: recargar) {
            guard let indice = estilos.firstIndex(where: { $0.id == formulario.id }) else {
                ultimoError = ErrorEstiloEstudio.noEncontrado.localizedDescription
                return .failure(.noEncontrado)
            }
            let (editado, chocan) = EdicionCompartida.reunir(alAbrir: alAbrir, formulario: formulario, ahora: estilos[indice],
                                                             campos: EstiloEstudio.editables)
            guard chocan.isEmpty else { return .failure(.cambiadoPorFuera(chocan)) }
            let limpio = EstiloEstudio(
                id: editado.id,
                nombre: editado.nombre,
                modalidad: editado.modalidad,
                modificadorPrompt: editado.modificadorPrompt,
                negativo: editado.negativo,
                relacionAspecto: editado.relacionAspecto,
                modoSemilla: editado.modoSemilla,
                semilla: editado.semilla
            )
            guard !limpio.nombre.isEmpty else {
                ultimoError = ErrorEstiloEstudio.nombreVacio.localizedDescription
                return .failure(.nombreVacio)
            }
            guard limpio.esValido else {
                ultimoError = ErrorEstiloEstudio.datosInvalidos.localizedDescription
                return .failure(.datosInvalidos)
            }
            guard !estilos.contains(where: { $0.id != limpio.id && $0.claveUnica == limpio.claveUnica }) else {
                ultimoError = ErrorEstiloEstudio.nombreDuplicado.localizedDescription
                return .failure(.nombreDuplicado)
            }
            let anteriores = estilos
            let activosAnteriores = estiloActivoPorModalidad
            estilos[indice] = limpio
            // Si cambió de modalidad, retira la selección en la modalidad anterior.
            for (mod, id) in estiloActivoPorModalidad where id == limpio.id && mod != limpio.modalidad {
                estiloActivoPorModalidad.removeValue(forKey: mod)
            }
            if let error = persistir() {
                estilos = anteriores
                estiloActivoPorModalidad = activosAnteriores
                return .failure(error)
            }
            ultimoError = avisoCopia
            avisoEstado = TextosZona02a.t("zona02a.estudioalmacenestilosestudioswif.007", String(describing: (limpio.nombre)))
            return .success(limpio)
        }
    }

    @discardableResult
    func borrarEstilo(id: UUID) -> Bool {
        compartido.editar(releer: recargar) {
            guard let indice = estilos.firstIndex(where: { $0.id == id }) else { return false }
            let nombre = estilos[indice].nombre
            let anteriores = estilos
            let activosAnteriores = estiloActivoPorModalidad
            estilos.remove(at: indice)
            for (mod, activoId) in estiloActivoPorModalidad where activoId == id {
                estiloActivoPorModalidad.removeValue(forKey: mod)
            }
            if persistir() != nil {
                estilos = anteriores
                estiloActivoPorModalidad = activosAnteriores
                return false
            }
            ultimoError = avisoCopia
            avisoEstado = TextosZona02a.t("zona02a.estudioalmacenestilosestudioswif.008", String(describing: (nombre)))
            return true
        }
    }

    func seleccionarEstilo(id: UUID?, para modalidad: ModalidadEstudio) {
        compartido.editar(releer: recargar) {
            let anterior = estiloActivoPorModalidad[modalidad]
            if let id {
                guard estilos.contains(where: { $0.id == id && $0.modalidad == modalidad }) else { return }
                estiloActivoPorModalidad[modalidad] = id
            } else {
                estiloActivoPorModalidad.removeValue(forKey: modalidad)
            }
            if estiloActivoPorModalidad[modalidad] != anterior {
                if persistir() != nil {
                    if let anterior {
                        estiloActivoPorModalidad[modalidad] = anterior
                    } else {
                        estiloActivoPorModalidad.removeValue(forKey: modalidad)
                    }
                    return
                }
            }
            ultimoError = avisoCopia
        }
    }

    // MARK: - Historial (últimos 50 prompts)

    func registrarHistorial(_ entrada: EntradaHistorialEstudio) {
        compartido.editar(releer: recargar) {
            guard entrada.esValida else { return }
            var nuevo = historial
            if let primera = nuevo.first, primera.coincideConContenido(entrada) {
                nuevo[0] = EntradaHistorialEstudio(
                    id: primera.id,
                    fecha: entrada.fecha,
                    modalidad: entrada.modalidad,
                    prompt: entrada.prompt,
                    negativo: entrada.negativo,
                    estiloId: entrada.estiloId,
                    estiloNombre: entrada.estiloNombre,
                    relacionAspecto: entrada.relacionAspecto,
                    ancho: entrada.ancho,
                    alto: entrada.alto,
                    semilla: entrada.semilla,
                    semillaBloqueada: entrada.semillaBloqueada,
                    modeloId: entrada.modeloId,
                    jobId: entrada.jobId ?? primera.jobId
                )
            } else {
                nuevo.insert(entrada, at: 0)
            }
            nuevo.sort { $0.fecha > $1.fecha }
            if nuevo.count > EntradaHistorialEstudio.limite {
                nuevo = Array(nuevo.prefix(EntradaHistorialEstudio.limite))
            }
            let anterior = historial
            historial = nuevo
            if persistir() != nil {
                historial = anterior
            }
        }
    }

    /// Actualiza la semilla real devuelta por el backend en la entrada asociada al
    /// trabajo concreto (`jobId` y `modalidad`) cuando se generó con semilla aleatoria.
    func actualizarSemillaDeTrabajo(jobId: String, modalidad: ModalidadEstudio, semilla: Int) {
        compartido.editar(releer: recargar) {
            guard !jobId.isEmpty, semilla >= 0, semilla <= Int(UInt32.max),
                  let indice = historial.firstIndex(where: {
                      $0.jobId == jobId && $0.modalidad == modalidad && $0.semilla == nil
                  }) else {
                return
            }
            let anterior = historial
            historial[indice].semilla = semilla
            if persistir() != nil {
                historial = anterior
            }
        }
    }

    /// Devuelve si quedó quitada: si no se pudo guardar, el historial sigue como estaba.
    @discardableResult
    func borrarEntradaHistorial(id: UUID) -> Bool {
        cambiarHistorial { $0.removeAll { $0.id == id } }
    }

    /// Devuelve al historial una entrada recién quitada, en su sitio por fecha.
    @discardableResult
    func reponerEntradaHistorial(_ entrada: EntradaHistorialEstudio) -> Bool {
        cambiarHistorial { historial in
            guard !historial.contains(where: { $0.id == entrada.id }) else { return }
            historial.append(entrada)
            historial.sort { $0.fecha > $1.fecha }
            historial = Array(historial.prefix(EntradaHistorialEstudio.limite))
        }
    }

    private func cambiarHistorial(_ cambio: (inout [EntradaHistorialEstudio]) -> Void) -> Bool {
        compartido.editar(releer: recargar) {
            let anterior = historial
            cambio(&historial)
            guard persistir() == nil else {
                historial = anterior
                return false
            }
            return true
        }
    }

    func vaciarHistorial() {
        compartido.editar(releer: recargar) {
            let anterior = historial
            historial = []
            if persistir() != nil {
                historial = anterior
            } else {
                avisoEstado = TextosZona02a.t("zona02a.estudioalmacenestilosestudioswif.009")
            }
        }
    }

    // MARK: - Exportar e importar

    func documentoActual() -> DocumentoEstilosEstudio {
        let activos = Dictionary(uniqueKeysWithValues: estiloActivoPorModalidad.map { ($0.key.rawValue, $0.value) })
        return DocumentoEstilosEstudio(
            versionContrato: DocumentoEstilosEstudio.versionActual,
            exportadoEn: nil,
            estilos: estilos,
            historial: historial,
            estilosActivos: activos.isEmpty ? nil : activos
        )
    }

    func exportar(a url: URL) throws {
        do {
            try repositorio.exportar(documentoActual(), a: url)
            ultimoError = avisoCopia
            avisoEstado = TextosZona02a.t("zona02a.estudioalmacenestilosestudioswif.011", String(describing: (url.lastPathComponent)))
        } catch {
            ultimoError = error.localizedDescription
            throw error
        }
    }

    @discardableResult
    func importar(desde url: URL, modo: ModoImportacionEstilos = .fusionar) throws -> ResumenImportacionEstilos {
        try compartido.editar(releer: recargar) {
            let importado: DocumentoEstilosEstudio
            do {
                importado = try repositorio.importar(desde: url)
                try ProcedenciaTextos.vigente?.anotar(llegado: importado, sobre: estilos)
            } catch {
                ultimoError = error.localizedDescription
                throw error
            }

            let estilosPrevios = estilos
            let historialPrevio = historial
            let activosPrevios = estiloActivoPorModalidad

            switch modo {
            case .reemplazar:
                estilos = importado.estilos
                historial = Array(importado.historial
                    .sorted { $0.fecha > $1.fecha }
                    .prefix(EntradaHistorialEstudio.limite))
                var nuevosActivos: [ModalidadEstudio: UUID] = [:]
                for (clave, id) in importado.estilosActivos ?? [:] {
                    if let mod = ModalidadEstudio(rawValue: clave),
                       estilos.contains(where: { $0.id == id && $0.modalidad == mod }) {
                        nuevosActivos[mod] = id
                    }
                }
                estiloActivoPorModalidad = nuevosActivos
            case .fusionar:
                var combinados = estilos
                for nuevo in importado.estilos {
                    // Sustituye en su sitio al del mismo id o, si no lo hay, al de la misma clave: nunca quedan dos.
                    if let indice = combinados.firstIndex(where: { $0.id == nuevo.id })
                        ?? combinados.firstIndex(where: { $0.claveUnica == nuevo.claveUnica }) {
                        combinados[indice] = nuevo
                        combinados = combinados.enumerated()
                            .filter { $0.offset == indice || $0.element.claveUnica != nuevo.claveUnica }.map(\.element)
                    } else if combinados.count < EstiloEstudio.limiteTotal {
                        combinados.append(nuevo)
                    }
                }
                estilos = combinados
                // Una selección activa cuyo estilo ya no está en su modalidad deja de ser válida.
                for (mod, activoId) in estiloActivoPorModalidad
                where !combinados.contains(where: { $0.id == activoId && $0.modalidad == mod }) {
                    estiloActivoPorModalidad.removeValue(forKey: mod)
                }

                var historialCombinado = historial
                let idsExistentes = Set(historialCombinado.map(\.id))
                for entrada in importado.historial where !idsExistentes.contains(entrada.id) {
                    historialCombinado.append(entrada)
                }
                historialCombinado.sort { $0.fecha > $1.fecha }
                historial = Array(historialCombinado.prefix(EntradaHistorialEstudio.limite))
            }

            if let error = persistir() {
                estilos = estilosPrevios
                historial = historialPrevio
                estiloActivoPorModalidad = activosPrevios
                throw error
            }

            let resumen = ResumenImportacionEstilos(
                estilosImportados: importado.estilos.count,
                entradasHistorialImportadas: importado.historial.count
            )
            ultimoError = avisoCopia
            avisoEstado = resumen.texto
            return resumen
        }
    }

    // MARK: - Persistencia

    private func persistir() -> ErrorEstiloEstudio? {
        guard !soloMemoria else { return nil }
        avisoCopia = nil
        if ilegible {
            rutaCopiaDanada = repositorio.apartarArchivoDanado(fecha: .now)
            escrituraBloqueadaPorCorrupcion = rutaCopiaDanada == nil
            guard let copia = rutaCopiaDanada else {
                let error = ErrorEstiloEstudio.escrituraFallida(TextosZona02a.t("zona02a.estudioalmacenestilosestudioswif.010"))
                ultimoError = error.localizedDescription
                return error
            }
            ilegible = false
            copiaSinAnunciar = copia
        }
        do {
            try repositorio.guardar(documentoActual())
            avisoCopia = copiaSinAnunciar.map(ArchivoApartado.aviso)
            copiaSinAnunciar = nil
            if let avisoCopia { anunciar(avisoCopia) }
            return nil
        } catch let error as ErrorEstiloEstudio {
            ultimoError = error.localizedDescription
            return error
        } catch {
            let envuelto = ErrorEstiloEstudio.escrituraFallida(error.localizedDescription)
            ultimoError = envuelto.localizedDescription
            return envuelto
        }
    }
}

extension EstiloEstudio {
    static let editables: [CampoEditable<EstiloEstudio>] = [
        CampoEditable(\.nombre) { OrdenPersonal.t("campo.nombre") },
        CampoEditable(\.modalidad) { OrdenPersonal.t("campo.modalidad") },
        CampoEditable(\.modificadorPrompt) { OrdenPersonal.t("campo.texto") },
        CampoEditable(\.negativo) { OrdenPersonal.t("campo.negativo") },
        CampoEditable(\.relacionAspecto) { OrdenPersonal.t("campo.aspecto") },
        CampoEditable(\.politicaDeSemilla) { OrdenPersonal.t("campo.semilla") },
    ]

    /// La semilla y qué se hace con ella son una sola decisión.
    fileprivate var politicaDeSemilla: PoliticaDeSemilla {
        get { PoliticaDeSemilla(modo: modoSemilla, valor: semilla) }
        set { (modoSemilla, semilla) = (newValue.modo, newValue.valor) }
    }

    fileprivate struct PoliticaDeSemilla: Equatable {
        let modo: ModoSemillaEstilo
        let valor: Int?
    }
}

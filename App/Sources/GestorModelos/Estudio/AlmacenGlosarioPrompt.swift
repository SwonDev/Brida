//
//  AlmacenGlosarioPrompt.swift — estado observable y persistencia del glosario
//  editable de términos fijados del Estudio
//

import Foundation
import GestorModelosCore
import Observation

nonisolated enum ModoImportacionGlosario: String, CaseIterable, Identifiable, Sendable {
    case fusionar
    case reemplazar

    var id: String { rawValue }

    var titulo: String {
        switch self {
        case .fusionar: TextosZona02a.t("zona02a.estudioalmacenglosariopromptswif.001")
        case .reemplazar: TextosZona02a.t("zona02a.estudioalmacenglosariopromptswif.016")
        }
    }
}

nonisolated struct ResumenImportacionGlosario: Equatable, Sendable {
    let terminosImportados: Int
    let omitidosPorLimite: Int

    var texto: String {
        let t = FormatoNumeros.plural(terminosImportados, TextosZona02a.t("zona02a.estudioalmacenglosariopromptswif.002"), TextosZona02a.t("zona02a.estudioalmacenglosariopromptswif.003"))
        if omitidosPorLimite > 0 {
            let o = FormatoNumeros.plural(omitidosPorLimite, TextosZona02a.t("zona02a.estudioalmacenglosariopromptswif.004"), TextosZona02a.t("zona02a.estudioalmacenglosariopromptswif.005"))
            return TextosZona02a.t("zona02a.estudioalmacenglosariopromptswif.006", String(describing: (t)), String(describing: (o)), String(describing: (TerminoGlosarioPrompt.limiteTotal)))
        }
        return TextosZona02a.t("zona02a.estudioalmacenglosariopromptswif.007", String(describing: (t)))
    }
}

@Observable
@MainActor
final class AlmacenGlosarioPrompt {
    static let compartido = AlmacenGlosarioPrompt()

    private(set) var terminos: [TerminoGlosarioPrompt] = []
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

    @ObservationIgnored private let repositorio: any RepositorioGlosarioPromptProtocolo
    @ObservationIgnored private var soloMemoria: Bool
    @ObservationIgnored private let compartido: ArchivoCompartido
    /// Dice dónde ha quedado un archivo que no se entendía.
    @ObservationIgnored private let anunciar: @MainActor (String) -> Void

    init(repositorio: any RepositorioGlosarioPromptProtocolo = RepositorioGlosarioPrompt(),
         soloMemoria: Bool = false,
         anunciar: @escaping @MainActor (String) -> Void = { PilaDeshacer.compartida.mostrarAviso($0) }) {
        self.repositorio = repositorio
        self.anunciar = anunciar
        self.soloMemoria = soloMemoria
        self.compartido = ArchivoCompartido { soloMemoria ? nil : repositorio.archivoCompartido }
        if soloMemoria {
            self.terminos = []
        } else {
            cargarDesdeDisco()
        }
    }

    /// Relee el glosario desde disco: tras un reinicio o cuando lo ha cambiado el Asistente.
    func recargar() {
        guard !soloMemoria else { return }
        cargarDesdeDisco()
    }

    private func cargarDesdeDisco() {
        do {
            if let doc = try compartido.leer({ try repositorio.cargar() }) {
                terminos = doc.terminos
                ilegible = false
                escrituraBloqueadaPorCorrupcion = false
                ultimoError = nil
            } else {
                terminos = []
                ilegible = false
                escrituraBloqueadaPorCorrupcion = false
                ultimoError = nil
            }
        } catch {
            // Lo que no se entiende no borra lo que ya se veía. El archivo se aparta al guardar, no al leer: puede ser un
            // fallo del disco y volver a leerse bien.
            ilegible = true
            ultimoError = TextosZona02a.t("datos-persona.glosario-ilegible")
        }
    }

    // MARK: - Consultas

    func activos(para modalidad: ModalidadMejoraPrompt) -> [TerminoGlosarioPrompt] {
        terminos.filter { $0.activo && $0.ambito.aplica(a: modalidad) }
    }

    func planProteccion(para texto: String, modalidad: ModalidadMejoraPrompt) -> PlanProteccionGlosario {
        ProtectorGlosarioPrompt.preparar(texto, terminos: terminos, modalidad: modalidad)
    }

    func filtrados(categoria: CategoriaTerminoGlosario? = nil,
                   ambito: AmbitoGlosarioPrompt? = nil,
                   consulta: String = "") -> [TerminoGlosarioPrompt] {
        let q = consulta.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        return terminos
            .filter { item in
                if let categoria, item.categoria != categoria { return false }
                if let ambito, item.ambito != ambito { return false }
                guard !q.isEmpty else { return true }
                return [item.termino, item.nota, item.categoria.titulo, item.ambito.titulo].contains {
                    $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                        .contains(q)
                }
            }
            .sorted {
                if $0.activo != $1.activo { return $0.activo && !$1.activo }
                return $0.termino.localizedStandardCompare($1.termino) == .orderedAscending
            }
    }

    // MARK: - CRUD

    @discardableResult
    func anadirTermino(_ borrador: TerminoGlosarioPrompt) -> Result<TerminoGlosarioPrompt, ErrorGlosarioPrompt> {
        compartido.editar(releer: recargar) {
            if let err = TerminoGlosarioPrompt.validarCamposCrudos(termino: borrador.termino, nota: borrador.nota) {
                ultimoError = err.localizedDescription
                return .failure(err)
            }
            let limpio = TerminoGlosarioPrompt(
                id: borrador.id,
                termino: borrador.termino,
                categoria: borrador.categoria,
                ambito: borrador.ambito,
                activo: borrador.activo,
                nota: borrador.nota
            )
            guard terminos.count < TerminoGlosarioPrompt.limiteTotal else {
                ultimoError = ErrorGlosarioPrompt.limiteAlcanzado.localizedDescription
                return .failure(.limiteAlcanzado)
            }
            guard !terminos.contains(where: { $0.claveUnica == limpio.claveUnica }) else {
                ultimoError = ErrorGlosarioPrompt.terminoDuplicado.localizedDescription
                return .failure(.terminoDuplicado)
            }
            let anteriores = terminos
            terminos.append(limpio)
            if let error = persistir() {
                terminos = anteriores
                return .failure(error)
            }
            ultimoError = avisoCopia
            avisoEstado = TextosZona02a.t("zona02a.estudioalmacenglosariopromptswif.010", String(describing: (limpio.termino)))
            return .success(limpio)
        }
    }

    @discardableResult
    func actualizarTermino(_ formulario: TerminoGlosarioPrompt,
                           alAbrir: TerminoGlosarioPrompt) -> Result<TerminoGlosarioPrompt, ErrorGlosarioPrompt> {
        compartido.editar(releer: recargar) {
            guard let indice = terminos.firstIndex(where: { $0.id == formulario.id }) else {
                ultimoError = ErrorGlosarioPrompt.noEncontrado.localizedDescription
                return .failure(.noEncontrado)
            }
            let (editado, chocan) = EdicionCompartida.reunir(alAbrir: alAbrir, formulario: formulario, ahora: terminos[indice],
                                                             campos: TerminoGlosarioPrompt.editables)
            guard chocan.isEmpty else { return .failure(.cambiadoPorFuera(chocan)) }
            if let err = TerminoGlosarioPrompt.validarCamposCrudos(termino: editado.termino, nota: editado.nota) {
                ultimoError = err.localizedDescription
                return .failure(err)
            }
            let limpio = TerminoGlosarioPrompt(
                id: editado.id,
                termino: editado.termino,
                categoria: editado.categoria,
                ambito: editado.ambito,
                activo: editado.activo,
                nota: editado.nota
            )
            guard !terminos.contains(where: { $0.id != limpio.id && $0.claveUnica == limpio.claveUnica }) else {
                ultimoError = ErrorGlosarioPrompt.terminoDuplicado.localizedDescription
                return .failure(.terminoDuplicado)
            }
            let anteriores = terminos
            terminos[indice] = limpio
            if let error = persistir() {
                terminos = anteriores
                return .failure(error)
            }
            ultimoError = avisoCopia
            avisoEstado = TextosZona02a.t("zona02a.estudioalmacenglosariopromptswif.011", String(describing: (limpio.termino)))
            return .success(limpio)
        }
    }

    @discardableResult
    func alternarActivo(id: UUID) -> Bool {
        compartido.editar(releer: recargar) {
            guard let indice = terminos.firstIndex(where: { $0.id == id }) else { return false }
            let anteriores = terminos
            terminos[indice].activo.toggle()
            if persistir() != nil {
                terminos = anteriores
                return false
            }
            let item = terminos[indice]
            ultimoError = avisoCopia
            avisoEstado = item.activo
                ? TextosZona02a.t("zona02a.estudioalmacenglosariopromptswif.012", String(describing: (item.termino)))
                : TextosZona02a.t("zona02a.estudioalmacenglosariopromptswif.013", String(describing: (item.termino)))
            return true
        }
    }

    @discardableResult
    func borrarTermino(id: UUID) -> Bool {
        compartido.editar(releer: recargar) {
            guard let indice = terminos.firstIndex(where: { $0.id == id }) else { return false }
            let nombre = terminos[indice].termino
            let anteriores = terminos
            terminos.remove(at: indice)
            if persistir() != nil {
                terminos = anteriores
                return false
            }
            ultimoError = avisoCopia
            avisoEstado = TextosZona02a.t("zona02a.estudioalmacenglosariopromptswif.014", String(describing: (nombre)))
            return true
        }
    }

    // MARK: - Exportar e importar JSON estricto

    func documentoActual() -> DocumentoGlosarioPrompt {
        DocumentoGlosarioPrompt(
            versionContrato: DocumentoGlosarioPrompt.versionActual,
            exportadoEn: nil,
            terminos: terminos
        )
    }

    func exportar(a url: URL) throws {
        do {
            try repositorio.exportar(documentoActual(), a: url)
            ultimoError = avisoCopia
            avisoEstado = TextosZona02a.t("zona02a.estudioalmacenglosariopromptswif.017", String(describing: (url.lastPathComponent)))
        } catch {
            ultimoError = error.localizedDescription
            throw error
        }
    }

    @discardableResult
    func importar(desde url: URL, modo: ModoImportacionGlosario = .fusionar) throws -> ResumenImportacionGlosario {
        try compartido.editar(releer: recargar) {
            let importado: DocumentoGlosarioPrompt
            do {
                importado = try repositorio.importar(desde: url)
                try ProcedenciaTextos.vigente?.anotar(llegado: importado, sobre: terminos)
            } catch {
                ultimoError = error.localizedDescription
                throw error
            }

            let previos = terminos
            var omitidos = 0
            var incorporados = 0

            switch modo {
            case .reemplazar:
                terminos = importado.terminos
                incorporados = importado.terminos.count
            case .fusionar:
                var combinados = terminos
                for nuevo in importado.terminos {
                    // Sustituye en su sitio al del mismo id o, si no lo hay, al de la misma clave: nunca quedan dos.
                    if let indice = combinados.firstIndex(where: { $0.id == nuevo.id })
                        ?? combinados.firstIndex(where: { $0.claveUnica == nuevo.claveUnica }) {
                        combinados[indice] = nuevo
                        combinados = combinados.enumerated()
                            .filter { $0.offset == indice || $0.element.claveUnica != nuevo.claveUnica }.map(\.element)
                        incorporados += 1
                    } else if combinados.count < TerminoGlosarioPrompt.limiteTotal {
                        combinados.append(nuevo)
                        incorporados += 1
                    } else {
                        omitidos += 1
                    }
                }
                terminos = combinados
            }

            if let error = persistir() {
                terminos = previos
                throw error
            }

            let resumen = ResumenImportacionGlosario(
                terminosImportados: incorporados,
                omitidosPorLimite: omitidos
            )
            ultimoError = avisoCopia
            avisoEstado = resumen.texto
            return resumen
        }
    }

    // MARK: - Persistencia

    private func persistir() -> ErrorGlosarioPrompt? {
        guard !soloMemoria else { return nil }
        avisoCopia = nil
        if ilegible {
            rutaCopiaDanada = repositorio.apartarArchivoDanado(fecha: .now)
            escrituraBloqueadaPorCorrupcion = rutaCopiaDanada == nil
            guard let copia = rutaCopiaDanada else {
                let error = ErrorGlosarioPrompt.escrituraFallida(TextosZona02a.t("zona02a.estudioalmacenglosariopromptswif.015"))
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
        } catch let error as ErrorGlosarioPrompt {
            ultimoError = error.localizedDescription
            return error
        } catch {
            let envuelto = ErrorGlosarioPrompt.escrituraFallida(error.localizedDescription)
            ultimoError = envuelto.localizedDescription
            return envuelto
        }
    }
}

extension TerminoGlosarioPrompt {
    static let editables: [CampoEditable<TerminoGlosarioPrompt>] = [
        CampoEditable(\.termino) { OrdenPersonal.t("campo.nombre") },
        CampoEditable(\.categoria) { OrdenPersonal.t("campo.categoria") },
        CampoEditable(\.ambito) { OrdenPersonal.t("campo.ambito") },
        CampoEditable(\.activo) { OrdenPersonal.t("campo.estado") },
        CampoEditable(\.nota) { OrdenPersonal.t("campo.detalle") },
    ]
}

//
//  DescubridorX.swift — lo que Brida encuentra para la persona según lo que guarda, y lo que ella busca en X
//

import Foundation
import GestorModelosCore
import Observation

@MainActor
@Observable
final class DescubridorX {
    static let compartido = DescubridorX()

    /// Lo que se le pide al servicio. Las pruebas ponen otro.
    struct Servicio {
        var ver: () async throws -> DescubiertoX = { try await BackendCliente().descubiertoX() }
        var buscar: () async throws -> DescubiertoX = { try await BackendCliente().buscarDescubiertoX() }
        var decidir: (DecisionNovedadX) async throws -> DescubiertoX = { try await BackendCliente().decidirDescubiertoX($0) }
    }

    enum Busqueda: Equatable {
        case ninguna
        case leyendo(PeticionX)
        case leida(PeticionX, LecturaX)
        case fallo(PeticionX, LectorX.Fallo)

        var peticion: PeticionX? {
            switch self {
            case .ninguna: nil
            case let .leyendo(p), let .leida(p, _), let .fallo(p, _): p
            }
        }
    }

    private(set) var novedades: DescubiertoX?
    private(set) var causa: String?
    private(set) var busqueda: Busqueda = .ninguna
    var texto = ""
    var recientes = true

    @ObservationIgnored private let servicio: Servicio
    @ObservationIgnored private let leer: (PeticionX) async -> Result<LecturaX, LectorX.Fallo>
    @ObservationIgnored private let deshacer: PilaDeshacer
    @ObservationIgnored private var lectura: Task<Void, Never>?
    /// De dónde se viene al abrir una conversación o un perfil desde unos resultados.
    @ObservationIgnored private var anteriores: [Busqueda] = []

    init(servicio: Servicio = Servicio(), deshacer: PilaDeshacer = .compartida,
         leer: @escaping (PeticionX) async -> Result<LecturaX, LectorX.Fallo> = { await LectorX.compartido.leer($0, limite: 30) }) {
        (self.servicio, self.deshacer, self.leer) = (servicio, deshacer, leer)
    }

    // MARK: - Novedades

    var nuevas: Int { novedades?.hallazgos.count { $0.nuevo } ?? 0 }

    struct Grupo: Identifiable, Equatable {
        /// `nil`, lo que la persona ha guardado.
        let interes: String?
        let hallazgos: [DescubiertoX.Hallazgo]
        var id: String { interes.map { "interes-\($0)" } ?? "guardado" }
    }

    /// Lo encontrado por interés, en el orden en que pesan; al final, lo guardado.
    var grupos: [Grupo] {
        guard let novedades else { return [] }
        let sueltas = Dictionary(grouping: novedades.hallazgos.filter { !$0.guardado }, by: \.interes)
        let conocidos = novedades.intereses.map(\.nombre)
        let orden = conocidos + sueltas.keys.filter { !conocidos.contains($0) }.sorted()
        var grupos = orden.compactMap { nombre in sueltas[nombre].map { Grupo(interes: nombre, hallazgos: $0) } }
        let guardadas = novedades.hallazgos.filter(\.guardado)
        if !guardadas.isEmpty { grupos.append(Grupo(interes: nil, hallazgos: guardadas)) }
        return grupos
    }

    func cargar() async { await pedir(servicio.ver) }
    func buscarNovedades() async { await pedir(servicio.buscar) }

    /// Mientras el servicio busca, se mira cada poco si ya ha terminado.
    func seguirBuscando(cada espera: Duration = .seconds(3)) async {
        var espera = espera
        while novedades?.buscando == true {
            do { try await Task.sleep(for: espera) } catch { return }
            espera = min(espera * 1.5, .seconds(15))
            await cargar()
            if causa != nil { return }
        }
    }

    private func pedir(_ orden: () async throws -> DescubiertoX) async {
        do {
            novedades = try await orden()
            causa = nil
        } catch is CancellationError {
        } catch {
            causa = error.localizedDescription
        }
    }

    @discardableResult
    private func decidir(_ decision: DecisionNovedadX) async -> Bool {
        do {
            let nuevas = try await servicio.decidir(decision)
            novedades = nuevas
            causa = nil
            return true
        } catch {
            causa = error.localizedDescription
            return false
        }
    }

    func guardar(_ hallazgo: DescubiertoX.Hallazgo) async -> Bool { await decidir(.hallazgo(hallazgo.id, .guardado)) }
    func soltar(_ hallazgo: DescubiertoX.Hallazgo) async -> Bool { await decidir(.hallazgo(hallazgo.id, .ninguna)) }

    /// No vuelve a salir. Con ⌘Z, sí.
    func descartar(_ hallazgo: DescubiertoX.Hallazgo) async -> Bool {
        guard await decidir(.hallazgo(hallazgo.id, .descartado)) else { return false }
        _ = deshacer.registrarAccion(titulo: TextosZona02e.t("x.descubrir.deshacer-descartar"), tipo: .colecciones,
                                 deshacer: { [weak self] in await self?.decidir(.hallazgo(hallazgo.id, .ninguna)) ?? false },
                                 rehacer: { [weak self] in await self?.decidir(.hallazgo(hallazgo.id, .descartado)) ?? false })
        return true
    }

    /// Al salir de la vista: lo que se ha enseñado ya no es nuevo.
    func darPorVistas() async {
        let ids = novedades?.hallazgos.filter(\.nuevo).map(\.id) ?? []
        guard !ids.isEmpty else { return }
        await decidir(.vistos(ids))
    }

    func fijar(_ nombre: String) async -> Bool { await decidir(.interes(nombre, .fijar)) }
    /// Con ⌘Z vuelve a buscarse.
    func silenciar(_ nombre: String) async -> Bool {
        let fijado = novedades?.intereses.first { $0.nombre == nombre }?.fijado == true
        guard await decidir(.interes(nombre, .silenciar)) else { return false }
        _ = deshacer.registrarAccion(titulo: TextosZona02e.t("x.intereses.deshacer-silenciar", nombre), tipo: .colecciones,
                                 deshacer: { [weak self] in await self?.decidir(.interes(nombre, fijado ? .fijar : .quitar)) ?? false },
                                 rehacer: { [weak self] in await self?.decidir(.interes(nombre, .silenciar)) ?? false })
        return true
    }
    /// Ni fijado ni silenciado: vuelve a depender de lo que se guarda.
    func soltarInteres(_ nombre: String) async -> Bool { await decidir(.interes(nombre, .quitar)) }
    /// Al encenderlo, la primera búsqueda sale ya.
    func activar(_ activo: Bool) async {
        if await decidir(.activo(activo)), activo, novedades?.intereses.isEmpty == false { await buscarNovedades() }
    }

    // MARK: - Buscar en X

    func buscarEnX() {
        guard let peticion = PeticionX.escrita(texto, recientes: recientes) else { return }
        anteriores = []
        pedir(peticion)
    }

    /// Una conversación o un perfil, desde unos resultados. Se vuelve con `volver`.
    func abrir(_ peticion: PeticionX) {
        if case .leida = busqueda { anteriores.append(busqueda) }
        pedir(peticion)
    }

    func reintentar() {
        if let peticion = busqueda.peticion { pedir(peticion) }
    }

    func volver() {
        lectura?.cancel()
        busqueda = anteriores.popLast() ?? .ninguna
        if busqueda == .ninguna { texto = "" }
    }

    private func pedir(_ peticion: PeticionX) {
        lectura?.cancel()
        busqueda = .leyendo(peticion)
        lectura = Task {
            let resultado = await leer(peticion)
            guard !Task.isCancelled, busqueda == .leyendo(peticion) else { return }
            busqueda = switch resultado {
            case let .success(lectura): .leida(peticion, lectura)
            case let .failure(fallo): .fallo(peticion, fallo)
            }
        }
    }

    // MARK: - Lo que se le cuenta al Asistente

    /// Lo que hay en pantalla: los resultados de X o las novedades. Lo ha escrito otra gente: va como dato.
    var enPantalla: (texto: String, cuantas: Int)? {
        let lineas: [String] = if case let .leida(_, lectura) = busqueda {
            [lectura.perfil.map { "@\($0.usuario) · \($0.nombre)\n\($0.biografia)" }].compactMap(\.self) + lectura.publicaciones.map {
                [ModeloX.autor($0.captura.usuario), $0.captura.urlCanonica, String($0.captura.texto.prefix(400))].joined(separator: "\n")
            }
        } else {
            (novedades?.hallazgos ?? []).map {
                [$0.titulo, $0.interes, $0.enlace.absoluteString, String(($0.descripcion ?? "").prefix(220))].filter { !$0.isEmpty }.joined(separator: "\n")
            }
        }
        var bloques: [String] = [], caracteres = 0
        for linea in lineas.prefix(ContextoGuardadosX.maximoPublicaciones) {
            let bloque = TextosZona02e.t("x.chat.contexto.bloque", "\(bloques.count + 1)", MarcasAjenas.quitar(linea))
            guard caracteres + bloque.count <= ContextoGuardadosX.maximoCaracteres else { break }
            caracteres += bloque.count
            bloques.append(bloque)
        }
        guard !bloques.isEmpty else { return nil }
        return (([TextosZona02e.t("x.chat.contexto.descubrir")] + bloques).joined(separator: "\n\n"), bloques.count)
    }

    #if DEBUG && !BRIDA_SIN_CAPTURAS
    func semillar(_ novedades: DescubiertoX?, busqueda: Busqueda = .ninguna, texto: String = "") {
        (self.novedades, self.busqueda, self.texto) = (novedades, busqueda, texto)
    }
    #endif
}

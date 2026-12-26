//
//  AlmacenPiezasBase.swift — qué herramientas faltan en este Mac y su instalación
//
//  Un solo almacén para toda la app: lo que se instala desde el editor de vídeo
//  deja de aparecer también en Motores.
//

import Foundation
import GestorModelosCore
import Observation

/// Lo que se descarga y lo que ocupará en el disco.
struct PesoDescarga: Equatable {
    static let nada = PesoDescarga(descarga: 0, ocupa: 0)
    var descarga: Int64
    var ocupa: Int64
}

@Observable
@MainActor
final class AlmacenPiezasBase {
    enum Fase: Equatable {
        case falta
        case instalando
        /// macOS enseña su instalador; Brida no sabe cuándo acaba.
        case instaladorAbierto
        case lista
        case error(String)
    }

    static let compartido = AlmacenPiezasBase()

    private let cliente: BackendCliente
    /// Falso en el almacén de toda la app dentro de una prueba: pintar una pantalla no mira ni instala nada en este Mac.
    private let activo: Bool
    private(set) var fases: [String: Fase] = [:]
    private(set) var bytes: [String: Int64] = [:]
    /// Lo que ocupa cada una ya puesta.
    private(set) var ocupan: [String: Int64] = [:]
    /// Lo que lleva la descarga de cada una; sin dato mientras se comprueba lo descargado.
    private(set) var bajados: [String: Int64] = [:]
    /// Las que la persona quitó de este Mac.
    private(set) var retiradas: Set<String> = []
    /// Lo pedido y sin terminar, pieza a pieza: si se cierra la app a medias, sigue al volver a abrirla. Lo que ya se instaló
    /// sale de aquí, para no reponerlo si la persona lo quita.
    @ObservationIgnored private let defaults: UserDefaults
    private static let clavePrincipalPedido = "programaPrincipalPedido"
    private let pausa: @Sendable () async throws -> Void
    /// El orden en que se pidió o cambió algo, y el de lo último que se sabe de cada pieza. Una consulta puede contestar
    /// cuando la instalación ya ha acabado: lo que cuenta es de antes, y nadie volvería a mirar.
    @ObservationIgnored private var turno = 0
    @ObservationIgnored private var ultimoDe: [String: Int] = [:]

    init(cliente: BackendCliente? = nil, defaults: UserDefaults = DefaultsDePrueba.paraProceso(),
         pausa: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(2)) }) {
        self.defaults = defaults
        self.pausa = pausa
        if let cliente {
            self.cliente = cliente
            activo = true
        } else {
#if BRIDA_SIN_CAPTURAS
            self.cliente = BackendCliente()
            activo = true
#else
            let semilla = ArgumentosCaptura.valor("piezas").map { BackendCliente(ejecutor: SemillaPiezasBase(modo: $0)) }
            self.cliente = semilla ?? BackendCliente()
            activo = semilla != nil || !AlmacenBrida.esProcesoDePruebas()
#endif
        }
    }

    /// Las que se enseñan en Motores, en orden fijo. Sin respuesta todavía no se afirma que falte nada.
    var faltantes: [String] {
        [PiezaBase.ffmpeg, PiezaBase.herramientasApple].filter { fases[$0] != nil && fases[$0] != .lista }
    }

    /// Una consulta que falla no cambia lo que se sabía: la instalación explica después su propio fallo.
    func comprobar() async {
        guard activo else { return }
        turno += 1
        let pedida = turno
        let respuesta: RespuestaPiezasBase
        do { respuesta = try await cliente.piezasBase() } catch { return }
        for pieza in respuesta.piezas where pedida > ultimoDe[pieza.id, default: 0] {
            ultimoDe[pieza.id] = pedida
            bytes[pieza.id] = pieza.bytes
            ocupan[pieza.id] = pieza.ocupa
            bajados[pieza.id] = pieza.bajados
            if pieza.retirada == true { retiradas.insert(pieza.id) } else { retiradas.remove(pieza.id) }
            if fases[pieza.id] == .instalando { continue }
            if pieza.instalada {
                fases[pieza.id] = .lista
            } else if fases[pieza.id] == nil || fases[pieza.id] == .lista {
                fases[pieza.id] = .falta
            }
        }
    }

    func instalar(_ id: String) async {
        guard activo, fases[id] != .instalando else { return }
        fases[id] = .instalando
        let seguimiento = Task { [weak self, pausa] in
            while !Task.isCancelled {
                do { try await pausa() } catch { return }
                await self?.comprobar()
            }
        }
        defer {
            seguimiento.cancel()
            turno += 1
            ultimoDe[id] = turno
        }
        do {
            let respuesta = try await cliente.instalarPieza(id)
            if case let .fallo(_, mensaje) = respuesta.error {
                fases[id] = .error(mensaje)
            } else {
                fases[id] = respuesta.resultado == .instaladorAbierto ? .instaladorAbierto : .lista
                ResolvedorEjecutables.olvidarDependencias()
            }
        } catch is CancellationError {
            fases[id] = .falta
        } catch {
            fases[id] = .error(TextosZona02d.t("piezas.sin-respuesta"))
        }
    }

    // MARK: - OMP y el terminal donde se abre

    /// Lo que falta para tener OMP. Un Tern que la persona quitó no cuenta: solo vuelve si lo pide en Ajustes.
    func faltanParaPrincipal(_ terminal: TerminalElegido) -> [String] {
        // Tern va antes: el que instala Brida es quien mantiene OMP al día.
        ((terminal == .tern && !retiradas.contains(PiezaBase.tern) ? [PiezaBase.tern] : []) + [PiezaBase.omp])
            .filter { fases[$0] != .lista }
    }

    /// Lo que suma al plan de la puesta en marcha, que se acepta con el mismo sí.
    func pesoPrincipal(_ terminal: TerminalElegido) -> PesoDescarga {
        faltanParaPrincipal(terminal).reduce(into: .nada) { suma, pieza in
            suma.descarga += bytes[pieza] ?? 0
            suma.ocupa += ocupan[pieza] ?? bytes[pieza] ?? 0
        }
    }

    func instalarPrincipal(_ terminal: TerminalElegido) async {
        anotarPedidas(faltanParaPrincipal(terminal))
        await comprobar()
        await instalar(pedidas: faltanParaPrincipal(terminal))
    }

    private func instalar(pedidas: [String]) async {
        var quedan = pedidas
        anotarPedidas(quedan)
        for pieza in pedidas {
            await instalar(pieza)
            if fases[pieza] == .lista { quedan.removeAll { $0 == pieza } }
            anotarPedidas(quedan)
        }
    }

    private func anotarPedidas(_ piezas: [String]) {
        if piezas.isEmpty { defaults.removeObject(forKey: Self.clavePrincipalPedido) }
        else { defaults.set(piezas, forKey: Self.clavePrincipalPedido) }
    }

    /// Al abrir la app: sigue con lo que la persona ya pidió y se quedó a medias.
    func reanudarPrincipal(_ terminal: TerminalElegido) async {
        guard let pedidas = defaults.stringArray(forKey: Self.clavePrincipalPedido) else { return }
        await comprobar()
        // Sin respuesta no se sabe qué ha quitado la persona: se queda para la próxima vez.
        guard fases[PiezaBase.omp] != nil else { return }
        let faltan = faltanParaPrincipal(terminal)
        await instalar(pedidas: pedidas.filter(faltan.contains))
    }
}

import Foundation
import GestorModelosCore
import Observation
import SwiftUI

private enum ResultadoLecturaSplat: Sendable {
    case exito(NubeSplat)
    case error(String)
}

@MainActor
@Observable
final class CargadorVisorSplat {
    typealias Lector = @Sendable (URL, @escaping @Sendable (LectorPLY.Progreso) -> Void) throws -> NubeSplat

    enum Estado: Equatable {
        case leyendo(LectorPLY.Progreso?)
        case listo(NubeSplat)
        case error(String)
    }

    static let tiempoLimite = Duration.seconds(30)
    static var errorTiempoLimite: String { TextosZona02b.texto("zona02b.galeriacargadorvisorsplatswift.001") }
    static var errorCancelacion: String { TextosZona02b.texto("zona02b.galeriacargadorvisorsplatswift.002") }

    private(set) var estado: Estado = .leyendo(nil)

    @ObservationIgnored private var idCarga = UUID()
    @ObservationIgnored private var tareaLectura: Task<ResultadoLecturaSplat, Never>?
    @ObservationIgnored private var tareaLimite: Task<Void, Never>?
    @ObservationIgnored private var tareaProgreso: Task<Void, Never>?
    @ObservationIgnored private var canalProgreso: AsyncStream<LectorPLY.Progreso>.Continuation?

    func cargar(
        url: URL,
        tiempoLimite: Duration = CargadorVisorSplat.tiempoLimite,
        lector: @escaping Lector = { url, progreso in
            try LectorPLY.leerParaVisor(url, progreso: progreso)
        }
    ) async {
        detenerLectura()
        let id = UUID()
        idCarga = id
        estado = .leyendo(nil)

        let (flujo, canal) = AsyncStream.makeStream(
            of: LectorPLY.Progreso.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        canalProgreso = canal
        let lectura: Task<ResultadoLecturaSplat, Never> = Task.detached(priority: .userInitiated) {
            do {
                let nube = try lector(url) { avance in
                    _ = canal.yield(avance)
                }
                canal.finish()
                return .exito(nube)
            } catch {
                canal.finish()
                return .error(error.localizedDescription)
            }
        }
        tareaLectura = lectura

        let observadorProgreso = Task { @MainActor [weak self] in
            for await avance in flujo {
                guard let self, self.idCarga == id else { return }
                if case .leyendo = self.estado {
                    self.estado = .leyendo(avance)
                }
            }
        }
        tareaProgreso = observadorProgreso

        let vigilancia = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: tiempoLimite)
            } catch {
                return
            }
            guard let self, self.idCarga == id, case .leyendo = self.estado else { return }
            self.estado = .error(Self.errorTiempoLimite)
            self.idCarga = UUID()
            self.tareaLectura = nil
            self.tareaLimite = nil
            self.canalProgreso = nil
            self.tareaProgreso?.cancel()
            self.tareaProgreso = nil
            lectura.cancel()
            canal.finish()
        }
        tareaLimite = vigilancia

        let resultado = await withTaskCancellationHandler {
            await lectura.value
        } onCancel: {
            lectura.cancel()
            Task { @MainActor [weak self] in
                self?.cancelar(id: id)
            }
        }

        vigilancia.cancel()
        canal.finish()
        await observadorProgreso.value
        guard idCarga == id else { return }
        tareaLectura = nil
        tareaLimite = nil
        tareaProgreso = nil
        canalProgreso = nil

        if Task.isCancelled {
            estado = .error(Self.errorCancelacion)
            idCarga = UUID()
            return
        }
        switch resultado {
        case .exito(let nube): estado = .listo(nube)
        case .error(let mensaje):
            estado = .error(
                TextosZona02b.texto("zona02b.galeriacargadorvisorsplatswift.003", [String(describing: (mensaje))])
            )
        }
    }

    func cancelar() {
        guard case .leyendo = estado else {
            detenerLectura()
            return
        }
        estado = .error(Self.errorCancelacion)
        detenerLectura()
    }

    private func cancelar(id: UUID) {
        guard idCarga == id, case .leyendo = estado else { return }
        cancelar()
    }

    private func detenerLectura() {
        idCarga = UUID()
        tareaLectura?.cancel()
        tareaLimite?.cancel()
        tareaProgreso?.cancel()
        canalProgreso?.finish()
        tareaLectura = nil
        tareaLimite = nil
        tareaProgreso = nil
        canalProgreso = nil
    }
}

struct IndicadorProgresoSplat: View {
    let progreso: LectorPLY.Progreso?

    private var porcentaje: Double { progreso?.fraccion ?? 0 }
    private var detalle: String {
        guard let progreso else { return TextosZona02b.texto("zona02b.galeriacargadorvisorsplatswift.004") }
        return switch progreso.fase {
        case .archivo:
            TextosZona02b.texto("zona02b.galeriacargadorvisorsplatswift.005", [String(describing: (FormatoNumeros.bytes(Int64(progreso.hechos)))), String(describing: (FormatoNumeros.bytes(Int64(progreso.total))))])
        case .vertices, .conversion:
            TextosZona02b.texto("zona02b.galeriacargadorvisorsplatswift.006", [String(describing: (FormatoNumeros.entero(progreso.hechos))), String(describing: (FormatoNumeros.entero(progreso.total)))])
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(progreso?.titulo ?? TextosZona02b.texto("zona02b.galeriacargadorvisorsplatswift.004"))
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoSecundario)
            GeometryReader { geometría in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Estilo.rellenoHover)
                    Rectangle()
                        .fill(Estilo.acento)
                        .frame(width: geometría.size.width * porcentaje)
                }
            }
            .frame(height: 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(TextosZona02b.texto("zona02b.galeriacargadorvisorsplatswift.007"))
            .accessibilityValue(TextosZona02b.texto("zona02b.galeriacargadorvisorsplatswift.008", [String(describing: (Int((porcentaje * 100).rounded())))]))
            Text(detalle)
                .font(Estilo.procedencia)
                .foregroundStyle(Estilo.textoSecundario)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

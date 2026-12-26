//
//  ArrastreInventario.swift — arrastrar los archivos de un modelo al Finder
//
//  Las rutas reales de un modelo solo las conoce el backend de gestión
//  (`gestion tamano`): unidades con su raíz y archivos relativos. Se leen al
//  pasar el puntero por la fila (lo más cerca posible del gesto), se cachean
//  por modelo y se entregan tal cual, sin copiar.
//
//  Vive fuera de `AlmacenGestion` para no compartir archivo con la unidad de
//  LoRAs que lo edita en paralelo; comparte el mismo cliente de lectura.
//

import Foundation
import GestorModelosCore
import Observation

@Observable
@MainActor
final class RegistroArrastreInventario: SuperficieArrastreBrida {
    static let compartido = RegistroArrastreInventario()

    /// Marcos de las filas en coordenadas de ventana, para el monitor de arrastre.
    @ObservationIgnored private(set) var marcos: [String: () -> CGRect] = [:]
    private(set) var rutasPorModelo: [String: [URL]] = [:]

    func registrarMarco(_ id: String, _ marco: @escaping () -> CGRect) {
        marcos[id] = marco
    }

    /// Una fila fuera de pantalla no conserva su marco.
    func olvidarMarco(_ id: String) {
        marcos[id] = nil
    }

    /// Archivos de un modelo, para el monitor de arrastre.
    func archivos(para id: String) -> [URL] { rutasDe(id) }
    @ObservationIgnored private var enCurso: Set<String> = []
    /// Preparaciones pendientes por fila: la última intención sustituye a la anterior.
    @ObservationIgnored private var intenciones: [String: Task<Void, Never>] = [:]

    /// Entrar en una fila prepara sus archivos tras una pausa; salir la cancela. Durante un
    /// desplazamiento la fila bajo el puntero cambia decenas de veces por segundo. Con una pausa de
    /// 300 ms, las filas donde el cursor se detenía más de 300 ms seguían lanzando una consulta al
    /// backend en el hilo principal (1,0 % de las muestras del perfil); por eso la pausa es de 1 s.
    /// Devuelve la tarea para que las pruebas esperen su fin.
    @discardableResult
    func alCambiarHover(_ id: String, dentro: Bool, cliente: BackendCliente?,
                        espera: Duration = .seconds(1)) -> Task<Void, Never>? {
        intenciones[id]?.cancel()
        intenciones[id] = nil
        guard dentro, let cliente else { return nil }
        let tarea = Task { [weak self] in
            try? await Task.sleep(for: espera)
            guard !Task.isCancelled else { return }
            await self?.preparar(id: id, cliente: cliente)
            if !Task.isCancelled { self?.intenciones[id] = nil }
        }
        intenciones[id] = tarea
        return tarea
    }

    /// Lee una vez las rutas del modelo. `cliente` es el del Inventario
    /// (sin estado); si ya están o hay una lectura en curso, no repite. Un modelo sin
    /// archivos queda como leído con la lista vacía: no se vuelve a consultar.
    func preparar(id: String, cliente: BackendCliente) async {
        guard rutasPorModelo[id] == nil, !enCurso.contains(id) else { return }
        enCurso.insert(id)
        defer { enCurso.remove(id) }
        guard let sobre = try? await cliente.gestionTamano(id), let datos = sobre.datos else { return }
        let unidades = datos.unidades.map(\.ruta)
        var vistos = Set<String>()
        var urls: [URL] = []
        for archivo in datos.archivos where archivo.unidad < unidades.count {
            let url = URL(fileURLWithPath: unidades[archivo.unidad])
                .appendingPathComponent(archivo.ruta)
            guard vistos.insert(url.path).inserted else { continue }
            urls.append(url)
        }
        rutasPorModelo[id] = urls
    }

    func rutasDe(_ id: String) -> [URL] { rutasPorModelo[id] ?? [] }

}

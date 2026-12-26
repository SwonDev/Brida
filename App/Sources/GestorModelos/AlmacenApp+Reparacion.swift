//
//  AlmacenApp+Reparacion.swift — puerta de la UI a la reparación asistida
//
//  Cualquier error puede abrir la hoja con una pista (código de diagnóstico o id
//  de instancia). La pista solo filtra el catálogo de solo lectura; la acción y
//  la ruta las fija el backend.
//

import Foundation
import GestorModelosCore

extension AlmacenApp {
    /// Abre «Arreglar con el Asistente» desde un error o desde el centro de avisos.
    func abrirReparacion(codigo: String? = nil, instancia: String? = nil) {
        reparacion.abrir(codigo: codigo, instancia: instancia)
    }

    /// Capturas: abre la hoja y deja el diagnóstico o el plan preparado. Es solo
    /// lectura: aplicar y deshacer exigen el clic real en la hoja. Solo la app de
    /// pruebas de una ranura la activa; Brida.app no interpreta `--reparacion`.
    func prepararCapturaReparacion() async {
        guard ArgumentosCaptura.entornoDeRanura(),
              let escenario = ArgumentosCaptura.escenarioReparacion() else { return }
        let codigo = ArgumentosCaptura.valor("reparacion-codigo")
        switch escenario {
        case .seccion:
            await reparacion.comprobarSistema()
        case .errores:
            // La captura de la fila fallida necesita que la cola termine de pintarse.
            try? await Task.sleep(for: .milliseconds(1500))
        case .diagnostico:
            reparacion.abrir()
            for _ in 0..<80 {
                switch reparacion.fase {
                case .eligiendo, .sinHallazgos, .error: break
                default:
                    try? await Task.sleep(for: .milliseconds(250))
                    continue
                }
                break
            }
        case .plan:
            // La captura espera a que el firmador tenga clave; el clic y la firma
            // siguen siendo de la persona.
            await esperarFirmaCaptura()
            reparacion.abrir(codigo: codigo ?? "permisos")
            await esperarPlanCaptura()
        }
        escribirMarcaCapturaReparacion()
    }

    private func esperarFirmaCaptura() async {
        for _ in 0..<60 {
            if case .activa = estadoFirmaBrida { return }
            if case .compatible = estadoFirmaBrida { return }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private func esperarPlanCaptura() async {
        for _ in 0..<80 {
            if case .plan = reparacion.fase { return }
            if case .error = reparacion.fase { return }
            if case .sinHallazgos = reparacion.fase { return }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private func escribirMarcaCapturaReparacion() {
        guard let ruta = ArgumentosCaptura.valor("reparacion-marca"),
              ruta.hasPrefix("/"), !ruta.contains("..") else { return }
        try? Data("listo".utf8).write(to: URL(fileURLWithPath: ruta), options: .atomic)
    }
}

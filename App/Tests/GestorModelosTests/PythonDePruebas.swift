//  PythonDePruebas.swift — el Python con el que las pruebas hablan con el servicio

import Foundation

nonisolated enum PythonDePruebas {
    /// El que prepara `App/python/preparar.sh`, si se indica; si no, el de Homebrew.
    static let ruta = ProcessInfo.processInfo.environment["BRIDA_PYTHON_DESARROLLO"] ?? "/opt/homebrew/bin/python3.12"
}

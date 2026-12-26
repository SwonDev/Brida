import Foundation
import WebKit

/// Aísla cada prueba que crea un almacén persistente de WebKit.
@MainActor
enum AlmacenesWebKitPruebas {
    struct Operaciones {
        let retirar: @MainActor (UUID) async throws -> Void
        let identificadores: @MainActor () async -> [UUID]

        static let webKit = Operaciones(
            retirar: { try await WKWebsiteDataStore.remove(forIdentifier: $0) },
            identificadores: { await WKWebsiteDataStore.allDataStoreIdentifiers }
        )
    }

    static let prefijoIdentificadores = "B71DA001-"

    static func nuevoIdentificador() -> UUID {
        let sufijo = UUID().uuidString.dropFirst(9)
        guard let identificador = UUID(uuidString: prefijoIdentificadores + sufijo) else {
            preconditionFailure("No se pudo crear el identificador de pruebas WebKit")
        }
        return identificador
    }

    static func conAlmacenes<Resultado>(
        cantidad: Int = 1,
        operaciones: Operaciones = .webKit,
        _ prueba: @MainActor ([UUID]) async throws -> Resultado
    ) async throws -> Resultado {
        let identificadores = (0..<cantidad).map { _ in nuevoIdentificador() }

        let resultado: Result<Resultado, Error>
        do {
            resultado = .success(try await prueba(identificadores))
        } catch {
            resultado = .failure(error)
        }
        do {
            try await retirar(identificadores, operaciones: operaciones)
        } catch let falloRetirada {
            if case .failure(let falloPrueba) = resultado {
                throw ErrorRetirada(
                    mensaje:
                        "Falló la prueba (\(falloPrueba.localizedDescription)) y también la limpieza del almacén WebKit: \(falloRetirada.localizedDescription)"
                )
            }
            throw falloRetirada
        }
        return try resultado.get()
    }

    private static func retirar(
        _ identificadores: [UUID], operaciones: Operaciones
    ) async throws {
        var errores: [String] = []
        for identificador in identificadores {
            for intento in 1...50 {
                do {
                    try await operaciones.retirar(identificador)
                    break
                } catch {
                    if intento < 50 {
                        try? await Task.sleep(for: .milliseconds(100))
                    } else {
                        errores.append("\(identificador): \(error.localizedDescription)")
                    }
                }
            }
        }

        for _ in 1...20 {
            let presentes = await operaciones.identificadores()
            let residuos = identificadores.filter(presentes.contains)
            if residuos.isEmpty {
                if errores.isEmpty { return }
                throw ErrorRetirada(
                    mensaje:
                        "Falló WKWebsiteDataStore.remove(forIdentifier:): \(errores.joined(separator: "; "))"
                )
            }
            try? await Task.sleep(for: .milliseconds(50))
        }

        let presentes = await operaciones.identificadores()
        let residuos = identificadores.filter(presentes.contains)
        throw ErrorRetirada(
            mensaje:
                "Quedaron almacenes WebKit de prueba tras remove(forIdentifier:): \(residuos.map(\.uuidString).joined(separator: ", ")); errores: \(errores.joined(separator: "; "))"
        )
    }

    private struct ErrorRetirada: LocalizedError {
        let mensaje: String
        var errorDescription: String? { mensaje }
    }
}

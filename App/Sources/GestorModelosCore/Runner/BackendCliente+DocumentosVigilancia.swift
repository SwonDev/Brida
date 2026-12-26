//
//  BackendCliente+DocumentosVigilancia.swift — lectura lateral de vigilancia
//
//  El backend publica `vigilancia` (`sin_respuesta`, `faltan`, `cambios`) en cada
//  colección de `documentos listar`. La app lee esa vista aditiva con un adaptador
//  lateral sobre **la misma respuesta**: una sola ejecución de la orden, sin una
//  segunda llamada al servicio y sin tocar el contrato compartido.
//

import Foundation

/// Vigilancia incremental que el backend declara por colección (vista aditiva de
/// `documentos listar`). Una colección sin vigilancia no aporta entrada.
public struct VigilanciaDocumentos: Decodable, Sendable, Equatable {
    /// Cambios que el vigilante acumula desde la última lectura.
    public struct Cambios: Decodable, Sendable, Equatable {
        public let altas: Int
        public let cambios: Int
        public let bajas: Int

        private enum CodingKeys: String, CodingKey {
            case altas, cambios, bajas
        }

        public init(altas: Int, cambios: Int, bajas: Int) {
            self.altas = altas
            self.cambios = cambios
            self.bajas = bajas
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            altas = (try? c.decode(Int.self, forKey: .altas)) ?? 0
            cambios = (try? c.decode(Int.self, forKey: .cambios)) ?? 0
            bajas = (try? c.decode(Int.self, forKey: .bajas)) ?? 0
        }
    }

    public let activa: Bool
    public let intervaloS: Int
    public let ultima: Int?
    public let estado: String
    public let cambios: Cambios
    /// Raíces que no respondieron a la sonda del vigilante.
    public let sinRespuesta: [String]
    /// Raíces que faltan en el disco.
    public let faltan: [String]

    private enum CodingKeys: String, CodingKey {
        case activa, estado, cambios, ultima, faltan
        case intervaloS = "intervalo_s"
        case sinRespuesta = "sin_respuesta"
    }

    public init(activa: Bool, intervaloS: Int = 0, ultima: Int? = nil, estado: String = "pendiente",
                cambios: Cambios = Cambios(altas: 0, cambios: 0, bajas: 0),
                sinRespuesta: [String] = [], faltan: [String] = []) {
        self.activa = activa
        self.intervaloS = intervaloS
        self.ultima = ultima
        self.estado = estado
        self.cambios = cambios
        self.sinRespuesta = sinRespuesta
        self.faltan = faltan
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        activa = (try? c.decode(Bool.self, forKey: .activa)) ?? false
        intervaloS = (try? c.decode(Int.self, forKey: .intervaloS)) ?? 0
        ultima = try? c.decode(Int.self, forKey: .ultima)
        estado = (try? c.decode(String.self, forKey: .estado)) ?? "pendiente"
        cambios = (try? c.decode(Cambios.self, forKey: .cambios)) ?? Cambios(altas: 0, cambios: 0, bajas: 0)
        sinRespuesta = (try? c.decode([String].self, forKey: .sinRespuesta)) ?? []
        faltan = (try? c.decode([String].self, forKey: .faltan)) ?? []
    }
}

extension BackendCliente {
    /// Una sola ejecución de `.documentosListar` decodifica de la misma
    /// `respuesta.datos` tanto la lista de colecciones como la vigilancia lateral
    /// de cada una (`colecciones[].vigilancia`). No hay una segunda llamada.
    @concurrent
    public func listarDocumentosConVigilancia() async throws
        -> (lista: RespuestaListarDocumentos, vigilancia: [String: VigilanciaDocumentos]) {
        let respuesta = try await ejecutor.ejecutar(.documentosListar, jsonStdin: nil)
        do {
            let lista = try JSONDecoder().decode(RespuestaListarDocumentos.self, from: respuesta.datos)
            return (lista, Self.vigilanciaDeColecciones(respuesta.datos))
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    /// Lee `vigilancia` de cada colección de los datos en crudo. Una colección sin
    /// vigilancia no aporta entrada: la lista no pierde colecciones que no la tienen.
    private static func vigilanciaDeColecciones(_ datos: Data) -> [String: VigilanciaDocumentos] {
        guard let raiz = try? JSONSerialization.jsonObject(with: datos) as? [String: Any],
              let colecciones = raiz["colecciones"] as? [[String: Any]] else { return [:] }
        let decodificador = JSONDecoder()
        var vigilancia: [String: VigilanciaDocumentos] = [:]
        for coleccion in colecciones {
            guard let id = coleccion["id"] as? String,
                  let bruto = coleccion["vigilancia"] as? [String: Any],
                  let datosVigilancia = try? JSONSerialization.data(withJSONObject: bruto),
                  let estado = try? decodificador.decode(VigilanciaDocumentos.self, from: datosVigilancia) else { continue }
            vigilancia[id] = estado
        }
        return vigilancia
    }
}
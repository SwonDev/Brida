import Foundation
@testable import GestorModelos
@testable import GestorModelosCore
import Testing

/// Fijar el puerto de un modelo desde su ficha, y decir quién lo ocupa cuando no se puede.
@Suite("Puerto de un modelo", .estadoDePruebaPropio)
@MainActor
struct PuertoModeloTests {
    private static func respuesta(_ json: String) throws -> RespuestaPuertoModelo {
        try JSONDecoder().decode(RespuestaPuertoModelo.self, from: Data(json.utf8))
    }

    private nonisolated static func salida(_ orden: OrdenBackend, _ json: String) -> EjecutorDoble.Respuesta {
        .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8)))
    }

    nonisolated static let ocupado = """
        {"version_contrato":1,"error":{"codigo":"puerto-ocupado","mensaje":"m"},"modelo":"m-1","puerto":null,
         "puerto_fijo":null,"ocupado_por":{"tipo":"proceso","id":null,"nombre":"nginx","pid":41}}
        """

    @Test("La orden solo admite un puerto válido o automático")
    func orden() {
        let fijar = ["puerto", "m-1.5", "8821", "--json"]
        #expect(OrdenBackend(argv: fijar)?.argumentos == fijar)
        #expect(OrdenBackend(argv: ["puerto", "m-1.5", "auto", "--json"])
            == .modeloPuerto(CambioPuerto(modelo: "m-1.5", puerto: nil)!))
        for valor in ["80", "65536", "08821", "+8821", "AUTO", ""] {
            #expect(OrdenBackend(argv: ["puerto", "m-1.5", valor, "--json"]) == nil, "\(valor)")
        }
        for modelo in ["rango", "-m", "../m", "org/m", "modeló", String(repeating: "a", count: 81)] {
            #expect(CambioPuerto(modelo: modelo, puerto: 8821) == nil, "\(modelo)")
        }
    }

    @Test("Un puerto ocupado dice quién lo usa, en los tres idiomas", arguments: ["es", "en", "zh-Hans"])
    func quienLoOcupa(idioma: String) throws {
        let locale = Locale(identifier: idioma)
        let proceso = try #require(PresentacionPuertoModelo.aviso(
            Self.respuesta(Self.ocupado), pedido: 8821, locale: locale))
        #expect(proceso.contains("8821") && proceso.contains("nginx") && proceso.contains("41"))
        for tipo in ["modelo", "programa"] {
            let json = Self.ocupado.replacingOccurrences(of: "proceso", with: tipo)
                .replacingOccurrences(of: "nginx", with: "Otro")
            let aviso = try #require(PresentacionPuertoModelo.aviso(Self.respuesta(json), pedido: 8821, locale: locale))
            #expect(aviso.contains("8821") && aviso.contains("Otro") && aviso != proceso)
        }
    }

    @Test("Un registro que el backend no acepta no se explica con el rango de puertos", arguments: ["es", "en", "zh-Hans"])
    func valorRechazado(idioma: String) throws {
        let locale = Locale(identifier: idioma)
        let json = Self.ocupado.replacingOccurrences(of: "puerto-ocupado", with: "valor")
        let aviso = try PresentacionPuertoModelo.aviso(Self.respuesta(json), pedido: nil, locale: locale)
        #expect(aviso == TextosZona02a.t("ficha.puerto.fallo", locale: locale))
        #expect(aviso != TextosZona02a.t("ficha.puerto.rango", locale: locale))
    }

    @Test("Fijar y soltar recargan el inventario; un rechazo deja el motivo y no recarga")
    func estado() async throws {
        let ejecutor = EjecutorDoble { orden in
            guard case let .modeloPuerto(cambio) = orden else { return nil }
            if cambio.puerto == 8899 { return Self.salida(orden, Self.ocupado) }
            let fijo = cambio.puerto != nil
            return Self.salida(orden, """
                {"version_contrato":1,"error":null,"modelo":"m-1","puerto":\(cambio.puerto ?? 8820),
                 "puerto_fijo":\(fijo),"ocupado_por":null}
                """)
        }
        var recargas = 0
        let estado = EstadoPuertoModelo(modelo: "m-1", cliente: BackendCliente(ejecutor: ejecutor)) { recargas += 1 }
        await estado.pedir(8899)
        #expect(estado.aviso?.contains("nginx") == true && recargas == 0)
        await estado.pedir(8821)
        #expect(estado.aviso == nil && recargas == 1)
        await estado.pedir(nil)
        #expect(estado.aviso == nil && recargas == 2)
        await estado.pedir(80)
        #expect(estado.aviso == TextosZona02a.t("ficha.puerto.rango") && recargas == 2)
    }
}

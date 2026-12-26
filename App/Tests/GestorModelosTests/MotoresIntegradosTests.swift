//
//  MotoresIntegradosTests.swift — integración automática de motores
//
//  Los sobres son salidas reales de `modelos-control motores-integrados` con un
//  estado aislado y un motor sembrado.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Guarda lo que se pidió, para comprobar que la activación solo sale firmada.
private nonisolated final class EjecutorActivacion: EjecutorBackend, @unchecked Sendable {
    private(set) var ordenes: [OrdenBackend] = []
    private(set) var entradas: [Data?] = []
    private let datos: Data

    init(datos: String) { self.datos = Data(datos.utf8) }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        ordenes.append(orden)
        entradas.append(jsonStdin)
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}

@Suite("Motores descubiertos", .estadoDePruebaPropio)
@MainActor
struct MotoresIntegradosTests {
    private static let integrado = #"{"version_contrato": 1, "estado": "ok", "error": null, "automatica": true, "motores": [{"id": "gen-ejemplo-motorfalso", "nombre": "motorfalso", "repo": "ejemplo/motorfalso", "enlace": "https://github.com/ejemplo/motorfalso", "estado": "integrado", "causa": null, "version": "1.2.0", "licencia": "MIT", "verificacion": "sha256 publicado por GitHub", "sha256": "abababababababababababababababababababababababababababababababab", "prueba": "responde", "retirable": true}]}"#
    private static let rechazo = #"{"version_contrato": 1, "estado": "error", "error": {"codigo": "motores_integrados", "mensaje": "ese motor no se integró automáticamente"}}"#

    private func sobre(_ texto: String) throws -> RespuestaMotoresIntegrados {
        try JSONDecoder().decode(RespuestaMotoresIntegrados.self, from: Data(texto.utf8))
    }

    private static let porConfirmar = #"{"version_contrato": 1, "estado": "ok", "error": null, "automatica": true, "motores": [{"id": "gen-ejemplo-nuevo", "nombre": "nuevo", "repo": "ejemplo/nuevo", "enlace": "https://github.com/ejemplo/nuevo", "estado": "propuesto", "causa": "esperando tu confirmación", "version": "0.9.0", "licencia": "MIT", "verificacion": "sha256 publicado por GitHub", "sha256": "cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd", "prueba": null, "retirable": true, "confirmacion": {"requerida": true, "huella": "huella-propuesta"}}]}"#

    @Test("Las órdenes son formas cerradas; solo activar lleva stdin y solo retirar invalida el catálogo")
    func ordenes() {
        let casos: [(OrdenBackend, [String])] = [
            (.motoresIntegrados, ["motores-integrados", "--json"]),
            (.motorIntegradoRetirar("gen-a-b"), ["motores-integrados", "retirar", "gen-a-b", "--json"]),
            (.motoresIntegracionActivar, ["motores-integrados", "automatica", "si", "--json"]),
            (.motoresIntegracionDesactivar, ["motores-integrados", "automatica", "no", "--json"]),
        ]
        for (orden, argumentos) in casos {
            #expect(orden.argumentos == argumentos)
            #expect(OrdenBackend(argv: argumentos) == orden)
            #expect(!orden.usaStdinJSON)
        }
        let activar = OrdenBackend.motorIntegradoActivar("gen-a-b")
        #expect(activar.argumentos == ["motores-integrados", "activar", "gen-a-b", "--json-stdin"])
        #expect(OrdenBackend(argv: activar.argumentos) == activar)
        #expect(activar.usaStdinJSON)
        #expect(activar.limiteStdin == 4 * 1024)
        #expect(OrdenBackend(argv: ["motores-integrados", "activar", "gen-a", "--json"]) == nil)
        #expect(OrdenBackend.motorIntegradoRetirar("gen-a").efectoEnInstantanea == .catalogo)
        #expect(OrdenBackend.motoresIntegrados.efectoEnInstantanea == .ninguna)
        #expect(OrdenBackend(argv: ["motores-integrados", "automatica", "quizas", "--json"]) == nil)
        #expect(OrdenBackend(argv: ["motores-integrados", "retirar", "-rf", "--json"]) == nil)
    }

    @Test("La lista dice de dónde salió cada motor y con qué se verificó")
    func procedencia() async throws {
        let almacen = AlmacenMotoresIntegrados(ejecutor: EjecutorTamanoFalso(datos: Self.integrado))
        await almacen.cargar()
        #expect(almacen.fase == .listo)
        #expect(almacen.automatica)
        let motor = try #require(almacen.motores.first)
        #expect(motor.retirable)
        #expect(PanelMotoresIntegrados.procedencia(motor)
            == "ejemplo/motorfalso · MIT · sha256 publicado por GitHub: abababababab…")
        #expect(PanelMotoresIntegrados.estado(motor).texto == "Integrado")
        #expect(PanelMotoresIntegrados.rotuloRetirada(motor) == "Retirar")
    }

    @Test("Cada estado tiene su rótulo y una propuesta se descarta en vez de retirarse")
    func estados() throws {
        var motor = try #require(try sobre(Self.porConfirmar).motores?.first)
        #expect(PanelMotoresIntegrados.estado(motor).texto == "Por confirmar")
        #expect(PanelMotoresIntegrados.rotuloRetirada(motor) == "Descartar")
        #expect(PanelMotoresIntegrados.nota(motor)?.hasPrefix("No está en el catálogo de confianza") == true)
        motor.confirmacion = nil
        #expect(PanelMotoresIntegrados.estado(motor).texto == "Pendiente de prueba")
        #expect(PanelMotoresIntegrados.nota(motor) == "Esperando tu confirmación")
        for (estado, rotulo) in [("cuarentena", "En cuarentena"), ("no_compatible", "No compatible"),
                                 ("algo_nuevo", "algo_nuevo")] {
            let texto = Self.porConfirmar.replacingOccurrences(of: #""propuesto""#, with: "\"\(estado)\"")
            let otro = try #require(try sobre(texto).motores?.first)
            #expect(PanelMotoresIntegrados.estado(otro).texto == rotulo)
            if estado == "cuarentena" {
                var parado = otro
                parado.confirmacion = nil
                #expect(PanelMotoresIntegrados.nota(parado) == "Brida lo paró: esperando tu confirmación")
            }
        }
    }

    @Test("Activar firma la huella propuesta; sin confirmación humana no se envía nada")
    func activar() async throws {
        let ejecutor = EjecutorActivacion(datos: Self.porConfirmar)
        let almacen = AlmacenMotoresIntegrados(ejecutor: ejecutor, firmador: FirmadorFalsoBrida())
        await almacen.cargar()
        let motor = try #require(almacen.motores.first)

        await almacen.activar(motor, confirmacion: nil)
        #expect(ejecutor.ordenes == [.motoresIntegrados])
        #expect(almacen.fallo != nil)

        let humana = ConfirmacionHumana.trasClicExplicito(
            accion: AccionFirmableBrida.motorInstalar.rawValue, huella: "huella-propuesta")
        await almacen.activar(motor, confirmacion: humana)
        #expect(ejecutor.ordenes == [.motoresIntegrados, .motorIntegradoActivar("gen-ejemplo-nuevo")])
        let enviado = try #require(ejecutor.entradas.last ?? nil)
        let objeto = try #require(try JSONSerialization.jsonObject(with: enviado) as? [String: Any])
        #expect(objeto["version_contrato"] as? Int == 1)
        let confirmacion = try #require(objeto["confirmacion"] as? [String: Any])
        #expect(confirmacion["confirmado"] as? Bool == true)
        #expect(confirmacion["huella"] as? String == "huella-propuesta")
        #expect(confirmacion["firma"] is [String: Any])
        #expect(almacen.fallo == nil)
    }

    @Test("Un fallo al leer es error; un fallo de una acción conserva la lista")
    func fallos() throws {
        let almacen = AlmacenMotoresIntegrados(ejecutor: EjecutorTamanoFalso(datos: Self.rechazo))
        almacen.aplicar(try sobre(Self.rechazo))
        guard case .error = almacen.fase else {
            Issue.record("sin lectura previa debe quedar en error")
            return
        }
        almacen.aplicar(try sobre(Self.integrado))
        almacen.aplicar(try sobre(Self.rechazo))
        #expect(almacen.fase == .listo)
        #expect(almacen.motores.count == 1)
        #expect(almacen.fallo != nil)
    }

    @Test("Solo se abre HTTPS con el host exacto de GitHub")
    func enlaceSeguro() {
        #expect(PanelMotoresIntegrados.enlaceSeguro("https://github.com/a/b") != nil)
        #expect(PanelMotoresIntegrados.enlaceSeguro("http://github.com/a/b") == nil)
        #expect(PanelMotoresIntegrados.enlaceSeguro("https://github.com.evil.test/a") == nil)
        #expect(PanelMotoresIntegrados.enlaceSeguro("file:///etc/passwd") == nil)
        #expect(PanelMotoresIntegrados.enlaceSeguro(nil) == nil)
    }

    @Test("Las semillas de captura decodifican y dan estados distintos")
    func semillas() {
        for (modo, motores) in [("aviso", 3), ("vacio", 0)] {
            let almacen = AlmacenMotoresIntegrados(ejecutor: EjecutorTamanoFalso(datos: Self.rechazo))
            SemillaCapturaNovedades.aplicarIntegrados(modo, en: almacen)
            #expect(almacen.fase == .listo)
            #expect(almacen.motores.count == motores)
        }
        let almacen = AlmacenMotoresIntegrados(ejecutor: EjecutorTamanoFalso(datos: Self.rechazo))
        SemillaCapturaNovedades.aplicarIntegrados("error", en: almacen)
        guard case .error = almacen.fase else {
            Issue.record("la semilla de error debe dejar el panel en error")
            return
        }
    }
}

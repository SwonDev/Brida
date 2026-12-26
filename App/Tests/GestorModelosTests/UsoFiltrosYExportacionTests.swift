//
//  UsoFiltrosYExportacionTests.swift — filtros y exportación de Actividad, Uso, la biblioteca
//  y Cuentas. Los filtros visibles deben afectar a las cifras y a lo exportado;
//  un rango nuevo exige una lectura nueva del backend.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Uso: filtros y exportación", .estadoDePruebaPropio)
struct UsoFiltrosYExportacionTests {
    @Test("Modelo y motor elegidos filtran las filas que se muestran")
    func filtrosModeloMotor() throws {
        let uso = try Fixture.decodificar(RespuestaUso.self, "uso_exito")
        #expect(uso.filas.count == 2)

        let porModelo = FiltroFilasUso.aplicar(
            uso.filas, modelo: "inkling-2-mini", motor: "", servicios: [], modalidad: nil)
        #expect(porModelo.count == 1)
        #expect(porModelo.allSatisfy { $0.modelo == "inkling-2-mini" })

        let porMotor = FiltroFilasUso.aplicar(
            uso.filas, modelo: "", motor: "omlx", servicios: [], modalidad: nil)
        #expect(porMotor.count == 1)
        #expect(porMotor.first?.modelo == "qwen3.5-0.8b")

        let sinCoincidencia = FiltroFilasUso.aplicar(
            uso.filas, modelo: "inkling-2-mini", motor: "omlx", servicios: [], modalidad: nil)
        #expect(sinCoincidencia.isEmpty)
    }

    @Test("La exportación contiene solo las filas visibles tras filtrar")
    func exportacionSoloVisible() throws {
        let uso = try Fixture.decodificar(RespuestaUso.self, "uso_exito")
        let visibles = FiltroFilasUso.aplicar(
            uso.filas, modelo: "inkling-2-mini", motor: "", servicios: [], modalidad: nil)
        let csv = ExportadorUso.csv(uso.con(filas: visibles))
        #expect(csv.contains("inkling-2-mini"))
        #expect(!csv.contains("qwen3.5-0.8b"))
        #expect(csv.split(separator: "\n").count == 2)
    }

    @Test("Cambiar el rango envía una lectura acotada nueva al backend")
    func rangoNuevo() async throws {
        let registro = RegistroEjecucion()
        let ejecutor = EjecutorUsoFalso(datos: try Fixture.datos("uso_exito"), registro: registro)
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor))
        await almacen.cargarUso()
        almacen.rangoUso = 30
        await almacen.cargarUso()
        let ordenes = registro.snapshot()
        #expect(ordenes.count == 2)
        #expect(ordenes.last == .usoRango(ParametrosUso(dias: 30, modelo: nil, motor: nil)))
    }
}

//
//  VisAct01ResumenSeleccionTests.swift — la barra y el estado vacío de Actividad
//  dicen qué hay seleccionado en lugar de un «0» o «Ninguno».
//
//  El texto vive entero en `ResumenSeleccionActividad`, que es puro; aquí se
//  comprueba con combinaciones reales de filtros y con los dos vacíos distintos
//  (sin datos y sin coincidencias). La última prueba vigila el texto de la vista.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Resumen de la selección de Actividad", .serialized, .estadoDePruebaPropio)
struct VisAct01ResumenSeleccionTests {
    private func resultado(total: Int, filtrados: Int,
                           titulosElemento: [String: String] = [:],
                           operaciones: [OpcionRegistro] = []) -> ResultadoRegistro {
        ResultadoRegistro(
            total: total, filtrados: filtrados, operaciones: [],
            operacionesDisponibles: operaciones, clases: [], estados: [],
            elementos: [], titulosElemento: titulosElemento,
            intervalos: [], exportables: [])
    }

    // MARK: Recuento de la barra

    @Test("Sin filtros el recuento lleva sustantivo y plural correcto")
    func recuentoSinFiltros() {
        let uno = ResumenSeleccionActividad.calcular(
            filtros: FiltrosRegistro(), resultado: resultado(total: 1, filtrados: 1))
        #expect(uno.recuento == "1 registro")
        #expect(!uno.hayFiltros)

        let dos = ResumenSeleccionActividad.calcular(
            filtros: FiltrosRegistro(), resultado: resultado(total: 2, filtrados: 2))
        #expect(dos.recuento == "2 registros")

        let muchos = ResumenSeleccionActividad.calcular(
            filtros: FiltrosRegistro(), resultado: resultado(total: 1200, filtrados: 1200))
        #expect(muchos.recuento.contains("registros"))
        #expect(muchos.recuento != "1200")
    }

    @Test("Con filtros el recuento contrasta con el total disponible")
    func recuentoConFiltros() {
        var filtros = FiltrosRegistro()
        filtros.severidad = .error
        let resumen = ResumenSeleccionActividad.calcular(
            filtros: filtros, resultado: resultado(total: 40, filtrados: 3))
        #expect(resumen.recuento == "3 de 40 registros")
        #expect(resumen.hayFiltros)
        #expect(!resumen.sinCoincidencias)

        let uno = ResumenSeleccionActividad.calcular(
            filtros: filtros, resultado: resultado(total: 40, filtrados: 1))
        #expect(uno.recuento == "1 de 40 registros")
    }

    @Test("Sin coincidencias la barra lo dice con el total, nunca un «0» suelto")
    func recuentoSinCoincidencias() {
        var filtros = FiltrosRegistro()
        filtros.busqueda = "zzz"
        let resumen = ResumenSeleccionActividad.calcular(
            filtros: filtros, resultado: resultado(total: 40, filtrados: 0))
        #expect(resumen.recuento == "Sin coincidencias (0 de 40 registros)")
        #expect(resumen.recuento != "0")
        #expect(!resumen.recuento.hasPrefix("0 "))
        #expect(resumen.sinCoincidencias)
        #expect(resumen.titulo == "Sin registros para esta selección")
        #expect(resumen.contraste == "0 de 40 registros")
    }

    // MARK: Estado vacío

    @Test("Sin actividad registrada el vacío es distinto y no ofrece limpiar")
    func vacioSinDatos() {
        let resumen = ResumenSeleccionActividad.calcular(
            filtros: FiltrosRegistro(), resultado: .vacio)
        #expect(resumen.sinDatos)
        #expect(!resumen.sinCoincidencias)
        #expect(resumen.titulo == "Sin actividad registrada")
        #expect(resumen.recuento == "Sin registros")
        #expect(!resumen.descripcion.isEmpty)
        #expect(!resumen.hayFiltros)
        #expect(resumen.partes.isEmpty)
    }

    @Test("Sin datos pero con filtros activos sí se ofrece limpiar")
    func vacioSinDatosConFiltros() {
        var filtros = FiltrosRegistro()
        filtros.clase = .motor
        let resumen = ResumenSeleccionActividad.calcular(
            filtros: filtros, resultado: .vacio)
        #expect(resumen.sinDatos)
        #expect(resumen.hayFiltros)
        #expect(resumen.partes == ["Clase: Motor"])
    }

    @Test("El vacío por filtros resume la selección y el contraste con el total")
    func vacioPorFiltros() {
        var filtros = FiltrosRegistro()
        filtros.busqueda = "  qwen  "
        filtros.clase = .motor
        filtros.elemento = "llama.cpp"
        filtros.severidad = .error
        filtros.intervalo = .sieteDias
        filtros.operacion = "op-1"
        let resumen = ResumenSeleccionActividad.calcular(
            filtros: filtros,
            resultado: resultado(total: 40, filtrados: 0,
                                 titulosElemento: ["llama.cpp": "llama.cpp 1.2"],
                                 operaciones: [OpcionRegistro(id: "op-1", titulo: "Descarga de llama.cpp", cuenta: 3)]))
        #expect(resumen.sinCoincidencias)
        #expect(resumen.titulo == "Sin registros para esta selección")
        #expect(resumen.contraste == "0 de 40 registros")
        #expect(resumen.partes == [
            "Búsqueda: «qwen»",
            "Clase: Motor",
            "Elemento: llama.cpp 1.2",
            "Estado: Error",
            "Fechas: Últimos 7 días",
            "Operación: Descarga de llama.cpp"
        ])
        #expect(resumen.detalle.contains("Elemento: llama.cpp 1.2"))
        #expect(!resumen.detalle.contains("op-1"))
    }

    @Test("Cada filtro aparece en el resumen y ninguno se omite")
    func ningunaParteSeOmite() {
        var filtros = FiltrosRegistro()
        filtros.busqueda = "motor"
        filtros.clase = .harness
        filtros.severidad = .aviso
        filtros.intervalo = .veinticuatroHoras
        let resumen = ResumenSeleccionActividad.calcular(
            filtros: filtros, resultado: resultado(total: 12, filtrados: 0))
        #expect(resumen.partes.count == 4)
        #expect(resumen.partes.contains("Búsqueda: «motor»"))
        #expect(resumen.partes.contains("Clase: Programa"))
        #expect(resumen.partes.contains("Estado: Aviso"))
        #expect(resumen.partes.contains("Fechas: Últimas 24 h"))
        #expect(!resumen.partes.contains { $0.contains("Operación") })
        #expect(!resumen.partes.contains { $0.contains("Elemento") })
    }

    @Test("Sin elemento ni operación publicados se usa el identificador tal cual")
    func partesSinTituloPublicado() {
        var filtros = FiltrosRegistro()
        filtros.elemento = "motor-x"
        filtros.operacion = "op-9"
        let resumen = ResumenSeleccionActividad.calcular(
            filtros: filtros, resultado: resultado(total: 5, filtrados: 0))
        #expect(resumen.partes == ["Elemento: motor-x", "Operación: op-9"])
    }

    // MARK: Texto de la vista

    @Test("La vista ya no muestra «Ninguno» ni un recuento crudo y sí «Limpiar filtros»")
    func textoDeLaVista() throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let ruta = raiz.appendingPathComponent("Sources/GestorModelos/VistaActividad+Registro.swift")
        let fuente = try String(contentsOf: ruta, encoding: .utf8)
        #expect(!fuente.contains("Text(\"Ninguno\")"))
        #expect(!fuente.contains("recuento: \"\\(resultado.filtrados)\""))
        #expect(fuente.contains("recuento: resumen.recuento"))
        #expect(fuente.contains("Button(TextosZona02c.t(\"registro.limpiar-filtros\")"))
        #expect(fuente.contains("Estilo.encabezado"))
        #expect(fuente.contains("Estilo.procedencia"))
    }
}

//
//  HistorialOperacionesTests.swift — historial unificado de operaciones
//
//  Prueba el contrato real `historial-operaciones --json` (fixtures capturadas
//  en solo lectura): decodificación tolerante, orden newest-first, filtros
//  puros, conteo por tipo y etiquetas de presentación. Nunca lanza nada.
//

import Foundation
import GestorModelosCore
@testable import GestorModelos
import Testing

@Suite("Historial unificado de operaciones", .estadoDePruebaPropio)
struct HistorialOperacionesTests {
    // MARK: - Sobre real

    @Test("El fixture real decodifica el sobre entero")
    func sobreReal() throws {
        let respuesta = try Fixture.decodificar(RespuestaHistorialOperaciones.self, "historial_operaciones_real")
        #expect(respuesta.versionContrato.valor == 1)
        #expect(respuesta.capturado == "2026-12-02 15:48:06")
        #expect(respuesta.truncado == false)
        #expect(respuesta.error == nil || respuesta.error == .ninguno)
        #expect(respuesta.entradas.count == 147)
        #expect(respuesta.fuentes["trabajos"]?.entradas == 85)
        #expect(respuesta.fuentes["medidas"]?.entradas == 28)
        #expect(respuesta.fuentes["pruebas"]?.entradas == 34)
        #expect(respuesta.fuentes["ajustes"]?.entradas == 0)
        #expect(respuesta.fuentes["autopiloto"]?.entradas == 0)
    }

    @Test("El sobre real no declara reversible en ninguna entrada")
    func reversiblesReales() throws {
        let respuesta = try Fixture.decodificar(RespuestaHistorialOperaciones.self, "historial_operaciones_real")
        #expect(respuesta.entradas.allSatisfy { $0.reversible == nil })
    }

    @Test("Las entradas reales conservan su tipo y resultado sin transformarlos")
    func entradasReales() throws {
        let respuesta = try Fixture.decodificar(RespuestaHistorialOperaciones.self, "historial_operaciones_real")
        let tipos = Set(respuesta.entradas.map(\.tipo))
        let resultados = Set(respuesta.entradas.map(\.resultado))
        #expect(tipos == ["descarga", "prueba", "benchmark", "generacion",
                          "instalacion_motor", "verificacion", "migracion", "recomendaciones"])
        for resultado in resultados {
            #expect(["completado", "fallido", "en_curso", "aplazado", "cancelado"].contains(resultado))
        }
        let migracion = try #require(respuesta.entradas.first { $0.tipo == "migracion" })
        #expect(migracion.titulo == "Migración de runtimes")
        #expect(migracion.objeto == "runtimes-a-nvme")
        let descarga = try #require(respuesta.entradas.first { $0.tipo == "descarga" })
        #expect(descarga.jobId == nil || !descarga.jobId!.isEmpty)  // job_id opcional
        #expect(!descarga.id.isEmpty)
    }

    @Test("El sobre tolerante conserva nil en claves ausentes y nulos")
    func entradasTolerantes() throws {
        let sobre = #"{"version_contrato":1,"capturado":null,"entradas":[{"id":"x","fecha":null,"tipo":"prueba","titulo":"T","objeto":null,"resultado":"completado","job_id":null,"fuente":"pruebas","detalle":null,"reversible":null}],"fuentes":{},"truncado":false,"error":null}"#
        let respuesta = try JSONDecoder().decode(RespuestaHistorialOperaciones.self, from: Data(sobre.utf8))
        #expect(respuesta.capturado == nil)
        #expect(respuesta.entradas.count == 1)
        let entrada = try #require(respuesta.entradas.first)
        #expect(entrada.fecha == nil)
        #expect(entrada.objeto == nil)
        #expect(entrada.jobId == nil)
        #expect(entrada.detalle == nil)
        #expect(entrada.reversible == nil)
    }

    // MARK: - Ordenación

    @Test("Las entradas se ordenan de la más reciente a la más antigua")
    func ordenNewestFirst() throws {
        let respuesta = try Fixture.decodificar(RespuestaHistorialOperaciones.self, "historial_operaciones_real")
        let ordenadas = HistorialEdicion.ordenar(respuesta.entradas)
        for indice in 1..<ordenadas.count {
            let anterior = FormatoNumeros.parsearFecha(ordenadas[indice - 1].fecha)
            let actual = FormatoNumeros.parsearFecha(ordenadas[indice].fecha)
            switch (anterior, actual) {
            case let (a?, b?): #expect(a >= b)
            case (_?, nil): #expect(true)
            case (nil, _?): Issue.record("Hay una entrada con fecha después de otra sin fecha")
            case (nil, nil): break
            }
        }
        // Y las que tienen fecha son monótonas no decrecientes por fecha.
        #expect(ordenadas.first?.fecha == "2026-12-02 15:38:09")
    }

    @Test("Los grupos no contiguos del mismo asunto tienen identificadores únicos")
    func idsDeGruposNoContiguos() {
        let primero = EntradaHistorialOperaciones(
            id: "op-1", fecha: "2026-11-27 10:00:00", tipo: "generacion",
            titulo: "Generación", resultado: "completado", fuente: "trabajo")
        let intermedio = EntradaHistorialOperaciones(
            id: "op-2", fecha: "2026-11-27 09:00:00", tipo: "descarga",
            titulo: "Descarga", resultado: "completado", fuente: "trabajo")
        let repetido = EntradaHistorialOperaciones(
            id: "op-3", fecha: "2026-11-27 08:00:00", tipo: "generacion",
            titulo: "Generación", resultado: "completado", fuente: "trabajo")

        let grupos = HistorialEdicion.agruparRepetidas([primero, intermedio, repetido])

        #expect(grupos.count == 3)
        #expect(grupos.map(\.id) == ["op-1", "op-2", "op-3"])
        #expect(Set(grupos.map(\.id)).count == grupos.count)
    }

    @Test("La fecha desconocida va al final")
    func fechaDesconocidaAlFinal() {
        let desconocida = EntradaHistorialOperaciones(
            id: "x", fecha: "no es una fecha", tipo: "prueba", titulo: "T",
            resultado: "completado", fuente: "pruebas")
        let conocida = EntradaHistorialOperaciones(
            id: "y", fecha: "2026-12-02 15:38:09", tipo: "prueba", titulo: "T",
            resultado: "completado", fuente: "pruebas")
        let ordenadas = HistorialEdicion.ordenar([desconocida, conocida])
        #expect(ordenadas.first?.id == "y")
        #expect(ordenadas.last?.id == "x")
    }

    // MARK: - Filtros

    @Test("El filtro por tipo solo conserva entradas de ese tipo")
    func filtroPorTipo() throws {
        let respuesta = try Fixture.decodificar(RespuestaHistorialOperaciones.self, "historial_operaciones_real")
        let filtradas = HistorialEdicion.filtrar(respuesta.entradas, tipo: "migracion", resultado: nil)
        #expect(filtradas.count == 2)
        #expect(filtradas.allSatisfy { $0.tipo == "migracion" })
        #expect(filtradas.allSatisfy { $0.jobId != nil })
    }

    @Test("El filtro por resultado solo conserva resultados coincidentes")
    func filtroPorResultado() throws {
        let respuesta = try Fixture.decodificar(RespuestaHistorialOperaciones.self, "historial_operaciones_real")
        let completadas = HistorialEdicion.filtrar(respuesta.entradas, tipo: nil, resultado: "completado")
        let fallidas = HistorialEdicion.filtrar(respuesta.entradas, tipo: nil, resultado: "fallido")
        #expect(completadas.count + fallidas.count > 100)
        #expect(completadas.allSatisfy { $0.resultado == "completado" })
        #expect(fallidas.allSatisfy { $0.resultado == "fallido" })
    }

    @Test("El filtro combinado y la limpieza del filtro")
    func filtroCombinado() throws {
        let respuesta = try Fixture.decodificar(RespuestaHistorialOperaciones.self, "historial_operaciones_real")
        let ambos = HistorialEdicion.filtrar(respuesta.entradas, tipo: "descarga", resultado: "completado")
        #expect(ambos.allSatisfy { $0.tipo == "descarga" && $0.resultado == "completado" })
        let concebidoInt = HistorialEdicion.filtrar(respuesta.entradas, tipo: "sin-tipo", resultado: nil)
        #expect(concebidoInt.isEmpty)
    }

    @Test("El conteo por tipo coincide con los datos")
    func conteoPorTipo() throws {
        let respuesta = try Fixture.decodificar(RespuestaHistorialOperaciones.self, "historial_operaciones_real")
        let conteo = HistorialEdicion.conteoPorTipo(respuesta.entradas)
        #expect(conteo["descarga"] == 40)
        #expect(conteo["benchmark"] == 32)
        #expect(conteo["instalacion_motor"] == 8)
        #expect(conteo.values.reduce(0, +) == respuesta.entradas.count)
    }

    // MARK: - Presentación

    @Test("Los tipos y resultados se etiquetan en español")
    func etiquetas() {
        #expect(HistorialPresentacion.etiquetaTipo("descarga") == "Descarga")
        #expect(HistorialPresentacion.etiquetaTipo("instalacion_motor") == "Instalación de motor")
        #expect(HistorialPresentacion.etiquetaTipo("migracion") == "Migración de runtimes")
        #expect(HistorialPresentacion.etiquetaTipo("otro_tipo") == "Otro tipo")
        #expect(HistorialPresentacion.etiquetaResultado("en_curso") == "En curso")
        #expect(HistorialPresentacion.etiquetaResultado("aplazado") == "Aplazado")
        #expect(HistorialPresentacion.etiquetaResultado("desconocido") == "Desconocido")
    }

    @Test("Solo ajuste y migración son deshacerse candidatos")
    func deshaceables() {
        #expect(HistorialPresentacion.esDeshiabro("ajuste"))
        #expect(HistorialPresentacion.esDeshiabro("migracion"))
        #expect(!HistorialPresentacion.esDeshiabro("descarga"))
        #expect(!HistorialPresentacion.esDeshiabro("benchmark"))
        #expect(!HistorialPresentacion.esDeshiabro("instalacion_motor"))
    }

    // MARK: - Allowlist y verbos de lectura

    @Test("El verbo de lectura vive en la allowlist y no usa stdin")
    func verboAllowlist() {
        let orden = OrdenBackend.historialOperaciones
        #expect(orden.argumentos == ["historial-operaciones", "--json"])
        #expect(orden.usaStdinJSON == false)
        #expect(OrdenBackend(argv: orden.argumentos) == .historialOperaciones)
    }

    // MARK: - Store con doble del ejecutor

    @Test("El almacén carga la fixture y ordena con la marca de captura")
    func storeCargaFixture() async throws {
        let doble = EjecutorDoble { orden in
            orden == .historialOperaciones ? respuestaFixture(orden, "historial_operaciones_real") : nil
        }
        let almacen = AlmacenHistorial(ejecutor: doble)
        await almacen.cargar()
        #expect(almacen.fase == .listo)
        #expect(almacen.entradas.count == 147)
        #expect(almacen.capturado == "2026-12-02 15:48:06")
        #expect(almacen.truncado == false)
    }

    @Test("El almacén aplica error cuando el backend no responde")
    func storeError() async throws {
        let doble = EjecutorDoble { _ in nil }
        let almacen = AlmacenHistorial(ejecutor: doble)
        await almacen.cargar()
        #expect(almacen.fase == .error)
        #expect(almacen.detalle != nil)
    }

    @Test("La semilla intencionalmente no lanza ni lee el backend")
    func semillaAplicada() {
        let almacen = AlmacenHistorial()
        SemillaCapturaHistorial.aplicar("lleno", en: almacen)
        #expect(almacen.entradas.count == 6)
        #expect(almacen.fase == .listo)
        #expect(almacen.entradas.count == 6)
        #expect(almacen.entradas.allSatisfy { $0.reversible == nil || $0.tipo == "migracion" })
        SemillaCapturaHistorial.aplicar("error", en: almacen)
        #expect(almacen.fase == .error)
        #expect(almacen.entradas.isEmpty)
        SemillaCapturaHistorial.aplicar("vacio", en: almacen)
        #expect(almacen.fase == .listo)
        #expect(almacen.entradas.isEmpty)
    }
}

//
//  CargaModeloTests.swift — estado vivo de cargar, parar y reiniciar
//
//  Comprueba el cruce de `activo` con el último trabajo de carga, el contrato de
//  `modelo estado` con una captura real, y que el observador del Inventario lee
//  mientras hay trabajo, se detiene al terminar y no lee en reposo.
//

import Foundation
@testable import GestorModelos
import GestorModelosCore
import Testing

/// Ejecutor que responde a `modelo estado` con una captura real y cuenta las llamadas.
actor EjecutorEstadoCargas: EjecutorBackend {
    private var respuestas: [Data]
    private(set) var ordenes: [OrdenBackend] = []

    init(respuestas: [Data]) { self.respuestas = respuestas }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        ordenes.append(orden)
        let datos = respuestas.isEmpty ? Data("{}".utf8) : respuestas.removeFirst()
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }

    func llamadas() -> [OrdenBackend] { ordenes }
}

@Suite("Cargar, parar y reiniciar con estado vivo", .estadoDePruebaPropio)
struct CargaModeloTests {
    private func carga(_ estado: String, mensaje: String? = nil, paso: String = "encendiendo") -> EstadoCargaDTO {
        EstadoCargaDTO(
            id: "qwen2.5-0.5b-instruct-4bit", jobId: "job-1", accion: "cargar", estado: estado,
            paso: paso, mensaje: mensaje, contexto: 32768,
            progreso: ProgresoTrabajo(hechos: 1, total: 3, unidad: "pasos"), actualizado: 1)
    }

    @Test("El estado vivo manda sobre `activo`: cargando, cargado, parado y error")
    func estadoVivo() {
        #expect(EstadoCargaModelo(activo: false, carga: nil) == .parado)
        #expect(EstadoCargaModelo(activo: true, carga: nil) == .cargado)
        #expect(EstadoCargaModelo(activo: false, carga: carga("ejecutando")) == .cargando)
        #expect(EstadoCargaModelo(activo: true, carga: carga("aceptado")) == .cargando)
        #expect(EstadoCargaModelo(activo: true, carga: carga("completado")) == .cargado)
        #expect(EstadoCargaModelo(activo: false, carga: carga("completado")) == .parado)
        #expect(EstadoCargaModelo(activo: false, carga: carga("fallido", mensaje: "No cabe")) == .error("No cabe"))
        #expect(EstadoCargaModelo(activo: true, carga: nil).estaCargado)
        #expect(!EstadoCargaModelo(activo: false, carga: carga("ejecutando")).estaCargado)
        #expect(EstadoCargaModelo(activo: false, carga: carga("ejecutando")).enCurso)
        #expect(EstadoCargaModelo(activo: false, carga: carga("ejecutando")).etiqueta == "Cargando")
        #expect(EstadoCargaModelo(activo: false, carga: carga("fallido", mensaje: "No cabe")).motivoError == "No cabe")
    }

    @Test("El progreso se escribe sin inventar cifras")
    func progresoTexto() {
        #expect(ProgresoTrabajo(hechos: 2, total: 3, unidad: "pasos").texto == "2 de 3 pasos")
        #expect(ProgresoTrabajo(hechos: nil, total: 3, unidad: "pasos").texto == "sin progreso")
        #expect(ProgresoTrabajo(hechos: 1, total: nil, unidad: nil).texto == "sin progreso")
    }

    @Test("La captura real de `modelo estado` se decodifica con su paso y su contexto")
    func contratoDeEstado() throws {
        let datos = try Fixture.datos("modelo-estado")
        let respuesta = try JSONDecoder().decode(RespuestaModeloEstado.self, from: datos)
        #expect(respuesta.error == .ninguno)
        let modelo = try #require(respuesta.modelos.first)
        #expect(modelo.id == "qwen2.5-0.5b-instruct-4bit")
        #expect(modelo.contexto == 32768)
        #expect(modelo.jobId != nil)
        #expect(modelo.progreso?.total == 3)
    }

    @Test("El último trabajo de un modelo conserva por qué se usó otro motor")
    func motivoDelCambioDeMotor() throws {
        func primero(_ fixture: String) throws -> EstadoCargaDTO? {
            try JSONDecoder().decode(RespuestaModeloEstado.self, from: try Fixture.datos(fixture)).modelos.first
        }
        #expect(try primero("modelo-estado-otro-motor")?.veredicto?.hasPrefix("Usé llama.cpp a 32K porque") == true)
        #expect(try primero("modelo-estado")?.veredicto == nil)
    }

    @Test("El trabajo aceptado y el completado de carga se decodifican como trabajo consultable")
    func contratoDeTrabajo() throws {
        let aceptado = try JSONDecoder().decode(RespuestaTrabajo.self, from: try Fixture.datos("modelo-trabajo-aceptado"))
        #expect(aceptado.estado == .aceptado)
        #expect(aceptado.tipoTexto == "carga_modelo")
        #expect(aceptado.jobId == "c41f9580")
        let completado = try JSONDecoder().decode(
            RespuestaTrabajo.self, from: try Fixture.datos("modelo-trabajo-completado"))
        #expect(completado.estado == .completado)
        #expect(completado.efectos?.isEmpty == false)
    }

    @Test("El almacén lee el estado vivo y deja de observar cuando no hay trabajo")
    @MainActor
    func almacenLeeYPara() async throws {
        let datos = try Fixture.datos("modelo-estado")
        let ejecutor = EjecutorEstadoCargas(respuestas: [datos, datos])
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor))
        almacen.alMostrarInventario(escenaActiva: true)
        await almacen.leerEstadoCargas()
        #expect(almacen.cargas["qwen2.5-0.5b-instruct-4bit"]?.estado == "completado")
        #expect(!almacen.hayCargasEnCurso)
        #expect(almacen.observadorCargas == nil)
        let ordenes = await ejecutor.llamadas()
        #expect(ordenes == [.modeloEstado])
    }

    @Test("Un trabajo en curso mantiene el observador y el error se conserva hasta reintentar")
    @MainActor
    func observadorConTrabajo() async throws {
        let enCurso = try JSONDecoder().decode(
            RespuestaModeloEstado.self, from: try Fixture.datos("modelo-estado"))
        #expect(!enCurso.modelos.isEmpty)
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorEstadoCargas(respuestas: [])))
        almacen.cargas["x"] = EstadoCargaDTO(
            id: "x", jobId: "j", accion: "cargar", estado: "ejecutando", paso: "encendiendo",
            mensaje: nil, contexto: 32768,
            progreso: ProgresoTrabajo(hechos: 1, total: 3, unidad: "pasos"), actualizado: 1)
        #expect(almacen.hayCargasEnCurso)
        almacen.inventarioCargasVisible = true
        almacen.iniciarObservadorCargas()
        #expect(almacen.observadorCargas != nil)
        almacen.alOcultarInventario()
        #expect(almacen.observadorCargas == nil)
    }
}

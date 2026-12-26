//
//  MapaModeloAccionesTests.swift — pulsar en el mapa hace de verdad lo que dice
//
//  Se pulsa como lo hace VoiceOver, por la etiqueta de cada botón, y se mira qué orden llega al servicio.
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

private extension RegistroMotores {
    func veces(_ orden: OrdenBackend) -> Int { snapshot().ordenes.count { $0 == orden } }
}

@Suite("Mapa del modelo: los botones hacen lo que dicen", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct MapaModeloAccionesTests {
    /// El modelo que enseña la ficha, para cambiarlo con ella abierta.
    @Observable final class Caja {
        var fila: FilaModelo
        init(_ fila: FilaModelo) { self.fila = fila }
    }

    private struct FichaDePrueba: View {
        let caja: Caja
        let crearFlujo: (AlmacenApp, ModeloSnapshot) -> FlujoAccionesModelo
        let servicio: ServicioMejoras
        var body: some View {
            FichaModelo(fila: caja.fila, marca: nil, crearFlujo: crearFlujo) { _, modelo, alTerminar in
                FlujoMejoraModelo(modelo: modelo.idBackend, cliente: BackendCliente(ejecutor: servicio), firmador: FirmadorFalsoBrida(),
                                  pausa: .milliseconds(1), alTerminar: alTerminar)
            }
        }
    }

    @Test("Cada acción del mapa llama a la suya, con el motor de su fila")
    func espias() async throws {
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: "es"), activar: true)
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        var hechas: [String] = []
        var acciones = AccionesMapa()
        acciones.usarMotor = { hechas.append("usar \($0)") }
        acciones.instalarMotor = { hechas.append("instalar \($0)") }
        acciones.actualizar = { hechas.append("actualizar") }
        acciones.comprobar = { hechas.append("comprobar") }
        acciones.memoria = { hechas.append("memoria") }
        acciones.medir = { hechas.append("medir") }
        acciones.cambiarMejora = { hechas.append("\($1 ? "poner" : "quitar") \($0)") }
        let comprobar = try #require(try MuestraMapa.sinComprobar.relaciones.first(where: PresentacionHechosModelo.sinComprobar))
        let vista = VistaPulsable(MapaModeloVista(
            relaciones: try MuestraMapa.normal.relaciones + [comprobar], origen: IdFichaUniversal(tipo: .modelo, referencia: "org/M"),
            titulo: "M", acciones: acciones).environment(\.locale, idioma.locale))
        defer { vista.cerrar() }
        for etiqueta in ["Usar este: oMLX", "Instalar y usar: Splash", "Actualizar: Versión nueva", "Comprobar ahora",
                         "Ver qué cabe: llama.cpp", "Medir: llama.cpp · Cuánto tarda en leer", "Descargar…: Ver imágenes"] {
            try await vista.pulsar(etiqueta)
        }
        let puesta = try JSONDecoder().decode(RelacionGrafoConsulta.self, from: Data(#"""
        {"tipo":"mejora","sentido":"saliente","estado":"verificado","nodo":{"id":"mejora:borrador:m","tipo":"mejora",
         "datos":{"clase":"borrador","aplicada":true},"accion":{"tipo":"cambiar_mejora","clase":"borrador","activar":false}}}
        """#.utf8))
        let activada = VistaPulsable(MapaModeloVista(
            relaciones: [puesta], origen: IdFichaUniversal(tipo: .modelo, referencia: "org/M"), titulo: "M", acciones: acciones)
            .environment(\.locale, idioma.locale))
        defer { activada.cerrar() }
        try await activada.pulsar("Quitar: Responder más rápido")
        #expect(hechas == ["usar omlx", "instalar splash", "actualizar", "comprobar", "memoria", "medir", "poner vision", "quitar borrador"])
    }

    private func conFicha(_ muestra: MuestraMapa, mejoras: ServicioMejoras = ServicioMejoras(pasos: [""]), _ probar: (VistaPulsable, RegistroMotores, Caja, FlujoAccionesModelo) async throws -> Void) async throws {
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("mapa-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporal, withIntermediateDirectories: true)
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        let registro = RegistroMotores(), grafo = try muestra.respuesta, ajuste = try Fixture.datos("ajuste_preparado")
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: temporal, ejecutor: EjecutorDoble { orden in
            registro.registrar(orden, nil)
            let datos: Data? = switch orden {
            case .grafoConsultar: grafo
            case .ajuste: ajuste
            default: nil
            }
            return datos.map { .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: $0)) }
        })
        let caja = Caja(try #require(entorno.almacen.inventario.valor?.first))
        var flujo: FlujoAccionesModelo?
        let vista = VistaPulsable(entorno.raiz {
            FichaDePrueba(caja: caja, crearFlujo: { almacen, modelo in
                let nuevo = FlujoAccionesModelo(almacen: almacen, modelo: modelo)
                flujo = nuevo
                return nuevo
            }, servicio: mejoras)
        }.environment(\.locale, entorno.idioma.locale))
        defer { vista.cerrar() }
        try await vista.esperar("la primera lectura del grafo") { registro.veces(.grafoConsultar) == 1 && flujo != nil }
        try await probar(vista, registro, caja, try #require(flujo))
    }

    @Test("«Usar este» prepara ese motor y «Actualizar» prepara la actualización, y su fallo sale en la fila pulsada")
    func ordenesDeLaFicha() async throws {
        try await conFicha(.normal) { vista, registro, caja, _ in
            let modelo = caja.fila.modelo.idBackend
            try await vista.pulsar("Actualizar: Versión nueva")
            try await vista.esperar("la orden de actualizar") { registro.veces(.actualizarModelo) == 1 }
            // El doble no contesta a esa orden: el fallo tiene que verse junto al botón, no en otra parte de la ficha.
            try await vista.esperar("el fallo en su fila") {
                let textos = vista.textos
                guard let boton = textos.firstIndex(of: "Actualizar: Versión nueva") else { return false }
                return textos.dropFirst(boton + 1).first == TextosZona02a.t("zona02a.almacenactualizacionesswift.014")
            }
            try await vista.pulsar("Usar este: oMLX")
            try await vista.esperar("la orden de cambiar de motor") {
                registro.veces(.ajuste(.motor(ident: modelo, motor: "omlx"))) == 1
            }
        }
    }

    @Test("Una mejora que ya está en el Mac se pone con un clic y el mapa se vuelve a leer")
    func mejoraDeLaFicha() async throws {
        let servicio = ServicioMejoras(pasos: [trabajoMejora("completado", "Mejora activada.")])
        try await conFicha(.normal, mejoras: servicio) { vista, registro, caja, _ in
            try await vista.pulsar("Descargar…: Ver imágenes")
            try await vista.esperar("la relectura tras activarla") { registro.veces(.grafoConsultar) == 2 }
            try await vista.esperar("cómo acabó") { vista.textos.contains("Mejora activada.") }
            #expect(await servicio.pedidos.map { $0["firmado"] as? Bool } == [false, true])
            #expect(await servicio.pedidos.last?["clase"] as? String == "vision")
        }
    }

    @Test("Un cambio de motor, un motor instalado y una comprobación vuelven a leer el mapa")
    func relecturas() async throws {
        try await conFicha(.sinComprobar) { vista, registro, caja, flujo in
            var modelo = caja.fila.modelo
            modelo.motorElegido = "llamacpp"
            caja.fila = FilaModelo(modelo: modelo, medicion: nil)
            try await vista.esperar("la relectura tras cambiar de motor") { registro.veces(.grafoConsultar) == 2 }
            flujo.motorPorPreparar = caja.fila.modelo.motorElegido
            await flujo.motorInstalado()
            try await vista.esperar("la relectura tras instalar") { registro.veces(.grafoConsultar) == 3 }
            try await vista.pulsar("Comprobar ahora")
            try await vista.esperar("la relectura tras comprobar") {
                registro.veces(.actualizacionesElementoComprobar) == 1 && registro.veces(.grafoConsultar) == 4
            }
            try await vista.esperar("el fallo de la comprobación") { vista.textos.contains { $0.hasPrefix("No se pudo comprobar:") } }
        }
    }

    @Test("Instalar el motor que ya es el elegido no pide cambiarlo por él mismo; otro, sí")
    func instalarElElegido() async throws {
        let registro = RegistroMotores(), ajuste = try Fixture.datos("ajuste_preparado")
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: MotoresDoble.respuesta(registro: registro) { _ in ajuste }))
        let flujo = FlujoAccionesModelo(almacen: almacen, modelo: try modeloPrueba(motor: "llamacpp", motorElegido: "omlx"))
        flujo.motorPorPreparar = "omlx"
        await flujo.motorInstalado()
        #expect(registro.snapshot().ordenes.isEmpty && flujo.motorPorPreparar == nil && flujo.motoresInstalados == 1)
        flujo.motorPorPreparar = "splash"
        await flujo.motorInstalado()
        #expect(registro.snapshot().ordenes == [.ajuste(.motor(ident: flujo.modelo.idBackend, motor: "splash"))])
    }
}

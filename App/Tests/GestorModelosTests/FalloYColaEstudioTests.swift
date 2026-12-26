//
//  FalloYColaEstudioTests.swift — lo que no sale se cuenta donde se mira, con su causa, y se puede volver a pedir
//

import AppKit
import Foundation
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Una creación que no sale", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct FalloYColaEstudioTests {
    /// Contesta al inventario y rechaza lo demás con `causa`.
    private func almacen(_ causa: String, en raiz: URL) throws -> AlmacenEstudio {
        let recursos = try Fixture.datos("estudio_recursos_reales")
        let cliente = BackendCliente(ejecutor: EjecutorRetenido(retener: { _ in false }) { orden in
            if case .generarRecursos = orden { return recursos }
            throw ErrorBackend.fallo(codigo: "x", mensaje: causa)
        })
        let a = AlmacenEstudio.propio(en: raiz, cliente: cliente)
        a.cargarColaEstudio()
        a.recursos = try EscenaAcabado.reales()
        a.carga = .listo
        a.sembrandoCapturaComponentes = true
        a.respuestaComponentes = try Fixture.decodificar(RespuestaComponentes.self, "componentes_completo_real")
        a.elegirModelo(try #require(a.modelos.first { $0.id.contains("krea2_turbo") }).id)
        a.prompt = "Un faro al atardecer"
        return a
    }

    private func carpeta() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("fallo-\(UUID().uuidString)") }

    @Test("El lienzo dice por qué, conserva lo escrito y volver a pedirla no deja dos cuentas")
    func causaYReintento() async throws {
        let raiz = carpeta()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let a = try almacen("No queda memoria para este modelo.", en: raiz)
        await a.generar()
        let fallo = try #require(a.fallo(en: .imagen), "bloqueo: \(a.motivoBloqueo ?? "ninguno"), cola: \(a.colaEstudio.elementos.map(\.estado))")
        #expect(fallo.causa == "No queda memoria para este modelo.")
        #expect(a.fallo(en: .video) == nil, "el fallo es de su modalidad")
        #expect(a.prompt == "Un faro al atardecer")
        #expect(a.colaEstudio.elementos.map(\.estado) == [.fallido])
        #expect(a.colaEstudio.elementos.first?.motivo == "No queda memoria para este modelo.")
        await a.reintentar(en: .imagen)
        #expect(a.colaEstudio.elementos.count == 1, "la que falló se retira al pedirla otra vez")
        #expect(a.fallo(en: .imagen) != nil)
    }

    @Test("Mirar algo ya hecho quita el fallo de delante")
    func mirarOtra() throws {
        let a = AlmacenEstudio.propio(en: carpeta())
        a.fallos[.imagen] = FalloCreacion(causa: "x")
        a.seleccionGaleria = "otra"
        #expect(a.fallo(en: .imagen) == nil)
    }

    @Test("Al volver a abrir Brida con todo acabado, pedir otra creación la hace: la cola no está en pausa")
    func reabrirConTodoAcabado() throws {
        var cola = ColaEstudio.vacia()
        let grupo = try cola.encolar(.imagen(.nuevo()), lote: 2)
        let ids = cola.elementos.filter { $0.grupo == grupo.id }.map(\.id)
        for id in ids { for estado in [EstadoElementoCola.enviando, .fallido] { try cola.marcar(id, estado: estado) } }
        cola.alReabrir()
        #expect(!cola.colaSuspendida)
        try cola.encolar(.imagen(.nuevo()), lote: 1)
        cola.alReabrir()
        #expect(cola.colaSuspendida, "lo que esperaba no empieza solo")
        #expect(throws: ErrorColaEstudio.elementoNoEncontrado) { try cola.retirar(UUID()) }
        try cola.retirar(ids[0])
        #expect(cola.elementos.count == 2 && cola.grupos.count == 2)
    }

    @Test("La cola mide lo que su lista y solo dice lo que hay")
    func hojaCola() async throws {
        let raiz = carpeta()
        defer { try? FileManager.default.removeItem(at: raiz) }
        func alto(_ filas: Int) async throws -> (alto: CGFloat, textos: [String]) {
            let a = AlmacenEstudio.propio(en: raiz)
            a.cargarColaEstudio()
            for _ in 0..<filas {
                try a.colaEstudio.encolar(.imagen(BorradorImagen(nucleo: NucleoBorrador(modo: .txt2img), prompt: "Un faro", negativo: "")), lote: 1)
                let id = try #require(a.colaEstudio.elementos.last?.id)
                try a.colaEstudio.marcar(id, estado: .enviando)
                try a.colaEstudio.marcar(id, estado: .fallido, motivo: "No queda memoria.")
            }
            let vista = VistaPulsable(conCapasDePrueba(VistaColaEstudio(almacen: a, cerrar: {}).frame(width: 640).fixedSize(horizontal: false, vertical: true)
                .background(MedidorDeAlto())))
            defer { vista.cerrar() }
            try await vista.esperar("la lista") { vista.textos.contains { $0.contains("No queda memoria.") } }
            return (MedidorDeAlto.ultimo, vista.textos)
        }
        let una = try await alto(1), cinco = try await alto(5)
        #expect(una.alto < 260 && cinco.alto > una.alto + 150, "\(una.alto) y \(cinco.alto)")
        #expect(!una.textos.contains { $0.contains("Grupo") || $0.contains(TextosZona02c.t("cola.pausa-ayuda")) }, "\(una.textos)")
        #expect(una.textos.contains(TextosZona02c.t("estudio.fallo.reintentar")))
    }

    @Test("Una sola frase mientras se crea: el paso manda sobre «Preparando»")
    func unaFrase() throws {
        #expect(AvanceCreacion.frase(hechos: 12, total: 20, paso: "preparando") == "Paso 12 de 20")
        #expect(AvanceCreacion.frase(hechos: nil, total: nil, paso: nil) == "Preparando el modelo…")
        #expect(AvanceCreacion(frase: "Paso 12 de 20", parando: true).frase == "Parando…")
    }
}

private struct MedidorDeAlto: View {
    nonisolated(unsafe) static var ultimo: CGFloat = 0
    var body: some View { Color.clear.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { Self.ultimo = $0 } }
}

@Suite("Parar un texto que se está escribiendo", .estadoDePruebaPropio)
@MainActor
struct PararTextoEstudioTests {
    @Test("Parar corta la orden, no borra lo que había y no se cuenta como un fallo")
    func parar() async throws {
        let ejecutor = EjecutorRetenido(respuesta: { _ in throw RunnerError.cancelado })
        let a = AlmacenTextoEstudio(cliente: BackendCliente(ejecutor: ejecutor))
        a.carga = .listo
        a.leidos = SemillaCapturaTexto.modelos()
        a.modeloId = "qwen3-8b-4bit"
        a.prompt = "Un cartel para una panadería"
        a.texto = "Lo de antes"
        a.empezar()
        await ejecutor.esperarRetenida()
        #expect(a.generando)
        a.parar()
        #expect(a.parando)
        ejecutor.liberarRetenida()
        _ = await esperarConPlazo(cada: .milliseconds(10)) { !a.generando }
        #expect(!a.generando && !a.parando)
        #expect(a.error == nil && a.errorEnvio == nil)
        #expect(a.texto == "Lo de antes" && a.prompt == "Un cartel para una panadería")
    }
}

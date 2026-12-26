import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
import UserNotifications
@testable import GestorModelos

@Suite("Primera ejecución y accesibilidad", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct PrimeraEjecucionAccesibilidadTests {
    @Test("La revisión aparece una vez y Ayuda permite repetirla")
    func persistenciaYRepeticion() throws {
        let defaults = DefaultsDePrueba.nuevo()

        let primera = EstadoPrimeraEjecucion(defaults: defaults)
        #expect(primera.mostrar)
        primera.marcarPrimeraVezPresentada()

        let siguienteArranque = EstadoPrimeraEjecucion(defaults: defaults)
        #expect(!siguienteArranque.mostrar)
        let revisionAnterior = siguienteArranque.revision
        siguienteArranque.repetirDesdeAyuda()
        #expect(siguienteArranque.mostrar)
        #expect(siguienteArranque.revision != revisionAnterior)
        siguienteArranque.ocultar()
        #expect(!EstadoPrimeraEjecucion(defaults: defaults).mostrar)
    }

    @Test("Leer el permiso de avisos distingue autorizado, pendiente y denegado")
    func estadoPermiso() {
        #expect(EstadoPermisoAvisos.desde(.authorized) == .permitido)
        #expect(EstadoPermisoAvisos.desde(.provisional) == .permitido)
        #expect(EstadoPermisoAvisos.desde(.notDetermined) == .sinDecidir)
        #expect(EstadoPermisoAvisos.desde(.denied) == .denegado)
    }

    @Test("El árbol AX de la fila expone estado, etiqueta, pista y acción")
    func arbolAccesibleDeLaFila() throws {
        var accionEjecutada = false
        let fila = representacion(
            titulo: "DiscoTrabajo",
            estado: "Revisar. El volumen no está montado.",
            accion: { accionEjecutada = true }
        )
        let vista = fila.crearVista()
        vista.setFrameSize(NSSize(width: 520, height: 180))
        let arbol = try #require(vista.accessibilityChildren() as? [ElementoAccesibleComprobacion])
        let texto = try #require(arbol.first { $0.accessibilityRole() == .staticText })
        let boton = try #require(arbol.first { $0.accessibilityRole() == .button })

        #expect(vista.accessibilityRole() == .group)
        #expect(vista.accessibilityLabel() == "DiscoTrabajo")
        #expect(texto.accessibilityLabel()?.contains("volumen no está montado") == true)
        #expect(texto.accessibilityLabel()?.contains("sin cambiar permisos") == true)
        #expect((texto.accessibilityParent() as? VistaAccesibleComprobacion) === vista)
        #expect(boton.accessibilityLabel() == "Abrir Autopiloto para DiscoTrabajo")
        #expect(boton.accessibilityHelp()?.contains("no la envía") == true)
        #expect(boton.accessibilityPerformPress())
        #expect(accionEjecutada)
    }

    @Test("El árbol AX de la lista conserva el orden de las cuatro comprobaciones")
    func ordenDeFocoDeLasComprobaciones() throws {
        let lista = RepresentacionAccesibleLista(filas: ["Backend", "DiscoTrabajo", "Motores", "Permisos"].map {
            representacion(titulo: $0, estado: "Correcto. Comprobado.")
        }).crearVista()
        lista.setFrameSize(NSSize(width: 720, height: 360))
        let grupos = try #require(lista.accessibilityChildren() as? [VistaAccesibleComprobacion])
        let destinos = try grupos.map { grupo -> String in
            let hijos = try #require(grupo.accessibilityChildren() as? [ElementoAccesibleComprobacion])
            let boton = try #require(hijos.first { $0.accessibilityRole() == .button })
            return try #require(boton.accessibilityLabel())
        }
        #expect(lista.accessibilityRole() == .group)
        #expect(lista.accessibilityLabel() == "Comprobaciones iniciales")
        #expect(grupos.allSatisfy { $0.frame.height == 90 })
        #expect(destinos == [
            "Abrir Autopiloto para Backend",
            "Abrir Autopiloto para DiscoTrabajo",
            "Abrir Autopiloto para Motores",
            "Abrir Autopiloto para Permisos",
        ])
    }

    @Test("El Asistente se ofrece solo donde hay algo que mirar, también en el árbol accesible")
    func asistenteSoloSiHaceFalta() async throws {
        #expect(EstadoComprobacionInicial.aviso("a").pideAyuda && EstadoComprobacionInicial.error("e").pideAyuda)
        #expect(!EstadoComprobacionInicial.correcto("c").pideAyuda && !EstadoComprobacionInicial.comprobando.pideAyuda)
        let sinAyuda = RepresentacionAccesibleComprobacion(titulo: "Motores", explicacion: "", estado: "Correcto.", etiquetaAccion: "Abrir",
                                                           pistaAccion: "", accion: nil).crearVista()
        #expect((sinAyuda.accessibilityChildren() as? [ElementoAccesibleComprobacion])?.map { $0.accessibilityRole() } == [.staticText])
    }

    @Test("Con una hoja encima, detrás nadie ofrece al Asistente", arguments: [true, false])
    func asistenteTrasLaHoja(tapada: Bool) async throws {
        let app = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }), lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
                             ahora: Date.init, firmador: FirmadorFalsoBrida())
        let escena = EscenaArbol(VistaPrimeraEjecucion(tapada: tapada, leerPermisoAvisos: { .desconocido }).environment(app).environment(EstadoSecciones())
            .environment(EstadoPrimeraEjecucion(defaults: DefaultsDePrueba.nuevo())).environment(SuperposicionesBrida()), ancho: 900, alto: 700)
        defer { escena.cerrar() }
        func ofrecidos() -> Int { escena.textos.count { $0.hasPrefix("Preguntar al Asistente") } }
        // El servicio no contesta: las filas acaban en error, que es donde se ofrece.
        let ofrecido = await escena.esperar(tapada ? 2 : 10) { ofrecidos() > 0 }
        #expect(ofrecido == !tapada, "\(escena.textos)")
    }

    @Test("El texto nuevo conserva AA y los límites no textuales superan 3:1")
    func contrasteMedido() {
        let paresTexto: [(UInt32, UInt32)] = [
            (0x161616, 0xFFFFFF), (0xFAFAFA, 0x161616),
            (0x5C5C5C, 0xFFFFFF), (0xAEAEAE, 0x161616),
        ]
        let paresControl: [(UInt32, UInt32)] = [
            (0x6B6B6B, 0xFFFFFF), (0x8F8F8F, 0x161616),
        ]
        for (texto, fondo) in paresTexto {
            #expect(Self.contraste(texto, fondo) >= 4.5)
        }
        for (borde, fondo) in paresControl {
            #expect(Self.contraste(borde, fondo) >= 3)
        }
    }

    @Test("La fila se refluye al usar los tres tamaños de texto de Brida")
    func escalaDeTexto() {
        defer { Estilo.tamanoActual = .estandar }
        var alturas: [CGFloat] = []
        for tamano in Estilo.TamanoTexto.allCases {
            Estilo.tamanoActual = tamano
            let vista = NSHostingView(rootView: fila("Motores").frame(width: 320))
            vista.layoutSubtreeIfNeeded()
            alturas.append(vista.fittingSize.height)
            #expect(vista.fittingSize.width <= 320)
        }
        #expect(alturas[2] >= alturas[0])
    }

    private func fila(_ titulo: String) -> FilaComprobacionInicial {
        FilaComprobacionInicial(
            titulo: titulo,
            explicacion: "Lectura de solo consulta; la app sigue disponible.",
            resultado: .correcto("Comprobado."),
            etiquetaAccion: "Abrir Autopiloto para \(titulo)",
            pistaAccion: "Prepara el diagnóstico y espera a que lo envíes.",
            accion: {}
        )
    }

    private func representacion(
        titulo: String,
        estado: String,
        accion: @escaping () -> Void = {}
    ) -> RepresentacionAccesibleComprobacion {
        RepresentacionAccesibleComprobacion(
            titulo: titulo,
            explicacion: "Comprueba el volumen sin cambiar permisos ni bloquear la app.",
            estado: estado,
            etiquetaAccion: "Abrir Autopiloto para \(titulo)",
            pistaAccion: "Abre el asistente con una consulta preparada; no la envía.",
            accion: accion
        )
    }

    private static func contraste(_ primero: UInt32, _ segundo: UInt32) -> Double {
        func canales(_ color: UInt32) -> SIMD3<Double> {
            SIMD3(Double((color >> 16) & 0xFF), Double((color >> 8) & 0xFF), Double(color & 0xFF)) / 255
        }
        func luminancia(_ c: SIMD3<Double>) -> Double {
            func lineal(_ valor: Double) -> Double {
                valor <= 0.04045 ? valor / 12.92 : pow((valor + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * lineal(c.x) + 0.7152 * lineal(c.y) + 0.0722 * lineal(c.z)
        }
        let l1 = luminancia(canales(primero))
        let l2 = luminancia(canales(segundo))
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }
}

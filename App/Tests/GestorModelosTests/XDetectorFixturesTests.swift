//
//  XDetectorFixturesTests.swift — el script de captura sobre fixtures HTML
//
//  Carga muestras HTML sintéticas en una sesión aislada, pulsa el botón que el script añade con
//  un clic de ratón nativo y valida lo que llega al puente. No hay red ni cuenta de X.
//

import Foundation
import Testing
import WebKit
@testable import GestorModelos
@testable import GestorModelosCore

extension XWebKitAlmacenReal {
    @Suite("X · detector con fixtures HTML", .serialized, .estadoDePruebaPropio)
    @MainActor
    struct XDetectorFixturesTests {
        @Test("Un hilo produce una captura con su raíz y las respuestas del mismo autor")
        func capturaConHilo() async throws {
            let mensaje = try await capturar("x-publicacion-con-hilo", base: "https://x.com/usuario/status/1001")

            let captura = try ValidadorCapturaX.validar(mensaje).get()

            #expect(captura.raiz.urlCanonica == "https://x.com/usuario/status/1001")
            #expect(captura.raiz.texto == "Probando un modelo local en el Mac, sin enviar nada fuera. repo")
            #expect(captura.raiz.enlaces.map(\.url) == [URL(string: "https://github.com/owner/repo")!])
            #expect(captura.raiz.medios == [URL(string: "https://pbs.twimg.com/media/ejemplo.jpg")!])
            #expect(captura.raiz.fecha != nil)
            #expect(captura.respuestas.map(\.urlCanonica) == ["https://x.com/usuario/status/1002"])
        }

        @Test("De un enlace acortado se lee su destino, escrito dentro, y de un vídeo su imagen")
        func enlaceAcortadoYVideo() async throws {
            let mensaje = try await capturar("x-enlace-acortado-y-video", base: "https://x.com/usuario/status/1001")

            let raiz = try ValidadorCapturaX.validar(mensaje).get().raiz

            #expect(raiz.enlaces.map(\.url.absoluteString) == ["https://huggingface.co/org-prueba/modelo-prueba", "https://t.co/bbb"])
            #expect(raiz.enlaces.map(\.acortado) == [false, true])
            #expect(raiz.medios.map(\.absoluteString) == ["https://pbs.twimg.com/ext_tw_video_thumb/1/pu/img/a.jpg"])
        }

        @Test("En el timeline, dos publicaciones seguidas del mismo autor no forman hilo")
        func timelineNoEsHilo() async throws {
            let mensaje = try await capturar("x-timeline-mismo-autor", base: "https://x.com/home")

            let captura = try ValidadorCapturaX.validar(mensaje).get()

            #expect(captura.raiz.urlCanonica == "https://x.com/usuario/status/1001")
            #expect(captura.respuestas.isEmpty)
        }

        @Test("Si X mueve el enlace permanente, la captura se rechaza en vez de guardar datos incompletos")
        func enlacePermanenteCambiado() async throws {
            let mensaje = try await capturar("x-enlace-permanente-cambiado", base: "https://x.com/usuario/status/1001")

            #expect(ValidadorCapturaX.validar(mensaje) == .failure(.noDisponible(.estructuraCambiada)))
        }

        /// Carga la muestra en la sesión con almacén no persistente, pulsa con el ratón el botón de Brida y devuelve el cuerpo del mensaje.
        private func capturar(_ nombre: String, base: String) async throws -> Any {
            let sesion = SesionWebX(identificador: UUID(), almacenWebKit: .nonPersistent())
            let buzon = BuzonCapturasPrueba()
            sesion.alRecibirCaptura = { buzon.recibir($0) }
            try await PruebasWebX.cargar(sesion.web, html: try PruebasWebX.fixture(nombre), base: base)

            let ventana = try await PruebasWebX.pulsarConRaton(sesion.web, selector: "'[data-brida-x]'")
            defer { ventana.close() }
            try await PruebasWebX.esperar { !buzon.datos.isEmpty }

            return try JSONSerialization.jsonObject(with: buzon.datos[0])
        }
    }
}

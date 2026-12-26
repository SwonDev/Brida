//
//  ProyectosConContenidoTests.swift — un proyecto enseña primero lo que tiene dentro y no pierde lo escrito
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Proyectos con contenido", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct ProyectosConContenidoTests {
    private func t(_ clave: String) -> String { TextosZona02b.texto(clave) }

    private func escena(_ cuantos: Int, _ hacer: (EscenaArbol, PantallasDeMuestra) async throws -> Void) async throws {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("proyectos-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let muestra = try await PantallasDeMuestra(escena: "proyectos-\(cuantos)", idioma: .espanol, carpeta: carpeta)
        let escena = EscenaArbol(muestra.vista, ancho: 1280, alto: 900)
        defer {
            escena.cerrar()
            PantallasDeMuestra.vaciarProyectos()
            AlmacenProyectos.compartido.borradores = [:]
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: carpeta)
        }
        #expect(await escena.esperar { escena.nodo(etiqueta: t("zona02b.proyectos.ajustes")) != nil })
        try await hacer(escena, muestra)
    }

    @Test("Los chats, las creaciones y los documentos van antes que los ajustes, y estos plegados", arguments: [0, 1, 40])
    func contenidoPrimero(cuantos: Int) async throws {
        try await escena(cuantos) { escena, _ in
            let textos = escena.textos
            let orden = ["zona02b.proyectosvistaproyectosswift.134", "zona02b.proyectos.creaciones", "zona02b.proyectos.documentos", "zona02b.proyectos.ajustes"]
                .map { textos.firstIndex(of: t($0)) }
            #expect(orden.allSatisfy { $0 != nil }, "\(textos)")
            #expect(orden.compactMap(\.self) == orden.compactMap(\.self).sorted())
            #expect(!textos.contains(t("zona02b.proyectosvistaproyectosswift.107")), "las instrucciones están plegadas")
            // Nada de por dentro: ni identificadores ni referencias.
            let uuid = #/[0-9a-f]{8}-[0-9a-f]{4}-/#
            #expect(!textos.contains { $0.lowercased().contains(uuid) || $0.contains("otono-") }, "\(textos)")
        }
    }

    @Test("Con cuarenta cosas se ven las primeras y el resto queda a un clic")
    func conMuchas() async throws {
        try await escena(40) { escena, _ in
            let mas = TextosZona02a.t("ficha.mapa.ver-mas-de", "34", t("zona02b.proyectosvistaproyectosswift.134"))
            #expect(await escena.esperar { escena.nodo(etiqueta: mas) != nil }, "\(escena.textos.suffix(60))")
            #expect(escena.nodo(etiqueta: t("zona02b.proyectos.buscar")) != nil, "con cuarenta proyectos se pueden buscar")
        }
    }

    @Test("Un solo «Guardar», y lo escrito sigue ahí al ir a otro proyecto y volver")
    func borradorQueEspera() async throws {
        try await escena(1) { escena, _ in
            let proyectos = AlmacenProyectos.compartido
            let primero = try #require(proyectos.proyectoSeleccionadoID)
            let otro = try proyectos.crear(nombre: "Otro")
            proyectos.seleccionarProyecto(primero)
            try await escena.asentar(6)
            // Lo que haría la persona en el campo de instrucciones.
            let alAbrir = try #require(proyectos.proyecto(id: primero))
            var formulario = alAbrir
            formulario.instrucciones = "A medio escribir"
            proyectos.borradores[primero] = BorradorProyecto(alAbrir: alAbrir, formulario: formulario)
            proyectos.seleccionarProyecto(otro.id)
            try await escena.asentar(6)
            #expect(proyectos.borradores[primero] != nil, "mientras se mira otro, el borrador espera")
            proyectos.seleccionarProyecto(primero)
            #expect(await escena.esperar { escena.textos.contains(t("zona02b.proyectos.sin-guardar")) }, "\(escena.textos)")
            let guardar = t("zona02b.proyectosvistaproyectosswift.110")
            #expect(escena.pulsar(guardar))
            #expect(await escena.esperar { proyectos.proyecto(id: primero)?.instrucciones == "A medio escribir" })
            #expect(await escena.esperar { !escena.textos.contains(t("zona02b.proyectos.sin-guardar")) })
        }
    }

    @Test("Crear sin nombre lo dice debajo del campo")
    func sinNombre() async throws {
        try await escena(1) { escena, _ in
            #expect(escena.pulsar(t("zona02b.proyectosvistaproyectosswift.097")))
            let crear = t("zona02b.proyectosvistaproyectosswift.051")
            #expect(await escena.esperar { escena.pulsar(crear) })
            let aviso = t("zona02b.proyectosmodeloproyectoswift.062")
            #expect(await escena.esperar { escena.textos.contains(aviso) })
            let textos = escena.textos
            let campo = try #require(textos.firstIndex(of: t("zona02b.proyectosvistaproyectosswift.104")))
            #expect(try #require(textos.firstIndex(of: aviso)) > campo, "el aviso va después del campo, no arriba de la página")
        }
    }

    @Test("Hasta que no se lee el historial, ningún chat sale como perdido")
    func sinAfirmarLoQueNoSeSabe() throws {
        let chat = AlmacenChatVLM(repositorio: DirectorioConversacionesVLM(directorio: FileManager.default.temporaryDirectory
            .appendingPathComponent("historial-\(UUID().uuidString)")))
        #expect(!chat.historialLeido)
    }
}

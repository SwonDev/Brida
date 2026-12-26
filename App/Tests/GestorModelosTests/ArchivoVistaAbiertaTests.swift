//
//  ArchivoVistaAbiertaTests — lo que lee `ui_estado` es la sección y la pestaña que se ven.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Asistente · vista abierta", .estadoDePruebaPropio)
@MainActor
struct ArchivoVistaAbiertaTests {
    private func leer(_ archivo: ArchivoVistaAbierta) throws -> [String: String] {
        ArchivoVistaAbierta.terminarEscrituras()
        return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: archivo.url))
    }

    @Test("Anota cada cambio de sección y de pestaña, y nunca la pestaña de una sección que ya no está delante")
    func anotaLoQueSeVe() throws {
        let carpeta = FileManager.default.temporaryDirectory.appending(path: "vista-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = ArchivoVistaAbierta(carpeta: carpeta.appending(path: "asistente"))
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        estado.seccion = try #require(Seccion.todasPorId["inicio"])
        estado.anotarVista = archivo.anotar
        #expect(try leer(archivo) == ["seccion": "inicio"])

        estado.seleccionar(try #require(Seccion.todasPorId["motores"]))
        #expect(try leer(archivo) == ["seccion": "motores"])
        estado.mostrar(pestana: "curvas", en: "motores")
        #expect(try leer(archivo) == ["seccion": "motores", "pestana": "curvas"])
        estado.mostrar(pestana: "imagen", en: "estudio")
        #expect(try leer(archivo) == ["seccion": "motores", "pestana": "curvas"])

        estado.seccion = try #require(Seccion.todasPorId["galeria"])
        #expect(try leer(archivo) == ["seccion": "galeria"], "asignar la sección directamente también cuenta")
    }

    @Test("Una app que no es la instalada no anota en la carpeta de la persona")
    func soloLaInstalada() {
        #expect(ArchivoVistaAbierta.deEstaApp(bundle: "dev.swon.brida.pruebas") == nil)
        #expect(ArchivoVistaAbierta.deEstaApp(bundle: "") == nil)
    }

    @Test("Las pestañas que anota la app son las que conoce el Asistente")
    func pestanasDelCatalogo() throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "Fixtures/catalogo_operaciones_backend.json")
        let raiz = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let superficie = try #require(raiz["superficie_ui"] as? [String: Any])
        let pestanas = try #require(superficie["pestanas"] as? [String: [String]])
        let app = [
            "estudio": ModalidadEstudio.allCases.map(\.rawValue),
            "galeria": PestanaGaleria.allCases.map(\.rawValue),
            "asistente": ModoVistaAsistente.allCases.map(\.rawValue),
            "harnesses": PestanaVistaHarnesses.allCases.map(\.rawValue),
            "civitai": PestanaCivitai.allCases.map(\.rawValue),
        ]
        for (seccion, suyas) in app {
            #expect(Set(suyas) == Set(pestanas[seccion] ?? []), "pestañas distintas en \(seccion)")
        }
        #expect(ModoVistaMotores.allCases.allSatisfy { pestanas["motores"]?.contains($0.rawValue) == true })
    }
}

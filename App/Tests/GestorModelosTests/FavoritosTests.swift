//
//  FavoritosTests.swift — favoritos y colecciones
//
//  Ida y vuelta del JSON versionado, filtros y saneado de datos corruptos.
//  La persistencia se prueba contra un directorio temporal, nunca contra los
//  datos de la app instalada.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Favoritos y colecciones", .estadoDePruebaPropio)
struct FavoritosTests {
    private func estado() -> EstadoFavoritos {
        EstadoFavoritos(
            favoritos: [
                FavoritoBrida(proveedor: .hf, modeloId: "org/modelo", titulo: "Modelo",
                              modalidad: "texto", coleccionId: "col-1"),
                FavoritoBrida(proveedor: .civitai, modeloId: "12345", titulo: "Estilo",
                              modalidad: "imagen", coleccionId: "col-2"),
            ],
            colecciones: [
                ColeccionBrida(id: "col-1", nombre: "Trabajo"),
                ColeccionBrida(id: "col-2", nombre: "Ocio"),
            ]
        )
    }

    @Test("Codificar y decodificar conserva los favoritos y las colecciones")
    func idaYVuelta() throws {
        let original = estado()
        let datos = try #require(original.codificada())
        #expect(EstadoFavoritos.decodificar(datos) == original)
    }

    @Test("Filtros por fuente, modalidad, colección y texto")
    func filtros() {
        let estado = estado()
        #expect(estado.filtrados(FiltrosFavoritos(fuente: .hf)).count == 1)
        #expect(estado.filtrados(FiltrosFavoritos(modalidad: "imagen")).count == 1)
        #expect(estado.filtrados(FiltrosFavoritos(coleccionId: "col-1")).count == 1)
        #expect(estado.filtrados(FiltrosFavoritos(texto: " ESTILO ")).count == 1)
        #expect(estado.filtrados(FiltrosFavoritos(fuente: .civitai, coleccionId: "col-1")).isEmpty)
        #expect(estado.modalidades == ["imagen", "texto"])
    }

    @Test("Alternar añade y quita sin duplicar")
    func alternar() {
        let favorito = FavoritoBrida(proveedor: .hf, modeloId: "org/nuevo", titulo: "Nuevo")
        let anadido = EstadoFavoritos.vacio.alternar(favorito)
        #expect(anadido.favoritos.count == 1)
        #expect(anadido.contiene(proveedor: .hf, modeloId: "org/nuevo"))
        #expect(anadido.alternar(favorito).favoritos.isEmpty)
    }

    @Test("Colecciones: crear, asignar y borrar sin dejar huérfanas")
    func colecciones() throws {
        let creada = EstadoFavoritos.vacio.crearColeccion(nombre: "  Proyectos  ")
        let id = try #require(creada.colecciones.first?.id)
        #expect(creada.colecciones.first?.nombre == "Proyectos")
        #expect(creada.crearColeccion(nombre: "PROYECTOS").colecciones.count == 1)
        let asignada = creada.agregar(FavoritoBrida(proveedor: .hf, modeloId: "a/b", titulo: "A"))
            .asignar(coleccionId: id, proveedor: .hf, modeloId: "a/b")
        #expect(asignada.favoritos.first?.coleccionId == id)
        let borrada = asignada.eliminarColeccion(id)
        #expect(borrada.colecciones.isEmpty)
        #expect(borrada.favoritos.first?.coleccionId == nil)
    }

    @Test("Datos rotos, de otra versión o excesivos caen al estado vacío")
    func lecturaSegura() throws {
        #expect(EstadoFavoritos.decodificar(nil) == .vacio)
        #expect(EstadoFavoritos.decodificar(Data("{".utf8)) == .vacio)
        var otraVersion = estado()
        otraVersion.version = 99
        #expect(EstadoFavoritos.decodificar(otraVersion.codificada()) == .vacio)
        var sucio = estado()
        sucio.favoritos[0].modeloId = "id con espacios"
        let conTituloLargo = EstadoFavoritos(
            favoritos: [FavoritoBrida(proveedor: .hf, modeloId: "ok/modelo",
                                      titulo: String(repeating: "x", count: 400))]
        )
        let sinColeccion = EstadoFavoritos(
            favoritos: [FavoritoBrida(proveedor: .hf, modeloId: "ok/modelo", titulo: "Ok",
                                      coleccionId: "col-que-no-existe")],
            colecciones: []
        )
        let leido = EstadoFavoritos.decodificar(sucio.codificada())
        #expect(leido.favoritos.count == 1)
        #expect(leido.favoritos[0].titulo == "Estilo")
        let largo = EstadoFavoritos.decodificar(conTituloLargo.codificada())
        #expect(largo.favoritos.first?.titulo == String(repeating: "x", count: 200))
        let sinHuerfanas = EstadoFavoritos.decodificar(sinColeccion.codificada())
        #expect(sinHuerfanas.favoritos.first?.coleccionId == nil)
    }

    @Test("Persistencia atómica en un directorio propio")
    func persistencia() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-s96-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let almacen = AlmacenFavoritos(directorio: raiz, semillaCaptura: false, deshacer: PilaDeshacer())
        let original = estado()
        try almacen.importarConRespaldo(original)
        #expect(FileManager.default.fileExists(atPath: raiz.appendingPathComponent("favoritos.json").path))
        let deDisco = AlmacenFavoritos(directorio: raiz, semillaCaptura: false)
        #expect(deDisco.estado == original)
    }
}

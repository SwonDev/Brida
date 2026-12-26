import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Importación de favoritos", .estadoDePruebaPropio)
@MainActor
struct ImportacionSeguraTests {
    @Test("la fusión evita duplicados y conserva referencias de colecciones aunque coincidan los IDs")
    func fusionSinPerderColecciones() {
        let local = EstadoFavoritos(
            favoritos: [
                FavoritoBrida(proveedor: .hf, modeloId: "org/base", titulo: "Base", coleccionId: "col-trabajo"),
                FavoritoBrida(proveedor: .civitai, modeloId: "42", titulo: "Local"),
            ],
            colecciones: [ColeccionBrida(id: "col-trabajo", nombre: "Trabajo")]
        )
        let entrante = EstadoFavoritos(
            favoritos: [
                FavoritoBrida(proveedor: .hf, modeloId: "org/base", titulo: "Base duplicada", coleccionId: "col-trabajo"),
                FavoritoBrida(proveedor: .civitai, modeloId: "77", titulo: "Nuevo", coleccionId: "col-trabajo"),
                FavoritoBrida(id: "civitai:42", proveedor: .hf, modeloId: "org/otro", titulo: "ID en conflicto"),
            ],
            colecciones: [
                ColeccionBrida(id: "col-trabajo", nombre: "Colección importada"),
                ColeccionBrida(id: "importada", nombre: "Trabajo"),
            ]
        )

        let fusion = local.fusionando(entrante)

        #expect(fusion.favoritos.count == 4)
        #expect(fusion.contiene(proveedor: .hf, modeloId: "org/base"))
        #expect(fusion.contiene(proveedor: .civitai, modeloId: "77"))
        #expect(fusion.favoritos.filter { $0.id == "civitai:42" }.count == 1)
        #expect(fusion.colecciones.count == 2)
        let nuevo = fusion.favoritos.first { $0.modeloId == "77" }
        let idRemapeado = nuevo?.coleccionId
        #expect(idRemapeado != nil && idRemapeado != "col-trabajo")
        if let idRemapeado {
            #expect(fusion.colecciones.first { $0.id == idRemapeado }?.nombre == "Colección importada")
        }
    }

    @Test("la importación crea la copia anterior antes de actualizar favoritos")
    func conservaCopiaAnterior() throws {
        let directorio = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-favoritos-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directorio) }
        try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
        let anterior = EstadoFavoritos(favoritos: [
            FavoritoBrida(proveedor: .hf, modeloId: "anterior", titulo: "Anterior")
        ])
        let archivo = directorio.appendingPathComponent("favoritos.json")
        let datosAnteriores = try #require(anterior.codificada())
        try datosAnteriores.write(to: archivo, options: .atomic)
        let almacen = AlmacenFavoritos(directorio: directorio)
        let nuevo = EstadoFavoritos(favoritos: [
            FavoritoBrida(proveedor: .civitai, modeloId: "nuevo", titulo: "Nuevo")
        ])

        try almacen.importarConRespaldo(nuevo)

        let respaldo = try Data(contentsOf: directorio.appendingPathComponent("favoritos.antes-importar.json"))
        #expect(respaldo == datosAnteriores)
        #expect(EstadoFavoritos.decodificar(try Data(contentsOf: archivo)) == nuevo)
        #expect(almacen.estado == nuevo)
    }

    @Test("si no se puede guardar la copia previa, la importación no cambia el estado")
    func falloAlGuardarRespaldoNoMutaEstado() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-favoritos-error-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        let noEsDirectorio = raiz.appendingPathComponent("bloqueo")
        try Data("archivo".utf8).write(to: noEsDirectorio)
        let almacen = AlmacenFavoritos(directorio: noEsDirectorio)
        let estadoAntes = almacen.estado
        let nuevo = EstadoFavoritos(favoritos: [
            FavoritoBrida(proveedor: .hf, modeloId: "nuevo", titulo: "Nuevo")
        ])

        #expect(throws: ErrorImportarFavoritos.copiaAnterior) {
            try almacen.importarConRespaldo(nuevo)
        }
        #expect(almacen.estado == estadoAntes)
    }

    @Test("una copia previa fallida impide cambiar preferencias y preparar descargas")
    func importacionFallidaNoAplicaElResto() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-importacion-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        let bloqueo = raiz.appendingPathComponent("archivo")
        try Data("no es un directorio".utf8).write(to: bloqueo)
        let almacenFavoritos = AlmacenFavoritos(directorio: bloqueo)
        let defaults = DefaultsDePrueba.nuevo()
        let preferencias = PreferenciasApp(defaults: defaults)
        let temaAntes = preferencias.tema
        let temaNuevo = temaAntes == .brida ? "coral" : "brida"
        let documento = DocumentoBrida(
            preferencias: PreferenciasExportadas(tema: temaNuevo),
            manifiesto: [ModeloManifiesto(origen: "hf", id: "org/modelo")],
            favoritos: EstadoFavoritos(favoritos: [
                FavoritoBrida(proveedor: .hf, modeloId: "org/modelo", titulo: "Modelo")
            ])
        )
        let importacion = AlmacenImportacion()

        #expect(throws: ErrorImportarFavoritos.copiaAnterior) {
            try importacion.confirmar(
                documento, modoFavoritos: .reemplazar, preferencias: preferencias,
                restauracion: RestauracionBrida(defaults: defaults), favoritos: almacenFavoritos
            )
        }

        #expect(preferencias.tema == temaAntes)
        #expect(importacion.planesPendientes.isEmpty)
        #expect(almacenFavoritos.estado.favoritos.isEmpty)
    }
}

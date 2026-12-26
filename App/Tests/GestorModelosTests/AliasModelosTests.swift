//
//  AliasModelosTests.swift — alias propio de un modelo
//
//  La persistencia se prueba contra un directorio temporal y un escritor inyectado:
//  nunca contra los datos de la app instalada ni contra `UserDefaults`.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Validación del alias", .estadoDePruebaPropio)
struct ValidacionAliasTests {
    @Test("El alias se normaliza y un texto vacío significa quitarlo")
    func normalizaYVacio() throws {
        #expect(try ValidacionAliasModelo.validar("  Mi   modelo  rápido ", paraId: "a", otrosNombres: [:])
            == "Mi modelo rápido")
        #expect(try ValidacionAliasModelo.validar("   \n ", paraId: "a", otrosNombres: [:]) == nil)
    }

    @Test("Rechaza caracteres de control y longitudes excesivas")
    func rechazos() {
        #expect(throws: ErrorAliasModelo.caracteresNoValidos) {
            try ValidacionAliasModelo.validar("a\u{0007}b", paraId: "a", otrosNombres: [:])
        }
        let largo = String(repeating: "x", count: ValidacionAliasModelo.longitudMaxima + 1)
        #expect(throws: ErrorAliasModelo.demasiadoLargo(maximo: ValidacionAliasModelo.longitudMaxima)) {
            try ValidacionAliasModelo.validar(largo, paraId: "a", otrosNombres: [:])
        }
        let justo = String(repeating: "x", count: ValidacionAliasModelo.longitudMaxima)
        #expect((try? ValidacionAliasModelo.validar(justo, paraId: "a", otrosNombres: [:])) == justo)
    }

    @Test("Un nombre ya usado choca sin distinguir mayúsculas ni tildes, salvo el del propio modelo")
    func colisiones() throws {
        let otros = ["b": "Rápido", "a": "Mío"]
        #expect(throws: ErrorAliasModelo.enUso(por: "Rápido")) {
            try ValidacionAliasModelo.validar("rapido", paraId: "a", otrosNombres: otros)
        }
        #expect(try ValidacionAliasModelo.validar("MÍO", paraId: "a", otrosNombres: otros) == "MÍO")
        #expect(ErrorAliasModelo.enUso(por: "Rápido").mensaje.contains("Rápido"))
    }
}

@Suite("Estado versionado de alias", .estadoDePruebaPropio)
struct EstadoAliasTests {
    @Test("Ida y vuelta del JSON")
    func idaYVuelta() throws {
        let original = EstadoAliasModelos(alias: ["m1": "Uno", "m2": "Dos"])
        #expect(EstadoAliasModelos.decodificar(try original.codificado()) == original)
    }

    @Test("Un archivo ilegible o ausente da un estado vacío")
    func ilegible() {
        #expect(EstadoAliasModelos.decodificar(nil) == EstadoAliasModelos())
        #expect(EstadoAliasModelos.decodificar(Data("no es json".utf8)) == EstadoAliasModelos())
    }

    @Test("Una versión posterior se lee vacía y se marca para no reescribirla")
    func versionPosterior() throws {
        let futuro = EstadoAliasModelos(version: EstadoAliasModelos.versionActual + 1, alias: ["m": "X"])
        let leido = EstadoAliasModelos.decodificar(try futuro.codificado())
        #expect(leido.alias.isEmpty)
        #expect(leido.esDeVersionPosterior)
    }

    @Test("Un alias que ya no pasa la validación (archivo editado a mano) se ignora")
    func ignoraInvalidos() throws {
        let sucio = EstadoAliasModelos(alias: ["ok": "Bien", "mal": "a\u{0001}b", "vacio": "  "])
        #expect(EstadoAliasModelos.decodificar(try sucio.codificado()).alias == ["ok": "Bien"])
    }
}

@MainActor
@Suite("Almacén de alias", .estadoDePruebaPropio)
struct AlmacenAliasTests {
    private func carpeta() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("r630-alias-\(UUID().uuidString)", isDirectory: true)
    }

    @Test("El alias sobrevive a un almacén nuevo sobre la misma carpeta")
    func persiste() throws {
        let dir = carpeta()
        defer { try? FileManager.default.removeItem(at: dir) }
        let primero = AlmacenAliasModelos(directorio: dir)
        #expect(try primero.fijar("  Mi modelo ", para: "m1", otrosNombres: [:]) == "Mi modelo")
        let segundo = AlmacenAliasModelos(directorio: dir)
        #expect(segundo.alias(de: "m1") == "Mi modelo")
        #expect(segundo.nombre(de: "m1", porDefecto: "Original") == "Mi modelo")
        #expect(segundo.nombre(de: "otro", porDefecto: "Original") == "Original")
        try segundo.quitar("m1")
        #expect(AlmacenAliasModelos(directorio: dir).alias(de: "m1") == nil)
    }

    @Test("La lectura nunca crea la carpeta; solo guardar la crea")
    func lecturaNoEscribe() throws {
        let dir = carpeta()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = AlmacenAliasModelos(directorio: dir)
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        _ = try AlmacenAliasModelos(directorio: dir).fijar("A", para: "m", otrosNombres: [:])
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("aliasModelos.json").path))
    }

    @Test("Un fallo de escritura se informa y el alias visible no cambia")
    func falloDeEscritura() {
        struct Boom: Error {}
        let almacen = AlmacenAliasModelos(directorio: carpeta(), guardarDatos: { _, _ in throw Boom() })
        #expect(throws: ErrorGuardarAlias.escritura) {
            try almacen.fijar("Nuevo", para: "m", otrosNombres: [:])
        }
        #expect(almacen.alias(de: "m") == nil)
        #expect(ErrorGuardarAlias.escritura.errorDescription?.contains("No se ha cambiado nada") == true)
    }

    @Test("Un archivo de una versión posterior no se pisa")
    func noPisaVersionPosterior() throws {
        let dir = carpeta()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let archivo = dir.appendingPathComponent("aliasModelos.json")
        let futuro = try EstadoAliasModelos(version: EstadoAliasModelos.versionActual + 1, alias: ["m": "X"]).codificado()
        try futuro.write(to: archivo)
        let almacen = AlmacenAliasModelos(directorio: dir)
        #expect(throws: ErrorGuardarAlias.versionPosterior) {
            try almacen.fijar("Mío", para: "m", otrosNombres: [:])
        }
        #expect(try Data(contentsOf: archivo) == futuro)
    }

    @Test("Un alias repetido o inválido no se guarda y el motivo es el de la validación")
    func rechazaSinGuardar() throws {
        let dir = carpeta()
        defer { try? FileManager.default.removeItem(at: dir) }
        let almacen = AlmacenAliasModelos(directorio: dir)
        #expect(throws: ErrorAliasModelo.enUso(por: "Ocupado")) {
            try almacen.fijar("ocupado", para: "m1", otrosNombres: ["m2": "Ocupado"])
        }
        #expect(almacen.alias(de: "m1") == nil)
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        #expect(PreferenciasModeloVista.mensaje(ErrorAliasModelo.caracteresNoValidos)
            == ErrorAliasModelo.caracteresNoValidos.mensaje)
    }

    @Test("El alias sustituye el nombre de inventario y deja las insignias y el id completo")
    func presentacion() throws {
        let dir = carpeta()
        defer { try? FileManager.default.removeItem(at: dir) }
        let almacen = AlmacenAliasModelos(directorio: dir)
        let modelo = ModeloSnapshot(
            idBackend: "inkling-2-mini", nombre: "Inkling 2 Mini 4bit", motor: "mlx", servidorPropio: true,
            activo: false, trabajando: false, ramGib: nil, usuarios: [], contexto: nil, vision: false,
            opcionesContexto: [], razonamiento: nil, razonamientoForzar: false, nivelesRazonamiento: [],
            motores: [], motorElegido: nil, tokS: nil)
        let antes = almacen.nombreInventario(modelo)
        _ = try almacen.fijar("Mi Inkling", para: "inkling-2-mini", otrosNombres: [:])
        let despues = almacen.nombreInventario(modelo)
        #expect(despues.nombre == "Mi Inkling")
        #expect(despues.insignias == antes.insignias)
        #expect(despues.completo == antes.completo)
        #expect(almacen.aplicar(NombreVisible(nombre: "X", completo: "x"), a: "otro").nombre == "X")
    }
}

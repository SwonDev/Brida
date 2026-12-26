//
//  EstadoLocalRecomendadosTests.swift — el uso y los ocultos persisten entre arranques
//
//  Cada prueba usa su propio directorio temporal: ni preferencias del sistema ni
//  el almacén real de la persona.
//

import Foundation
import GestorModelosCore
import Testing

@Suite("Estado local de Recomendados", .estadoDePruebaPropio)
struct EstadoLocalRecomendadosTests {
    @Test("Guardar y leer devuelve lo mismo; el uso del repo no distingue mayúsculas")
    func ida_y_vuelta() throws {
        let directorio = DirectorioPruebaRecomendados.nuevo()
        defer { DirectorioPruebaRecomendados.quitar(directorio) }
        var datos = DatosLocalesRecomendados()
        datos.registrarUsoModelo("Org/Modelo")
        datos.registrarUsoModelo("org/modelo")
        datos.registrarUsoModalidad("imagen")
        datos.ocultar(repo: "org/otro", motivo: "Pesa demasiado", ahora: 10)

        let archivo = ArchivoLocalRecomendados(directorio: directorio)
        try archivo.guardar(datos)
        let leido = ArchivoLocalRecomendados(directorio: directorio).leer()

        #expect(leido.aviso == nil)
        #expect(leido.datos == datos)
        #expect(leido.datos.usoPorModelo == ["org/modelo": 2])
        #expect(leido.datos.usoPorModalidad == ["imagen": 1])
    }

    @Test("Sin archivo, la lectura está vacía y no crea nada")
    func sinArchivo() {
        let directorio = DirectorioPruebaRecomendados.nuevo()
        defer { DirectorioPruebaRecomendados.quitar(directorio) }
        let lectura = ArchivoLocalRecomendados(directorio: directorio).leer()
        #expect(lectura.datos == DatosLocalesRecomendados())
        #expect(lectura.aviso == nil)
        #expect(!FileManager.default.fileExists(
            atPath: directorio.appendingPathComponent(ArchivoLocalRecomendados.nombre).path))
    }

    @Test("Un archivo corrupto o de otra versión se lee como vacío con aviso")
    func corruptoOVersionAjena() throws {
        let directorio = DirectorioPruebaRecomendados.nuevo()
        defer { DirectorioPruebaRecomendados.quitar(directorio) }
        let destino = directorio.appendingPathComponent(ArchivoLocalRecomendados.nombre)
        let archivo = ArchivoLocalRecomendados(directorio: directorio)

        try Data("no es json".utf8).write(to: destino)
        #expect(archivo.leer().datos == DatosLocalesRecomendados())
        #expect(archivo.leer().aviso != nil)

        try Data(#"{"version": 99, "uso_por_modelo": {"a/b": 3}}"#.utf8).write(to: destino)
        #expect(archivo.leer().datos.usoPorModelo.isEmpty)
        #expect(archivo.leer().aviso != nil)
    }

    @Test("Sin directorio todo vive en memoria y guardar no escribe nada")
    func enMemoria() throws {
        let archivo = ArchivoLocalRecomendados(directorio: nil)
        var datos = DatosLocalesRecomendados()
        datos.registrarUsoModalidad("texto")
        try archivo.guardar(datos)
        #expect(archivo.leer().datos == DatosLocalesRecomendados())
    }

    @Test("Un campo ausente en un archivo válido se rellena sin perder el resto")
    func camposAusentes() throws {
        let directorio = DirectorioPruebaRecomendados.nuevo()
        defer { DirectorioPruebaRecomendados.quitar(directorio) }
        try Data(#"{"version": 1, "uso_por_modalidad": {"voz": 2}}"#.utf8).write(
            to: directorio.appendingPathComponent(ArchivoLocalRecomendados.nombre))
        let lectura = ArchivoLocalRecomendados(directorio: directorio).leer()
        #expect(lectura.aviso == nil)
        #expect(lectura.datos.usoPorModalidad == ["voz": 2])
        #expect(lectura.datos.ocultos.isEmpty)
    }
}

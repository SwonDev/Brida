//
//  NombreAlmacenamientoTests.swift — fuente única del nombre visible del almacenamiento
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("NombreAlmacenamiento — fuente única del nombre visible", .estadoDePruebaPropio)
struct NombreAlmacenamientoTests {
    @Test("Sin troncal configurado devuelve las formas genéricas con concordancia y contracciones")
    func sinTroncalConfigurado() {
        let nombre = NombreAlmacenamiento(configuracion: ConfiguracionAlmacenamiento())

        #expect(nombre.nombreTroncal == nil)
        #expect(!nombre.tieneTroncal)
        #expect(nombre.enFrase == "el almacenamiento de datos")
        #expect(nombre.titulo == "Almacenamiento de datos")
        #expect(nombre.alInicio == "El almacenamiento de datos")
        #expect(nombre.en == "en el almacenamiento de datos")
        #expect(nombre.a == "al almacenamiento de datos")
        #expect(nombre.de == "del almacenamiento de datos")
    }

    @Test("Con troncal configurado usa su nombre en todas las posiciones sin artículo innecesario")
    func conTroncalConfigurado() {
        let configuracion = ConfiguracionAlmacenamiento(
            troncal: AsignacionVolumen(
                uuid: "vol-datos-1",
                nombre: "DiscoTrabajo",
                ruta: "/Volumes/DiscoTrabajo"
            )
        )
        let nombre = NombreAlmacenamiento(configuracion: configuracion)

        #expect(nombre.nombreTroncal == "DiscoTrabajo")
        #expect(nombre.tieneTroncal)
        #expect(nombre.enFrase == "DiscoTrabajo")
        #expect(nombre.titulo == "DiscoTrabajo")
        #expect(nombre.alInicio == "DiscoTrabajo")
        #expect(nombre.en == "en DiscoTrabajo")
        #expect(nombre.a == "a DiscoTrabajo")
        #expect(nombre.de == "de DiscoTrabajo")
    }

    @Test("Recorta espacios del nombre del troncal y trata un nombre en blanco como ausente")
    func normalizaEspaciosYVacios() {
        let conEspacios = NombreAlmacenamiento(
            configuracion: ConfiguracionAlmacenamiento(
                troncal: AsignacionVolumen(uuid: "v1", nombre: "  NAS Estudio \n", ruta: "/Volumes/NAS")
            )
        )
        #expect(conEspacios.nombreTroncal == "NAS Estudio")
        #expect(conEspacios.titulo == "NAS Estudio")
        #expect(conEspacios.a == "a NAS Estudio")
        #expect(conEspacios.de == "de NAS Estudio")

        let enBlanco = NombreAlmacenamiento(
            configuracion: ConfiguracionAlmacenamiento(
                troncal: AsignacionVolumen(uuid: "v2", nombre: "   \n\t ", ruta: "/Volumes/Vacio")
            )
        )
        #expect(enBlanco.nombreTroncal == nil)
        #expect(!enBlanco.tieneTroncal)
        #expect(enBlanco.enFrase == "el almacenamiento de datos")
        #expect(enBlanco.titulo == "Almacenamiento de datos")
    }

    @Test("El principal leído del archivo conserva su identidad: así se sabe si es este Mac",
          arguments: [("/", true), ("/Volumes/DatosPrueba", false)])
    func leidoConservaIdentidadYRuta(ruta: String, esEsteMac: Bool) throws {
        let archivo = FileManager.default.temporaryDirectory.appendingPathComponent("nombre-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: archivo) }
        try Data(#"{"version": 1, "troncal": {"uuid": "AABB-CCDD", "nombre": "Principal", "ruta": "\#(ruta)"}}"#.utf8)
            .write(to: archivo)
        let leido = NombreAlmacenamiento.desde(url: archivo)
        #expect(leido.idTroncal == "AABB-CCDD")
        #expect(leido.rutaTroncal == ruta)
        #expect(leido.estaEnEsteMac == esEsteMac)
    }

    @Test("Recién estrenada, la app sabe por la biblioteca elegida si el almacén es este Mac", arguments: [
        ("/Users/persona/Brida/AI", true), ("~/Brida/AI", true), ("/Volumes/DatosPrueba/AI", false), ("", false),
    ])
    func bibliotecaSinPrincipalElegido(biblioteca: String, esEsteMac: Bool) throws {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("nombre-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacenamiento = carpeta.appendingPathComponent("almacenamiento.json")
        let raices = carpeta.appendingPathComponent("raices.json")
        try JSONEncoder().encode(["nvme": biblioteca]).write(to: raices)

        let estrenada = NombreAlmacenamiento.desde(url: almacenamiento, raices: raices)
        #expect(estrenada.estaEnEsteMac == esEsteMac)
        #expect(estrenada.tieneTroncal == esEsteMac)
        #expect((CondicionGlobal.desde(detalle: "fallo(codigo: no_montado)", almacenamiento: estrenada) == nil) == esEsteMac)

        try Data(#"{"version": 1, "troncal": {"uuid": "u-1", "nombre": "Elegido", "ruta": "/Volumes/Elegido"}}"#.utf8)
            .write(to: almacenamiento)
        #expect(NombreAlmacenamiento.desde(url: almacenamiento, raices: raices).titulo == "Elegido")
    }

    @Test("Lee desde almacenamiento.json reutilizando el lector existente y tolera archivo ausente")
    func lecturaDesdeArchivo() throws {
        let carpeta = FileManager.default.temporaryDirectory.standardizedFileURL
            .appendingPathComponent("nombre-almac-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }

        let ausente = carpeta.appendingPathComponent("ausente.json")
        #expect(NombreAlmacenamiento.desde(url: ausente).titulo == "Almacenamiento de datos")

        let archivo = carpeta.appendingPathComponent("almacenamiento.json")
        let conTroncal = ConfiguracionAlmacenamiento(
            troncal: AsignacionVolumen(uuid: "u-1", nombre: "Archivo Externo", ruta: "/Volumes/Archivo Externo")
        )
        try conTroncal.codificar().write(to: archivo, options: .atomic)
        let leido = NombreAlmacenamiento.desde(url: archivo)
        #expect(leido.titulo == "Archivo Externo")
        #expect(leido.de == "de Archivo Externo")

        let sinTroncal = ConfiguracionAlmacenamiento()
        try sinTroncal.codificar().write(to: archivo, options: .atomic)
        let leidoVacio = NombreAlmacenamiento.desde(url: archivo)
        #expect(leidoVacio.titulo == "Almacenamiento de datos")
        #expect(leidoVacio.de == "del almacenamiento de datos")
    }

    @Test("La sección y los textos de error reflejan tanto el troncal como la forma genérica")
    @MainActor
    func textosDeSeccionYErrorConYSinTroncal() throws {
        let seccion = try #require(Seccion.todasPorId["almacenamiento"])
        let conTroncal = NombreAlmacenamiento(nombreTroncal: "SSD Estudio")
        let sinTroncal = NombreAlmacenamiento(nombreTroncal: nil)

        #expect(seccion.titulo == "Almacenamiento", "la sección se llama igual tenga el nombre que tenga el disco")

        #expect(AlmacenApp.textoAlmacenamiento(ErrorLocal.ausente("almacenamiento.json"), almacenamiento: conTroncal)
                == "El desglose de SSD Estudio todavía no existe.")
        #expect(AlmacenApp.textoAlmacenamiento(ErrorLocal.ausente("almacenamiento.json"), almacenamiento: sinTroncal)
                == "El desglose del almacenamiento de datos todavía no existe.")
        #expect(AlmacenApp.textoAlmacenamiento(ErrorLocal.formatoInvalido("almacenamiento.json"), almacenamiento: conTroncal)
                == "El desglose de SSD Estudio no es legible.")
        #expect(AlmacenApp.textoAlmacenamiento(ErrorLocal.formatoInvalido("almacenamiento.json"), almacenamiento: sinTroncal)
                == "El desglose del almacenamiento de datos no es legible.")
    }

    @Test("SaludInicio y DatosPanel usan el nombre resuelto en tarjeta y leyenda de disco")
    func saludYDatosPanelUsanNombreAlmacenamiento() throws {
        let estado = try Fixture.decodificar(RespuestaEstadoApp.self, "estado_app_exito")
        let motores = try Fixture.decodificar(RespuestaMotores.self, "motores_exito")
        let harnesses = try Fixture.decodificar(RespuestaHarnesses.self, "harnesses_exito")
        let actividad = try Fixture.decodificar(RespuestaActividad.self, "actividad_exito")
        let disco = try JSONDecoder().decode(
            DatosDisco.self,
            from: Data(#"{"libre_gib":400,"total_gib":1000,"fecha":1764000000}"#.utf8)
        )

        let conTroncal = NombreAlmacenamiento(nombreTroncal: "Red Mac")
        let saludCon = EnsambladorSalud.construir(
            estado: estado, motores: motores, harnesses: harnesses, actividad: actividad,
            disco: disco, vigilante: nil, nombreAlmacenamiento: conTroncal)
        let tarjetaCon = try #require(saludCon.tarjetas.first { $0.id == "almacenamiento" })
        #expect(tarjetaCon.titulo == "Red Mac")
        // El detalle no repite el título: solo la cifra total.
        #expect(!tarjetaCon.detalle.contains("Red Mac"))
        #expect(tarjetaCon.detalle == "De 1,07 TB totales.")
        let panelCon = DatosPanel.construir(salud: saludCon, modelos: .leidos([]), pruebas: [], nombreAlmacenamiento: conTroncal)
        #expect(panelCon.puntosMemoria.first { $0.id == "disco" }?.etiqueta == "Red Mac usado")

        let sinTroncal = NombreAlmacenamiento(nombreTroncal: nil)
        let saludSin = EnsambladorSalud.construir(
            estado: estado, motores: motores, harnesses: harnesses, actividad: actividad,
            disco: disco, vigilante: nil, nombreAlmacenamiento: sinTroncal)
        let tarjetaSin = try #require(saludSin.tarjetas.first { $0.id == "almacenamiento" })
        #expect(tarjetaSin.titulo == "Almacenamiento de datos")
        #expect(!tarjetaSin.detalle.contains("Almacenamiento de datos"))
        let panelSin = DatosPanel.construir(salud: saludSin, modelos: .leidos([]), pruebas: [], nombreAlmacenamiento: sinTroncal)
        #expect(panelSin.puntosMemoria.first { $0.id == "disco" }?.etiqueta == "Almacenamiento de datos usado")
    }
}

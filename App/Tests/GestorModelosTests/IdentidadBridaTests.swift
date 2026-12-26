//
//  IdentidadBridaTests.swift — el identificador sellado y lo que se guardó con otros nombres
//

import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite(.estadoDePruebaPropio)
struct IdentidadBridaTests {
    @Test("Sin sellar o mal escrito vale el del proyecto; sellado, el suyo")
    func base() {
        #expect(IdentidadBrida.base(info: [:]) == "dev.swon.brida")
        #expect(IdentidadBrida.base(info: ["BridaIdentificador": "org.ejemplo.brida"]) == "org.ejemplo.brida")
        for malo in ["", "brida", "org..brida", "../brida", "org.ejemplo.bri da"] {
            #expect(IdentidadBrida.base(info: ["BridaIdentificador": malo]) == IdentidadBrida.porOmision, "\(malo)")
        }
        // El del paquete no cuenta: una copia de pruebas no puede pasar por la instalada.
        #expect(IdentidadBrida.base(info: ["CFBundleIdentifier": "org.ejemplo.brida.pruebas.2"]) == IdentidadBrida.porOmision)
    }

    @Test("Una copia de pruebas o de capturas no es la instalada: ni barra, ni llavero")
    func lasCopiasNoSonLaInstalada() {
        for copia in [IdentidadBrida.pruebas, IdentidadBrida.pruebas + ".2", IdentidadBrida.prefijoCapturas + "a"] {
            #expect(!PoliticaAyudanteBarra.esAppCanonica(identificadorApp: copia), "\(copia)")
            #expect(SeleccionAlmacenFirmaBrida.modo(
                bundleIdentifier: copia, rutaEjecutable: "/Applications/Brida.app/Contents/MacOS/Brida",
                rutasInstaladas: ["/Applications/Brida.app/Contents/MacOS/Brida"], argumentos: ["Brida"],
                procesoPrueba: false,
                firma: FirmaEjecutableBrida(identificador: copia, esAdHoc: false, hoja: nil, valida: true,
                                            equipo: "ABCDE12345", sellada: .equipo("ABCDE12345"))) == .aislado, "\(copia)")
        }
        #expect(PoliticaAyudanteBarra.esAppCanonica(identificadorApp: IdentidadBrida.aplicacion))
    }
}

@Suite(.estadoDePruebaPropio)
struct NombresAnterioresTests {
    private let nombres = NombresAnteriores(almacenamiento: "disco-antiguo", carpetaDatos: "DATOS_ANTIGUOS/Brida")

    private func conPreferencias(_ cuerpo: (UserDefaults, String) throws -> Void) throws {
        try cuerpo(DefaultsDePrueba.nuevo(), "brida.pruebas.mudanza")
    }

    @Test("Lo guardado con el nombre anterior pasa al vigente sin perder nada")
    func mudaPreferencias() throws {
        try conPreferencias { defaults, dominio in
            var sesion = EstadoRestauracion()
            sesion.consultaInventario = "/Volumes/DiscoTrabajo/disco-antiguo y disco-antiguo"
            let datosSesion = try #require(sesion.codificada())
            var crudo = try #require(try JSONSerialization.jsonObject(with: datosSesion) as? [String: Any])
            crudo["seccion"] = "disco-antiguo"
            defaults.set(try JSONSerialization.data(withJSONObject: crudo), forKey: EstadoRestauracion.clave)
            defaults.set("disco-antiguo", forKey: Navegacion.clavePersistida)
            defaults.set(true, forKey: "b4.disco-antiguo.filtros.plegada")
            defaults.set("lista", forKey: "vista.disco-antiguo.modo")
            defaults.set(try JSONSerialization.data(withJSONObject: ["ver.seccion.disco-antiguo": ["tecla": "k"]]),
                         forKey: "atajos")
            defaults.set("Disco disco-antiguo", forKey: "nota")

            #expect(nombres.mudarPreferencias(defaults, dominio: dominio) == 5)

            #expect(Navegacion.restaurarSeccion(defaults: defaults).id == "almacenamiento")
            #expect(defaults.string(forKey: Navegacion.clavePersistida) == "almacenamiento")
            #expect(defaults.bool(forKey: "b4.almacenamiento.filtros.plegada"))
            #expect(defaults.string(forKey: "vista.almacenamiento.modo") == "lista")
            #expect(defaults.object(forKey: "vista.disco-antiguo.modo") == nil)
            let atajos = try #require(defaults.data(forKey: "atajos"))
            let mapa = try JSONSerialization.jsonObject(with: atajos) as? [String: Any]
            #expect(mapa?.keys.sorted() == ["ver.seccion.almacenamiento"])
            // Una frase o una ruta que lo contiene no es un identificador.
            #expect(defaults.string(forKey: "nota") == "Disco disco-antiguo")
            let restaurada = EstadoRestauracion.decodificar(defaults.data(forKey: EstadoRestauracion.clave))
            #expect(restaurada.consultaInventario == "/Volumes/DiscoTrabajo/disco-antiguo y disco-antiguo")

            #expect(nombres.mudarPreferencias(defaults, dominio: dominio) == 0, "la segunda vez no hay nada que mudar")
        }
    }

    @Test("Lo que ya se eligió con el nombre vigente manda sobre lo anterior")
    func loVigenteManda() throws {
        try conPreferencias { defaults, dominio in
            defaults.set("rejilla", forKey: "vista.almacenamiento.modo")
            defaults.set("lista", forKey: "vista.disco-antiguo.modo")
            nombres.mudarPreferencias(defaults, dominio: dominio)
            #expect(defaults.string(forKey: "vista.almacenamiento.modo") == "rejilla")
            #expect(defaults.object(forKey: "vista.disco-antiguo.modo") == nil)
        }
    }

    @Test("Sin nombres anteriores no se toca ninguna preferencia")
    func sinNombresNoTocaNada() throws {
        try conPreferencias { defaults, dominio in
            defaults.set("disco-antiguo", forKey: "seccion")
            #expect(NombresAnteriores.leer(nil).mudarPreferencias(defaults, dominio: dominio) == 0)
            #expect(defaults.string(forKey: "seccion") == "disco-antiguo")
        }
    }

    @Test("Un enlace antiguo a la sección de almacenamiento la abre")
    func enlaceAntiguo() {
        #expect(nombres.seccionVigente("disco-antiguo") == "almacenamiento")
        #expect(nombres.seccionVigente("motores") == "motores")
        #expect(EnlaceBrida.parsear("brida://seccion/disco-antiguo", anteriores: nombres)
                == .success(.seccion(.almacenamiento)))
        #expect(EnlaceBrida.parsear("brida://seccion/disco-antiguo", anteriores: NombresAnteriores())
                == .failure(.seccionDesconocida("disco-antiguo")))
    }

    @Test("Un Atajo de macOS guardado con el nombre anterior sigue abriendo la sección")
    @MainActor func atajoAntiguo() {
        let destino = DestinoIntentsBrida.seccion("disco-antiguo")
        #expect(destino.url(anteriores: nombres)?.absoluteString == "brida://seccion/almacenamiento")
        #expect(destino.url(anteriores: NombresAnteriores()) == nil)
    }

    @Test("La instantánea guardada con el nombre anterior se lee hasta que hay una nueva")
    func instantaneaAnterior() async throws {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("instantanea-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let vieja = AlmacenInstantaneaSeccion<String>(url: carpeta.appendingPathComponent("disco-antiguo-v1.json"))
        try await vieja.escribir("antes", ahora: Date(timeIntervalSince1970: 1_000), generacion: 1)
        let nueva = AlmacenInstantaneaSeccion<String>(
            url: carpeta.appendingPathComponent("almacenamiento-v1.json"), nombreAnterior: "disco-antiguo-v1.json")
        #expect(nueva.leer()?.0 == "antes")
        try await nueva.escribir("ahora", ahora: Date(timeIntervalSince1970: 2_000), generacion: 2)
        #expect(nueva.leer()?.0 == "ahora")
    }

    @Test("Las exportaciones van a la carpeta de Brida o a la que ya existía")
    func carpetaDeExportaciones() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("exportaciones-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let vigente = raiz.appendingPathComponent("Brida/exportaciones").path
        #expect(ExportacionActividad.carpetaPorDefecto(raiz: raiz, anteriores: nombres) == vigente)
        #expect(try FileManager.default.contentsOfDirectory(atPath: raiz.path).isEmpty, "no crea nada")
        let anterior = raiz.appendingPathComponent("DATOS_ANTIGUOS/Brida/exportaciones", isDirectory: true)
        try FileManager.default.createDirectory(at: anterior, withIntermediateDirectories: true)
        #expect(ExportacionActividad.carpetaPorDefecto(raiz: raiz, anteriores: nombres) == anterior.path)
        #expect(ExportacionActividad.carpetaPorDefecto(raiz: raiz, anteriores: NombresAnteriores()) == vigente)
    }
}

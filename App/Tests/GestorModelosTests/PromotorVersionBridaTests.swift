import Darwin
import Foundation
import Testing
@testable import GestorModelos

/// App instalada y copia preparada en una carpeta temporal propia; ninguna prueba toca otra cosa.
private nonisolated struct EscenarioPromocion {
    let base: URL
    let destino: URL
    let origen: URL
    var raiz: URL { base.appendingPathComponent("actualizaciones", isDirectory: true) }
    /// Huella de la copia preparada tal y como está ahora; vacía si no está firmada.
    var huella: String { PromotorVersionBrida.huella(de: origen) ?? "" }

    init(fallaEnDefinitiva: Bool = false) throws {
        base = EntornoActualizacion.raizTemporal
            .appendingPathComponent("promotor-\(UUID().uuidString)", isDirectory: true)
        destino = try AppDePrueba.crear(en: base.appendingPathComponent("instalada"), version: "1.3.0")
        origen = try AppDePrueba.crear(en: base.appendingPathComponent("preparada"), version: "1.4.0",
                                       fallaEnDefinitiva: fallaEnDefinitiva)
    }

    func promotor(_ alPasar: @escaping @Sendable (PromotorVersionBrida.Punto) throws -> Void = { _ in })
        -> PromotorVersionBrida {
        PromotorVersionBrida(identificadorEsperado: AppDePrueba.identificador,
                             argumentoAutocomprobacion: "--autocomprobacion-instalacion",
                             raiz: raiz, tiempoAutocomprobacion: 10, alPasar: alPasar)
    }

    func hermanos() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: destino.deletingLastPathComponent().path).sorted()
    }

    /// Reproduce el arranque de una app que se quedó sin poder abrirse después de instalarse.
    func estropearInstalada() throws {
        try Data("#!/bin/sh\nexit 3\n".utf8).write(to: destino.appendingPathComponent("Contents/MacOS/Brida"))
    }

    func borrar() { try? FileManager.default.removeItem(at: base) }
}

private nonisolated struct Corte: Error {}

@Suite("Actualización de Brida como una sola transacción", .fueraDelGrupoCooperativo, .estadoDePruebaPropio)
nonisolated struct PromotorVersionBridaTests {
    @Test("Un corte en cualquier punto deja una versión completa y el arranque la cierra",
          arguments: PromotorVersionBrida.Punto.allCases)
    func corte(en punto: PromotorVersionBrida.Punto) throws {
        let escenario = try EscenarioPromocion()
        defer { escenario.borrar() }
        #expect(throws: Corte.self) {
            try escenario.promotor { if $0 == punto { throw Corte() } }
                .promover(desde: escenario.origen, hacia: escenario.destino, huella: escenario.huella, firmaDelProyecto: true)
        }
        let yaIntercambiada = punto == .intercambiada || punto == .validada
        #expect(AppDePrueba.version(escenario.destino) == (yaIntercambiada ? "1.4.0" : "1.3.0"))

        let esperado: PromotorVersionBrida.Recuperacion = switch punto {
        case .candidataValidada: .nada
        case .diarioEscrito: .sinInstalar
        case .intercambiada, .validada: .completada(desde: "1.3.0")
        }
        #expect(try escenario.promotor().recuperar(destino: escenario.destino) == esperado)
        #expect(AppDePrueba.version(escenario.destino) == (yaIntercambiada ? "1.4.0" : "1.3.0"))
        #expect(try escenario.promotor().recuperar(destino: escenario.destino) == .nada, "Solo se recupera una vez")

        #expect(try escenario.hermanos() == ["Brida.app"], "No queda copia de la versión que no se usa")
    }

    @Test("Abrir otra copia de Brida no cierra la actualización que esta dejó a medias")
    func otraCopia() throws {
        let escenario = try EscenarioPromocion()
        defer { escenario.borrar() }
        let otra = try AppDePrueba.crear(en: escenario.base.appendingPathComponent("otra"), version: "1.3.0")
        #expect(throws: Corte.self) {
            try escenario.promotor { if $0 == .intercambiada { throw Corte() } }
                .promover(desde: escenario.origen, hacia: escenario.destino, huella: escenario.huella, firmaDelProyecto: true)
        }
        try escenario.estropearInstalada()
        #expect(try escenario.promotor().recuperar(destino: otra) == .nada)
        #expect(try escenario.promotor().recuperar(destino: escenario.destino) == .revertida(version: "1.4.0"))
        #expect(AppDePrueba.version(escenario.destino) == "1.3.0")
        #expect(AppDePrueba.version(otra) == "1.3.0")
    }

    @Test("Mientras quede el diario, el barrido no borra la anterior")
    func anteriorConservada() throws {
        let escenario = try EscenarioPromocion()
        defer { escenario.borrar() }
        #expect(throws: Corte.self) {
            try escenario.promotor { if $0 == .intercambiada { throw Corte() } }
                .promover(desde: escenario.origen, hacia: escenario.destino, huella: escenario.huella, firmaDelProyecto: true)
        }
        let promotor = escenario.promotor(), carpeta = escenario.destino.deletingLastPathComponent()
        let barrer = {
            promotor.barrer(destino: escenario.destino, descargas: escenario.base.appendingPathComponent("no"),
                            registros: escenario.base.appendingPathComponent("no"), ahora: Date().addingTimeInterval(3700))
        }
        #expect(barrer().isEmpty)
        let oculta = try #require(try escenario.hermanos().first { $0.hasPrefix(".") })
        #expect(AppDePrueba.version(carpeta.appendingPathComponent(oculta)) == "1.3.0")

        #expect(try promotor.recuperar(destino: escenario.destino) == .completada(desde: "1.3.0"))

        // Sin diario, una copia oculta y vieja sí es un resto.
        let resto = TemporalesActualizacion.hermano(de: escenario.destino)
        try FileManager.default.createDirectory(at: resto, withIntermediateDirectories: false)
        #expect(barrer().map(\.lastPathComponent) == [resto.lastPathComponent])
    }

    @Test("Si tras el corte la nueva no funciona, el arranque devuelve la anterior completa")
    func recuperacionRevierte() throws {
        let escenario = try EscenarioPromocion()
        defer { escenario.borrar() }
        #expect(throws: Corte.self) {
            try escenario.promotor { if $0 == .intercambiada { throw Corte() } }
                .promover(desde: escenario.origen, hacia: escenario.destino, huella: escenario.huella, firmaDelProyecto: true)
        }
        try escenario.estropearInstalada()
        #expect(try escenario.promotor().recuperar(destino: escenario.destino) == .revertida(version: "1.4.0"))
        #expect(AppDePrueba.version(escenario.destino) == "1.3.0")
        #expect(try escenario.promotor().recuperar(destino: escenario.destino) == .nada)
    }

    @Test("Una instalación hecha después del corte manda y no queda nada de la anterior")
    func instalacionPosterior() throws {
        let escenario = try EscenarioPromocion()
        defer { escenario.borrar() }
        #expect(throws: Corte.self) {
            try escenario.promotor { if $0 == .intercambiada { throw Corte() } }
                .promover(desde: escenario.origen, hacia: escenario.destino, huella: escenario.huella, firmaDelProyecto: true)
        }
        try FileManager.default.removeItem(at: escenario.destino)
        _ = try AppDePrueba.crear(en: escenario.destino.deletingLastPathComponent(), version: "1.5.0")
        #expect(try escenario.promotor().recuperar(destino: escenario.destino) == .nada)
        #expect(AppDePrueba.version(escenario.destino) == "1.5.0")
        #expect(try escenario.hermanos() == ["Brida.app"])
    }

    @Test("Nunca falta la app instalada: solo hay un cambio y es un intercambio")
    func destinoSiemprePresente() throws {
        let escenario = try EscenarioPromocion()
        defer { escenario.borrar() }
        let destino = escenario.destino
        let resultado = try escenario.promotor { _ in
            #expect(AppDePrueba.version(destino) != nil)
        }.promover(desde: escenario.origen, hacia: destino, huella: escenario.huella, firmaDelProyecto: true)
        #expect(AppDePrueba.version(destino) == "1.4.0")
        #expect(AppDePrueba.version(resultado.anterior) == "1.3.0")
        #expect(try escenario.hermanos().count == 2)
    }

    @Test("Si la instalada desaparece mientras se prepara la nueva, no se instala nada")
    func destinoBorradoDesdeFuera() throws {
        let escenario = try EscenarioPromocion()
        defer { escenario.borrar() }
        try FileManager.default.removeItem(at: escenario.destino)
        #expect(throws: ErrorActualizacionBrida.promocionFallida) {
            try escenario.promotor().promover(desde: escenario.origen, hacia: escenario.destino, huella: escenario.huella, firmaDelProyecto: true)
        }
        #expect(try escenario.hermanos().isEmpty)
    }

    @Test("Dos actualizaciones a la vez: la segunda no toca nada")
    func candado() throws {
        let escenario = try EscenarioPromocion()
        defer { escenario.borrar() }
        try FileManager.default.createDirectory(at: escenario.raiz, withIntermediateDirectories: true)
        let descriptor = open(escenario.raiz.appendingPathComponent(".promocion.lock").path, O_CREAT | O_RDWR, 0o600)
        defer { close(descriptor) }
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        #expect(throws: ErrorActualizacionBrida.promocionEnCurso) {
            try escenario.promotor().promover(desde: escenario.origen, hacia: escenario.destino, huella: escenario.huella, firmaDelProyecto: true)
        }
        #expect(try escenario.hermanos() == ["Brida.app"])
    }

    @Test("Un diario que apunta fuera de los hermanos de la app no mueve ni borra nada")
    func diarioAjeno() throws {
        let escenario = try EscenarioPromocion()
        defer { escenario.borrar() }
        let ajena = try AppDePrueba.crear(en: escenario.base.appendingPathComponent("ajena"), version: "9.9.9")
        try FileManager.default.createDirectory(at: escenario.raiz, withIntermediateDirectories: true)
        let diario: [String: Any] = [
            "destino": escenario.destino.path, "temporal": "../ajena/Brida.app",
            "inodoAnterior": 1, "inodoNueva": 2, "huellaNueva": "", "versionAnterior": "1.3.0", "versionNueva": "1.4.0",
            "aperturas": 0,
        ]
        try JSONSerialization.data(withJSONObject: diario)
            .write(to: escenario.promotor().rutaDiario(de: escenario.destino))
        #expect(try escenario.promotor().recuperar(destino: escenario.destino) == .nada)
        #expect(AppDePrueba.version(ajena) == "9.9.9")
        #expect(AppDePrueba.version(escenario.destino) == "1.3.0")
    }

    @Test("Una versión firmada por otro origen se rechaza sin llegar a ejecutarse")
    func otroOrigen() throws {
        let escenario = try EscenarioPromocion()
        defer { escenario.borrar() }
        let testigo = escenario.base.appendingPathComponent("ejecutada")
        try Data("#!/bin/sh\ntouch '\(testigo.path)'\n".utf8)
            .write(to: escenario.origen.appendingPathComponent("Contents/MacOS/Brida"))
        try firmar(escenario.origen)
        // Con requisito propio, la instalada exige continuidad; la preparada solo tiene firma local.
        try firmar(escenario.destino, requisito: "designated => info[CFBundleShortVersionString] = \"1.3.0\"")
        #expect(throws: ErrorActualizacionBrida.firmaDeOtroOrigen) {
            try escenario.promotor().promover(desde: escenario.origen, hacia: escenario.destino, huella: escenario.huella, firmaDelProyecto: true)
        }
        #expect(!FileManager.default.fileExists(atPath: testigo.path))
        #expect(AppDePrueba.version(escenario.destino) == "1.3.0")
        #expect(try escenario.hermanos() == ["Brida.app"])

        try firmar(escenario.destino)
        _ = try escenario.promotor().promover(desde: escenario.origen, hacia: escenario.destino, huella: escenario.huella, firmaDelProyecto: true)
        #expect(FileManager.default.fileExists(atPath: testigo.path), "El testigo tiene que detectar la ejecución")
    }

    @Test("Una instalación sin certificado acepta la versión siguiente con requisito de certificado")
    func instaladaSinCertificadoRecibeFirmada() throws {
        let escenario = try EscenarioPromocion()
        defer { escenario.borrar() }
        try firmar(escenario.origen, requisito: Self.requisitoConCertificado)
        let resultado = try escenario.promotor().promover(desde: escenario.origen, hacia: escenario.destino, huella: escenario.huella, firmaDelProyecto: true)
        #expect(AppDePrueba.version(escenario.destino) == "1.4.0")
        #expect(AppDePrueba.version(resultado.anterior) == "1.3.0")
    }

    @Test("Una instalación con requisito de certificado rechaza una versión sin certificado")
    func instaladaConCertificadoRechazaSinCertificado() throws {
        let escenario = try EscenarioPromocion()
        defer { escenario.borrar() }
        let testigo = escenario.base.appendingPathComponent("ejecutada")
        try Data("#!/bin/sh\ntouch '\(testigo.path)'\n".utf8)
            .write(to: escenario.origen.appendingPathComponent("Contents/MacOS/Brida"))
        try firmar(escenario.origen)
        try firmar(escenario.destino, requisito: Self.requisitoConCertificado)
        #expect(throws: ErrorActualizacionBrida.firmaDeOtroOrigen) {
            try escenario.promotor().promover(desde: escenario.origen, hacia: escenario.destino, huella: escenario.huella, firmaDelProyecto: true)
        }
        #expect(!FileManager.default.fileExists(atPath: testigo.path))
        #expect(AppDePrueba.version(escenario.destino) == "1.3.0")
        #expect(try escenario.hermanos() == ["Brida.app"])
    }

    @Test("Una copia preparada que cambió después de verificarla no se ejecuta ni se instala, aunque esté bien firmada")
    func copiaCambiadaTrasVerificar() throws {
        let escenario = try EscenarioPromocion()
        defer { escenario.borrar() }
        let verificada = escenario.huella
        let testigo = escenario.base.appendingPathComponent("ejecutada")
        try Data("#!/bin/sh\ntouch '\(testigo.path)'\n".utf8)
            .write(to: escenario.origen.appendingPathComponent("Contents/MacOS/Brida"))
        try firmar(escenario.origen)
        #expect(throws: ErrorActualizacionBrida.copiaCambiada) {
            try escenario.promotor().promover(desde: escenario.origen, hacia: escenario.destino, huella: verificada, firmaDelProyecto: true)
        }
        #expect(!FileManager.default.fileExists(atPath: testigo.path))
        #expect(AppDePrueba.version(escenario.destino) == "1.3.0")
        #expect(try escenario.hermanos() == ["Brida.app"])
    }

    @Test("Si tras un corte la instalada no es la copia verificada, el arranque devuelve la anterior")
    func recuperacionConCopiaCambiada() throws {
        let escenario = try EscenarioPromocion()
        defer { escenario.borrar() }
        #expect(throws: Corte.self) {
            try escenario.promotor { if $0 == .intercambiada { throw Corte() } }
                .promover(desde: escenario.origen, hacia: escenario.destino, huella: escenario.huella, firmaDelProyecto: true)
        }
        try Data("#!/bin/sh\n# otra\nexit 0\n".utf8)
            .write(to: escenario.destino.appendingPathComponent("Contents/MacOS/Brida"))
        try firmar(escenario.destino)
        #expect(try escenario.promotor().recuperar(destino: escenario.destino) == .revertida(version: "1.4.0"))
        #expect(AppDePrueba.version(escenario.destino) == "1.3.0")
    }

    @Test("Una copia preparada hace días no rebaja la versión que se instaló después", arguments: ["1.4.0", "1.5.0"])
    func sinRebajar(instaladaDespues: String) throws {
        let escenario = try EscenarioPromocion()
        defer { escenario.borrar() }
        try FileManager.default.removeItem(at: escenario.destino)
        _ = try AppDePrueba.crear(en: escenario.destino.deletingLastPathComponent(), version: instaladaDespues)
        #expect(throws: ErrorActualizacionBrida.versionNoNueva) {
            try escenario.promotor().promover(desde: escenario.origen, hacia: escenario.destino, huella: escenario.huella, firmaDelProyecto: true)
        }
        #expect(AppDePrueba.version(escenario.destino) == instaladaDespues)
        #expect(try escenario.hermanos() == ["Brida.app"])
    }

    @Test("Si macOS no deja sustituir la app, lo dice y no deja restos")
    func sustitucionBloqueada() throws {
        let escenario = try EscenarioPromocion()
        // Un archivo inmutable responde igual que el permiso de gestión de apps: EPERM.
        try #require(chflags(escenario.destino.path, UInt32(UF_IMMUTABLE)) == 0)
        defer {
            _ = chflags(escenario.destino.path, 0)
            escenario.borrar()
        }
        #expect(throws: ErrorActualizacionBrida.permisoDeApps) {
            try escenario.promotor().promover(desde: escenario.origen, hacia: escenario.destino, huella: escenario.huella, firmaDelProyecto: true)
        }
        #expect(AppDePrueba.version(escenario.destino) == "1.3.0")
        #expect(try escenario.hermanos() == ["Brida.app"])
    }

    /// Requisito de doble de certificado: no hay certificado real en las pruebas, pero la forma es la
    /// que deja una firma con identidad (certificado) y no la de una firma local por huella.
    private static let requisitoConCertificado =
        "designated => identifier \"\(AppDePrueba.identificador)\" and certificate leaf = H\"0000000000000000000000000000000000000000\""

    @Test("Si la firma de la instalada no se puede leer, no se instala nada encima")
    func firmaInstaladaIlegible() throws {
        let escenario = try EscenarioPromocion()
        defer { escenario.borrar() }
        try FileManager.default.removeItem(at: escenario.destino.appendingPathComponent("Contents/_CodeSignature"))
        let retirada = try EjecutorProcesoBrida.ejecutar(
            "/usr/bin/codesign", argumentos: ["--remove-signature", escenario.destino.path])
        try #require(retirada.codigo == 0, "\(retirada.salida)")
        #expect(throws: ErrorActualizacionBrida.firmaDeOtroOrigen) {
            try escenario.promotor().promover(desde: escenario.origen, hacia: escenario.destino, huella: escenario.huella, firmaDelProyecto: true)
        }
        #expect(AppDePrueba.version(escenario.destino) == "1.3.0")
    }

    private func firmar(_ app: URL, requisito: String? = nil) throws {
        let firma = try EjecutorProcesoBrida.ejecutar("/usr/bin/codesign", argumentos: [
            "--force", "--sign", "-", "--identifier", AppDePrueba.identificador,
        ] + (requisito.map { ["-r=\($0)"] } ?? []) + [app.path])
        try #require(firma.codigo == 0, "\(firma.salida)")
    }
}

@MainActor
@Suite("Arranque tras una actualización interrumpida", .estadoDePruebaPropio)
struct ArranqueActualizacionTests {
    private func almacen(_ escenario: EscenarioPromocion, abierta: String = "1.3.0") -> AlmacenActualizacionBrida {
        AlmacenActualizacionBrida(preferencias: DefaultsDePrueba.nuevo(), raiz: escenario.raiz,
                                  destino: escenario.destino, identificador: AppDePrueba.identificador,
                                  argumentos: ["Brida"], versionInstalada: abierta, colaboradores: .dePrueba())
    }

    @Test("Explica que la nueva no llegó a instalarse o que volvió la anterior",
          arguments: [PromotorVersionBrida.Punto.diarioEscrito, .intercambiada])
    func explica(punto: PromotorVersionBrida.Punto) async throws {
        let escenario = try EscenarioPromocion()
        defer { escenario.borrar() }
        #expect(throws: Corte.self) {
            try escenario.promotor { if $0 == punto { throw Corte() } }
                .promover(desde: escenario.origen, hacia: escenario.destino, huella: escenario.huella, firmaDelProyecto: true)
        }
        if punto == .intercambiada { try escenario.estropearInstalada() }
        // Quien se abre es la que ha quedado en su sitio.
        let almacen = almacen(escenario, abierta: punto == .intercambiada ? "1.4.0" : "1.3.0")
        await almacen.arrancar()
        let clave = punto == .diarioEscrito ? "actualizacion.error.interrumpida" : "actualizacion.error.revertida-al-arrancar"
        #expect(almacen.fase == .fallo(TextosZona02a.t(clave)))
        #expect(AppDePrueba.version(escenario.destino) == "1.3.0")
        #expect(almacen.registro.ultima?.desde == (punto == .intercambiada ? "1.3.0" : nil), "La versión con la que se sigue")
    }

    @Test("Abrir otra ventana no repite el arranque ni toca una instalación en marcha")
    func unaVezPorProceso() async throws {
        let escenario = try EscenarioPromocion()
        defer { escenario.borrar() }
        let almacen = almacen(escenario)
        await almacen.arrancar()
        #expect(throws: Corte.self) {
            try escenario.promotor { if $0 == .intercambiada { throw Corte() } }
                .promover(desde: escenario.origen, hacia: escenario.destino, huella: escenario.huella, firmaDelProyecto: true)
        }
        let antes = try escenario.hermanos()
        await almacen.arrancar()
        #expect(almacen.fase == .sinConfigurar)
        #expect(try escenario.hermanos() == antes)
    }

    @Test("Sin nada pendiente, el arranque no cambia el estado")
    func sinPendientes() async throws {
        let escenario = try EscenarioPromocion()
        defer { escenario.borrar() }
        let almacen = almacen(escenario)
        await almacen.arrancar()
        #expect(almacen.fase == .sinConfigurar)
        #expect(try escenario.hermanos() == ["Brida.app"])
    }
}

@Suite("Barrido de temporales de la actualización", .estadoDePruebaPropio)
nonisolated struct TemporalesActualizacionTests {
    @Test("Borra solo los temporales propios con más de una hora")
    func barrido() throws {
        let gestor = FileManager.default
        let base = EntornoActualizacion.raizTemporal
            .appendingPathComponent("barrido-\(UUID().uuidString)", isDirectory: true)
        defer { try? gestor.removeItem(at: base) }
        let apps = base.appendingPathComponent("apps"), descargas = base.appendingPathComponent("descargas")
        let version = descargas.appendingPathComponent("v1.4.0"), registros = base.appendingPathComponent("tmp")
        for carpeta in [apps, version, registros] {
            try gestor.createDirectory(at: carpeta, withIntermediateDirectories: true)
        }
        let app = apps.appendingPathComponent("Brida.app")
        let id = UUID().uuidString
        func archivo(_ url: URL) throws -> URL { try Data("x".utf8).write(to: url); return url }
        func carpeta(_ url: URL) throws -> URL {
            try gestor.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            return url
        }
        let propios = [
            try carpeta(TemporalesActualizacion.hermano(de: app)),
            try archivo(TemporalesActualizacion.hermano(de: version.appendingPathComponent("Brida.zip"))),
            try archivo(TemporalesActualizacion.registroDeProceso(en: registros)),
        ]
        let enlace = version.appendingPathComponent(".enlace.zip.tmp-\(id)")
        try gestor.createSymbolicLink(at: enlace, withDestinationURL: version.appendingPathComponent("Brida.zip"))
        let ajenos = [
            try carpeta(app),
            try carpeta(apps.appendingPathComponent("Brida.app.respaldo-20261201T100000Z")),
            try carpeta(apps.appendingPathComponent(".Otra.app.tmp-\(id)")),
            try archivo(apps.appendingPathComponent(".notas.tmp-borrador")),
            try archivo(version.appendingPathComponent("Brida.zip")),
            try archivo(version.appendingPathComponent("visible.tmp-\(id)")),
            try archivo(version.appendingPathComponent(".oculto")),
            try archivo(registros.appendingPathComponent("brida-actualizacion-notas.log")),
            enlace,
        ]
        let existe = { (url: URL) in (try? gestor.attributesOfItem(atPath: url.path)) != nil }

        let reciente = TemporalesActualizacion.barrer(app: app, descargas: descargas, registros: registros)
        #expect(reciente.isEmpty)
        #expect(propios.allSatisfy(existe), "Un temporal reciente puede estar en uso")

        let borrados = TemporalesActualizacion.barrer(app: app, descargas: descargas, registros: registros,
                                                      ahora: Date().addingTimeInterval(3700))
        #expect(Set(borrados.map(\.lastPathComponent)) == Set(propios.map(\.lastPathComponent)))
        #expect(!propios.contains(where: existe))
        for ajeno in ajenos { #expect(existe(ajeno), "No es un temporal propio: \(ajeno.lastPathComponent)") }
    }
}

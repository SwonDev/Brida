//
//  ActualizacionSolaTests.swift — Brida se descarga, se instala y se estrena sola, o no toca nada
//
//  Usan el mismo servidor en 127.0.0.1 y las mismas apps firmadas en un temporal que
//  `ActualizacionBridaTests`. Nada abre la Brida del Mac ni pide permisos.
//

import AppKit
import CryptoKit
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

extension ColaboradoresActualizacion {
    /// Nada en marcha y nada que abrir; cada prueba cambia lo que mira.
    static func dePrueba(
        ocupacion: @escaping @MainActor @Sendable (TimeInterval?) -> MotivoEsperaActualizacion? = { _ in nil },
        turno: MotivoEsperaActualizacion? = nil,
        descarga: @escaping @MainActor (Int?) -> MotivoEsperaActualizacion? = { _ in nil },
        relevar: @escaping @MainActor (URL) -> Void = { _ in },
        permisos: @escaping @MainActor () async -> [PermisoBrida] = { [] },
        otraAbierta: @escaping @MainActor @Sendable () -> Bool = { false }
    ) -> ColaboradoresActualizacion {
        ColaboradoresActualizacion(
            reposo: 600, estreno: .zero, ocupacion: ocupacion, otraAbierta: otraAbierta,
            pedirTurno: {
                if let turno { return .ocupado(turno) }
                return await TurnoActualizacion.pedir(orden: TurnoFalso.libre)
            },
            descarga: descarga, relevar: relevar, permisos: permisos, anotar: { _ in true })
    }
}

/// Guiones que contestan como `brida-turno`.
private enum TurnoFalso {
    static let libre = guion("libre", #"echo '{"libre": true, "motivo": null}'; cat > /dev/null"#)

    static func guion(_ nombre: String, _ cuerpo: String) -> URL {
        let ruta = EntornoActualizacion.raizTemporal.appendingPathComponent("turno-\(nombre)-\(getpid()).sh")
        try? Data("#!/bin/sh\n\(cuerpo)\n".utf8).write(to: ruta)
        _ = chmod(ruta.path, 0o755)
        return ruta
    }
}

@Suite("Descarga que sigue donde se quedó", .estadoDePruebaPropio)
struct DescargaReanudableTests {
    private let contenido = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })

    private func conServidor(_ prueba: (ServidorFixtureReleases, URL, URL) async throws -> Void) async throws {
        let servidor = try ServidorFixtureReleases()
        let base = try await servidor.iniciar()
        let carpeta = EntornoActualizacion.raizTemporal.appendingPathComponent("reanudar-\(UUID().uuidString)")
        defer {
            servidor.detener()
            try? FileManager.default.removeItem(at: carpeta)
        }
        try await prueba(servidor, base.appendingPathComponent("Brida.zip"), carpeta.appendingPathComponent("Brida.zip"))
    }

    private func descargar(_ url: URL, _ destino: URL, tamano: Int? = nil) async throws {
        try await ClienteReleasesGitHub().descargar(url, a: destino, tamano: tamano ?? contenido.count, enSegundoPlano: true)
    }

    private func publicar(_ servidor: ServidorFixtureReleases, _ datos: Data, marca: String, corte: Int? = nil) {
        servidor.registrar(ruta: "/Brida.zip", respuesta: .init(estado: 200, tipo: "application/zip", cuerpo: datos,
                                                                retrasoCierre: corte == nil ? 0 : 0.5, marca: marca,
                                                                cortarTras: corte))
    }

    @Test("Tras un corte pide solo lo que falta y el archivo queda entero")
    func sigue() async throws {
        try await conServidor { servidor, url, destino in
            publicar(servidor, contenido, marca: "\"a\"", corte: 120_000)
            await #expect(throws: (any Error).self) { try await descargar(url, destino) }
            #expect(!FileManager.default.fileExists(atPath: destino.path))
            let recibido = try Data(contentsOf: destino.appendingPathExtension("parcial")).count
            #expect(recibido > 0 && recibido <= 120_000)

            publicar(servidor, contenido, marca: "\"a\"")
            try await descargar(url, destino)
            #expect(servidor.tramos == ["bytes=\(recibido)-"])
            #expect(try Data(contentsOf: destino) == contenido)
            #expect(try FileManager.default.contentsOfDirectory(atPath: destino.deletingLastPathComponent().path) == ["Brida.zip"])
        }
    }

    @Test("Si el archivo del servidor ha cambiado, empieza de cero y no mezcla los dos")
    func cambiado() async throws {
        try await conServidor { servidor, url, destino in
            publicar(servidor, contenido, marca: "\"a\"", corte: 90_000)
            await #expect(throws: (any Error).self) { try await descargar(url, destino) }
            let otro = Data(contenido.reversed())
            publicar(servidor, otro, marca: "\"b\"")
            try await descargar(url, destino)
            #expect(servidor.tramos.count == 1)
            #expect(try Data(contentsOf: destino) == otro)
        }
    }

    @Test("Un archivo mayor que el publicado no se guarda, y uno menor no se da por bueno")
    func tamano() async throws {
        try await conServidor { servidor, url, destino in
            publicar(servidor, contenido, marca: "\"a\"")
            for tamano in [contenido.count - 1, contenido.count + 1] {
                await #expect(throws: ErrorActualizacionBrida.descargaFallida) { try await descargar(url, destino, tamano: tamano) }
                #expect(!FileManager.default.fileExists(atPath: destino.path))
            }
        }
    }
}

@Suite("La versión nueva se estrena vigilada por la anterior", .estadoDePruebaPropio)
struct RelevoBridaTests {
    private struct Escenario {
        let base: URL, destino: URL
        var promotor: PromotorVersionBrida {
            PromotorVersionBrida(identificadorEsperado: AppDePrueba.identificador, argumentoAutocomprobacion: "--x",
                                 raiz: base.appendingPathComponent("actualizaciones"))
        }
        var registro: RegistroActualizacionBrida { RegistroActualizacionBrida(raiz: promotor.raiz) }

        /// 1.3.0 sustituida por 1.4.0, que nadie ha abierto.
        init() throws {
            base = EntornoActualizacion.raizTemporal.appendingPathComponent("relevo-\(UUID().uuidString)", isDirectory: true)
            destino = try AppDePrueba.crear(en: base.appendingPathComponent("instalada"), version: "1.3.0")
            try instalar("1.4.0")
        }

        func instalar(_ version: String) throws {
            let nueva = try AppDePrueba.crear(en: base.appendingPathComponent("nueva-\(version)"), version: version)
            _ = try promotor.promover(desde: nueva, hacia: destino, huella: #require(PromotorVersionBrida.huella(de: nueva)),
                                      firmaDelProyecto: true)
        }

        var version: String? { AppDePrueba.version(destino) }
        var hermanos: [String] {
            get throws { try FileManager.default.contentsOfDirectory(atPath: destino.deletingLastPathComponent().path) }
        }
        func borrar() { try? FileManager.default.removeItem(at: base) }
    }

    /// Anota qué versión estaba instalada al abrir cada vez y abre un proceso de mentira.
    private nonisolated final class Abridor: @unchecked Sendable {
        private let candado = NSLock()
        private var vistas: [String] = []
        private var procesos: [Process] = []
        var abiertas: [String] { candado.withLock { vistas } }

        func abridor(vive segundos: [Double], alAbrir: @escaping @Sendable () -> Void = {}) -> AbridorBrida {
            AbridorBrida { app, _ in
                let proceso = Process()
                proceso.executableURL = URL(fileURLWithPath: "/bin/sleep")
                let turno = self.candado.withLock {
                    self.vistas.append(AppDePrueba.version(app) ?? "ninguna")
                    return self.vistas.count - 1
                }
                proceso.arguments = [String(segundos[min(turno, segundos.count - 1)])]
                do { try proceso.run() } catch { return nil }
                self.candado.withLock { self.procesos.append(proceso) }
                alAbrir()
                return proceso.processIdentifier
            }
        }

        func acabar() { candado.withLock { procesos }.filter(\.isRunning).forEach { $0.terminate() } }
    }

    private static let plazos = RelevoBrida.Plazos(cierre: 5, apertura: 1.5, paso: 0.02)
    /// Un PID que ya no existe: la versión anterior se ha cerrado.
    private static let cerrada: Int32 = 99_999_999

    @Test("Si la nueva funciona, se queda y no queda copia de la anterior")
    func funciona() async throws {
        let escenario = try Escenario(), abridor = Abridor()
        defer { abridor.acabar(); escenario.borrar() }
        let promotor = escenario.promotor, destino = escenario.destino
        await RelevoBrida.cumplir(.abrir(cerrandose: Self.cerrada, activa: false), destino: destino, promotor: promotor,
                                  registro: escenario.registro,
                                  abridor: abridor.abridor(vive: [30]) { try? promotor.darPorBuena(destino: destino, version: "1.4.0") },
                                  plazos: Self.plazos)
        #expect(abridor.abiertas == ["1.4.0"])
        #expect(escenario.version == "1.4.0")
        #expect(try escenario.hermanos == ["Brida.app"])
        #expect(escenario.registro.ultima == nil)
    }

    @Test("Si la nueva se cierra o se queda colgada al abrirse, vuelve la anterior y esa versión no se repite",
          arguments: [0.0, 30.0])
    func noFunciona(vive: Double) async throws {
        let escenario = try Escenario(), abridor = Abridor()
        defer { abridor.acabar(); escenario.borrar() }
        await RelevoBrida.cumplir(.abrir(cerrandose: Self.cerrada, activa: true), destino: escenario.destino,
                                  promotor: escenario.promotor, registro: escenario.registro,
                                  abridor: abridor.abridor(vive: [vive, 0]), plazos: Self.plazos)
        #expect(abridor.abiertas == ["1.4.0", "1.3.0"], "Se abre la nueva y, al fallar, la de antes")
        #expect(escenario.version == "1.3.0")
        #expect(try escenario.hermanos == ["Brida.app"])
        #expect(escenario.registro.ultima == .init(version: "1.4.0", desde: "1.3.0", desenlace: .revertida))
        #expect(escenario.registro.retirada(try #require(VersionBridaComparable("v1.4"))))
        #expect(!escenario.registro.retirada(try #require(VersionBridaComparable("1.4.1"))))
    }

    @Test("Si la carpeta no deja devolver la anterior a su sitio, se abre donde está y no se vuelve a abrir la que falla")
    func sinPermisoParaVolver() async throws {
        let escenario = try Escenario(), abridor = Abridor()
        let carpeta = escenario.destino.deletingLastPathComponent().path
        defer {
            chmod(carpeta, 0o755)
            abridor.acabar()
            escenario.borrar()
        }
        try #require(chmod(carpeta, 0o555) == 0)
        await RelevoBrida.cumplir(.volver(cerrandose: Self.cerrada), destino: escenario.destino,
                                  promotor: escenario.promotor, registro: escenario.registro,
                                  abridor: abridor.abridor(vive: [0]), plazos: Self.plazos)
        #expect(abridor.abiertas == ["1.3.0"])
        #expect(escenario.version == "1.4.0", "Con permiso otra vez, la próxima apertura lo termina")
        #expect(escenario.registro.retirada(try #require(VersionBridaComparable("1.4.0"))))
    }

    @Test("Si otro proceso ya está devolviendo la anterior, no se abre una segunda Brida")
    func otroVuelve() async throws {
        let escenario = try Escenario(), abridor = Abridor()
        defer { abridor.acabar(); escenario.borrar() }
        let candado = open(escenario.promotor.raiz.appendingPathComponent(".promocion.lock").path, O_RDWR | O_CLOEXEC)
        try #require(candado >= 0 && flock(candado, LOCK_EX | LOCK_NB) == 0)
        defer { close(candado) }
        await RelevoBrida.cumplir(.volver(cerrandose: Self.cerrada), destino: escenario.destino,
                                  promotor: escenario.promotor, registro: escenario.registro,
                                  abridor: abridor.abridor(vive: [0]), plazos: Self.plazos)
        #expect(abridor.abiertas.isEmpty)
    }

    @Test("Mientras la anterior no se cierre, no se abre la nueva ni se deshace nada")
    func anteriorAbierta() async throws {
        let escenario = try Escenario(), abridor = Abridor()
        defer { abridor.acabar(); escenario.borrar() }
        var plazos = Self.plazos
        plazos.cierre = 0.1
        await RelevoBrida.cumplir(.abrir(cerrandose: getpid(), activa: false), destino: escenario.destino,
                                  promotor: escenario.promotor, registro: escenario.registro,
                                  abridor: abridor.abridor(vive: [0]), plazos: plazos)
        #expect(abridor.abiertas.isEmpty)
        #expect(escenario.version == "1.4.0")
        #expect(escenario.promotor.pendiente(destino: escenario.destino) != nil)
    }

    @Test("Una versión que no llegó a funcionar se detecta al volver a abrirla; un corte de luz le da otra oportunidad")
    func aperturas() throws {
        let escenario = try Escenario()
        defer { escenario.borrar() }
        func abrir(_ pid: Int32, _ sesion: String) throws -> String {
            switch try escenario.promotor.anotarApertura(destino: escenario.destino, pid: pid, sesion: sesion) {
            case .normal: "normal"
            case .primera: "primera"
            case .fallida: "fallida"
            }
        }
        #expect(try abrir(getpid(), "a") == "primera")
        #expect(try abrir(1, "a") == "normal", "La otra sigue abierta")
        #expect(try abrir(Self.cerrada, "b") == "primera", "El Mac se reinició a mitad")
        #expect(try abrir(Self.cerrada - 1, "b") == "fallida")
        #expect(try abrir(Self.cerrada - 1, "c") == "fallida", "Dos reinicios seguidos ya no son mala suerte")
        try escenario.promotor.darPorBuena(destino: escenario.destino, version: "1.4.0")
        #expect(try abrir(Self.cerrada, "c") == "normal")
    }

    @Test("Con una versión sin estrenar, la siguiente guarda la última que se sabe que funciona")
    func dosSeguidas() throws {
        let escenario = try Escenario()
        defer { escenario.borrar() }
        try escenario.instalar("1.5.0")
        let pendiente = try #require(escenario.promotor.pendiente(destino: escenario.destino))
        #expect(pendiente.versionAnterior == "1.3.0" && pendiente.versionNueva == "1.5.0")
        #expect(try escenario.hermanos.count == 2)
        #expect(try escenario.promotor.volver(destino: escenario.destino)?.versionNueva == "1.5.0")
        #expect(escenario.version == "1.3.0")
        #expect(try escenario.promotor.volver(destino: escenario.destino) == nil, "Solo se vuelve una vez")
    }

    @Test("La anterior espera más de lo que la nueva tarda en darse por buena, y el reposo del Mac no cuenta")
    func plazosEntreVersiones() {
        let plazos = RelevoBrida.Plazos()
        #expect(OcupacionBrida.estreno > .seconds(60), "Una versión que se cae al minuto tiene que poder deshacerse")
        // Después del estreno se comprueba la firma (120 s) y se ejecuta la autocomprobación (20 s).
        #expect(OcupacionBrida.estreno + .seconds(140) < .seconds(plazos.apertura))
        #expect(type(of: BitacoraActualizacion.reloj) == SuspendingClock.self)
    }

    @Test("Lo que una versión lee de otra no cambia: argumentos, archivos y diario")
    func contratoEntreVersiones() throws {
        #expect(RelevoBrida.argumento == "--relevo-actualizacion" && RelevoBrida.variable == "BRIDA_RELEVO")
        #expect(ActualizacionSinVentana.argumento == "--actualizar-sola")
        #expect(AutocomprobacionInstalacion.argumento == "--autocomprobacion-instalacion")
        #expect(RelevoBrida.Orden.abrir(cerrandose: 7, activa: true).argumentos == ["abrir", "7", "delante"])
        #expect(RelevoBrida.Orden.vigilar(7).argumentos == ["vigilar", "7"])
        #expect(RelevoBrida.Orden.volver(cerrandose: 7).argumentos == ["volver", "7"])
        for orden in [RelevoBrida.Orden.abrir(cerrandose: 7, activa: false), .vigilar(7), .volver(cerrandose: 7)] {
            #expect(RelevoBrida.Orden(orden.argumentos[...]) == orden)
        }
        for mala in [["abrir"], ["abrir", "x"], ["vigilar", "-1"], ["otra", "7"]] { #expect(RelevoBrida.Orden(mala[...]) == nil) }
        #expect(RegistroActualizacionBrida.raizDelMac(argumentos: ["Brida"]).path
            .hasSuffix("Library/Application Support/Brida/actualizaciones"))

        let escenario = try Escenario()
        defer { escenario.borrar() }
        let ruta = escenario.promotor.rutaDiario(de: escenario.destino)
        let huella = SHA256.hash(data: Data(escenario.destino.resolvingSymlinksInPath().path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        #expect(ruta.lastPathComponent == "promocion-\(huella).json")
        let enlace = escenario.base.appendingPathComponent("enlace")
        try FileManager.default.createSymbolicLink(at: enlace, withDestinationURL: escenario.destino.deletingLastPathComponent())
        #expect(escenario.promotor.pendiente(destino: enlace.appendingPathComponent("Brida.app")) != nil, "La misma app por un enlace")
        let diario = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: ruta)) as? [String: Any])
        #expect(Set(diario.keys) == ["destino", "temporal", "inodoAnterior", "inodoNueva", "huellaNueva", "versionAnterior",
                                     "versionNueva", "aperturas"])
    }
}

@Suite("Actualización sin que nadie la pida", .estadoDePruebaPropio)
struct ActualizacionSolaTests {
    private func almacen(_ entorno: EntornoActualizacion, instalada: String = "1.3.0", automatica: Bool? = nil,
                         _ colaboradores: ColaboradoresActualizacion = .dePrueba()) throws -> AlmacenActualizacionBrida {
        let origen = try #require(OrigenPublicacionBrida(info: [
            OrigenPublicacionBrida.claveInfoRepositorio: "proyecto/brida",
            OrigenPublicacionBrida.claveInfoClavePublica: entorno.clavePublica]))
        let preferencias = DefaultsDePrueba.nuevo()
        if let automatica { preferencias.set(automatica, forKey: AlmacenActualizacionBrida.claveAutomatica) }
        return AlmacenActualizacionBrida(
            cliente: entorno.cliente, preferencias: preferencias, raiz: entorno.raizActualizaciones, destino: entorno.destino,
            identificador: AppDePrueba.identificador, argumentos: ["Brida"], versionInstalada: instalada, origen: origen,
            colaboradores: colaboradores)
    }

    private func conPublicacion(_ prueba: (EntornoActualizacion) async throws -> Void) async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        entorno.publicarAdjuntos(firma: entorno.firma)
        try await prueba(entorno)
    }

    @Test("Una copia publicada se actualiza sola de fábrica; con el interruptor apagado, solo avisa")
    func interruptor() async throws {
        try await conPublicacion { entorno in
            let apagada = try almacen(entorno, automatica: false)
            await apagada.comprobar()
            await apagada.avanzarSola()
            guard case .disponible = apagada.fase else {
                Issue.record("Tenía que avisar: \(apagada.fase)")
                return
            }
            #expect(entorno.cliente.recuento.descargas == 0)

            var relevada: URL?
            let sola = try almacen(entorno, .dePrueba(relevar: { relevada = $0 }))
            #expect(sola.automatica)
            await sola.comprobar()
            await sola.avanzarSola()
            #expect(sola.fase == .instalada(version: "v1.4.0"))
            #expect(AppDePrueba.version(entorno.destino) == "1.4.0")
            #expect(relevada.flatMap(AppDePrueba.version) == "1.3.0")
            #expect(sola.registro.ultima?.version == "1.4.0")
        }
    }

    @Test("Una Brida compilada en el Mac no se actualiza sola")
    func compilacionPropia() {
        let almacen = AlmacenActualizacionBrida(preferencias: DefaultsDePrueba.nuevo(), raiz: EntornoActualizacion.raizTemporal,
                                                destino: EntornoActualizacion.raizTemporal, identificador: "x",
                                                argumentos: ["Brida"], versionInstalada: "1.0.0", origen: nil,
                                                colaboradores: .dePrueba())
        #expect(!almacen.automatica && almacen.fase == .sinConfigurar)
    }

    @Test("Sin una clave con la que comprobar quién la firma, no se instala nada sin un clic aunque se pida")
    func sinClave() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        for clave in ["", "corta"] {
            let preferencias = DefaultsDePrueba.nuevo()
            preferencias.set("proyecto/brida", forKey: AlmacenActualizacionBrida.claveRepositorio)
            preferencias.set(clave, forKey: AlmacenActualizacionBrida.claveClavePublica)
            let propia = AlmacenActualizacionBrida(
                cliente: entorno.cliente, preferencias: preferencias, raiz: entorno.raizActualizaciones, destino: entorno.destino,
                identificador: AppDePrueba.identificador, argumentos: ["Brida"], versionInstalada: "1.3.0", origen: nil,
                colaboradores: .dePrueba())
            propia.cambiarAutomatica(true)
            #expect(!propia.automatica)
            await propia.comprobar()
            await propia.avanzarSola()
            guard case .disponible = propia.fase else {
                Issue.record("Tenía que limitarse a avisar: \(propia.fase)")
                return
            }
            guard clave.isEmpty else { continue }
            await propia.preparar()
            await propia.promover(sola: true)
            #expect(AppDePrueba.version(entorno.destino) == "1.3.0")
        }
    }

    @Test("Con algo en marcha espera, dice por qué y no toca la app; después sigue sin volver a descargar")
    func espera() async throws {
        try await conPublicacion { entorno in
            var motivo: MotivoEsperaActualizacion? = .respuesta
            var reposos: [TimeInterval?] = []
            let sola = try almacen(entorno, .dePrueba(ocupacion: { reposos.append($0); return motivo }))
            await sola.comprobar()
            await sola.avanzarSola()
            guard case .preparada = sola.fase else {
                Issue.record("Tenía que quedar lista: \(sola.fase)")
                return
            }
            #expect(sola.espera == .respuesta && reposos == [600])
            #expect(AppDePrueba.version(entorno.destino) == "1.3.0")
            motivo = nil
            await sola.avanzarSola()
            #expect(sola.fase == .instalada(version: "v1.4.0"))
            #expect(entorno.cliente.recuento.descargas == 1)
        }
    }

    @Test("Si alguien empieza algo mientras se comprueba la copia, no se cambia nada")
    func empiezaAMitad() async throws {
        try await conPublicacion { entorno in
            var preguntas = 0
            let sola = try almacen(entorno, .dePrueba(ocupacion: { _ in preguntas += 1; return preguntas == 2 ? .descarga : nil }))
            await sola.comprobar()
            await sola.avanzarSola()
            guard case .preparada = sola.fase else {
                Issue.record("Tenía que seguir lista: \(sola.fase)")
                return
            }
            #expect(sola.espera == .descarga)
            #expect(try FileManager.default.contentsOfDirectory(
                atPath: entorno.destino.deletingLastPathComponent().path) == ["Brida.app"])
        }
    }

    @Test("Si el backend está trabajando o cambiando motores, no se instala", arguments: [MotivoEsperaActualizacion.trabajo, .motores])
    func turnoOcupado(motivo: MotivoEsperaActualizacion) async throws {
        try await conPublicacion { entorno in
            let sola = try almacen(entorno, .dePrueba(turno: motivo))
            await sola.comprobar()
            await sola.avanzarSola()
            #expect(sola.espera == motivo)
            #expect(AppDePrueba.version(entorno.destino) == "1.3.0")
        }
    }

    @Test("Con la batería o el disco justos no descarga")
    func condicionesJustas() async throws {
        try await conPublicacion { entorno in
            let sola = try almacen(entorno, .dePrueba(descarga: { _ in .bateria }))
            await sola.comprobar()
            await sola.avanzarSola()
            #expect(sola.espera == .bateria && entorno.cliente.recuento.descargas == 0)
        }
        let aqui = [EntornoActualizacion.raizTemporal]
        #expect(CondicionesDescarga.motivo(bytes: 1, volumenes: aqui, bajoConsumo: true, bateria: nil) == .bateria)
        #expect(CondicionesDescarga.motivo(bytes: 1, volumenes: aqui, bajoConsumo: false, bateria: 39) == .bateria)
        #expect(CondicionesDescarga.motivo(bytes: 1 << 50, volumenes: aqui, bajoConsumo: false, bateria: nil) == .disco)
        #expect(CondicionesDescarga.motivo(bytes: 1, volumenes: aqui, bajoConsumo: false, bateria: 40) == nil)
    }

    @Test("Una descarga cortada no es un fallo: espera y no insiste enseguida")
    func corte() async throws {
        try await conPublicacion { entorno in
            entorno.servidor.registrar(ruta: entorno.rutaDescarga, respuesta: .init(
                estado: 200, tipo: "application/zip", cuerpo: try Data(contentsOf: entorno.paquete), marca: "\"a\"", cortarTras: 500))
            let sola = try almacen(entorno)
            await sola.comprobar()
            await sola.avanzarSola()
            guard case .disponible = sola.fase else {
                Issue.record("Tenía que seguir ofrecida: \(sola.fase)")
                return
            }
            #expect(sola.espera == .red && sola.siguienteIntento > Date())
            await sola.avanzarSola()
            #expect(entorno.cliente.recuento.descargas == 1)
        }
    }

    @Test("Sin la firma del proyecto o con otra suma no se instala nada, y lo descargado se tira", arguments: [true, false])
    func noVerificada(sinFirma: Bool) async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: sinFirma ? entorno.huella : String(repeating: "0", count: 64))
        let otra = try Curve25519.Signing.PrivateKey().signature(for: Data(entorno.huella.utf8)).base64EncodedString()
        entorno.publicarAdjuntos(firma: sinFirma ? otra : entorno.firma)
        let sola = try almacen(entorno)
        await sola.comprobar()
        await sola.avanzarSola()
        #expect(sola.fase == .fallo(ErrorLegible.causa(
            sinFirma ? ErrorActualizacionBrida.firmaInvalida : .huellaNoCoincide)))
        #expect(AppDePrueba.version(entorno.destino) == "1.3.0")
        let descargas = FileManager.default.enumerator(at: entorno.raizActualizaciones, includingPropertiesForKeys: nil)
        #expect((descargas?.allObjects as? [URL])?.contains { $0.pathExtension == "zip" } == false)
    }

    @Test("Cerrarse para instalar la siguiente no da por buena una versión que nadie ha abierto")
    func dosActualizacionesSeguidas() async throws {
        try await conPublicacion { entorno in
            let intermedia = try AppDePrueba.crear(en: entorno.raiz.appendingPathComponent("intermedia"), version: "1.3.1")
            let avisos = NotificationCenter()
            var colaboradores = ColaboradoresActualizacion.dePrueba()
            colaboradores.avisos = avisos
            let abierta = try almacen(entorno, instalada: "1.3.1", colaboradores)
            _ = try abierta.promotor.promover(desde: intermedia, hacia: entorno.destino,
                                              huella: #require(PromotorVersionBrida.huella(de: intermedia)), firmaDelProyecto: true)
            await abierta.arrancar()
            #expect(abierta.promotor.pendiente(destino: entorno.destino) == nil, "La 1.3.1 ya se ha estrenado")
            await abierta.avanzarSola()
            #expect(abierta.fase == .instalada(version: "v1.4.0"))
            avisos.post(name: NSApplication.willTerminateNotification, object: nil)
            #expect(abierta.promotor.pendiente(destino: entorno.destino)?.versionAnterior == "1.3.1",
                    "La 1.3.1 tiene que seguir ahí por si la 1.4.0 no se abre")
        }
    }

    @Test("Cerrar Brida mientras se estrena sí la da por buena")
    func cerrarAlEstrenar() async throws {
        try await conPublicacion { entorno in
            let nueva = try AppDePrueba.crear(en: entorno.raiz.appendingPathComponent("nueva"), version: "1.3.1")
            let avisos = NotificationCenter()
            var colaboradores = ColaboradoresActualizacion.dePrueba()
            colaboradores.avisos = avisos
            colaboradores.estreno = .seconds(60)
            let abierta = try almacen(entorno, instalada: "1.3.1", colaboradores)
            _ = try abierta.promotor.promover(desde: nueva, hacia: entorno.destino,
                                              huella: #require(PromotorVersionBrida.huella(de: nueva)), firmaDelProyecto: true)
            let arranque = Task { await abierta.arrancar() }
            defer { arranque.cancel() }
            for _ in 0..<100 where abierta.promotor.pendiente(destino: entorno.destino) != nil {
                avisos.post(name: NSApplication.willTerminateNotification, object: nil)
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(abierta.promotor.pendiente(destino: entorno.destino) == nil)
        }
    }

    @Test("Una Brida anterior que sigue abierta no da por buena la que han puesto en su sitio")
    func abiertaDurante() async throws {
        try await conPublicacion { entorno in
            let nueva = try AppDePrueba.crear(en: entorno.raiz.appendingPathComponent("nueva"), version: "1.3.1")
            let abierta = try almacen(entorno)
            _ = try abierta.promotor.promover(desde: nueva, hacia: entorno.destino,
                                              huella: #require(PromotorVersionBrida.huella(de: nueva)), firmaDelProyecto: true)
            await abierta.arrancar()
            #expect(abierta.promotor.pendiente(destino: entorno.destino) != nil)
            #expect(abierta.fase == .instalada(version: "1.3.1"))
        }
    }

    @Test("Si alguien abre Brida mientras la barra la cambia, no se cambia")
    func seAbreAMitad() async throws {
        try await conPublicacion { entorno in
            var preguntas = 0
            let cerrada = try almacen(entorno, .dePrueba(otraAbierta: { preguntas += 1; return preguntas > 1 }))
            #expect(await ActualizacionSinVentana.actualizar(destino: entorno.destino, almacen: cerrada) == "espera:otra-cuenta")
            #expect(AppDePrueba.version(entorno.destino) == "1.3.0")
        }
    }

    @Test("Un paquete rechazado no se vuelve a descargar cada vez que mira la barra")
    func rechazadaNoSeRepite() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        entorno.publicarAdjuntos(firma: try Curve25519.Signing.PrivateKey().signature(for: Data(entorno.huella.utf8)).base64EncodedString())
        let cerrada = try almacen(entorno)
        #expect(await ActualizacionSinVentana.actualizar(destino: entorno.destino, almacen: cerrada) == "fallo")
        #expect(await ActualizacionSinVentana.actualizar(destino: entorno.destino, almacen: cerrada) == "al-dia")
        #expect(entorno.cliente.recuento.descargas == 1)
    }

    @Test("Una versión que no pasa la comprobación al instalarse tampoco se vuelve a extraer en cada vuelta")
    func fallidaNoSeRepite() async throws {
        let entorno = try await EntornoActualizacion.crear(fallaEnDefinitiva: true)
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        entorno.publicarAdjuntos(firma: entorno.firma)
        let cerrada = try almacen(entorno)
        #expect(await ActualizacionSinVentana.actualizar(destino: entorno.destino, almacen: cerrada) == "fallo")
        #expect(await ActualizacionSinVentana.actualizar(destino: entorno.destino, almacen: cerrada) == "al-dia")
        #expect(entorno.cliente.recuento.consultas == 1)
        #expect(AppDePrueba.version(entorno.destino) == "1.3.0")
    }

    @Test("Si la red falla justo al pedir la firma, el paquete se conserva y solo se pide otra vez la firma")
    func sinRedParaLaFirma() async throws {
        try await conPublicacion { entorno in
            entorno.servidor.registrar(ruta: entorno.rutaDescarga + ".sig",
                                       respuesta: .init(estado: 503, tipo: "text/plain", cuerpo: Data()))
            let cerrada = try almacen(entorno)
            #expect(await ActualizacionSinVentana.actualizar(destino: entorno.destino, almacen: cerrada) == "espera:red")
            #expect(AppDePrueba.version(entorno.destino) == "1.3.0")
            entorno.publicarAdjuntos(firma: entorno.firma)
            cerrada.siguienteIntento = .distantPast   // la barra lo repite en otro proceso
            #expect(await ActualizacionSinVentana.actualizar(destino: entorno.destino, almacen: cerrada) == "instalada")
            #expect(entorno.cliente.recuento.descargas == 1)
        }
    }

    @Test("Lo que espera a que acabe un trabajo no se vuelve a extraer en cada vuelta de la barra")
    func retenidaUnaHora() async throws {
        try await conPublicacion { entorno in
            let cerrada = try almacen(entorno, .dePrueba(turno: .trabajo))
            #expect(await ActualizacionSinVentana.actualizar(destino: entorno.destino, almacen: cerrada) == "espera:trabajo")
            #expect(await ActualizacionSinVentana.actualizar(destino: entorno.destino, almacen: cerrada) == "al-dia")
            #expect(entorno.cliente.recuento.consultas == 1)
        }
    }

    @Test("Apagarla mientras se descarga impide que se instale")
    func apagarAMitad() async throws {
        try await conPublicacion { entorno in
            let preferencias = DefaultsDePrueba.nuevo()
            let origen = try #require(OrigenPublicacionBrida(info: [
                OrigenPublicacionBrida.claveInfoRepositorio: "proyecto/brida",
                OrigenPublicacionBrida.claveInfoClavePublica: entorno.clavePublica]))
            // Otro proceso: la persona lo cambia en Ajustes mientras la barra descarga.
            let sola = AlmacenActualizacionBrida(
                cliente: entorno.cliente, preferencias: preferencias, raiz: entorno.raizActualizaciones, destino: entorno.destino,
                identificador: AppDePrueba.identificador, argumentos: ["Brida"], versionInstalada: "1.3.0", origen: origen,
                colaboradores: .dePrueba(descarga: { _ in
                    preferencias.set(false, forKey: AlmacenActualizacionBrida.claveAutomatica)
                    return nil
                }))
            await sola.comprobar()
            await sola.avanzarSola()
            #expect(AppDePrueba.version(entorno.destino) == "1.3.0")
        }
    }

    @Test("Sin sitio para anotarlo, Brida se reinicia igual después de cambiarse")
    func registroIlegible() async throws {
        try await conPublicacion { entorno in
            var relevada = false
            let sola = try almacen(entorno, .dePrueba(relevar: { _ in relevada = true }))
            try FileManager.default.createDirectory(at: entorno.raizActualizaciones.appendingPathComponent("registro.json"),
                                                    withIntermediateDirectories: true)
            await sola.comprobar()
            await sola.avanzarSola()
            #expect(sola.fase == .instalada(version: "v1.4.0") && relevada)
        }
    }

    @Test("Mientras otra Brida descarga, esta no toca sus archivos")
    func dosDescargas() async throws {
        try await conPublicacion { entorno in
            let sola = try almacen(entorno)
            await sola.comprobar()
            let otra = try #require(CandadoActualizacion(entorno.raizActualizaciones, "descarga"))
            await sola.avanzarSola()
            guard case .disponible = sola.fase else {
                Issue.record("Tenía que seguir ofrecida: \(sola.fase)")
                return
            }
            #expect(entorno.cliente.recuento.descargas == 0)
            otra.soltar()
            sola.siguienteIntento = .distantPast
            await sola.avanzarSola()
            #expect(sola.fase == .instalada(version: "v1.4.0"))
        }
    }

    @Test("La versión que no se pudo abrir no se vuelve a instalar; la siguiente, sí")
    func retirada() async throws {
        try await conPublicacion { entorno in
            let sola = try almacen(entorno)
            try sola.registro.anotarRetirada("1.4.0", seSigueCon: "1.3.0")
            await sola.comprobar()
            await sola.avanzarSola()
            #expect(sola.fase == .fallo(ErrorLegible.causa(ErrorActualizacionBrida.versionRetirada("1.4.0"))))
            #expect(entorno.cliente.recuento.descargas == 0)
        }
    }

    @Test("Si macOS va a retirar permisos, primero se dice y se espera a que la persona lo sepa")
    func permisos() async throws {
        try await conPublicacion { entorno in
            var concedidos: [PermisoBrida] = [.accesibilidad, .avisos]
            let sola = try almacen(entorno, .dePrueba(permisos: { concedidos }))
            await sola.contarLoUltimo()
            await sola.comprobar()
            await sola.avanzarSola()
            #expect(sola.espera == .permisos && sola.permisosPorPerder == [.accesibilidad])
            #expect(BandaActualizacion.contenido(sola) == .perdera(version: "1.4.0", permisos: [.accesibilidad]))
            #expect(AppDePrueba.version(entorno.destino) == "1.3.0")
            await sola.aceptarPerderPermisos()
            #expect(sola.fase == .instalada(version: "v1.4.0"))

            concedidos = [.avisos]
            let reabierta = try almacen(entorno, instalada: "1.4.0", .dePrueba(permisos: { concedidos }))
            await reabierta.arrancar()
            #expect(BandaActualizacion.contenido(reabierta) == .actualizada(version: "1.4.0", permisos: [.accesibilidad]))
            concedidos = [.accesibilidad, .avisos]
            await reabierta.releerPermisos()
            #expect(BandaActualizacion.contenido(reabierta) == .actualizada(version: "1.4.0", permisos: []))
            reabierta.cerrarLoUltimo()
            #expect(BandaActualizacion.contenido(reabierta) == nil && reabierta.registro.ultima?.vista == true)
        }
    }

    @Test("Con Brida cerrada, la barra la deja instalada y pendiente de estreno; al día siguiente no repite")
    func sinVentana() async throws {
        try await conPublicacion { entorno in
            let cerrada = try almacen(entorno)
            #expect(await ActualizacionSinVentana.actualizar(destino: entorno.destino, almacen: cerrada) == "instalada")
            #expect(AppDePrueba.version(entorno.destino) == "1.4.0")
            #expect(cerrada.promotor.pendiente(destino: entorno.destino)?.versionAnterior == "1.3.0")
            #expect(await ActualizacionSinVentana.actualizar(destino: entorno.destino, almacen: cerrada) == "al-dia")
            #expect(entorno.cliente.recuento.consultas == 1, "Una consulta al día")
        }
    }

    @Test("Con Brida cerrada, lo que espera se vuelve a mirar en una hora y no al día siguiente")
    func sinVentanaEsperando() async throws {
        try await conPublicacion { entorno in
            let cerrada = try almacen(entorno, .dePrueba(descarga: { _ in .disco }))
            #expect(await ActualizacionSinVentana.actualizar(destino: entorno.destino, almacen: cerrada) == "espera:disco")
            #expect(!cerrada.consultaVencida(86_400))
            #expect(cerrada.consultaVencida(86_400, ahora: Date().addingTimeInterval(3_700)))
        }
    }

    @Test("Otro proceso con el mismo ejecutable cuenta como abierta, se llegue como se llegue a la app")
    func otraInstancia() throws {
        let base = EntornoActualizacion.raizTemporal.appendingPathComponent("instancias-\(UUID().uuidString)")
        let ejecutable = base.appendingPathComponent("real/Brida.app/Contents/MacOS/Brida")
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: ejecutable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: ejecutable)
        // macOS no deja correr una copia de un programa suyo si conserva la firma de Apple.
        let firma = try EjecutorProcesoBrida.ejecutar("/usr/bin/codesign", argumentos: ["--force", "--sign", "-", ejecutable.path])
        try #require(firma.codigo == 0)
        try FileManager.default.createSymbolicLink(at: base.appendingPathComponent("enlace"),
                                                   withDestinationURL: base.appendingPathComponent("real"))
        let apps = ["real", "enlace"].map { base.appendingPathComponent("\($0)/Brida.app") }
        #expect(apps.allSatisfy { !InstanciasBrida.hayOtra(en: $0) })
        let proceso = Process()
        proceso.executableURL = ejecutable
        proceso.arguments = ["30"]
        try proceso.run()
        defer { proceso.terminate() }
        #expect(apps.allSatisfy(InstanciasBrida.hayOtra))
        #expect(InstanciasBrida.hayOtra(en: base.appendingPathComponent("no-esta/Brida.app")), "Ante la duda, espera")
    }

    @Test("Una copia de prueba solo busca en este Mac")
    func servidorDePrueba() {
        func leer(_ servidor: String) -> PruebaActualizacionBrida? {
            PruebaActualizacionBrida(info: [PruebaActualizacionBrida.claveInfo: ["servidor": servidor, "reposo": 3.0]])
        }
        #expect(leer("http://127.0.0.1:8080")?.reposo == 3)
        for ajeno in ["https://127.0.0.1", "http://localhost.ejemplo.com", "http://10.0.0.1", ""] { #expect(leer(ajeno) == nil) }
        #expect(PruebaActualizacionBrida(info: [:]) == nil)
    }
}

@Suite("Cuándo no se puede cerrar Brida", .serialized, .estadoCompartidoEnSerie)
struct OcupacionBridaTests {
    private final class Pantalla { var motivo: MotivoEsperaActualizacion? }

    @Test("Cada pantalla contesta por sí misma y se olvida al desaparecer")
    func fuentes() {
        let ocupacion = OcupacionBrida()
        var pantalla: Pantalla? = Pantalla()
        ocupacion.registrar(pantalla!) { $0.motivo }
        let libre = ocupacion.motivo(reposo: nil, ventanas: [])
        pantalla?.motivo = .creacion
        #expect(libre != .creacion && ocupacion.motivo(reposo: nil, ventanas: []) == .creacion)
        pantalla = nil
        #expect(ocupacion.motivo(reposo: nil, ventanas: []) != .creacion)
    }

    @Test("Un texto a medio escribir cuenta; un cuadro vacío o de solo lectura, no")
    func texto() {
        let ventana = NSWindow(contentRect: .init(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered,
                               defer: false)
        ventana.isReleasedWhenClosed = false
        defer { ventana.close() }
        let editor = NSTextView(frame: .init(x: 0, y: 0, width: 200, height: 100))
        ventana.contentView?.addSubview(editor)
        ventana.setFrameOrigin(.init(x: -4_000, y: -4_000))
        ventana.orderBack(nil)
        #expect(!OcupacionBrida.hayTexto([ventana]))
        editor.string = "Hola"
        #expect(OcupacionBrida.hayTexto([ventana]))
        editor.isEditable = false
        #expect(!OcupacionBrida.hayTexto([ventana]))
    }

    @Test("Con Brida oculta, sus ventanas siguen contando")
    func oculta() {
        let ventana = NSWindow(contentRect: .init(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered,
                               defer: true)
        ventana.isReleasedWhenClosed = false
        defer { ventana.close() }
        let editor = NSTextView(frame: .init(x: 0, y: 0, width: 200, height: 100))
        ventana.contentView?.addSubview(editor)
        editor.string = "Hola"
        #expect(!ventana.isVisible && !OcupacionBrida.hayTexto([ventana], oculta: false))
        #expect(OcupacionBrida.hayTexto([ventana], oculta: true))
    }

    @Test("El reposo cuenta desde que acaba lo que la tenía ocupada")
    func reposoDespues() {
        let ocupacion = OcupacionBrida(), pantalla = Pantalla()
        ocupacion.registrar(pantalla) { $0.motivo }
        #expect(ocupacion.motivo(reposo: 600, ventanas: [], sinUsar: 900) == nil)
        pantalla.motivo = .reproduccion
        #expect(ocupacion.motivo(reposo: 600, ventanas: [], sinUsar: 900) == .reproduccion)
        pantalla.motivo = nil
        #expect(ocupacion.motivo(reposo: 600, ventanas: [], sinUsar: 900) == .enUso, "Acaba de terminar: sigue ahí")
        #expect(ocupacion.motivo(reposo: 0, ventanas: [], sinUsar: 900) == nil)
    }

    @Test("Mientras la barra graba la pantalla, Brida no se reinicia, tampoco si se lo piden")
    func grabacion() {
        var grabando = true
        let ocupacion = OcupacionBrida(grabando: { grabando })
        #expect(ocupacion.motivo(reposo: 600, ventanas: [], sinUsar: 900) == .creacion && ocupacion.motivo(reposo: nil, ventanas: []) == .creacion)
        grabando = false
        #expect(ocupacion.motivo(reposo: nil, ventanas: []) == nil)
        #expect(ActualizacionSinVentana.ocupacion(grabando: true) == .creacion, "con la app cerrada, la barra se releva sola")
        #expect(ActualizacionSinVentana.ocupacion(grabando: false) == nil)
    }

    /// Con su propia ocupación: un diálogo abierto en otra prueba a la vez se diría antes que el audio.
    @Test("Un audio que suena cuenta como uso hasta que acaba, y una conversación por voz abierta también", .estadoDePruebaPropio)
    func reproduccion() async throws {
        let base = EntornoActualizacion.raizTemporal.appendingPathComponent("audio-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: base) }
        try Self.silencio(segundos: 1).write(to: base)
        let audio = MotorAudioLocal(), video = ReproductorVideoLocal()
        for (cargar, reiniciar, soltar) in [(audio.cargar, audio.reiniciar, audio.soltar), (video.cargar, video.reiniciar, video.soltar)] {
            cargar(base)
            #expect(OcupacionBrida.compartida.motivo(reposo: nil, ventanas: []) != .reproduccion)
            reiniciar()
            #expect(OcupacionBrida.compartida.motivo(reposo: nil, ventanas: []) == .reproduccion)
            for _ in 0..<200 where OcupacionBrida.compartida.motivo(reposo: nil, ventanas: []) == .reproduccion {
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(OcupacionBrida.compartida.motivo(reposo: nil, ventanas: []) != .reproduccion, "Al terminar deja de contar")
            soltar()
        }
        typealias Fase = AlmacenVozTiempoReal.Fase
        for fase in [Fase.iniciando, .escuchando, .procesando, .hablando] { #expect(fase.conversando) }
        for fase in [Fase.parado, .aplazado, .error] { #expect(!fase.conversando) }
    }

    /// Un WAV mono de 16 bits a 8 kHz.
    private static func silencio(segundos: Int) -> Data {
        let bytes = segundos * 16_000
        var wav = Data()
        func entero(_ valor: Int, _ cuantos: Int) {
            for posicion in 0..<cuantos { wav.append(UInt8(truncatingIfNeeded: valor >> (8 * posicion))) }
        }
        wav.append(contentsOf: "RIFF".utf8)
        entero(36 + bytes, 4)
        wav.append(contentsOf: "WAVEfmt ".utf8)
        for (valor, cuantos) in [(16, 4), (1, 2), (1, 2), (8_000, 4), (16_000, 4), (2, 2), (16, 2)] { entero(valor, cuantos) }
        wav.append(contentsOf: "data".utf8)
        entero(bytes, 4)
        wav.append(Data(count: bytes))
        return wav
    }

    @Test("Una orden al backend sin contestar impide cerrar")
    func ordenes() {
        TrabajoPropioBrida.empieza()
        #expect(OcupacionBrida().motivo(reposo: nil, ventanas: []) == .trabajo)
        TrabajoPropioBrida.acaba()
    }
}

@Suite("Turno con el backend", .estadoDePruebaPropio)
struct TurnoActualizacionTests {
    @Test("Sin respuesta, con una ilegible o con un motivo desconocido, no se instala")
    func fallaCerrado() async {
        for (nombre, cuerpo) in [("mudo", "exit 1"), ("roto", "echo hola"), ("raro", #"echo '{"libre": false, "motivo": "otro"}'"#)] {
            guard case .ocupado(.trabajo) = await TurnoActualizacion.pedir(orden: TurnoFalso.guion(nombre, cuerpo)) else {
                Issue.record("\(nombre) tenía que impedirlo")
                continue
            }
        }
        guard case .ocupado(.motores) = await TurnoActualizacion.pedir(
            orden: TurnoFalso.guion("motores", #"echo '{"libre": false, "motivo": "motores"}'"#)) else {
            Issue.record("Tenía que decir que hay motores actualizándose")
            return
        }
        guard case .ocupado(.trabajo) = await TurnoActualizacion.pedir(
            orden: TurnoFalso.guion("lento", "exec sleep 20"), plazo: 0.3) else {
            Issue.record("Tenía que rendirse")
            return
        }
    }

    @Test("El turno dura hasta que se suelta")
    func dura() async throws {
        let marca = EntornoActualizacion.raizTemporal.appendingPathComponent("turno-\(UUID().uuidString)")
        let orden = TurnoFalso.guion("marca", #"echo '{"libre": true, "motivo": null}'; cat > /dev/null; touch '\#(marca.path)'"#)
        guard case .libre(let turno) = await TurnoActualizacion.pedir(orden: orden) else {
                Issue.record("Tenía que estar libre")
                return
            }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!FileManager.default.fileExists(atPath: marca.path))
        turno.soltar()
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: marca.path) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(FileManager.default.fileExists(atPath: marca.path))
        try? FileManager.default.removeItem(at: marca)
    }
}

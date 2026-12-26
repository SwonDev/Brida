//
//  CopiaDeAlmacenTests.swift — mover la biblioteca a otro disco, de principio a fin
//
//  Un Mac recién estrenado que lo lleva todo a un disco externo: qué queda en su sitio, qué pasa si se corta en
//  cualquier punto y cuándo se puede borrar el disco anterior.
//

import Darwin
import Foundation
import os
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

/// Corta la copia en su comprobación número `tras`: antes de cada escritura se mira si hay que parar.
func corteCopia(tras: Int) -> @Sendable () -> Bool {
    let consultas = OSAllocatedUnfairLock(initialState: 0)
    return { consultas.withLock { $0 += 1; return $0 > tras } }
}

final class DetectorCambiante: DetectorVolumenes {
    private let actuales: OSAllocatedUnfairLock<[VolumenMontado]>
    init(_ volumenes: [VolumenMontado]) { actuales = .init(initialState: volumenes) }
    func montados() -> [VolumenMontado] { actuales.withLock { $0 } }
    func poner(_ volumenes: [VolumenMontado]) { actuales.withLock { $0 = volumenes } }
}

private let checkpoint = "imagen/checkpoints/huggingface/sdxl.safetensors"
private let peso = "huggingface/hub/models--org--sdxl/snapshots/abc/sdxl.safetensors"

/// La biblioteca de un Mac recién estrenado (`~/Brida/AI`), con un modelo descargado y su enlace del Estudio.
struct EscenaCopia {
    let raiz: URL
    let destinos: DestinosConfiguracion
    let datos: URL
    let biblioteca: URL
    let disco: URL
    let mac: VolumenMontado
    let nuevo: VolumenMontado
    var detector: DetectorVolumenesSimulado { DetectorVolumenesSimulado(volumenes: [mac, nuevo]) }
    var casa: URL { destinos.carpetaPersonal }
    var enElDisco: URL { disco.appendingPathComponent("AI") }

    init() throws {
        raiz = try casaTemporal("copia-almacen")
        destinos = .aisladas(en: raiz.appendingPathComponent("casa", isDirectory: true))
        datos = raiz.appendingPathComponent("datos-brida", isDirectory: true)
        disco = raiz.appendingPathComponent("Disco", isDirectory: true)
        biblioteca = destinos.carpetaPersonal.appendingPathComponent("Brida/AI", isDirectory: true)
        mac = VolumenMontado(uuid: "mac", nombre: "Macintosh HD", ruta: "/", libreBytes: 1, totalBytes: 2, tipo: "APFS", externo: false)
        nuevo = volumenSimulado(disco, uuid: "nuevo")
        try FileManager.default.createDirectory(at: disco, withIntermediateDirectories: true)
        try escribir("ajustes", en: datos.appendingPathComponent("config.json"))
        for modelo in ["a", "b"] { try escribir("peso-\(modelo)", en: biblioteca.appendingPathComponent("models/\(modelo)/w.gguf")) }
        try escribir("peso", en: biblioteca.appendingPathComponent(peso))
        try enlazar(checkpoint, a: biblioteca.appendingPathComponent(peso).path)
        try escribir(#"{"nvme": "\#(biblioteca.path)"}"#, en: destinos.raices)
    }

    func escribir(_ texto: String, en url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(texto.utf8).write(to: url)
    }

    func enlazar(_ relativa: String, a destino: String) throws {
        let url = biblioteca.appendingPathComponent(relativa)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destino)
    }

    func pedir() throws -> CopiaPendiente {
        let plan = try CambioTroncal.planificar(datosBrida: datos, troncalActual: nil, nuevo: nuevo, detector: detector,
                                                destinos: destinos, dispositivoSistema: dispositivoSistemaAjeno)
        return CopiaPendiente(plan: plan, aceptaDiscoInterno: false, destinos: destinos)
    }

    @discardableResult
    func mover(_ copia: CopiaPendiente, con detector: (any DetectorVolumenes)? = nil,
               cancelada: @Sendable @escaping () -> Bool = { false },
               progreso: @MainActor @Sendable @escaping (Int, Int) -> Void = { _, _ in }) async throws -> CopiaPendiente {
        try await copia.mover(a: nuevo, destinos: destinos, detector: detector ?? self.detector,
                              dispositivoSistema: dispositivoSistemaAjeno, cancelada: cancelada, progreso: progreso).copia
    }

    /// Lo que hace la app al abrirse con una copia a medias.
    func retomar() async throws -> CopiaPendiente {
        try CompromisoAlmacenamiento.recuperar(diario: destinos.diario)
        let nota = try #require(CopiaPendiente.cargar(destinos))
        #expect(nota.situacion(destinos) == .porCopiar)
        return try await mover(nota.actualizada(nuevo: nuevo, destinos: destinos, detector: detector,
                                                dispositivoSistema: dispositivoSistemaAjeno))
    }

    func borrarOrigen(_ copia: CopiaPendiente, con detector: (any DetectorVolumenes)? = nil) throws -> ResultadoBorrado {
        try copia.borrarOrigen(destinos, detector: detector ?? self.detector, dispositivoSistema: dispositivoSistemaAjeno)
    }

    func empezarVacio() throws -> ConfiguracionAlmacenamiento {
        var configuracion = ConfiguracionAlmacenamiento.cargar(de: destinos.almacenamiento)
        configuracion.troncal = AsignacionVolumen(uuid: nuevo.uuid, nombre: nuevo.nombre, ruta: nuevo.ruta)
        return try CambioTroncal.confirmar(configuracion: configuracion, nuevo: nuevo, destinos: destinos,
                                           detector: detector, dispositivoSistema: dispositivoSistemaAjeno)
    }

    @MainActor func app(_ detector: any DetectorVolumenes) -> CopiaDeAlmacen {
        CopiaDeAlmacen(destinos: destinos, detector: detector, dispositivoSistema: dispositivoSistemaAjeno) {
            // Donde guarda sus datos la app: con el disco nuevo en uso, en él.
            ConfiguracionAlmacenamiento.cargar(de: destinos.almacenamiento).troncal == nil
                ? datos : disco.appendingPathComponent("Brida/Datos")
        }
    }

    func arbol(_ carpeta: URL) -> [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: carpeta.path)) ?? []).sorted()
    }

    func texto(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
    func limpiar() { limpiarCasas(raiz) }
}

@Suite(.estadoDePruebaPropio)
struct CopiaDeAlmacenTests {
    @Test("Aunque se cancele a quien espera, la copia no se da por hecha antes de terminar")
    func esperaCancelada() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let pedida = try e.pedir()
        let espera = Task { try await e.mover(pedida) }
        espera.cancel()
        #expect(try await e.borrarOrigen(espera.value).restantes.isEmpty)
        #expect(e.texto(e.enElDisco.appendingPathComponent(checkpoint)) == "peso")
    }

    @Test("Tras mover y borrar el origen, un modelo enlazado en imagen/ se sigue abriendo")
    func enlaceDeImagenTrasBorrarElOrigen() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let antes = e.arbol(e.biblioteca)
        let copia = try await e.mover(e.pedir())
        #expect(copia.enlacesAlOrigen(e.destinos).isEmpty)
        let resultado = try e.borrarOrigen(copia)
        #expect(resultado.restantes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: e.biblioteca.path))
        #expect(e.arbol(e.enElDisco) == antes)
        #expect(e.texto(e.enElDisco.appendingPathComponent(checkpoint)) == "peso")
        // Relativo: también aguanta la mudanza siguiente o que el disco se monte con otro nombre.
        #expect(MigracionAlmacenamiento.apunta(e.enElDisco.appendingPathComponent(checkpoint)) == "../../../" + peso)
        #expect(CopiaPendiente.cargar(e.destinos) == nil)
    }

    @Test("Se corte donde se corte, el origen queda intacto y al volver a abrir la app la copia se completa")
    func corteEnCadaPaso() async throws {
        var cortes = 0
        for hasta in 0... {
            let e = try EscenaCopia(); defer { e.limpiar() }
            let antes = e.arbol(e.biblioteca), raices = e.texto(e.destinos.raices)
            let pedida = try e.pedir()
            do {
                try await e.mover(pedida, cancelada: corteCopia(tras: hasta))
                break
            } catch CambioTroncal.Error.cancelada {
                cortes += 1
            }
            #expect(e.arbol(e.biblioteca) == antes, "corte \(hasta)")
            #expect(e.texto(e.destinos.raices) == raices, "corte \(hasta)")
            // Lo que hay a la vista en el disco es la copia entera o nada.
            #expect([[], antes].contains(e.arbol(e.enElDisco).filter { $0 != MigracionAlmacenamiento.nombreDiario }), "corte \(hasta)")
            let copia = try await e.retomar()
            #expect(e.arbol(e.enElDisco) == antes, "corte \(hasta)")
            #expect(e.arbol(e.disco).allSatisfy { !$0.contains("brida-copia") }, "corte \(hasta)")
            #expect(try e.borrarOrigen(copia).restantes.isEmpty, "corte \(hasta)")
            #expect(e.texto(e.enElDisco.appendingPathComponent(checkpoint)) == "peso", "corte \(hasta)")
        }
        #expect(cortes > 15, "la copia pasa por más pasos que \(cortes)")
    }

    @Test("Un corte justo después de cambiar de disco se termina al volver a abrir la app")
    func corteTrasConfirmar() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let pedida = try e.pedir()
        try pedida.guardar(e.destinos)
        let plan = try await CambioTroncal.ejecutar(pedida.plan, detector: e.detector,
                                                    dispositivoSistema: dispositivoSistemaAjeno) { _, _ in }
        var configuracion = ConfiguracionAlmacenamiento()
        configuracion.troncal = AsignacionVolumen(uuid: e.nuevo.uuid, nombre: e.nuevo.nombre, ruta: e.nuevo.ruta)
        let diario = e.enElDisco.appendingPathComponent(MigracionAlmacenamiento.nombreDiario)
        let progreso = try Data(contentsOf: diario)
        try CambioTroncal.confirmar(configuracion: configuracion, nuevo: e.nuevo, destinos: e.destinos, detector: e.detector,
                                    dispositivoSistema: dispositivoSistemaAjeno, plan: plan)
        try progreso.write(to: diario)

        var nota = try #require(CopiaPendiente.cargar(e.destinos))
        #expect(nota.situacion(e.destinos) == .porBorrar)
        try nota.darPorCopiada(e.destinos, detector: e.detector, dispositivoSistema: dispositivoSistemaAjeno)
        #expect(!FileManager.default.fileExists(atPath: diario.path))
        #expect(try e.borrarOrigen(#require(CopiaPendiente.cargar(e.destinos))).restantes.isEmpty)
    }

    @Test("Con una copia a medias en el disco, «Empezar vacío» la retira y los modelos de este Mac se siguen usando")
    func empezarVacioTrasUnCorte() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let antes = e.arbol(e.biblioteca)
        await #expect(throws: CambioTroncal.Error.cancelada) {
            try await e.mover(e.pedir(), cancelada: corteCopia(tras: 22))
        }
        #expect(e.arbol(e.disco).contains { $0.hasPrefix(".AI.brida-copia/") }, "el corte llegó a los modelos")
        let guardada = try e.empezarVacio()
        #expect(guardada.adicionales.flatMap(\.bibliotecas).map(\.raiz) == [e.biblioteca.path])
        #expect(e.arbol(e.disco) == ["AI"])
        #expect(e.arbol(e.biblioteca) == antes)
        #expect(CopiaPendiente.cargar(e.destinos) == nil)
    }

    @Test("Una copia a medias que quedó a la vista se retira igual y se puede reanudar")
    func copiaAMediasALaVista() async throws {
        for reanudar in [true, false] {
            let e = try EscenaCopia(); defer { e.limpiar() }
            try e.escribir("home = \(e.biblioteca.path)/python/bin", en: e.biblioteca.appendingPathComponent("a/pyvenv.cfg"))
            let modelos = try #require(try e.pedir().plan.pares.last)
            struct Corte: Error {}
            #expect(throws: Corte.self) {
                try MigracionAlmacenamiento.ejecutar(modelos.plan, origen: modelos.origen, destino: modelos.destino,
                                                     tras: { if $0 == 1 { throw Corte() } })
            }
            #expect(FileManager.default.fileExists(atPath: e.enElDisco.appendingPathComponent("models/b").path))
            if reanudar {
                try await e.mover(e.pedir())
                #expect(e.arbol(e.enElDisco) == e.arbol(e.biblioteca))
            } else {
                _ = try e.empezarVacio()
                #expect(e.arbol(e.enElDisco).isEmpty)
                #expect(e.arbol(modelos.provisional).isEmpty, "no queda ningún resto oculto")
            }
        }
    }

    @Test("Lo que la persona descargó en una copia a medias que estaba a la vista no se borra ni se reemplaza")
    func descargasEnUnaCopiaALaVista() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let modelos = try #require(try e.pedir().plan.pares.last)
        struct Corte: Error {}
        #expect(throws: Corte.self) {
            try MigracionAlmacenamiento.ejecutar(modelos.plan, origen: modelos.origen, destino: modelos.destino,
                                                 tras: { if $0 == 1 { throw Corte() } })
        }
        let suyo = "models/mio/w.gguf", aparte = modelos.provisional
        try e.escribir("descargado", en: e.enElDisco.appendingPathComponent(suyo))
        try e.escribir("otro b", en: e.enElDisco.appendingPathComponent("models/b/w.gguf"))
        await #expect(throws: MigracionAlmacenamiento.Error.colision("models/b/w.gguf")) { try await e.mover(e.pedir()) }
        #expect(e.texto(aparte.appendingPathComponent(suyo)) == "descargado")
        #expect(e.texto(aparte.appendingPathComponent("models/b/w.gguf")) == "otro b")

        CambioTroncal.descartarCopia(de: modelos)
        #expect(e.arbol(aparte).filter { $0.hasSuffix("w.gguf") } == ["models/b/w.gguf", suyo], "descartar solo quita lo copiado")

        try FileManager.default.removeItem(at: aparte.appendingPathComponent("models/b/w.gguf"))
        try await e.mover(e.pedir())
        #expect(e.texto(e.enElDisco.appendingPathComponent(suyo)) == "descargado")
        #expect(e.texto(e.enElDisco.appendingPathComponent("models/b/w.gguf")) == "peso-b")
    }

    @Test("Si el corte llega con todo en su sitio y sin confirmar, se retoma aunque el origen haya cambiado un enlace")
    func corteSinConfirmar() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let version = "runtimes/motor/actual", enlace = e.biblioteca.appendingPathComponent(version)
        try e.enlazar(version, a: "v1")
        let copia = try e.pedir()
        try await CambioTroncal.ejecutar(copia.plan, detector: e.detector, dispositivoSistema: dispositivoSistemaAjeno) { _, _ in }
        try FileManager.default.removeItem(at: enlace)
        try e.enlazar(version, a: "v2")
        try await e.mover(e.pedir())
        #expect(e.arbol(e.enElDisco) == e.arbol(e.biblioteca))
        #expect(MigracionAlmacenamiento.apunta(e.enElDisco.appendingPathComponent(version)) == "v2")
    }

    @Test("La copia a medias de otra biblioteca se retira antes de copiar; si es lo único que queda, no se toca")
    func copiaDeOtroOrigen() async throws {
        for sigueEnSuSitio in [true, false] {
            let e = try EscenaCopia(); defer { e.limpiar() }
            let modelos = try #require(try e.pedir().plan.pares.last)
            let otra = e.raiz.appendingPathComponent("otra", isDirectory: true)
            try e.escribir("ajeno", en: otra.appendingPathComponent("models/ajeno/w.gguf"))
            let plan = try MigracionAlmacenamiento.planificar(origen: otra, destino: modelos.destino, espacioLibreDestino: 1 << 30)
            try MigracionAlmacenamiento.ejecutar(plan, origen: otra, destino: modelos.provisional, provisional: true)
            let ajeno = modelos.provisional.appendingPathComponent("models/ajeno/w.gguf")
            if sigueEnSuSitio {
                try await e.mover(e.pedir())
                #expect(e.arbol(e.enElDisco) == e.arbol(e.biblioteca))
            } else {
                try FileManager.default.removeItem(at: otra)
                await #expect(throws: MigracionAlmacenamiento.Error.self) { try await e.mover(e.pedir()) }
                #expect(e.texto(ajeno) == "ajeno")
            }
        }
    }

    @Test("Una caché propia dentro de la biblioteca se mueve con ella y su ruta también")
    func cachePropia() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        try e.escribir("{}", en: e.biblioteca.appendingPathComponent("hub/models--o--propio/snapshots/abc/config.json"))
        try e.escribir(#"{"nvme": "\#(e.biblioteca.path)", "hf_hub": "\#(e.biblioteca.path)/hub"}"#, en: e.destinos.raices)
        let copia = try await e.mover(e.pedir())
        #expect(RaicesBackend.claves(en: e.destinos.raices)["hf_hub"] == e.enElDisco.path + "/hub")
        #expect(try #require(e.texto(e.destinos.rutasEnv)).contains(#"HF_HUB_CACHE="\#(e.enElDisco.path)/hub""#))
        #expect(try e.borrarOrigen(copia).restantes.isEmpty)
        #expect(e.texto(e.enElDisco.appendingPathComponent("hub/models--o--propio/snapshots/abc/config.json")) == "{}")
    }

    @Test("El borrado del origen se puede repetir si se cortó a la mitad")
    func borradoCortado() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let copia = try await e.mover(e.pedir())
        try FileManager.default.removeItem(at: e.biblioteca.appendingPathComponent("models/a/w.gguf"))
        try FileManager.default.removeItem(at: e.biblioteca.appendingPathComponent(checkpoint))
        #expect(try e.borrarOrigen(copia).restantes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: e.biblioteca.path))
        #expect(e.texto(e.enElDisco.appendingPathComponent("models/a/w.gguf")) == "peso-a")
    }

    @Test("Con el disco anterior desconectado no se da nada por borrado")
    func origenDesconectado() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        // La biblioteca vive en otro disco externo.
        let viejo = volumenSimulado(e.casa.appendingPathComponent("Brida"), uuid: "viejo")
        let con = DetectorVolumenesSimulado(volumenes: [e.mac, viejo, e.nuevo])
        let previo = AsignacionVolumen(uuid: viejo.uuid, nombre: viejo.nombre, ruta: viejo.ruta)
        try e.escribir(String(decoding: ConfiguracionAlmacenamiento(troncal: previo).codificar(), as: UTF8.self), en: e.destinos.almacenamiento)
        let plan = try CambioTroncal.planificar(datosBrida: e.datos, troncalActual: previo, nuevo: e.nuevo, detector: con,
                                                destinos: e.destinos, dispositivoSistema: dispositivoSistemaAjeno)
        let copia = try await e.mover(CopiaPendiente(plan: plan, aceptaDiscoInterno: false, destinos: e.destinos), con: con)
        #expect(throws: CambioTroncal.Error.origenNoMontado("Brida")) { try e.borrarOrigen(copia) }
        #expect(CopiaPendiente.cargar(e.destinos) != nil)
        #expect(try e.borrarOrigen(copia, con: con).restantes.isEmpty)
    }

    @Test("Con un enlace que aún lleva al origen no se borra nada")
    func enlaceSinRehacer() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let copia = try await e.mover(e.pedir())
        let antes = e.arbol(e.biblioteca)
        let enlace = e.enElDisco.appendingPathComponent("imagen/loras.safetensors")
        try FileManager.default.createSymbolicLink(atPath: enlace.path, withDestinationPath: e.biblioteca.path + "/models/a/w.gguf")
        #expect(copia.enlacesAlOrigen(e.destinos) == [enlace.path])
        #expect(throws: CambioTroncal.Error.enlacesAlOrigen([enlace.path])) { try e.borrarOrigen(copia) }
        #expect(e.arbol(e.biblioteca) == antes)
        // Al volver a abrir la app se rehace y ya se puede.
        var nota = try #require(CopiaPendiente.cargar(e.destinos))
        try nota.darPorCopiada(e.destinos, detector: e.detector, dispositivoSistema: dispositivoSistemaAjeno)
        #expect(MigracionAlmacenamiento.apunta(enlace) == e.enElDisco.path + "/models/a/w.gguf")
        #expect(try e.borrarOrigen(nota).restantes.isEmpty)
    }

    @Test("Lo que cambió en el disco nuevo no impide borrar: su original se conserva")
    func cambiosEnElDiscoNuevo() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let copia = try await e.mover(e.pedir())
        try e.escribir("ajustes nuevos", en: e.disco.appendingPathComponent("Brida/Datos/config.json"))
        let resultado = try e.borrarOrigen(copia)
        #expect(resultado.restantes == ["datos-brida/config.json"])
        #expect(!FileManager.default.fileExists(atPath: e.biblioteca.path))
        #expect(e.texto(e.datos.appendingPathComponent("config.json")) == "ajustes")
    }

    @Test("Lo que se descarga mientras se copia también llega al disco nuevo")
    func descargaDuranteLaCopia() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let copia = try await e.mover(e.pedir(), progreso: { hechos, _ in
            guard hechos == 2 else { return }
            try? e.escribir("tarde", en: e.biblioteca.appendingPathComponent("models/tardio/w.gguf"))
            try? e.escribir("peso-a cambiado", en: e.biblioteca.appendingPathComponent("models/a/w.gguf"))
        })
        #expect(e.texto(e.enElDisco.appendingPathComponent("models/tardio/w.gguf")) == "tarde")
        #expect(e.texto(e.enElDisco.appendingPathComponent("models/a/w.gguf")) == "peso-a cambiado")
        #expect(try e.borrarOrigen(copia).restantes.isEmpty)
    }

    @Test("Los catálogos, los enlaces de los motores y sus entornos de Python pasan a la ruta nueva")
    func loQueNombraLaBiblioteca() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let catalogo = e.casa.appendingPathComponent(".gestor-modelos-app/modelos-locales.overrides.json")
        try e.escribir(#"{"mi-modelo": {"pesos": "\#(e.biblioteca.path)/models/a/w.gguf", "args": ["--modelo=~/Brida/AI/models/b"], "nota": "AI/models"}}"#, en: catalogo)
        let motor = e.casa.appendingPathComponent(".minimax/modelos-mlx/mi-modelo")
        try FileManager.default.createDirectory(at: motor.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: motor.path, withDestinationPath: e.biblioteca.path + "/models/a")
        let python = "runtimes/mtplx/v1/.cache/uv-python/cpython/bin"
        try e.escribir("python", en: e.biblioteca.appendingPathComponent(python + "/python3"))
        try e.escribir("home = \(e.biblioteca.path)/\(python)\nversion = 3.14\n", en: e.biblioteca.appendingPathComponent("runtimes/mtplx/v1/.venv/pyvenv.cfg"))
        try e.enlazar("runtimes/mtplx/v1/.venv/bin/python", a: e.biblioteca.path + "/\(python)/python3")

        let copia = try await e.mover(e.pedir())
        #expect(try e.borrarOrigen(copia).restantes.isEmpty)
        #expect(e.texto(catalogo) == #"{"mi-modelo": {"pesos": "\#(e.enElDisco.path)/models/a/w.gguf", "args": ["--modelo=\#(e.enElDisco.path)/models/b"], "nota": "AI/models"}}"#)
        #expect(MigracionAlmacenamiento.apunta(motor) == e.enElDisco.path + "/models/a")
        #expect(e.texto(e.enElDisco.appendingPathComponent("runtimes/mtplx/v1/.venv/pyvenv.cfg")) == "home = \(e.enElDisco.path)/\(python)\nversion = 3.14\n")
        #expect(e.texto(e.enElDisco.appendingPathComponent("runtimes/mtplx/v1/.venv/bin/python")) == "python")
    }

    @Test("Si después se elige otro almacén, la copia pendiente queda anulada")
    func otroAlmacenDespues() throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let nota = try e.pedir()
        #expect(nota.situacion(e.destinos) == .porCopiar)
        try e.escribir(#"{"nvme": "\#(e.raiz.path)/otra/AI"}"#, en: e.destinos.raices)
        #expect(nota.situacion(e.destinos) == .anulada)
    }

    @Test("Cada enlace, según a dónde lleve", arguments: [
        ("/v/AI/models/a", "/v/AI/imagen/x", "../../models/a"),
        ("/V/ai/models/a", "/v/AI/imagen", "../models/a"),
        ("../models/a", "/v/AI/imagen", nil),
        ("/v/AI", "/v/AI/imagen", ".."),
        ("/v/AI-2/m", "/v/AI", nil),
        ("/v/AI/runtimes/m", "/v/AI", nil),
        ("/v/datos/x", "/v/AI/imagen", "/n/Brida/Datos/x"),
        ("../../fuera/x", "/v/AI/imagen", "/v/fuera/x"),
        ("/usr/bin/python3", "/v/AI/imagen", nil),
    ] as [(String, String, String?)])
    func enlaces(apunta: String, carpeta: String, enLaCopia: String?) {
        let mudanzas = Mudanzas([Mudanza(de: "/v/AI", a: "/n/AI", seQuedan: ["runtimes"]), Mudanza(de: "/v/datos", a: "/n/Brida/Datos")])
        #expect(mudanzas.enlace(apunta, en: carpeta) == enLaCopia)
    }
}

// MARK: - La copia dentro de la app

@Suite(.estadoDePruebaPropio)
@MainActor
struct CopiaDeAlmacenEnLaAppTests {
    @Test("Al abrir la app, una copia cortada espera a su disco, sigue sola y después ofrece borrar el anterior")
    func seRetomaAlAbrir() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        await #expect(throws: CambioTroncal.Error.cancelada) {
            try await e.mover(e.pedir(), cancelada: corteCopia(tras: 20))
        }
        let detector = DetectorCambiante([e.mac])
        let app = e.app(detector)
        await app.retomar()
        #expect(app.estado == .parada(motivo: TextosZona02c.t("cambio.copia-espera-disco", "Disco")))

        detector.poner([e.mac, e.nuevo])
        await app.retomar()
        #expect(app.estado == .copiada(enlaces: 0))
        #expect(app.aviso == .motores)
        #expect(ConfiguracionAlmacenamiento.cargar(de: e.destinos.almacenamiento).troncal?.uuid == "nuevo")

        // Otra apertura: ya no hay nada que copiar, y el borrado se sigue ofreciendo.
        let otra = e.app(detector)
        await otra.retomar()
        #expect(otra.estado == .copiada(enlaces: 0))
        await otra.borrarOrigen()
        #expect(otra.estado == .ninguna)
        #expect(!FileManager.default.fileExists(atPath: e.biblioteca.path))
        #expect(e.texto(e.enElDisco.appendingPathComponent(checkpoint)) == "peso")
    }

    @Test("Cancelar retira lo copiado y deja todo como estaba")
    func cancelar() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        let antes = e.arbol(e.biblioteca)
        let app = e.app(DetectorVolumenesSimulado(volumenes: [e.mac, e.nuevo]))
        let plan = try e.pedir().plan
        let tarea = Task { await app.empezar(plan, a: e.nuevo, aceptaDiscoInterno: false) }
        while app.estado == .ninguna { await Task.yield() }
        await app.cancelar()
        await tarea.value
        #expect(app.estado == .ninguna)
        #expect(e.arbol(e.disco).isEmpty)
        #expect(e.arbol(e.biblioteca) == antes)
        #expect(CopiaPendiente.cargar(e.destinos) == nil)
        #expect(RaicesBackend.claves(en: e.destinos.raices)["nvme"] == e.biblioteca.path)
    }

    @Test("Una copia parada también se puede cancelar")
    func cancelarParada() async throws {
        let e = try EscenaCopia(); defer { e.limpiar() }
        await #expect(throws: CambioTroncal.Error.cancelada) {
            try await e.mover(e.pedir(), cancelada: corteCopia(tras: 20))
        }
        let detector = DetectorCambiante([e.mac])
        let app = e.app(detector)
        await app.retomar()
        await app.cancelar()
        #expect(app.estado == .ninguna)
        // Sin el disco delante no se puede retirar lo copiado: se hace en cuanto vuelve, sin copiar nada más.
        #expect(!e.arbol(e.disco).isEmpty)
        detector.poner([e.mac, e.nuevo])
        await app.retomar()
        #expect(app.estado == .ninguna)
        #expect(e.arbol(e.disco).isEmpty)
        #expect(CopiaPendiente.cargar(e.destinos) == nil)
    }
}

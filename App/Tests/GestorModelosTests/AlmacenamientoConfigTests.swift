//
//  AlmacenamientoConfigTests.swift — volúmenes simulados, desconexión, compromiso atómico y ausencia de un disco fijo
//
//  Sin disco real: los volúmenes son un detector simulado y los archivos viven en
//  carpetas temporales propias de cada prueba. No se toca rutas.env ni ~/.config.
//

import Foundation
import Darwin
import Testing
@testable import GestorModelosCore

/// Detector simulado: los volúmenes se declaran a mano.
private struct DetectorSimulado: DetectorVolumenes {
    let volumenes: [VolumenMontado]
    func montados() -> [VolumenMontado] { volumenes }
}

private func volumen(_ uuid: String, _ nombre: String, ruta: String, externo: Bool = true) -> VolumenMontado {
    VolumenMontado(uuid: uuid, nombre: nombre, ruta: ruta,
                          libreBytes: 500_000_000_000, totalBytes: 1_000_000_000_000,
                          tipo: "APFS", externo: externo)
}

/// Carpeta propia de cada prueba bajo el temporal del proceso (`TMPDIR` del arnés). Los volúmenes se simulan
/// con el detector y con `dispositivoSistema` inyectado: no se supone en qué disco cae el temporal.
private func carpetaTemporal(_ prefijo: String = "almac-01") throws -> URL {
    let url = FileManager.default.temporaryDirectory.standardizedFileURL
        .appendingPathComponent("\(prefijo)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite(.estadoDePruebaPropio)
struct AlmacenamientoConfigTests {

    // MARK: Volúmenes y montaje

    @Test("Una carpeta suelta en la ruta no cuenta como montaje, aunque el detector la liste")
    func carpetaSueltaNoEsMontaje() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let detector = DetectorSimulado(volumenes: [volumen("UUID-A", "Disco", ruta: carpeta.path)])
        // Simula un directorio normal del sistema: comparte dispositivo con la raíz.
        var informacion = stat()
        #expect(carpeta.path.withCString { stat($0, &informacion) } == 0)
        #expect(VerificacionMontaje.comprobar(ruta: carpeta.path, uuidEsperado: "UUID-A",
                                              detector: detector, dispositivoSistema: informacion.st_dev)
                == .noMontado)
    }

    @Test("Con dispositivo distinto del sistema y UUID esperado, el volumen está montado")
    func montajeCorrectoSeAcepta() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let detector = DetectorSimulado(volumenes: [volumen("UUID-A", "Disco", ruta: carpeta.path)])
        // dev_t(-1) simula un sistema de archivos distinto del de la carpeta temporal.
        #expect(VerificacionMontaje.comprobar(ruta: carpeta.path, uuidEsperado: "UUID-A",
                                              detector: detector, dispositivoSistema: dev_t(-1)) == .montado)
    }

    @Test("Si la ruta es de otro volumen, se informa del UUID encontrado y no se acepta")
    func otroVolumenSeInforma() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let detector = DetectorSimulado(volumenes: [volumen("UUID-B", "Otro", ruta: carpeta.path)])
        #expect(VerificacionMontaje.comprobar(ruta: carpeta.path, uuidEsperado: "UUID-A",
                                              detector: detector, dispositivoSistema: dev_t(-1))
                == .otroVolumen(uuidEncontrado: "UUID-B"))
    }

    // MARK: Multi-volumen y desconexión

    @Test("Un volumen desconectado aparece como desconectado y su asignación se conserva")
    func desconexionConservaAsignacion() throws {
        let troncal = AsignacionVolumen(uuid: "UUID-T", nombre: "Troncal", ruta: "/Volumes/Troncal")
        let adicional = AsignacionVolumen(uuid: "UUID-X", nombre: "Videos", ruta: "/Volumes/Videos")
        let configuracion = ConfiguracionAlmacenamiento(
            troncal: troncal,
            adicionales: [VolumenAdicional(volumen: adicional, tipos: [.video])])

        // Solo está montado el troncal: el adicional se marca como desconectado.
        let soloTroncal = [volumen("UUID-T", "Troncal", ruta: "/Volumes/Troncal")]
        #expect(configuracion.estadoTroncal(entre: soloTroncal).map { if case .montado = $0 { true } else { false } } == true)
        #expect(configuracion.estadosAdicionales(entre: soloTroncal) == [.desconectado(adicional)])

        // Al volver el volumen, la asignación se recupera sin haber borrado nada.
        let todos = soloTroncal + [volumen("UUID-X", "Videos", ruta: "/Volumes/Videos")]
        let estados = configuracion.estadosAdicionales(entre: todos)
        #expect(estados.count == 1)
        if case let .montado(recuperado) = estados[0] { #expect(recuperado.uuid == "UUID-X") } else { Issue.record("Debía recuperarse") }
    }

    @Test("La configuración sobrevive al ida y vuelta por JSON con el volumen desconectado")
    func configuracionIdaYVuelta() throws {
        let configuracion = ConfiguracionAlmacenamiento(
            troncal: AsignacionVolumen(uuid: "UUID-T", nombre: "Troncal", ruta: "/Volumes/Troncal"),
            adicionales: [VolumenAdicional(volumen: AsignacionVolumen(uuid: "UUID-X", nombre: "Videos", ruta: "/Volumes/Videos"),
                                           tipos: [.video, .loras])])
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("almacenamiento.json")
        try configuracion.codificar().write(to: archivo)
        #expect(ConfiguracionAlmacenamiento.cargar(de: archivo) == configuracion)
    }

    @Test("Un JSON dañado o de una versión futura devuelve configuración vacía sin borrar el archivo")
    func lecturaTolerante() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("almacenamiento.json")
        try Data("no es json".utf8).write(to: archivo)
        #expect(ConfiguracionAlmacenamiento.cargar(de: archivo) == ConfiguracionAlmacenamiento())
        #expect(FileManager.default.fileExists(atPath: archivo.path))
    }

    @Test("Un tipo de biblioteca va al volumen adicional montado que lo aloja; si no hay, ninguno")
    func asignacionPorTipo() {
        let configuracion = ConfiguracionAlmacenamiento(
            adicionales: [VolumenAdicional(volumen: AsignacionVolumen(uuid: "UUID-X", nombre: "Videos", ruta: "/Volumes/Videos"),
                                           tipos: [.video])])
        let montados = [volumen("UUID-X", "Videos", ruta: "/Volumes/Videos")]
        #expect(configuracion.volumenParaTipo(.video, entre: montados)?.uuid == "UUID-X")
        #expect(configuracion.volumenParaTipo(.modelos, entre: montados) == nil)
        #expect(configuracion.volumenParaTipo(.video, entre: []) == nil)
    }

    // MARK: Rutas derivadas

    @Test("Las rutas derivadas cuelgan del troncal elegido y cubren las variables de rutas.env")
    func rutasDerivadas() {
        let rutas = RutasEntorno.derivar(desde: "/Volumes/Mi Disco/")
        let contenido = rutas.contenidoRutasEnv()
        #expect(contenido.contains("export HF_HUB_CACHE=\"/Volumes/Mi Disco/AI/huggingface/hub\""))
        #expect(contenido.contains("export LLAMA_CACHE=\"/Volumes/Mi Disco/AI/llama.cpp\""))
        #expect(contenido.contains("export MODELOS_LOCALES=\"/Volumes/Mi Disco/AI/models\""))
        #expect(!contenido.contains("//AI"))
    }

    // MARK: Compromiso atómico

    @Test("El compromiso aplica todos los archivos y borra el diario")
    func compromisoCompleto() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let a = carpeta.appendingPathComponent("rutas.env")
        let b = carpeta.appendingPathComponent("config/brida.json")
        let diario = carpeta.appendingPathComponent("compromiso.json")
        try CompromisoAlmacenamiento.aplicar([
            CambioArchivo(destino: a, contenido: Data("uno".utf8)),
            CambioArchivo(destino: b, contenido: Data("dos".utf8)),
        ], diario: diario)
        #expect(try String(contentsOf: a, encoding: .utf8) == "uno")
        #expect(try String(contentsOf: b, encoding: .utf8) == "dos")
        #expect(!FileManager.default.fileExists(atPath: diario.path))
        // almacenamiento.json, raices.json y rutas.env son del usuario: 0600.
        for destino in [a, b] {
            let permisos = try FileManager.default.attributesOfItem(atPath: destino.path)[.posixPermissions] as? Int
            #expect(permisos == 0o600)
        }
    }

    @Test("Un corte antes del punto de compromiso no cambia ningún destino")
    func cortePreviaAlCompromiso() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let a = carpeta.appendingPathComponent("rutas.env")
        let b = carpeta.appendingPathComponent("brida.json")
        try Data("viejo-a".utf8).write(to: a)
        try Data("viejo-b".utf8).write(to: b)
        let diario = carpeta.appendingPathComponent("compromiso.json")
        struct Corte: Error {}

        #expect(throws: Corte.self) {
            try CompromisoAlmacenamiento.aplicar([
                CambioArchivo(destino: a, contenido: Data("nuevo-a".utf8)),
                CambioArchivo(destino: b, contenido: Data("nuevo-b".utf8)),
            ], diario: diario, antesDeConfirmar: { throw Corte() })
        }
        #expect(try CompromisoAlmacenamiento.recuperar(diario: diario))
        #expect(try String(contentsOf: a, encoding: .utf8) == "viejo-a")
        #expect(try String(contentsOf: b, encoding: .utf8) == "viejo-b")
        #expect(try CompromisoAlmacenamiento.recuperar(diario: diario) == false)
    }

    @Test("Un corte después del compromiso se reanuda: recuperar termina todos los renombrados")
    func reanudacionTrasCorte() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let a = carpeta.appendingPathComponent("rutas.env")
        let b = carpeta.appendingPathComponent("motores.json")
        let c = carpeta.appendingPathComponent("brida.json")
        try Data("viejo".utf8).write(to: a)
        try Data("viejo".utf8).write(to: b)
        try Data("viejo".utf8).write(to: c)
        let diario = carpeta.appendingPathComponent("compromiso.json")
        struct Corte: Error {}

        // Corte tras renombrar solo el primero: quedan dos pendientes.
        #expect(throws: Corte.self) {
            try CompromisoAlmacenamiento.aplicar([
                CambioArchivo(destino: a, contenido: Data("nuevo".utf8)),
                CambioArchivo(destino: b, contenido: Data("nuevo".utf8)),
                CambioArchivo(destino: c, contenido: Data("nuevo".utf8)),
            ], diario: diario, tras: { indice in if indice == 1 { throw Corte() } })
        }
        #expect(try String(contentsOf: a, encoding: .utf8) == "nuevo")
        #expect(try String(contentsOf: b, encoding: .utf8) == "viejo")

        #expect(try CompromisoAlmacenamiento.recuperar(diario: diario))
        #expect(try String(contentsOf: b, encoding: .utf8) == "nuevo")
        #expect(try String(contentsOf: c, encoding: .utf8) == "nuevo")
        #expect(!FileManager.default.fileExists(atPath: diario.path))
    }

    // MARK: Fallo cerrado y ausencia de un disco fijo

    @Test("El código del almacenamiento no fija DiscoTrabajo fuera de la lista blanca del asistente")
    func sinDiscoFijoEnElNucleoNuevo() throws {
        // Lista blanca: solo los valores por defecto del asistente (ninguno en el núcleo nuevo).
        let fuentes = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelosCore/Almacenamiento", isDirectory: true)
        let archivos = try FileManager.default.contentsOfDirectory(at: fuentes, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(!archivos.isEmpty)
        for archivo in archivos {
            let texto = try String(contentsOf: archivo, encoding: .utf8)
            #expect(!texto.contains("DiscoTrabajo"), "\(archivo.lastPathComponent) fija DiscoTrabajo")
        }
    }
}

@Suite(.estadoDePruebaPropio)
struct MigracionYDiscoInternoTests {

    @Test("Con la protección activa, el disco interno no puede ser el troncal")
    func discoInternoProtegido() {
        let interno = VolumenMontado(uuid: "UUID-SYS", nombre: "Macintosh HD", ruta: "/",
                                     libreBytes: 900, totalBytes: 1000, tipo: "APFS", externo: false)
        let protegida = ConfiguracionAlmacenamiento(protegerDiscoInterno: true)
        let permitida = ConfiguracionAlmacenamiento()
        #expect(!protegida.puedeSerTroncal(interno))
        #expect(permitida.puedeSerTroncal(interno))
    }

    @Test("El asistente propone el externo con más espacio; con la protección y sin externos, ninguno")
    func recomendacionDeVolumen() {
        let sistema = VolumenMontado(uuid: "UUID-SYS", nombre: "Macintosh HD", ruta: "/",
                                     libreBytes: 900, totalBytes: 1000, tipo: "APFS", externo: false)
        let pequeno = volumen("UUID-1", "Pequeño", ruta: "/Volumes/Pequeño")
        let grande = VolumenMontado(uuid: "UUID-2", nombre: "Grande", ruta: "/Volumes/Grande",
                                    libreBytes: 800_000_000_000_000, totalBytes: 2000_000_000_000_000, tipo: "APFS", externo: true)
        #expect(ConfiguracionAlmacenamiento.recomendado(entre: [sistema, pequeno, grande], protegerDiscoInterno: true)?.uuid == "UUID-2")
        #expect(ConfiguracionAlmacenamiento.recomendado(entre: [sistema], protegerDiscoInterno: true) == nil)
        #expect(ConfiguracionAlmacenamiento.recomendado(entre: [sistema], protegerDiscoInterno: false)?.uuid == "UUID-SYS")
    }

    @Test("Un volumen de red nunca se propone solo, aunque sea el que más espacio tiene")
    func recomendacionSinRed() {
        let sistema = VolumenMontado(uuid: "UUID-SYS", nombre: "Macintosh HD", ruta: "/",
                                     libreBytes: 900, totalBytes: 1000, tipo: "APFS", externo: false)
        let red = VolumenMontado(uuid: "red:smbfs://192.0.2.10/datosprueba", nombre: "DatosPrueba",
                                 ruta: "/Volumes/DatosPrueba", libreBytes: 9_000_000, totalBytes: 10_000_000,
                                 tipo: "smbfs", externo: true)
        let usb = VolumenMontado(uuid: "UUID-USB", nombre: "USB", ruta: "/Volumes/USB",
                                 libreBytes: 50, totalBytes: 100, tipo: "APFS", externo: true)
        #expect(ConfiguracionAlmacenamiento.recomendado(entre: [sistema, red, usb], protegerDiscoInterno: false)?.uuid == "UUID-USB")
        #expect(ConfiguracionAlmacenamiento.recomendado(entre: [sistema, red], protegerDiscoInterno: false)?.uuid == "UUID-SYS")
        #expect(ConfiguracionAlmacenamiento.recomendado(entre: [sistema, red], protegerDiscoInterno: true) == nil)
    }

    @Test("La configuración sin el campo de protección se lee con la protección desactivada")
    func campoNuevoPorDefecto() throws {
        let json = Data(#"{"version":1,"adicionales":[]}"#.utf8)
        let configuracion = try JSONDecoder().decode(ConfiguracionAlmacenamiento.self, from: json)
        #expect(configuracion.protegerDiscoInterno == false)
        #expect(configuracion.troncal == nil)
    }

    @Test("El sistema de la ruta / cuenta como montado con su UUID")
    func volumenDeSistemaMontado() {
        let detector = DetectorSimulado(volumenes: [VolumenMontado(uuid: "UUID-SYS", nombre: "Macintosh HD", ruta: "/",
                                                                  libreBytes: 1, totalBytes: 2, tipo: "APFS", externo: false)])
        #expect(VerificacionMontaje.comprobar(ruta: "/", uuidEsperado: "UUID-SYS", detector: detector) == .montado)
    }

    @Test("La migración calcula tamaño y espacio antes de copiar y no toca el origen")
    func planPrevio() throws {
        let origen = try arbolDePrueba(["a.gguf": 3000, "carpeta/b.safetensors": 5000])
        defer { try? FileManager.default.removeItem(at: origen) }
        let destino = origen.deletingLastPathComponent().appendingPathComponent("destino-\(UUID().uuidString)")
        let plan = try MigracionAlmacenamiento.planificar(origen: origen, destino: destino, espacioLibreDestino: 4000)
        #expect(plan.totalBytes == 8000)
        #expect(plan.archivos.map(\.ruta) == ["a.gguf", "carpeta/b.safetensors"])
        #expect(!plan.espacioSuficiente)
        #expect(FileManager.default.fileExists(atPath: origen.appendingPathComponent("a.gguf").path))
    }

    @Test("Una migración interrumpida se reanuda y todos los archivos quedan verificados por hash")
    func migracionConInterrupcionYReanudacion() throws {
        let origen = try arbolDePrueba(["a.gguf": 300_000, "carpeta/b.bin": 200_000, "c.txt": 10])
        defer { try? FileManager.default.removeItem(at: origen) }
        let destino = origen.deletingLastPathComponent().appendingPathComponent("destino-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: destino) }
        let plan = try MigracionAlmacenamiento.planificar(origen: origen, destino: destino, espacioLibreDestino: 10_000_000)
        struct Corte: Error {}

        #expect(throws: Corte.self) {
            try MigracionAlmacenamiento.ejecutar(plan, origen: origen, destino: destino,
                                                 tras: { indice in if indice == 1 { throw Corte() } })
        }
        // Tras el corte solo hay un archivo copiado; el diario guarda su hash verificado.
        #expect(FileManager.default.fileExists(atPath: destino.appendingPathComponent("a.gguf").path))
        #expect(!FileManager.default.fileExists(atPath: destino.appendingPathComponent("c.txt").path))

        try MigracionAlmacenamiento.ejecutar(plan, origen: origen, destino: destino)
        for archivo in plan.archivos {
            let hashOrigen = try MigracionAlmacenamiento.sha256(de: origen.appendingPathComponent(archivo.ruta))
            let hashDestino = try MigracionAlmacenamiento.sha256(de: destino.appendingPathComponent(archivo.ruta))
            #expect(hashOrigen == hashDestino, "\(archivo.ruta) no coincide")
            // El origen se conserva hasta la confirmación posterior.
            #expect(FileManager.default.fileExists(atPath: origen.appendingPathComponent(archivo.ruta).path))
        }
        #expect(!FileManager.default.fileExists(atPath: destino.appendingPathComponent(MigracionAlmacenamiento.nombreDiario).path))
    }

    @Test("Al reanudar, vuelve a copiar un destino alterado después del último hash verificado")
    func reanudacionReverificaDestino() throws {
        let origen = try arbolDePrueba(["a.bin": 128_000, "b.bin": 96_000])
        defer { try? FileManager.default.removeItem(at: origen) }
        let destino = origen.deletingLastPathComponent().appendingPathComponent("destino-recheck-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: destino) }
        let plan = try MigracionAlmacenamiento.planificar(origen: origen, destino: destino,
                                                         espacioLibreDestino: 1_000_000)
        struct Corte: Error {}
        #expect(throws: Corte.self) {
            try MigracionAlmacenamiento.ejecutar(plan, origen: origen, destino: destino,
                                                 tras: { indice in if indice == 1 { throw Corte() } })
        }
        try Data("alterado".utf8).write(to: destino.appendingPathComponent("a.bin"))

        try MigracionAlmacenamiento.ejecutar(plan, origen: origen, destino: destino)
        #expect(try MigracionAlmacenamiento.sha256(de: origen.appendingPathComponent("a.bin"))
                == MigracionAlmacenamiento.sha256(de: destino.appendingPathComponent("a.bin")))
        #expect(!FileManager.default.fileExists(atPath: destino.appendingPathComponent(MigracionAlmacenamiento.nombreDiario).path))
    }

    @Test("Si el volumen se desconecta antes de escribir, la migración no crea el destino")
    func desconexionAntesDeEscrituraNoCreaDestino() throws {
        let origen = try arbolDePrueba(["a.bin": 128_000])
        defer { try? FileManager.default.removeItem(at: origen) }
        let destino = origen.deletingLastPathComponent().appendingPathComponent("destino-desconectado-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: destino) }
        let plan = try MigracionAlmacenamiento.planificar(origen: origen, destino: destino,
                                                         espacioLibreDestino: 1_000_000)
        #expect(throws: MigracionAlmacenamiento.Error.destinoNoMontado) {
            try MigracionAlmacenamiento.ejecutar(plan, origen: origen, destino: destino,
                comprobarDestino: { throw MigracionAlmacenamiento.Error.destinoNoMontado })
        }
        #expect(!FileManager.default.fileExists(atPath: destino.path))
    }

    /// Crea un árbol temporal con archivos de los tamaños indicados (bytes deterministas).
    private func arbolDePrueba(_ archivos: [String: Int]) throws -> URL {
        let raiz = try carpetaTemporal("almac-mig")
        for (ruta, bytes) in archivos {
            let url = raiz.appendingPathComponent(ruta)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<bytes).map { UInt8($0 % 251) }).write(to: url)
        }
        return raiz
    }
}

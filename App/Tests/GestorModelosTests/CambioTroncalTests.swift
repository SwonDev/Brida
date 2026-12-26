//
//  CambioTroncalTests.swift — conexión de `rutas.env` y `raices.json` al troncal
//
//  Sin disco real: los volúmenes son carpetas bajo el temporal del arnés con un detector simulado y los
//  destinos son siempre los aislados. Ninguna prueba lee ni escribe `~/.config`.
//

import Foundation
import Darwin
import Testing
@testable import GestorModelosCore

private struct DetectorFijo: DetectorVolumenes {
    var volumenes: [VolumenMontado]
    func montados() -> [VolumenMontado] { volumenes }
}

/// Carpeta propia de la prueba bajo el temporal del proceso. Los volúmenes se simulan con un detector y con
/// `dispositivoSistema` inyectado, así que no importa en qué disco caiga el temporal.
private func carpetaPrueba(_ prefijo: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.standardizedFileURL
        .appendingPathComponent("\(prefijo)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func volumenEn(_ carpeta: URL, uuid: String, externo: Bool = true,
                       libre: Int64 = 1_000_000_000) -> VolumenMontado {
    VolumenMontado(uuid: uuid, nombre: carpeta.lastPathComponent, ruta: carpeta.path,
                   libreBytes: libre, totalBytes: 2_000_000_000, tipo: "APFS", externo: externo)
}

/// Pequeño sistema de archivos de la prueba: dos volúmenes y los destinos aislados.
private struct Escenario {
    let raiz: URL
    let viejo: URL
    let nuevo: URL
    let destinos: DestinosConfiguracion
    let datosBrida: URL

    init() throws {
        raiz = try carpetaPrueba("cambio-troncal")
        viejo = raiz.appendingPathComponent("volumen-viejo", isDirectory: true)
        nuevo = raiz.appendingPathComponent("volumen-nuevo", isDirectory: true)
        datosBrida = raiz.appendingPathComponent("datos-brida", isDirectory: true)
        destinos = .aisladas(en: raiz.appendingPathComponent("almacen", isDirectory: true))
        for carpeta in [viejo, nuevo, datosBrida] {
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        }
    }

    func escribir(_ texto: String, en url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(texto.utf8).write(to: url)
    }

    func limpiar() { try? FileManager.default.removeItem(at: raiz) }
}

private let sistemaAjeno = dev_t(-1)

@Suite(.estadoDePruebaPropio)
struct CambioTroncalTests {

    // MARK: raices.json

    @Test("raices.json nuevo solo lleva `nvme`: el resto lo deriva rutas.py")
    func raicesNuevo() throws {
        let datos = try RaicesBackend.contenido(existente: nil, raizModelos: "/Volumes/Disco/AI")
        let objeto = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: String])
        #expect(objeto == ["nvme": "/Volumes/Disco/AI"])
    }

    @Test("Al cambiar de troncal se conservan las claves ajenas y se sueltan las derivadas del anterior")
    func raicesConservaAjenas() throws {
        let previo = Data("""
        {"nvme": "/Volumes/Viejo/AI", "runtimes": "/Users/x/AI/runtimes",
         "hf_hub": "/Volumes/Viejo/AI/huggingface/hub", "estado": "/Volumes/Otro/estado"}
        """.utf8)
        let datos = try RaicesBackend.contenido(existente: previo, raizModelos: "/Volumes/Nuevo/AI")
        let objeto = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: String])
        #expect(objeto["nvme"] == "/Volumes/Nuevo/AI")
        #expect(objeto["runtimes"] == "/Users/x/AI/runtimes")
        #expect(objeto["hf_hub"] == nil, "colgaba del troncal anterior: debe seguir al nuevo")
        #expect(objeto["estado"] == "/Volumes/Otro/estado", "elegida a mano fuera del troncal: se respeta")
    }

    @Test("Un raices.json ilegible no se pisa")
    func raicesIlegible() {
        #expect(throws: RaicesBackend.Error.ilegible) {
            try RaicesBackend.contenido(existente: Data("no es json".utf8), raizModelos: "/Volumes/N/AI")
        }
    }

    // MARK: rutas.env

    @Test("rutas.env existente: se reescriben los valores conocidos y se conserva todo lo demás")
    func rutasEnvConservaLoDemas() {
        let previo = """
        # Cabecera de la persona
        export MODELOS_LOCALES="/Volumes/Viejo/AI/models"        # GGUF propios
        export OTRA_COSA="no tocar"
        export HF_HUB_CACHE="/Volumes/Viejo/AI/huggingface/hub"
        # El token sigue en ~/.cache/huggingface
        """
        let nuevo = RutasEntorno.derivar(desde: "/Volumes/Nuevo").aplicar(sobre: previo)
        #expect(nuevo.contains("# Cabecera de la persona"))
        #expect(nuevo.contains("export MODELOS_LOCALES=\"/Volumes/Nuevo/AI/models\"        # GGUF propios"))
        #expect(nuevo.contains("export OTRA_COSA=\"no tocar\""))
        #expect(nuevo.contains("export HF_HUB_CACHE=\"/Volumes/Nuevo/AI/huggingface/hub\""))
        #expect(nuevo.contains("export LLAMA_CACHE=\"/Volumes/Nuevo/AI/llama.cpp\""), "las que faltaban se añaden")
        #expect(!nuevo.contains("Viejo"))
        #expect(nuevo.hasSuffix("\n"))
    }

    @Test("Sin rutas.env previo se genera el archivo completo")
    func rutasEnvNuevo() {
        let rutas = RutasEntorno.derivar(desde: "/Volumes/Nuevo")
        #expect(rutas.aplicar(sobre: nil) == rutas.contenidoRutasEnv())
    }

    // MARK: volúmenes

    @Test("El disco interno escribe en la carpeta personal, nunca en la raíz del sistema")
    func discoInternoUsaCarpetaPersonal() {
        let casa = URL(fileURLWithPath: "/Users/prueba", isDirectory: true)
        let interno = VolumenMontado(uuid: "mac", nombre: "Mac", ruta: "/", libreBytes: 1, totalBytes: 2,
                                     tipo: "APFS", externo: false)
        #expect(interno.raizModelos(carpetaPersonal: casa).path == "/Users/prueba/Brida/AI",
                "no se reutiliza ~/AI: puede contener otras cosas")
        #expect(interno.raizDatos(carpetaPersonal: casa).path == "/Users/prueba/Brida/Datos")
        let externo = VolumenMontado(uuid: "x", nombre: "X", ruta: "/Volumes/X", libreBytes: 1, totalBytes: 2,
                                     tipo: "APFS", externo: true)
        #expect(externo.raizModelos(carpetaPersonal: casa).path == "/Volumes/X/AI")
    }

    @Test("Con el disco interno y una carpeta personal que cuelga de la raíz del sistema no se escribe nada")
    func raizNoEscribibleFallaCerrado() throws {
        let e = try Escenario()
        defer { e.limpiar() }
        let interno = VolumenMontado(uuid: "mac", nombre: "Mac", ruta: "/", libreBytes: 1_000_000_000,
                                     totalBytes: 2_000_000_000, tipo: "APFS", externo: false)
        let detector = DetectorFijo(volumenes: [interno])
        // Una carpeta personal que cuelga directamente de `/` no sirve: la raíz derivada sería `/Users/Brida/AI`.
        let destinos = DestinosConfiguracion(almacenamiento: e.destinos.almacenamiento, raices: e.destinos.raices,
                                             rutasEnv: e.destinos.rutasEnv, diario: e.destinos.diario,
                                             carpetaPersonal: URL(fileURLWithPath: "/Users", isDirectory: true),
                                             aislado: true)
        var configuracion = ConfiguracionAlmacenamiento()
        configuracion.troncal = AsignacionVolumen(uuid: interno.uuid, nombre: interno.nombre, ruta: interno.ruta)

        #expect(throws: CambioTroncal.Error.raizNoEscribible) {
            try CambioTroncal.confirmar(configuracion: configuracion, nuevo: interno, destinos: destinos,
                                        detector: detector, conexion: .activa, aceptaDiscoInterno: true)
        }
        #expect(throws: CambioTroncal.Error.raizNoEscribible) {
            try CambioTroncal.planificar(datosBrida: e.datosBrida, troncalActual: nil, nuevo: interno,
                                         detector: detector, destinos: destinos)
        }
        for archivo in [destinos.almacenamiento, destinos.raices, destinos.rutasEnv, destinos.diario] {
            #expect(!FileManager.default.fileExists(atPath: archivo.path))
        }
    }

    // MARK: destinos aislados

    @Test("En pruebas, los destinos viven en el almacén aislado y nunca en ~/.config")
    func destinosAisladosEnPruebas() {
        #expect(AlmacenamientoConfig.esInstanciaAislada())
        let destinos = AlmacenamientoConfig.destinos
        let casaReal = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path + "/.config"
        for url in [destinos.almacenamiento, destinos.raices, destinos.rutasEnv, destinos.diario] {
            #expect(url.standardizedFileURL.path.hasPrefix(AlmacenBrida.base().standardizedFileURL.path + "/"))
            #expect(!url.standardizedFileURL.path.hasPrefix(casaReal))
        }
        #expect(destinos.aislado)
        #expect(destinos.carpetaPersonal.standardizedFileURL.path
                != FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path)
        #expect(destinos.carpetaPersonal.standardizedFileURL.path
            .hasPrefix(AlmacenBrida.base().standardizedFileURL.path + "/"))
    }

    @Test("Con --almacen, un bundle de pruebas o el render sin pantalla, la instancia es aislada")
    func instanciaAisladaPorArgumentos() {
        let normal: [String: String] = [:]
        let produccion = "dev.swon.brida"
        #expect(!AlmacenamientoConfig.esInstanciaAislada(argumentos: ["Brida"], entorno: normal,
                                                          identificadorBundle: produccion, incluirBundles: false))
        #expect(AlmacenamientoConfig.esInstanciaAislada(argumentos: ["Brida", "--almacen=/tmp/x"], entorno: normal,
                                                         identificadorBundle: produccion, incluirBundles: false))
        #expect(AlmacenamientoConfig.esInstanciaAislada(argumentos: ["Brida"], entorno: normal,
                                                         identificadorBundle: produccion + ".pruebas.5",
                                                         incluirBundles: false))
        #expect(AlmacenamientoConfig.esInstanciaAislada(argumentos: ["Brida", "--render-sin-pantalla=x"],
                                                         entorno: normal, identificadorBundle: produccion,
                                                         incluirBundles: false))
    }

    @Test("Los destinos reales siguen la convención de rutas.py y de las terminales")
    func destinosReales() {
        let casa = URL(fileURLWithPath: "/Users/prueba", isDirectory: true)
        let reales = DestinosConfiguracion.reales(carpetaPersonal: casa)
        #expect(reales.raices.path == "/Users/prueba/.config/brida/raices.json")
        #expect(reales.almacenamiento.path == "/Users/prueba/.config/brida/almacenamiento.json")
        #expect(reales.rutasEnv.path == "/Users/prueba/.config/modelos-locales/rutas.env")
        #expect(!reales.aislado)
    }

    // MARK: confirmar (vía real: archivos, compromiso y verificación de montaje)

    @Test("Confirmar escribe configuración, raices.json y rutas.env juntos y conserva lo que ya había")
    func confirmarEscribeTresArchivos() throws {
        let e = try Escenario()
        defer { e.limpiar() }
        try e.escribir("# mío\nexport MODELOS_LOCALES=\"/x/viejo\"   # propio\nexport OTRA=\"1\"\n", en: e.destinos.rutasEnv)
        try e.escribir(#"{"runtimes": "/r"}"#, en: e.destinos.raices)
        let nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        var configuracion = ConfiguracionAlmacenamiento()
        configuracion.troncal = AsignacionVolumen(uuid: nuevo.uuid, nombre: nuevo.nombre, ruta: nuevo.ruta)

        try CambioTroncal.confirmar(configuracion: configuracion, nuevo: nuevo, destinos: e.destinos,
                                    detector: DetectorFijo(volumenes: [nuevo]), conexion: .activa, dispositivoSistema: sistemaAjeno)

        #expect(ConfiguracionAlmacenamiento.cargar(de: e.destinos.almacenamiento).troncal?.uuid == "nuevo")
        let raices = try #require(try JSONSerialization.jsonObject(
            with: Data(contentsOf: e.destinos.raices)) as? [String: String])
        #expect(raices["nvme"] == e.nuevo.appendingPathComponent("AI").path)
        #expect(raices["runtimes"] == "/r")
        let env = try String(contentsOf: e.destinos.rutasEnv, encoding: .utf8)
        #expect(env.contains("# mío"))
        #expect(env.contains("export MODELOS_LOCALES=\"\(e.nuevo.path)/AI/models\"   # propio"))
        #expect(env.contains("export OTRA=\"1\""))
        var esCarpeta: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: e.nuevo.appendingPathComponent("AI").path, isDirectory: &esCarpeta)
                && esCarpeta.boolValue, "rutas.py exige que la raíz exista")
        #expect(!FileManager.default.fileExists(atPath: e.destinos.diario.path), "el diario se retira al terminar")
    }

    @Test("Cambiar de almacén conserva los motores instalados y la caché de modelos propia",
          arguments: [(viejoEnRed: true, motorEnElNuevo: false), (viejoEnRed: false, motorEnElNuevo: false),
                      (viejoEnRed: false, motorEnElNuevo: true)])
    func confirmarConservaMotores(viejoEnRed: Bool, motorEnElNuevo: Bool) throws {
        let e = try Escenario()
        defer { e.limpiar() }
        let casa = e.destinos.carpetaPersonal
        let modelosViejos = e.viejo.appendingPathComponent("AI")
        let motores = viejoEnRed ? casa.appendingPathComponent("AI/runtimes") : modelosViejos.appendingPathComponent("runtimes")
        let cache = casa.appendingPathComponent("cache-propia/hub")
        try e.escribir("x", en: motores.appendingPathComponent("llamacpp/bin"))
        if motorEnElNuevo { try e.escribir("x", en: e.nuevo.appendingPathComponent("AI/runtimes/llamacpp/bin")) }
        try e.escribir(#"{"nvme": "\#(modelosViejos.path)", "hf_hub": "\#(cache.path)"}"#, en: e.destinos.raices)
        var configuracion = ConfiguracionAlmacenamiento()
        configuracion.troncal = AsignacionVolumen(uuid: viejoEnRed ? "red:smb://nas/modelos" : "viejo",
                                                  nombre: "Viejo", ruta: e.viejo.path)
        try e.escribir(String(decoding: try configuracion.codificar(), as: UTF8.self), en: e.destinos.almacenamiento)
        let nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        configuracion.troncal = AsignacionVolumen(uuid: nuevo.uuid, nombre: nuevo.nombre, ruta: nuevo.ruta)

        try CambioTroncal.confirmar(configuracion: configuracion, nuevo: nuevo, destinos: e.destinos,
                                    detector: DetectorFijo(volumenes: [nuevo]), conexion: .activa, dispositivoSistema: sistemaAjeno)

        let raices = RaicesBackend.claves(en: e.destinos.raices)
        #expect(raices["runtimes"] == (motorEnElNuevo ? nil : motores.path), "los motores copiados siguen al almacén nuevo")
        #expect(raices["hf_hub"] == cache.path)
        #expect(try String(contentsOf: e.destinos.rutasEnv, encoding: .utf8).contains("export HF_HUB_CACHE=\"\(cache.path)\""))
    }

    @Test("De un Mac recién estrenado a otro disco: los motores siguen en uso y los modelos, en su sitio")
    func confirmarDesdeUnMacRecienEstrenado() throws {
        let e = try Escenario()
        defer { e.limpiar() }
        let biblioteca = e.destinos.carpetaPersonal.appendingPathComponent("Brida/AI")
        let motores = biblioteca.appendingPathComponent("runtimes")
        let modelo = biblioteca.appendingPathComponent("huggingface/hub/models--org--previo/peso")
        try e.escribir("x", en: motores.appendingPathComponent("llamacpp/bin"))
        try e.escribir("x", en: modelo)
        try e.escribir(#"{"nvme": "\#(biblioteca.path)", "hf_hub": "\#(biblioteca.path)/huggingface/hub"}"#, en: e.destinos.raices)
        let nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        var configuracion = ConfiguracionAlmacenamiento()
        configuracion.troncal = AsignacionVolumen(uuid: nuevo.uuid, nombre: nuevo.nombre, ruta: nuevo.ruta)

        try CambioTroncal.confirmar(configuracion: configuracion, nuevo: nuevo, destinos: e.destinos,
                                    detector: DetectorFijo(volumenes: [nuevo]), conexion: .activa, dispositivoSistema: sistemaAjeno)

        let raices = RaicesBackend.claves(en: e.destinos.raices)
        #expect(raices["nvme"] == e.nuevo.appendingPathComponent("AI").path)
        #expect(raices["runtimes"] == motores.path)
        #expect(FileManager.default.fileExists(atPath: modelo.path))
    }

    @Test("Mover desde un Mac recién estrenado, o desde una carpeta propia, incluye los modelos",
          arguments: ["Brida/AI", "Modelos/AI"])
    func moverDesdeUnMacRecienEstrenado(carpeta: String) throws {
        let e = try Escenario()
        defer { e.limpiar() }
        let biblioteca = e.destinos.carpetaPersonal.appendingPathComponent(carpeta)
        try e.escribir("x", en: biblioteca.appendingPathComponent("imagen/loras/mia.safetensors"))
        try e.escribir("ajustes", en: e.datosBrida.appendingPathComponent("config.json"))
        try e.escribir(#"{"nvme": "\#(biblioteca.path)"}"#, en: e.destinos.raices)
        let nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        let plan = try CambioTroncal.planificar(
            datosBrida: e.datosBrida, troncalActual: nil, nuevo: nuevo, detector: DetectorFijo(volumenes: [nuevo]),
            destinos: e.destinos, conexion: .activa, dispositivoSistema: sistemaAjeno)
        #expect(plan.pares.map(\.etiqueta) == ["Datos de Brida", "Modelos y cachés"])
        #expect(plan.pares.last?.origen.path == biblioteca.path)
        #expect(plan.volumenOrigenNombre == NombreAlmacenamiento.nombreDelDiscoDelMac)
    }

    @Test("Una biblioteca que contiene el destino no se copia dentro de sí misma")
    func bibliotecaQueContieneElDestino() throws {
        let e = try Escenario()
        defer { e.limpiar() }
        try e.escribir("x", en: e.nuevo.appendingPathComponent("models/w.gguf"))
        try e.escribir(#"{"nvme": "\#(e.nuevo.path)"}"#, en: e.destinos.raices)
        let nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        let plan = try CambioTroncal.planificar(
            datosBrida: e.datosBrida, troncalActual: nil, nuevo: nuevo, detector: DetectorFijo(volumenes: [nuevo]),
            destinos: e.destinos, conexion: .activa, dispositivoSistema: sistemaAjeno)
        #expect(plan.pares.map(\.etiqueta) == ["Datos de Brida"])
    }

    /// Cambia el almacén a `disco` con lo que haya guardado ahora y devuelve la configuración escrita.
    private func cambiar(_ e: Escenario, a disco: VolumenMontado, montados: [VolumenMontado],
                         plan: PlanTroncal? = nil) throws -> ConfiguracionAlmacenamiento {
        var nueva = ConfiguracionAlmacenamiento.cargar(de: e.destinos.almacenamiento)
        nueva.troncal = AsignacionVolumen(uuid: disco.uuid, nombre: disco.nombre, ruta: disco.ruta)
        let guardada = try CambioTroncal.confirmar(
            configuracion: nueva, nuevo: disco, destinos: e.destinos, detector: DetectorFijo(volumenes: montados),
            conexion: .activa, dispositivoSistema: sistemaAjeno, plan: plan)
        #expect(ConfiguracionAlmacenamiento.cargar(de: e.destinos.almacenamiento) == guardada)
        return guardada
    }

    @Test("Empezar vacío declara la biblioteca que se queda en este Mac")
    func empezarVacioConservaLaBibliotecaDeEsteMac() throws {
        let e = try Escenario()
        defer { e.limpiar() }
        let biblioteca = e.destinos.carpetaPersonal.appendingPathComponent("Modelos/AI")
        try e.escribir("x", en: biblioteca.appendingPathComponent("imagen/loras/mia.safetensors"))
        try e.escribir(#"{"nvme": "\#(biblioteca.path)", "hf_hub": "\#(biblioteca.path)/hub"}"#, en: e.destinos.raices)
        let mac = VolumenMontado(uuid: "mac", nombre: "Macintosh HD", ruta: "/", libreBytes: 1, totalBytes: 2,
                                 tipo: "APFS", externo: false)
        let nuevo = volumenEn(e.nuevo, uuid: "nuevo")

        let guardada = try cambiar(e, a: nuevo, montados: [mac, nuevo])

        #expect(guardada.adicionales == [VolumenAdicional(
            volumen: AsignacionVolumen(uuid: "mac", nombre: "Macintosh HD", ruta: "/"), tipos: [],
            bibliotecas: [BibliotecaAnterior(raiz: biblioteca.path, hfHub: biblioteca.path + "/hub")])])
    }

    @Test("De un disco externo a otro: el que conserva la biblioteca y los motores queda declarado",
          arguments: [true, false])
    func deUnExternoAOtro(viejoConectado: Bool) throws {
        let e = try Escenario()
        defer { e.limpiar() }
        let viejo = volumenEn(e.viejo, uuid: "viejo"), nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        let motores = e.viejo.appendingPathComponent("AI/runtimes")
        try e.escribir("x", en: motores.appendingPathComponent("mlx-vlm/v1/bin"))
        try e.escribir("x", en: e.viejo.appendingPathComponent("AI/models/Mi-GGUF/w.gguf"))
        try e.escribir(#"{"nvme": "\#(e.viejo.path)/AI", "runtimes": "\#(motores.path)"}"#, en: e.destinos.raices)
        let asignado = AsignacionVolumen(uuid: viejo.uuid, nombre: viejo.nombre, ruta: viejo.ruta)
        try e.escribir(String(decoding: try ConfiguracionAlmacenamiento(troncal: asignado).codificar(), as: UTF8.self),
                       en: e.destinos.almacenamiento)

        let montados = viejoConectado ? [viejo, nuevo] : [nuevo]
        let guardada = try cambiar(e, a: nuevo, montados: montados)

        #expect(RaicesBackend.claves(en: e.destinos.raices)["runtimes"] == motores.path)
        #expect(guardada.adicionales == [VolumenAdicional(
            volumen: asignado, tipos: [], bibliotecas: [BibliotecaAnterior(raiz: e.viejo.path + "/AI")])])
        #expect(guardada.declaracion(de: motores.path, montados: montados)?.uuid == "viejo")
    }

    @Test("Volver al disco anterior no lo deja repetido, y el otro pasa a ser el conservado")
    func idaYVuelta() throws {
        let e = try Escenario()
        defer { e.limpiar() }
        let viejo = volumenEn(e.viejo, uuid: "viejo"), nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        for disco in [viejo, nuevo] {
            try e.escribir("x", en: URL(fileURLWithPath: disco.ruta).appendingPathComponent("AI/models/w.gguf"))
        }
        try e.escribir(#"{"nvme": "\#(e.viejo.path)/AI"}"#, en: e.destinos.raices)

        _ = try cambiar(e, a: nuevo, montados: [viejo, nuevo])
        let guardada = try cambiar(e, a: viejo, montados: [viejo, nuevo])

        #expect(guardada.adicionales.map(\.volumen.uuid) == ["nuevo"])
        #expect(guardada.adicionales.flatMap(\.bibliotecas) == [BibliotecaAnterior(raiz: e.nuevo.path + "/AI")])
    }

    @Test("Al mover, la biblioteca copiada no se conserva; el disco de unos motores elegidos a mano sigue declarado")
    func moverNoConservaLaCopiada() throws {
        let e = try Escenario()
        defer { e.limpiar() }
        let viejo = volumenEn(e.viejo, uuid: "viejo"), nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        try e.escribir("x", en: e.viejo.appendingPathComponent("AI/models/w.gguf"))
        try e.escribir(#"{"nvme": "\#(e.viejo.path)/AI", "runtimes": "\#(e.viejo.path)/motores"}"#, en: e.destinos.raices)
        let plan = try CambioTroncal.planificar(
            datosBrida: e.datosBrida, troncalActual: nil, nuevo: nuevo, detector: DetectorFijo(volumenes: [viejo, nuevo]),
            destinos: e.destinos, conexion: .activa, dispositivoSistema: sistemaAjeno)

        let guardada = try cambiar(e, a: nuevo, montados: [viejo, nuevo], plan: plan)

        #expect(guardada.adicionales == [VolumenAdicional(
            volumen: AsignacionVolumen(uuid: "viejo", nombre: viejo.nombre, ruta: viejo.ruta), tipos: [])])
    }

    @Test("El disco del Mac declarado no cubre otro disco, esté montado o no")
    func elDiscoDelMacNoCubreOtros() throws {
        let configuracion = ConfiguracionAlmacenamiento(
            troncal: AsignacionVolumen(uuid: "mac", nombre: "Macintosh HD", ruta: "/"))
        let montado = VolumenMontado(uuid: "x", nombre: "X", ruta: "/private/tmp/x", libreBytes: 1, totalBytes: 2,
                                     tipo: "APFS", externo: true)
        #expect(configuracion.declaracion(de: "/Users/prueba/AI", montados: [montado])?.uuid == "mac")
        #expect(configuracion.declaracion(de: "/Volumes/Ausente/AI/runtimes", montados: [montado]) == nil)
        #expect(configuracion.declaracion(de: "/private/tmp/x/AI", montados: [montado]) == nil)
    }

    @Test("Unos motores en red, o que no se sabe dónde están, nunca se fijan como carpeta de motores",
          arguments: [(true, true), (false, false), (nil, false)] as [(Bool?, Bool)])
    func motoresEnRedNoSeConservan(local: Bool?, seConservan: Bool) throws {
        let e = try Escenario()
        defer { e.limpiar() }
        let motores = e.viejo.appendingPathComponent("AI/runtimes")
        try e.escribir("x", en: motores.appendingPathComponent("llamacpp/bin"))
        let conservada = RaicesBackend.motoresAConservar(
            enUso: motores.path, nueva: e.nuevo.appendingPathComponent("AI/runtimes").path, sonda: { _ in local })
        #expect(conservada == (seConservan ? motores.path : nil))
    }

    @Test("Fallo cerrado: un disco desconectado, ajeno o protegido no escribe nada")
    func confirmarFalloCerrado() throws {
        let e = try Escenario()
        defer { e.limpiar() }
        let nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        var configuracion = ConfiguracionAlmacenamiento()
        configuracion.troncal = AsignacionVolumen(uuid: nuevo.uuid, nombre: nuevo.nombre, ruta: nuevo.ruta)

        #expect(throws: CambioTroncal.Error.volumenNoMontado) {
            try CambioTroncal.confirmar(configuracion: configuracion, nuevo: nuevo, destinos: e.destinos,
                                        detector: DetectorFijo(volumenes: []), conexion: .activa, dispositivoSistema: sistemaAjeno)
        }
        let otro = volumenEn(e.nuevo, uuid: "otro")
        #expect(throws: CambioTroncal.Error.otroVolumen) {
            try CambioTroncal.confirmar(configuracion: configuracion, nuevo: nuevo, destinos: e.destinos,
                                        detector: DetectorFijo(volumenes: [otro]), conexion: .activa, dispositivoSistema: sistemaAjeno)
        }
        // Carpeta suelta: mismo dispositivo que el sistema, aunque el detector la liste.
        var informacion = stat()
        #expect(e.nuevo.path.withCString { stat($0, &informacion) } == 0)
        #expect(throws: CambioTroncal.Error.volumenNoMontado) {
            try CambioTroncal.confirmar(configuracion: configuracion, nuevo: nuevo, destinos: e.destinos,
                                        detector: DetectorFijo(volumenes: [nuevo]), conexion: .activa, dispositivoSistema: informacion.st_dev)
        }
        configuracion.protegerDiscoInterno = true
        let interno = volumenEn(e.nuevo, uuid: "interno", externo: false)
        #expect(throws: CambioTroncal.Error.discoInternoProtegido) {
            try CambioTroncal.confirmar(configuracion: configuracion, nuevo: interno, destinos: e.destinos,
                                        detector: DetectorFijo(volumenes: [interno]), conexion: .activa, dispositivoSistema: sistemaAjeno)
        }
        for archivo in [e.destinos.almacenamiento, e.destinos.raices, e.destinos.rutasEnv, e.destinos.diario] {
            #expect(!FileManager.default.fileExists(atPath: archivo.path))
        }
        #expect(!FileManager.default.fileExists(atPath: e.nuevo.appendingPathComponent("AI").path))
    }

    @Test("Un rutas.env ilegible o un raices.json dañado detienen el cambio sin tocar nada")
    func confirmarNoPisaArchivosIlegibles() throws {
        let e = try Escenario()
        defer { e.limpiar() }
        let nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        let detector = DetectorFijo(volumenes: [nuevo])
        var configuracion = ConfiguracionAlmacenamiento()
        configuracion.troncal = AsignacionVolumen(uuid: nuevo.uuid, nombre: nuevo.nombre, ruta: nuevo.ruta)

        try e.escribir("{dañado", en: e.destinos.raices)
        #expect(throws: CambioTroncal.Error.raicesIlegibles) {
            try CambioTroncal.confirmar(configuracion: configuracion, nuevo: nuevo, destinos: e.destinos,
                                        detector: detector, conexion: .activa, dispositivoSistema: sistemaAjeno)
        }
        #expect(try String(contentsOf: e.destinos.raices, encoding: .utf8) == "{dañado")

        try FileManager.default.removeItem(at: e.destinos.raices)
        try FileManager.default.createDirectory(at: e.destinos.rutasEnv.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data([0xFF, 0xFE, 0x00]).write(to: e.destinos.rutasEnv)
        #expect(throws: CambioTroncal.Error.rutasEnvIlegible) {
            try CambioTroncal.confirmar(configuracion: configuracion, nuevo: nuevo, destinos: e.destinos,
                                        detector: detector, conexion: .activa, dispositivoSistema: sistemaAjeno)
        }
        #expect(!FileManager.default.fileExists(atPath: e.destinos.almacenamiento.path))
    }

    @Test("Un compromiso cortado después de confirmarse se termina al recuperar; antes, se descarta")
    func compromisoCortadoSeRecupera() throws {
        let e = try Escenario()
        defer { e.limpiar() }
        let nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        var configuracion = ConfiguracionAlmacenamiento()
        configuracion.troncal = AsignacionVolumen(uuid: nuevo.uuid, nombre: nuevo.nombre, ruta: nuevo.ruta)
        // Se reproduce el compromiso real con un corte tras el primer renombrado.
        struct Corte: Error {}
        let modelos = e.nuevo.appendingPathComponent("AI")
        try FileManager.default.createDirectory(at: modelos, withIntermediateDirectories: true)
        let cambios = [
            CambioArchivo(destino: e.destinos.almacenamiento, contenido: try configuracion.codificar()),
            CambioArchivo(destino: e.destinos.raices,
                          contenido: try RaicesBackend.contenido(existente: nil, raizModelos: modelos.path)),
            CambioArchivo(destino: e.destinos.rutasEnv,
                          contenido: Data(RutasEntorno.derivar(desde: e.nuevo.path).contenidoRutasEnv().utf8)),
        ]
        #expect(throws: Corte.self) {
            try CompromisoAlmacenamiento.aplicar(cambios, diario: e.destinos.diario, tras: { if $0 == 1 { throw Corte() } })
        }
        #expect(!FileManager.default.fileExists(atPath: e.destinos.rutasEnv.path), "cortado a medias")
        // `confirmar` termina antes el compromiso interrumpido y lo deja todo coherente.
        try CambioTroncal.confirmar(configuracion: configuracion, nuevo: nuevo, destinos: e.destinos,
                                    detector: DetectorFijo(volumenes: [nuevo]), conexion: .activa, dispositivoSistema: sistemaAjeno)
        for archivo in [e.destinos.almacenamiento, e.destinos.raices, e.destinos.rutasEnv] {
            #expect(FileManager.default.fileExists(atPath: archivo.path))
        }
        #expect(!FileManager.default.fileExists(atPath: e.destinos.diario.path))
    }

    // MARK: plan, copia y borrado

    @Test("Mover: el plan incluye los datos de Brida y los modelos del troncal anterior; se copia y se verifica")
    func moverConModelos() async throws {
        let e = try Escenario()
        defer { e.limpiar() }
        try e.escribir("ajustes", en: e.datosBrida.appendingPathComponent("config.json"))
        try e.escribir("pesos", en: e.viejo.appendingPathComponent("AI/models/m.gguf"))
        let viejo = volumenEn(e.viejo, uuid: "viejo")
        let nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        let detector = DetectorFijo(volumenes: [viejo, nuevo])
        let actual = AsignacionVolumen(uuid: viejo.uuid, nombre: viejo.nombre, ruta: viejo.ruta)

        let plan = try CambioTroncal.planificar(datosBrida: e.datosBrida, troncalActual: actual, nuevo: nuevo,
                                                detector: detector, destinos: e.destinos,
                                                conexion: .activa, dispositivoSistema: sistemaAjeno)
        #expect(plan.pares.map(\.etiqueta) == ["Datos de Brida", "Modelos y cachés"])
        #expect(plan.totalArchivos == 2)
        #expect(plan.espacioSuficiente)

        try await CambioTroncal.ejecutar(plan, detector: detector, dispositivoSistema: sistemaAjeno) { _, _ in }
        #expect(try String(contentsOf: e.nuevo.appendingPathComponent("AI/models/m.gguf"), encoding: .utf8) == "pesos")
        #expect(try String(contentsOf: e.nuevo.appendingPathComponent("Brida/Datos/config.json"), encoding: .utf8) == "ajustes")
        #expect(FileManager.default.fileExists(atPath: e.viejo.appendingPathComponent("AI/models/m.gguf").path),
                "el origen se conserva hasta confirmar su borrado")

        let resultado = try CambioTroncal.borrarOrigenes(plan, detector: detector, dispositivoSistema: sistemaAjeno)
        #expect(resultado.restantes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: e.viejo.appendingPathComponent("AI").path))
        #expect(!FileManager.default.fileExists(atPath: e.datosBrida.path))
    }

    @Test("Borrar el origen se niega si una copia ya no coincide")
    func borrarSeNiegaSiLaCopiaCambio() async throws {
        let e = try Escenario()
        defer { e.limpiar() }
        try e.escribir("ajustes", en: e.datosBrida.appendingPathComponent("config.json"))
        let nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        let detector = DetectorFijo(volumenes: [nuevo])
        let plan = try CambioTroncal.planificar(datosBrida: e.datosBrida, troncalActual: nil, nuevo: nuevo,
                                                detector: detector, destinos: e.destinos,
                                                conexion: .activa, dispositivoSistema: sistemaAjeno)
        try await CambioTroncal.ejecutar(plan, detector: detector, dispositivoSistema: sistemaAjeno) { _, _ in }
        try e.escribir("alterado", en: e.nuevo.appendingPathComponent("Brida/Datos/config.json"))
        #expect(throws: CambioTroncal.Error.copiaNoCoincide("config.json")) {
            try CambioTroncal.borrarOrigenes(plan, detector: detector, dispositivoSistema: sistemaAjeno)
        }
        #expect(FileManager.default.fileExists(atPath: e.datosBrida.appendingPathComponent("config.json").path))
    }

    @Test("Un destino que ya tiene datos ajenos no se sobrescribe")
    func destinoOcupado() throws {
        let e = try Escenario()
        defer { e.limpiar() }
        try e.escribir("ajeno", en: e.nuevo.appendingPathComponent("Brida/Datos/otro.json"))
        try e.escribir("ajustes", en: e.datosBrida.appendingPathComponent("config.json"))
        let nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        #expect(throws: CambioTroncal.Error.destinoOcupado(e.nuevo.appendingPathComponent("Brida/Datos").path)) {
            try CambioTroncal.planificar(datosBrida: e.datosBrida, troncalActual: nil, nuevo: nuevo,
                                         detector: DetectorFijo(volumenes: [nuevo]), destinos: e.destinos,
                                         conexion: .activa, dispositivoSistema: sistemaAjeno)
        }
    }

    @Test("Sin el disco de la biblioteca en uso no hay plan: cambiar de disco dejaría a Brida sin sus modelos")
    func troncalAnteriorDesconectado() throws {
        let e = try Escenario()
        defer { e.limpiar() }
        try e.escribir("ajustes", en: e.datosBrida.appendingPathComponent("config.json"))
        let viejo = volumenEn(e.viejo, uuid: "viejo")
        let nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        #expect(throws: CambioTroncal.Error.origenNoMontado(viejo.nombre)) {
            try CambioTroncal.planificar(
                datosBrida: e.datosBrida,
                troncalActual: AsignacionVolumen(uuid: viejo.uuid, nombre: viejo.nombre, ruta: viejo.ruta),
                nuevo: nuevo, detector: DetectorFijo(volumenes: [nuevo]), destinos: e.destinos,
                conexion: .activa, dispositivoSistema: sistemaAjeno)
        }
    }

    // MARK: modo sin conexión de rutas (ya no es el predeterminado)

    @Test("Sin conexión de rutas, el cambio solo guarda almacenamiento.json y no toca rutas.env ni raices.json")
    func conexionPendienteSoloGuardaLaConfiguracion() throws {
        let e = try Escenario()
        defer { e.limpiar() }
        try e.escribir("export MODELOS_LOCALES=\"/x/viejo\"\n", en: e.destinos.rutasEnv)
        try e.escribir(#"{"nvme": "/Volumes/Viejo/AI"}"#, en: e.destinos.raices)
        let nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        var configuracion = ConfiguracionAlmacenamiento()
        configuracion.troncal = AsignacionVolumen(uuid: nuevo.uuid, nombre: nuevo.nombre, ruta: nuevo.ruta)

        try CambioTroncal.confirmar(configuracion: configuracion, nuevo: nuevo, destinos: e.destinos,
                                    detector: DetectorFijo(volumenes: [nuevo]), conexion: .pendiente,
                                    dispositivoSistema: sistemaAjeno)

        #expect(ConfiguracionAlmacenamiento.cargar(de: e.destinos.almacenamiento).troncal?.uuid == "nuevo")
        #expect(try String(contentsOf: e.destinos.rutasEnv, encoding: .utf8) == "export MODELOS_LOCALES=\"/x/viejo\"\n")
        #expect(try String(contentsOf: e.destinos.raices, encoding: .utf8) == #"{"nvme": "/Volumes/Viejo/AI"}"#)
        #expect(!FileManager.default.fileExists(atPath: e.nuevo.appendingPathComponent("AI").path))
    }

    @Test("Sin conexión de rutas, mover copia solo los datos de Brida")
    func conexionPendienteNoMueveModelos() throws {
        let e = try Escenario()
        defer { e.limpiar() }
        try e.escribir("ajustes", en: e.datosBrida.appendingPathComponent("config.json"))
        try e.escribir("pesos", en: e.viejo.appendingPathComponent("AI/models/m.gguf"))
        let viejo = volumenEn(e.viejo, uuid: "viejo")
        let nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        let plan = try CambioTroncal.planificar(
            datosBrida: e.datosBrida,
            troncalActual: AsignacionVolumen(uuid: viejo.uuid, nombre: viejo.nombre, ruta: viejo.ruta),
            nuevo: nuevo, detector: DetectorFijo(volumenes: [viejo, nuevo]), destinos: e.destinos,
            conexion: .pendiente, dispositivoSistema: sistemaAjeno)
        #expect(plan.pares.map(\.etiqueta) == ["Datos de Brida"])
    }
}

// MARK: - Conexión activa, plan atado al disco, borrado verificado, disco interno

@Suite(.estadoDePruebaPropio)
struct CambioTroncalRonda4Tests {

    private func listo(_ e: Escenario, nuevoUUID: String = "nuevo") throws
        -> (nuevo: VolumenMontado, detector: DetectorFijo) {
        let nuevo = volumenEn(e.nuevo, uuid: nuevoUUID)
        return (nuevo, DetectorFijo(volumenes: [nuevo]))
    }

    private func planParaDatos(_ e: Escenario, nuevo: VolumenMontado, detector: DetectorFijo) throws -> PlanTroncal {
        try CambioTroncal.planificar(datosBrida: e.datosBrida, troncalActual: nil, nuevo: nuevo, detector: detector,
                                     destinos: e.destinos, dispositivoSistema: sistemaAjeno)
    }

    // MARK: Conexión activa y estado compartido

    @Test("La conexión de rutas está activa por defecto: confirmar escribe raices.json y rutas.env")
    func conexionActivaPorDefecto() throws {
        #expect(CambioTroncal.conexionPorDefecto == .activa)
        let e = try Escenario()
        defer { e.limpiar() }
        let (nuevo, detector) = try listo(e)
        var configuracion = ConfiguracionAlmacenamiento()
        configuracion.troncal = AsignacionVolumen(uuid: nuevo.uuid, nombre: nuevo.nombre, ruta: nuevo.ruta)
        try CambioTroncal.confirmar(configuracion: configuracion, nuevo: nuevo, destinos: e.destinos,
                                    detector: detector, dispositivoSistema: sistemaAjeno)
        #expect(FileManager.default.fileExists(atPath: e.destinos.raices.path))
        #expect(try String(contentsOf: e.destinos.rutasEnv, encoding: .utf8).contains("HF_HUB_CACHE"))
    }

    @Test("Confirmar conserva `estado` y `runtimes` de raices.json aunque el troncal cambie")
    func confirmarConservaEstadoYClaves() throws {
        let e = try Escenario()
        defer { e.limpiar() }
        // `estado` fijado al HOME, como en esta instalación; `runtimes` y una caché que sí sigue al troncal.
        try e.escribir("""
        {"nvme": "\(e.viejo.path)/AI", "estado": "/Users/x/.local/state/modelos-motores",
         "runtimes": "/Users/x/AI/runtimes", "hf_hub": "\(e.viejo.path)/AI/huggingface/hub"}
        """, en: e.destinos.raices)
        let (nuevo, detector) = try listo(e)
        var configuracion = ConfiguracionAlmacenamiento()
        configuracion.troncal = AsignacionVolumen(uuid: nuevo.uuid, nombre: nuevo.nombre, ruta: nuevo.ruta)
        try CambioTroncal.confirmar(configuracion: configuracion, nuevo: nuevo, destinos: e.destinos,
                                    detector: detector, dispositivoSistema: sistemaAjeno)
        let raices = try #require(try JSONSerialization.jsonObject(
            with: Data(contentsOf: e.destinos.raices)) as? [String: String])
        #expect(raices["estado"] == "/Users/x/.local/state/modelos-motores", "el estado compartido no se toca")
        #expect(raices["runtimes"] == "/Users/x/AI/runtimes")
        #expect(raices["nvme"] == e.nuevo.appendingPathComponent("AI").path)
        #expect(raices["hf_hub"] == nil, "la caché que colgaba del troncal anterior sigue al nuevo")
    }

    @Test("`estado` explícito bajo el troncal anterior se conserva y se queda fuera del plan y del borrado")
    func estadoExplicitoNoViajaNiSeBorra() async throws {
        let e = try Escenario()
        defer { e.limpiar() }
        try e.escribir("pesos", en: e.viejo.appendingPathComponent("AI/models/m.gguf"))
        try e.escribir("firma", en: e.viejo.appendingPathComponent("AI/estado/modelos-motores/registro.json"))
        try e.escribir(#"{"nvme": "\#(e.viejo.path)/AI", "estado": "\#(e.viejo.path)/AI/estado/modelos-motores"}"#,
                       en: e.destinos.raices)
        let viejo = volumenEn(e.viejo, uuid: "viejo")
        let nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        let detector = DetectorFijo(volumenes: [viejo, nuevo])
        let plan = try CambioTroncal.planificar(
            datosBrida: e.datosBrida,
            troncalActual: AsignacionVolumen(uuid: viejo.uuid, nombre: viejo.nombre, ruta: viejo.ruta),
            nuevo: nuevo, detector: detector, destinos: e.destinos, dispositivoSistema: sistemaAjeno)
        let modelos = try #require(plan.pares.first { $0.etiqueta == "Modelos y cachés" })
        #expect(modelos.plan.archivos.map(\.ruta) == ["models/m.gguf"])
        #expect(modelos.plan.excluidos == ["estado/modelos-motores"])

        try await CambioTroncal.ejecutar(plan, detector: detector, dispositivoSistema: sistemaAjeno) { _, _ in }
        var configuracion = ConfiguracionAlmacenamiento()
        configuracion.troncal = AsignacionVolumen(uuid: nuevo.uuid, nombre: nuevo.nombre, ruta: nuevo.ruta)
        try CambioTroncal.confirmar(configuracion: configuracion, nuevo: nuevo, destinos: e.destinos,
                                    detector: detector, dispositivoSistema: sistemaAjeno, plan: plan)
        let resultado = try CambioTroncal.borrarOrigenes(plan, detector: detector, dispositivoSistema: sistemaAjeno)
        #expect(!resultado.restantes.isEmpty, "queda lo que otra configuración sigue usando")
        #expect(try String(contentsOf: e.viejo.appendingPathComponent("AI/estado/modelos-motores/registro.json"),
                           encoding: .utf8) == "firma")
        #expect(!FileManager.default.fileExists(atPath: e.viejo.appendingPathComponent("AI/models/m.gguf").path))
        let raices = try #require(try JSONSerialization.jsonObject(
            with: Data(contentsOf: e.destinos.raices)) as? [String: String])
        #expect(raices["estado"] == e.viejo.path + "/AI/estado/modelos-motores")
    }

    @Test("Hacia un troncal de red, los runtimes ejecutables no viajan")
    func troncalDeRedNoRecibeRuntimes() throws {
        let e = try Escenario()
        defer { e.limpiar() }
        try e.escribir("pesos", en: e.viejo.appendingPathComponent("AI/models/m.gguf"))
        try e.escribir("bin", en: e.viejo.appendingPathComponent("AI/runtimes/splash/1.7.7/splash"))
        let viejo = volumenEn(e.viejo, uuid: "viejo")
        let nuevo = volumenEn(e.nuevo, uuid: "red:smbfs://192.0.2.2/datos")
        let plan = try CambioTroncal.planificar(
            datosBrida: e.datosBrida,
            troncalActual: AsignacionVolumen(uuid: viejo.uuid, nombre: viejo.nombre, ruta: viejo.ruta),
            nuevo: nuevo, detector: DetectorFijo(volumenes: [viejo, nuevo]), destinos: e.destinos,
            dispositivoSistema: sistemaAjeno)
        let modelos = try #require(plan.pares.first { $0.etiqueta == "Modelos y cachés" })
        #expect(modelos.plan.archivos.map(\.ruta) == ["models/m.gguf"])
        #expect(modelos.plan.excluidos == ["runtimes"])
    }

    @Test("Al conservar carpetas se declara su disco externo, pero un disco de red sin declarar se queda sin declarar")
    func discoDeRedNoSeDeclaraSolo() {
        let externo = VolumenMontado(uuid: "motores", nombre: "Motores", ruta: "/Volumes/Motores", libreBytes: 0,
                                     totalBytes: 0, tipo: "apfs", externo: true)
        let red = VolumenMontado(uuid: "red:smbfs://192.0.2.2/datos", nombre: "Red", ruta: "/Volumes/Red",
                                 libreBytes: 0, totalBytes: 0, tipo: "smbfs", externo: true)
        var configuracion = ConfiguracionAlmacenamiento()
        configuracion.cubrir(raices: ["runtimes": "/Volumes/Motores/AI/runtimes", "generaciones": "/Volumes/Red/salidas"],
                             antes: ConfiguracionAlmacenamiento(), montados: [externo, red])
        #expect(configuracion.adicionales.map(\.volumen.ruta) == ["/Volumes/Motores"])
    }

    @Test("`estado` derivado del troncal viaja dentro del plan verificado")
    func estadoDerivadoViaja() throws {
        let e = try Escenario()
        defer { e.limpiar() }
        try e.escribir("firma", en: e.viejo.appendingPathComponent("AI/estado/modelos-motores/registro.json"))
        let viejo = volumenEn(e.viejo, uuid: "viejo")
        let nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        let plan = try CambioTroncal.planificar(
            datosBrida: e.datosBrida,
            troncalActual: AsignacionVolumen(uuid: viejo.uuid, nombre: viejo.nombre, ruta: viejo.ruta),
            nuevo: nuevo, detector: DetectorFijo(volumenes: [viejo, nuevo]), destinos: e.destinos,
            dispositivoSistema: sistemaAjeno)
        let modelos = try #require(plan.pares.first { $0.etiqueta == "Modelos y cachés" })
        #expect(modelos.plan.archivos.map(\.ruta) == ["estado/modelos-motores/registro.json"])
        #expect(modelos.plan.excluidos.isEmpty)
    }

    @Test("El texto exacto de raices.json: lo fija también la prueba del backend que lo lee con rutas.py")
    func raicesFormatoExacto() throws {
        let previo = Data(#"{"estado": "/Users/x/.local/state/modelos-motores"}"#.utf8)
        let datos = try RaicesBackend.contenido(existente: previo, raizModelos: "/Volumes/Nuevo/AI")
        #expect(String(decoding: datos, as: UTF8.self) == """
        {
          "estado" : "/Users/x/.local/state/modelos-motores",
          "nvme" : "/Volumes/Nuevo/AI"
        }
        """)
    }

    // MARK: El plan es del disco para el que se calculó

    @Test("Selección cambiada tras calcular el plan: ni se copia ni se borra con otro disco")
    func seleccionCambiadaTrasElPlan() async throws {
        let e = try Escenario()
        defer { e.limpiar() }
        try e.escribir("ajustes", en: e.datosBrida.appendingPathComponent("config.json"))
        let (nuevo, detector) = try listo(e)
        let plan = try planParaDatos(e, nuevo: nuevo, detector: detector)
        #expect(plan.volumenUUID == "nuevo" && plan.volumenRuta == e.nuevo.path)

        await #expect(throws: CambioTroncal.Error.planDeOtroDisco) {
            try await CambioTroncal.ejecutar(plan, volumenUUID: "otro", detector: detector,
                                             dispositivoSistema: sistemaAjeno) { _, _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: e.nuevo.appendingPathComponent("Brida").path),
                "no se escribió nada en el disco del plan")
        #expect(throws: CambioTroncal.Error.planDeOtroDisco) {
            try CambioTroncal.borrarOrigenes(plan, volumenUUID: "otro", detector: detector,
                                             dispositivoSistema: sistemaAjeno)
        }
        #expect(FileManager.default.fileExists(atPath: e.datosBrida.appendingPathComponent("config.json").path))
    }

    @Test("La confirmación puede nombrar disco, origen y destino: el plan los guarda")
    func planGuardaDiscoOrigenYDestino() throws {
        let e = try Escenario()
        defer { e.limpiar() }
        try e.escribir("ajustes", en: e.datosBrida.appendingPathComponent("config.json"))
        let (nuevo, detector) = try listo(e)
        let plan = try planParaDatos(e, nuevo: nuevo, detector: detector)
        #expect(plan.volumenNombre == nuevo.nombre)
        #expect(plan.pares.first?.origen == e.datosBrida)
        #expect(plan.pares.first?.destino.path == e.nuevo.path + "/Brida/Datos")
        #expect(plan.totalElementos == 1)
    }

    // MARK: Lado app: un disco sustituto con otro identificador

    @Test("Disco sustituto con otro identificador en la misma ruta: la copia se detiene y no escribe")
    func discoSustitutoDetieneLaCopia() async throws {
        let e = try Escenario()
        defer { e.limpiar() }
        try e.escribir("ajustes", en: e.datosBrida.appendingPathComponent("config.json"))
        let (nuevo, detector) = try listo(e)
        let plan = try planParaDatos(e, nuevo: nuevo, detector: detector)
        // Se desmonta el disco del plan y otro ocupa su ruta.
        let sustituto = DetectorFijo(volumenes: [volumenEn(e.nuevo, uuid: "sustituto")])
        await #expect(throws: CambioTroncal.Error.otroVolumen) {
            try await CambioTroncal.ejecutar(plan, detector: sustituto, dispositivoSistema: sistemaAjeno) { _, _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: e.nuevo.appendingPathComponent("Brida").path))
        #expect(throws: CambioTroncal.Error.otroVolumen) {
            try CambioTroncal.borrarOrigenes(plan, detector: sustituto, dispositivoSistema: sistemaAjeno)
        }
        let ausente = DetectorFijo(volumenes: [])
        await #expect(throws: CambioTroncal.Error.volumenNoMontado) {
            try await CambioTroncal.ejecutar(plan, detector: ausente, dispositivoSistema: sistemaAjeno) { _, _ in }
        }
    }

    // MARK: Ocultos, enlaces, colisiones y borrado verificado

    @Test("Ocultos, carpetas vacías y enlaces entran en el plan; solo se borra lo verificado y lo demás queda")
    func ocultosEnlacesYBorradoVerificado() async throws {
        let e = try Escenario()
        defer { e.limpiar() }
        try e.escribir("visible", en: e.datosBrida.appendingPathComponent("a.txt"))
        try e.escribir("oculto", en: e.datosBrida.appendingPathComponent(".secreto"))
        try e.escribir("dentro", en: e.datosBrida.appendingPathComponent(".carpeta/b.txt"))
        try FileManager.default.createDirectory(at: e.datosBrida.appendingPathComponent("vacia"),
                                                withIntermediateDirectories: true)
        #expect(symlink("a.txt", e.datosBrida.appendingPathComponent("enlace").path) == 0)
        #expect(mkfifo(e.datosBrida.appendingPathComponent("tuberia").path, 0o600) == 0)
        let (nuevo, detector) = try listo(e)
        let plan = try planParaDatos(e, nuevo: nuevo, detector: detector)
        let datos = try #require(plan.pares.first?.plan)
        #expect(datos.archivos.map(\.ruta) == [".carpeta/b.txt", ".secreto", "a.txt"])
        #expect(datos.enlaces == [EnlaceMigracion(ruta: "enlace", apunta: "a.txt")])
        #expect(datos.carpetas.contains("vacia") && datos.carpetas.contains(".carpeta"))
        #expect(datos.omitidos == ["tuberia"])

        try await CambioTroncal.ejecutar(plan, detector: detector, dispositivoSistema: sistemaAjeno) { _, _ in }
        let copia = e.nuevo.appendingPathComponent("Brida/Datos")
        #expect(try String(contentsOf: copia.appendingPathComponent(".secreto"), encoding: .utf8) == "oculto")
        #expect(try String(contentsOf: copia.appendingPathComponent(".carpeta/b.txt"), encoding: .utf8) == "dentro")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: copia.appendingPathComponent("enlace").path) == "a.txt")
        var esCarpeta: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: copia.appendingPathComponent("vacia").path, isDirectory: &esCarpeta)
                && esCarpeta.boolValue, "una carpeta vacía también se copia")

        // Aparece un archivo después de calcular el plan: no está verificado y no se borra.
        try e.escribir("nuevo", en: e.datosBrida.appendingPathComponent("posterior.txt"))
        let resultado = try CambioTroncal.borrarOrigenes(plan, detector: detector, dispositivoSistema: sistemaAjeno)
        #expect(resultado.restantes.contains { $0.hasSuffix("posterior.txt") })
        #expect(resultado.restantes.contains { $0.hasSuffix("tuberia") })
        #expect(FileManager.default.fileExists(atPath: e.datosBrida.appendingPathComponent("posterior.txt").path))
        #expect(!FileManager.default.fileExists(atPath: e.datosBrida.appendingPathComponent(".secreto").path))
        #expect(!FileManager.default.fileExists(atPath: e.datosBrida.appendingPathComponent("a.txt").path))
        #expect(FileManager.default.fileExists(atPath: e.datosBrida.path), "la carpeta con restos no se borra entera")
    }

    @Test("Colisión de destino: lo que ya hay y es distinto no se reemplaza; la misma copia se adopta")
    func colisionDeDestino() async throws {
        let e = try Escenario()
        defer { e.limpiar() }
        try e.escribir("origen", en: e.datosBrida.appendingPathComponent("config.json"))
        try e.escribir("igual", en: e.datosBrida.appendingPathComponent("igual.json"))
        let (nuevo, detector) = try listo(e)
        let plan = try planParaDatos(e, nuevo: nuevo, detector: detector)
        // Después del plan alguien deja un archivo distinto en el destino, y una copia idéntica de otro.
        let copia = e.nuevo.appendingPathComponent("Brida/Datos")
        try e.escribir("AJENO", en: copia.appendingPathComponent("config.json"))
        try e.escribir("igual", en: copia.appendingPathComponent("igual.json"))
        await #expect(throws: MigracionAlmacenamiento.Error.colision("config.json")) {
            try await CambioTroncal.ejecutar(plan, detector: detector, dispositivoSistema: sistemaAjeno) { _, _ in }
        }
        #expect(try String(contentsOf: copia.appendingPathComponent("config.json"), encoding: .utf8) == "AJENO",
                "el archivo ajeno sigue intacto")
        #expect(FileManager.default.fileExists(atPath: e.datosBrida.appendingPathComponent("config.json").path))
    }

    @Test("Un enlace colocado en el destino tras el plan no desvía la escritura fuera del disco")
    func enlaceEnElDestinoNoDesvia() async throws {
        let e = try Escenario()
        defer { e.limpiar() }
        try e.escribir("dato", en: e.datosBrida.appendingPathComponent("sub/config.json"))
        let (nuevo, detector) = try listo(e)
        let plan = try planParaDatos(e, nuevo: nuevo, detector: detector)
        // `sub` del destino pasa a ser un enlace hacia una carpeta fuera del disco validado.
        let fuera = e.raiz.appendingPathComponent("fuera", isDirectory: true)
        try FileManager.default.createDirectory(at: fuera, withIntermediateDirectories: true)
        let copia = e.nuevo.appendingPathComponent("Brida/Datos")
        try FileManager.default.createDirectory(at: copia, withIntermediateDirectories: true)
        #expect(symlink(fuera.path, copia.appendingPathComponent("sub").path) == 0)
        var detenida = false
        do { try await CambioTroncal.ejecutar(plan, detector: detector, dispositivoSistema: sistemaAjeno) { _, _ in } }
        catch MigracionAlmacenamiento.Error.enlaceEnRuta { detenida = true }
        #expect(detenida, "el enlace en la ruta de destino detiene la copia")
        #expect((try? FileManager.default.contentsOfDirectory(atPath: fuera.path))?.isEmpty == true,
                "nada se escribió a través del enlace")
    }

    @Test("Un enlace en el origen no se sigue: el archivo al que apunta fuera del plan no se copia ni se borra")
    func enlaceEnElOrigenNoSeSigue() async throws {
        let e = try Escenario()
        defer { e.limpiar() }
        try e.escribir("ajeno", en: e.raiz.appendingPathComponent("otra-cosa/importante.txt"))
        try e.escribir("dato", en: e.datosBrida.appendingPathComponent("config.json"))
        #expect(symlink(e.raiz.appendingPathComponent("otra-cosa").path,
                        e.datosBrida.appendingPathComponent("atajo").path) == 0)
        let (nuevo, detector) = try listo(e)
        let plan = try planParaDatos(e, nuevo: nuevo, detector: detector)
        #expect(plan.pares.first?.plan.archivos.map(\.ruta) == ["config.json"])
        try await CambioTroncal.ejecutar(plan, detector: detector, dispositivoSistema: sistemaAjeno) { _, _ in }
        // `atajo` se recreó como enlace, no como una copia de lo que hay detrás.
        let tipoAtajo = try FileManager.default.attributesOfItem(
            atPath: e.nuevo.appendingPathComponent("Brida/Datos/atajo").path)[.type] as? FileAttributeType
        #expect(tipoAtajo == .typeSymbolicLink)
        _ = try CambioTroncal.borrarOrigenes(plan, detector: detector, dispositivoSistema: sistemaAjeno)
        #expect(try String(contentsOf: e.raiz.appendingPathComponent("otra-cosa/importante.txt"), encoding: .utf8) == "ajeno")
    }

    @Test("No se borra un origen que contiene la carpeta que Brida usa ahora ni el destino")
    func origenEnUsoNoSeBorra() async throws {
        let e = try Escenario()
        defer { e.limpiar() }
        try e.escribir("ajustes", en: e.datosBrida.appendingPathComponent("config.json"))
        let (nuevo, detector) = try listo(e)
        let plan = try planParaDatos(e, nuevo: nuevo, detector: detector)
        try await CambioTroncal.ejecutar(plan, detector: detector, dispositivoSistema: sistemaAjeno) { _, _ in }
        // La base activa de Brida cuelga del origen que se quiere borrar.
        #expect(throws: CambioTroncal.Error.origenEnUso("Datos de Brida")) {
            try CambioTroncal.borrarOrigenes(plan, detector: detector, dispositivoSistema: sistemaAjeno,
                                             baseActiva: e.datosBrida.appendingPathComponent("interna"))
        }
        #expect(FileManager.default.fileExists(atPath: e.datosBrida.appendingPathComponent("config.json").path))
    }

    // MARK: El disco interno solo con aviso aceptado

    @Test("El disco interno del Mac exige aceptar el aviso en confirmar y en ejecutar")
    func discoInternoExigeAceptacion() async throws {
        let e = try Escenario()
        defer { e.limpiar() }
        try e.escribir("ajustes", en: e.datosBrida.appendingPathComponent("config.json"))
        let interno = volumenEn(e.nuevo, uuid: "interno", externo: false)
        let detector = DetectorFijo(volumenes: [interno])
        var configuracion = ConfiguracionAlmacenamiento()
        configuracion.troncal = AsignacionVolumen(uuid: interno.uuid, nombre: interno.nombre, ruta: interno.ruta)
        #expect(throws: CambioTroncal.Error.discoInternoSinConfirmar) {
            try CambioTroncal.confirmar(configuracion: configuracion, nuevo: interno, destinos: e.destinos,
                                        detector: detector, dispositivoSistema: sistemaAjeno)
        }
        #expect(!FileManager.default.fileExists(atPath: e.destinos.almacenamiento.path))
        let plan = try planParaDatos(e, nuevo: interno, detector: detector)
        #expect(plan.destinoInterno)
        await #expect(throws: CambioTroncal.Error.discoInternoSinConfirmar) {
            try await CambioTroncal.ejecutar(plan, detector: detector, dispositivoSistema: sistemaAjeno) { _, _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: e.nuevo.appendingPathComponent("Brida").path))
        try CambioTroncal.confirmar(configuracion: configuracion, nuevo: interno, destinos: e.destinos,
                                    detector: detector, dispositivoSistema: sistemaAjeno, aceptaDiscoInterno: true)
        #expect(FileManager.default.fileExists(atPath: e.destinos.almacenamiento.path))
    }

    // MARK: La raíz de datos de Brida sigue al troncal

    @Test("La raíz de datos sigue al disco troncal y falla cerrada si el disco no está o es otro")
    func baseSigueAlTroncal() throws {
        let e = try Escenario()
        defer { e.limpiar() }
        let porOmision = e.raiz.appendingPathComponent("soporte/Brida", isDirectory: true)
        let nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        let detector = DetectorFijo(volumenes: [nuevo])

        // Sin troncal elegido: la carpeta de siempre.
        #expect(BaseSegunTroncal.calcular(porOmision: porOmision, destinos: e.destinos, detector: detector,
                                          dispositivoSistema: sistemaAjeno) == porOmision)
        var configuracion = ConfiguracionAlmacenamiento()
        configuracion.troncal = AsignacionVolumen(uuid: nuevo.uuid, nombre: nuevo.nombre, ruta: nuevo.ruta)
        try e.escribir(String(decoding: try configuracion.codificar(), as: UTF8.self), en: e.destinos.almacenamiento)

        let base = BaseSegunTroncal.calcular(porOmision: porOmision, destinos: e.destinos, detector: detector,
                                             dispositivoSistema: sistemaAjeno)
        #expect(base.path == e.nuevo.path + "/Brida/Datos")
        // Disco desconectado o sustituido: ruta inerte, nunca el disco del Mac ni el disco ajeno.
        for detectorMalo in [DetectorFijo(volumenes: []), DetectorFijo(volumenes: [volumenEn(e.nuevo, uuid: "otro")])] {
            let inerte = BaseSegunTroncal.calcular(porOmision: porOmision, destinos: e.destinos,
                                                   detector: detectorMalo, dispositivoSistema: sistemaAjeno)
            #expect(inerte == BaseSegunTroncal.inerte)
            #expect(throws: (any Error).self) {
                try FileManager.default.createDirectory(at: inerte, withIntermediateDirectories: true)
            }
        }
    }

    // MARK: Recuperación del diario antes de los escritores

    @Test("Un compromiso cortado se termina al resolver la raíz de datos por primera vez")
    func recuperacionAntesDeLosEscritores() throws {
        let e = try Escenario()
        defer { e.limpiar() }
        let nuevo = volumenEn(e.nuevo, uuid: "nuevo")
        var configuracion = ConfiguracionAlmacenamiento()
        configuracion.troncal = AsignacionVolumen(uuid: nuevo.uuid, nombre: nuevo.nombre, ruta: nuevo.ruta)
        struct Corte: Error {}
        let cambios = [CambioArchivo(destino: e.destinos.almacenamiento, contenido: try configuracion.codificar()),
                       CambioArchivo(destino: e.destinos.rutasEnv, contenido: Data("export A=\"1\"\n".utf8))]
        // Corte tras el punto de compromiso: el archivo de configuración aún no está.
        #expect(throws: Corte.self) {
            try CompromisoAlmacenamiento.aplicar(cambios, diario: e.destinos.diario, tras: { if $0 == 1 { throw Corte() } })
        }
        #expect(!FileManager.default.fileExists(atPath: e.destinos.rutasEnv.path))
        let porOmision = e.raiz.appendingPathComponent("soporte/Brida", isDirectory: true)
        // `resolver` usa los destinos reales de la carpeta personal indicada (aquí, una de prueba).
        let casa = e.raiz.appendingPathComponent("casa-real", isDirectory: true)
        let reales = DestinosConfiguracion.reales(carpetaPersonal: casa)
        try FileManager.default.createDirectory(at: reales.diario.deletingLastPathComponent(), withIntermediateDirectories: true)
        let cambiosReales = [CambioArchivo(destino: reales.almacenamiento, contenido: try configuracion.codificar()),
                             CambioArchivo(destino: reales.rutasEnv.deletingLastPathComponent()
                                .appendingPathComponent("marca.env"), contenido: Data("x\n".utf8))]
        try FileManager.default.createDirectory(at: reales.rutasEnv.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(throws: Corte.self) {
            try CompromisoAlmacenamiento.aplicar(cambiosReales, diario: reales.diario, tras: { if $0 == 1 { throw Corte() } })
        }
        BaseSegunTroncal.olvidar()
        let resuelta = BaseSegunTroncal.resolver(porOmision: porOmision, carpetaPersonal: casa, detector: DetectorFijo(volumenes: [nuevo]),
                                                 dispositivoSistema: sistemaAjeno, ahora: Date(timeIntervalSince1970: 1))
        #expect(!FileManager.default.fileExists(atPath: reales.diario.path), "el diario se terminó antes de resolver")
        #expect(FileManager.default.fileExists(atPath: reales.almacenamiento.path))
        #expect(resuelta.path == e.nuevo.path + "/Brida/Datos")
        BaseSegunTroncal.olvidar()
    }
}

import AppKit
import CryptoKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import BarraBrida

@Suite("El historial del portapapeles", .estadoDePruebaPropio)
@MainActor
struct PortapapelesTests {
    private let carpeta = CarpetaDePrueba()
    private let tabla = TablaFalsa()
    private let clave = ClaveFalsa()
    private let permisos = PermisosFalsos()

    private final class Mundo { var app: (id: String?, nombre: String?) = ("com.prueba.notas", "Notas"); var cierres: [Bool] = []; var fecha = Date(timeIntervalSince1970: 1_800_000_000); var pregunta: PreguntaUtilidad? }
    private let mundo = Mundo()

    /// Las vueltas las da la prueba: con el reloj de verdad se colaría una de más si el Mac va cargado.
    private static let nunca: TimeInterval = 86_400

    private func abrir(espera: Duration = .zero) async -> UtilidadPortapapeles {
        let utilidad = UtilidadPortapapeles(carpeta: carpeta.url, tabla: tabla, clave: clave, permisos: permisos,
                                            acciones: AccionesUtilidades(cerrar: { [mundo] in mundo.cierres.append($0) }),
                                            preguntar: { [mundo] in mundo.pregunta = $0 }, delante: { [mundo] in mundo.app }, ahora: { [mundo] in mundo.fecha }, espera: espera,
                                            cadencia: Self.nunca)
        utilidad.arrancar()
        await utilidad.terminarPendiente()
        return utilidad
    }

    private func copiar(_ utilidad: UtilidadPortapapeles, _ texto: String, marcas: [String] = [], mas: [String: Data] = [:]) async {
        tabla.copiar(texto, marcas: marcas, mas: mas)
        utilidad.revisar()
        await utilidad.terminarPendiente()
    }

    @Test("Guarda lo copiado, sin repetir, y al volver a abrirse sigue ahí")
    func guarda() async {
        let utilidad = await abrir()
        await copiar(utilidad, "uno")
        await copiar(utilidad, "https://brida.app/dos")
        await copiar(utilidad, "#0B6E77")
        await copiar(utilidad, "uno")
        #expect(utilidad.entradas.map(\.texto) == ["uno", "#0B6E77", "https://brida.app/dos"])
        #expect(utilidad.entradas.map(\.clase) == [.texto, .color, .enlace])
        #expect(utilidad.entradas.first?.nombreApp == "Notas")
        utilidad.parar()
        #expect(utilidad.entradas.isEmpty)
        let otra = await abrir()
        #expect(otra.entradas.map(\.texto) == ["uno", "#0B6E77", "https://brida.app/dos"])
    }

    @Test("Lo que ya estaba copiado al encenderla no se guarda")
    func loDeAntes() async {
        tabla.copiar("de antes")
        let utilidad = await abrir()
        utilidad.revisar()
        await utilidad.terminarPendiente()
        #expect(utilidad.entradas.isEmpty && tabla.leidos.isEmpty)
    }

    @Test("Una marca de secreto impide leer el contenido, no solo guardarlo", arguments: LectorPortapapeles.marcasOcultas.sorted())
    func secretos(marca: String) async {
        let utilidad = await abrir()
        await copiar(utilidad, "contraseña", marcas: [marca])
        #expect(utilidad.entradas.isEmpty && tabla.leidos.isEmpty)
    }

    @Test("De un gestor de contraseñas no se lee nada, esté delante o firme la copia")
    func gestores() async {
        let utilidad = await abrir()
        mundo.app = ("com.apple.Passwords", "Contraseñas")
        await copiar(utilidad, "secreto")
        #expect(utilidad.entradas.isEmpty && tabla.leidos.isEmpty)
        mundo.app = ("com.prueba.notas", "Notas")
        utilidad.revisar()   // pasa una vuelta: el gestor ya no cuenta como delante
        await copiar(utilidad, "secreto", mas: [LectorPortapapeles.marcaOrigen: Data("com.bitwarden.desktop".utf8)])
        #expect(utilidad.entradas.isEmpty && tabla.leidos == [LectorPortapapeles.marcaOrigen])
    }

    @Test("Si la marca de secreto llega después de la copia, lo guardado se borra")
    func marcaTardia() async {
        let utilidad = await abrir()
        await copiar(utilidad, "secreto lento")
        #expect(utilidad.entradas.count == 1)
        tabla.contenido["org.nspasteboard.ConcealedType"] = Data()
        utilidad.revisar()
        await utilidad.terminarPendiente()
        #expect(utilidad.entradas.isEmpty)
    }

    private var enElDisco: [String] { (try? FileManager.default.contentsOfDirectory(atPath: carpeta.url.path)) ?? [] }

    @Test("Un secreto marcado un instante después de copiarse no llega a tocar el disco")
    func marcaEnLaEspera() async throws {
        let utilidad = await abrir(espera: .milliseconds(120))
        tabla.copiar(String(repeating: "secreto ", count: 2_000))
        utilidad.revisar()
        try await Task.sleep(for: .milliseconds(20))
        #expect(enElDisco.isEmpty, "mientras espera solo está en memoria")
        tabla.contenido["org.nspasteboard.ConcealedType"] = Data()
        await utilidad.terminarPendiente()
        #expect(utilidad.entradas.isEmpty && enElDisco.isEmpty)
        // Si mientras espera se copia otra cosa, ya no se puede saber si lo era.
        tabla.copiar("quizá un secreto")
        utilidad.revisar()
        tabla.copiar("lo siguiente")
        await utilidad.terminarPendiente()
        #expect(utilidad.entradas.isEmpty && enElDisco.isEmpty)
        utilidad.revisar()
        await utilidad.terminarPendiente()
        #expect(utilidad.entradas.map(\.texto) == ["lo siguiente"])
    }

    @Test("Una marca tardía borra lo recién guardado, no algo igual que ya estaba y se había fijado")
    func marcaTardiaRepetida() async {
        let utilidad = await abrir()
        await copiar(utilidad, "repetido")
        await copiar(utilidad, "otra")
        utilidad.fijar(utilidad.entradas[1].id)
        await copiar(utilidad, "repetido")
        tabla.contenido["org.nspasteboard.ConcealedType"] = Data()
        utilidad.revisar()
        await utilidad.terminarPendiente()
        #expect(utilidad.entradas.map(\.texto) == ["repetido", "otra"])
    }

    @Test("Lo que llega del iPhone o de otro Mac no se lee: no dice de qué app sale")
    func deOtroEquipo() async {
        let utilidad = await abrir()
        await copiar(utilidad, "contraseña del iPhone", marcas: [LectorPortapapeles.marcaOtroEquipo])
        #expect(utilidad.entradas.isEmpty && tabla.leidos.isEmpty)
    }

    /// Los de la App Store y los de Homebrew, comprobados en sus fichas.
    @Test("Los gestores de contraseñas se reconocen por su identificador real, con mayúsculas o sin ellas",
          arguments: ["com.nordsec.nordpass", "com.nordpass.safari.app.password.manager", "com.keepersecurity.passwordmanager",
                      "com.callpod.keepermac.lite", "com.SiberSystems.RoboForm", "com.sibersystems.RoboFormMac", "com.lastpass.LastPass",
                      "com.lastpass.lastpassmacdesktop", "com.markmcguill.strongbox", "com.markmcguill.strongbox.pro", "com.keepassium.ios",
                      "com.hicknhacksoftware.MacPass", "in.sinew.Enpass-Desktop", "com.bitwarden.desktop", "com.apple.Passwords"])
    func gestoresReales(app: String) async {
        let utilidad = await abrir()
        mundo.app = (app, "Gestor")
        await copiar(utilidad, "secreto")
        #expect(utilidad.entradas.isEmpty && tabla.leidos.isEmpty)
    }

    @Test("Su carpeta no entra en Time Machine y solo la abre esta cuenta")
    func fueraDeLaCopia() async throws {
        let utilidad = await abrir()
        await copiar(utilidad, "uno")
        #expect(try carpeta.url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(try FileManager.default.attributesOfItem(atPath: carpeta.url.path)[.posixPermissions] as? Int == 0o700)
    }

    @Test("Un portapapeles que se queda vacío se deja de mirar")
    func vaciado() async {
        let utilidad = await abrir()
        tabla.contenido = [:]
        tabla.cuenta += 1
        for _ in 0..<UtilidadPortapapeles.vueltasDeEspera { utilidad.revisar() }
        let antes = tabla.vecesMirada
        for _ in 0..<5 { utilidad.revisar() }
        #expect(tabla.vecesMirada == antes)
    }

    @Test("Con la sesión de otra persona delante no se mira, aunque se encienda la pantalla")
    func otraSesion() async {
        let utilidad = await abrir()
        let centro = NSWorkspace.shared.notificationCenter
        #expect(utilidad.mirando)
        centro.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        centro.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        centro.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        #expect(!utilidad.mirando)
        centro.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        #expect(utilidad.mirando)
        utilidad.parar()
        #expect(!utilidad.mirando)
    }

    @Test("Lo que no cabe no se guarda y se dice, y el aviso sigue ahí al abrir el panel")
    func muyGrande() async {
        let utilidad = await abrir()
        await copiar(utilidad, String(repeating: "x", count: AjustesPortapapeles.bytesPorCopia + 1))
        #expect(utilidad.entradas.isEmpty && utilidad.nota != nil)
        utilidad.mirar(.fila)
        utilidad.mirar(.pantalla)
        #expect(utilidad.nota != nil)
        utilidad.mirar(.nadie)
        #expect(utilidad.nota == nil)
    }

    @Test("Una clave que aquí no sirve no la deja parada si no había nada guardado")
    func claveDeOtroMac() async {
        clave.estado.withLock { $0.noSeLee = true }
        let utilidad = await abrir()
        #expect(utilidad.situacion == .lista)
        await copiar(utilidad, "uno")
        utilidad.parar()
        #expect(await abrir().situacion == .ilegible, "con algo guardado no se crea otra encima")
    }

    @Test("Accesibilidad se pide al activar el pegado directo, no con cada ajuste")
    func pideUnaVez() async {
        let utilidad = await abrir()
        permisos.estados[.accesibilidad] = .falta
        utilidad.cambiarAjustes { $0.pegarDirecto = true }
        utilidad.cambiarAjustes { $0.maximo = 500 }
        #expect(permisos.pedidos == [.accesibilidad])
    }

    @Test("Sin el permiso de macOS no se lee nada, y lo copiado mientras tanto no se guarda luego")
    func sinPermiso() async {
        let utilidad = await abrir()
        permisos.estados[.pegarDesdeOtras] = .falta
        await copiar(utilidad, "sin permiso")
        #expect(utilidad.entradas.isEmpty && tabla.leidos.isEmpty)
        permisos.estados[.pegarDesdeOtras] = .concedido
        utilidad.revisar()
        await utilidad.terminarPendiente()
        #expect(utilidad.entradas.isEmpty)
    }

    @Test("En pausa no se guarda, y al seguir tampoco lo copiado durante la pausa")
    func pausa() async {
        let utilidad = await abrir()
        utilidad.pausar(true)
        await copiar(utilidad, "en pausa")
        utilidad.pausar(false)
        utilidad.revisar()
        await utilidad.terminarPendiente()
        #expect(utilidad.entradas.isEmpty && tabla.leidos.isEmpty)
        await copiar(utilidad, "después")
        #expect(utilidad.entradas.count == 1)
    }

    @Test("Quien copia vacía primero y escribe después: no se pierde")
    func vacioYLuego() async {
        let utilidad = await abrir()
        tabla.contenido = [:]
        tabla.cuenta += 1
        utilidad.revisar()
        tabla.contenido = [UTType.utf8PlainText.identifier: Data("ahora sí".utf8)]
        utilidad.revisar()
        await utilidad.terminarPendiente()
        #expect(utilidad.entradas.map(\.texto) == ["ahora sí"])
    }

    @Test("En el disco no queda nada legible: ni textos, ni apps, ni nombres de archivo")
    func cifrado() async throws {
        let utilidad = await abrir()
        let largo = "palabra-secreta " + String(repeating: "x", count: 20_000)
        await copiar(utilidad, largo)
        await copiar(utilidad, "otra palabra-secreta corta")
        let archivos = try FileManager.default.contentsOfDirectory(at: carpeta.url, includingPropertiesForKeys: nil)
        #expect(archivos.count == 2, "el índice y el texto largo")
        for archivo in archivos {
            let datos = try Data(contentsOf: archivo)
            for texto in ["palabra-secreta", "Notas", "com.prueba"] { #expect(datos.range(of: Data(texto.utf8)) == nil, "\(archivo.lastPathComponent)") }
            #expect(try FileManager.default.attributesOfItem(atPath: archivo.path)[.posixPermissions] as? Int == 0o600)
        }
        utilidad.usar(try #require(utilidad.entradas.last))
        await utilidad.terminarPendiente()
        #expect(tabla.puesto?.texto == largo, "el texto largo vuelve entero")
    }

    @Test("Apagarla borra los archivos y la clave, aunque quede algo a medio guardar")
    func apagar() async throws {
        let almacen = AlmacenUtilidades(carpeta: carpeta.url, archivo: AjustesEnMemoria(), permisos: permisos, atajos: AtajosFalsos()) { [tabla, permisos] id, entorno in
            id == .portapapeles ? UtilidadPortapapeles(carpeta: entorno.carpeta, tabla: tabla, clave: ClavePortapapelesEnclave(carpeta: entorno.carpeta), permisos: permisos, delante: { (nil, nil) }, espera: .zero, cadencia: Self.nunca) : nil
        }
        almacen.encender(.portapapeles)
        let utilidad = try #require(almacen.utilidad(.portapapeles) as? UtilidadPortapapeles)
        await utilidad.terminarPendiente()
        await copiar(utilidad, "uno")
        let suya = carpeta.url.appendingPathComponent("portapapeles")
        #expect(CajaPortapapeles.hayAlgo(en: suya) && FileManager.default.fileExists(atPath: suya.appendingPathComponent("clave").path))
        #expect(utilidad.perdida?.contains("1 copia ") == true)
        // Una copia grande que aún se está guardando cuando se apaga.
        tabla.copiar(String(repeating: "y", count: 5_000_000))
        utilidad.revisar()
        await Task.yield()
        almacen.pedirApagar(.portapapeles)
        almacen.contestar(true)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!FileManager.default.fileExists(atPath: suya.path))
        #expect(utilidad.entradas.isEmpty)
    }

    @Test("Lo ilegible no se borra solo: sin clave, con otra o con un archivo cambiado")
    func ilegible() async throws {
        let utilidad = await abrir()
        await copiar(utilidad, "uno")
        utilidad.parar()
        let buena = clave.estado.withLock { $0.clave }
        clave.estado.withLock { $0.clave = nil }
        #expect(await abrir().situacion == .ilegible)
        clave.estado.withLock { $0.clave = SymmetricKey(size: .bits256) }
        #expect(await abrir().situacion == .ilegible)
        clave.estado.withLock { $0.clave = buena }
        #expect(await abrir().entradas.count == 1, "con su clave vuelve entero")
        clave.estado.withLock { $0.clave = nil }
        let rota = await abrir()
        #expect(rota.perdida != nil)
        rota.pedirEmpezarDeNuevo()
        mundo.pregunta?.aceptar()
        await rota.terminarPendiente()
        #expect(rota.situacion == .lista && rota.entradas.isEmpty)
        await copiar(rota, "de nuevo")
        #expect(await abrir().entradas.map(\.texto) == ["de nuevo"])
    }

    @Test("Sin poder crear la clave no se guarda nada; si ya había algo, no se borra")
    func sinClave() async {
        clave.estado.withLock { $0.falla = true }
        #expect(await abrir().situacion == .sinClave)
        clave.estado.withLock { $0.falla = false }
        let utilidad = await abrir()
        await copiar(utilidad, "uno")
        utilidad.parar()
        clave.estado.withLock { $0.falla = true }
        #expect(await abrir().situacion == .ilegible)
        clave.estado.withLock { $0.falla = false }
        #expect(await abrir().entradas.count == 1)
    }

    @Test("La clave de verdad es la misma al volver a leerla, no está en claro y solo la lee esta cuenta", .enabled(if: SecureEnclave.isAvailable))
    func claveDeVerdad() throws {
        let enclave = ClavePortapapelesEnclave(carpeta: carpeta.url)
        #expect(try enclave.leer() == nil)
        let creada = try enclave.crear()
        #expect(try ClavePortapapelesEnclave(carpeta: carpeta.url).leer() == creada)
        #expect(try Data(contentsOf: enclave.url).range(of: creada.withUnsafeBytes { Data($0) }) == nil)
        #expect(try FileManager.default.attributesOfItem(atPath: enclave.url.path)[.posixPermissions] as? Int == 0o600)
        #expect(try enclave.crear() != creada)
        try Data("rota".utf8).write(to: enclave.url)
        #expect(throws: (any Error).self) { try enclave.leer() }
    }

    @Test("Copiar de un gestor de contraseñas o de una app excluida y cambiar de app enseguida no la guarda ni la lee")
    func cambioRapidoDeApp() async {
        let utilidad = await abrir()
        utilidad.haEstadoDelante("com.apple.Passwords")
        await copiar(utilidad, "secreto sin marca")
        #expect(utilidad.entradas.isEmpty && tabla.leidos.isEmpty)
        await copiar(utilidad, "normal")
        #expect(utilidad.entradas.map(\.texto) == ["normal"], "a la vuelta siguiente ya no cuenta")
        utilidad.cambiarAjustes { $0.excluidas = ["com.prueba.banco"] }
        mundo.app = ("com.prueba.banco", "Banco")
        utilidad.revisar()
        mundo.app = ("com.prueba.notas", "Notas")
        await copiar(utilidad, "del banco")
        #expect(utilidad.entradas.count == 1, "estaba delante en la vuelta anterior")
    }

    @Test("Con los ajustes estropeados se queda en pausa y lo dice, en vez de olvidar las apps excluidas")
    func ajustesEstropeados() async throws {
        let utilidad = await abrir()
        utilidad.cambiarAjustes { $0.excluidas = ["com.prueba.banco"] }
        utilidad.parar()
        let archivo = carpeta.url.appendingPathComponent("ajustes.json")
        try Data("roto".utf8).write(to: archivo)
        let otra = await abrir()
        #expect(otra.ajustes.pausado && otra.ajustesPerdidos)
        await copiar(otra, "algo")
        #expect(otra.entradas.isEmpty && tabla.leidos.isEmpty)
        #expect(try Data(contentsOf: archivo) == Data("roto".utf8), "no se pisa hasta que la persona decide")
        otra.pausar(false)
        #expect(!otra.ajustesPerdidos)
    }

    @Test("Se queda en su número, su tiempo y su tamaño, y lo fijado no se va")
    func topes() {
        let ahora = Date(timeIntervalSince1970: 1_800_000_000)
        func entrada(_ dias: Double, _ bytes: Int = 10, fijada: Bool = false) -> EntradaPortapapeles {
            EntradaPortapapeles(id: UUID(), fecha: ahora.addingTimeInterval(-dias * 86_400), clase: .texto, texto: "a", entero: true, app: nil,
                                nombreApp: nil, fijada: fijada, bytes: bytes, huella: UUID().uuidString)
        }
        var ajustes = AjustesPortapapeles()
        ajustes.maximo = 2
        ajustes.dias = 7
        let entradas = [entrada(0), entrada(90, fijada: true), entrada(1), entrada(2), entrada(8)]
        #expect(UtilidadPortapapeles.sobrantes(entradas, ajustes, ahora: ahora) == [entradas[3].id, entradas[4].id])
        ajustes.maximo = 50
        let pesadas = [entrada(0, 60), entrada(1, 60), entrada(2, 30), entrada(3, 40, fijada: true)]
        #expect(UtilidadPortapapeles.sobrantes(pesadas, ajustes, ahora: ahora, bytesMaximos: 130) == [pesadas[1].id])
    }

    @Test("Al borrar o caducar se van también sus archivos")
    func piezas() async throws {
        let utilidad = await abrir()
        await copiar(utilidad, String(repeating: "z", count: 9_000))
        await copiar(utilidad, String(repeating: "w", count: 9_000))
        func archivos() throws -> Int { try FileManager.default.contentsOfDirectory(atPath: carpeta.url.path).count { UUID(uuidString: $0) != nil } }
        #expect(try archivos() == 2)
        utilidad.borrar(utilidad.entradas[0].id)
        await utilidad.terminarPendiente()
        #expect(try archivos() == 1)
        mundo.fecha += 31 * 86_400
        utilidad.pasada()
        await utilidad.terminarPendiente()
        #expect(try archivos() == 0 && utilidad.entradas.isEmpty)
    }

    @Test("Volver a copiar no crea otra entrada, cierra el panel y pega solo si se eligió y hay permiso")
    func usar() async throws {
        let utilidad = await abrir()
        await copiar(utilidad, "con formato", mas: [UTType.rtf.identifier: Data("{\\rtf1 con formato}".utf8)])
        await copiar(utilidad, "dos")
        utilidad.usar(utilidad.entradas[1])
        await utilidad.terminarPendiente()
        #expect(tabla.puesto?.datos.keys.first == UTType.rtf.identifier && tabla.puesto?.texto == "con formato")
        utilidad.revisar()
        await utilidad.terminarPendiente()
        #expect(utilidad.entradas.map(\.texto) == ["con formato", "dos"], "lo usado pasa al principio y no se duplica")
        utilidad.usar(utilidad.entradas[0], sinFormato: true)
        await utilidad.terminarPendiente()
        #expect(tabla.puesto?.datos.isEmpty == true)
        permisos.estados[.accesibilidad] = .falta
        utilidad.cambiarAjustes { $0.pegarDirecto = true }
        #expect(permisos.pedidos == [.accesibilidad])
        utilidad.usar(utilidad.entradas[0])
        await utilidad.terminarPendiente()
        permisos.estados[.accesibilidad] = .concedido
        utilidad.usar(utilidad.entradas[0])
        await utilidad.terminarPendiente()
        #expect(mundo.cierres == [false, false, false, true])
    }

    @Test("Lo que se pone en el portapapeles se queda en este Mac y vuelve igual")
    func portapapelesDeVerdad() throws {
        let propia = NSPasteboard.withUniqueName()
        defer { propia.releaseGlobally() }
        let sistema = PortapapelesSistema(propia)
        let formato = Data("{\\rtf1 hola}".utf8)
        let cuenta = try #require(sistema.poner(CopiaPortapapeles(clase: .texto, texto: "hola", datos: [UTType.rtf.identifier: formato])))
        #expect(cuenta == sistema.cuenta && sistema.texto(UTType.utf8PlainText.identifier) == "hola")
        #expect(sistema.datos(UTType.rtf.identifier) == formato)
        let leida = LectorPortapapeles.leer(sistema, app: nil, nombreApp: nil, excluidas: [])
        #expect(leida?.texto == "hola" && leida?.datos[UTType.rtf.identifier] == formato)
        let archivo = carpeta.url.appendingPathComponent("a b.txt")
        try FileManager.default.createDirectory(at: carpeta.url, withIntermediateDirectories: true)
        try Data().write(to: archivo)
        _ = sistema.poner(CopiaPortapapeles(clase: .archivos, texto: "a b.txt", rutas: [archivo.path]))
        #expect(LectorPortapapeles.leer(sistema, app: nil, nombreApp: nil, excluidas: [])?.rutas == [archivo.path])
    }

    @Test("Una imagen se guarda en PNG con sus medidas y su miniatura")
    func imagen() async throws {
        let mapa = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 300, pixelsHigh: 200, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let utilidad = await abrir()
        tabla.contenido = [UTType.tiff.identifier: try #require(mapa.tiffRepresentation)]
        tabla.cuenta += 1
        utilidad.revisar()
        await utilidad.terminarPendiente()
        let entrada = try #require(utilidad.entradas.first)
        #expect(entrada.clase == .imagen && entrada.ancho == 300 && entrada.alto == 200 && entrada.miniatura != nil)
        utilidad.usar(entrada)
        await utilidad.terminarPendiente()
        #expect(tabla.puesto?.datos[UTType.png.identifier]?.starts(with: [0x89, 0x50, 0x4E, 0x47]) == true)
    }

    @Test("Una imagen sin comprimir se mide ya en PNG: una captura normal no se pierde")
    func imagenSinComprimir() async throws {
        let mapa = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3_000, pixelsHigh: 2_000, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let tiff = try #require(mapa.tiffRepresentation)
        try #require(tiff.count > AjustesPortapapeles.bytesPorCopia)
        let utilidad = await abrir()
        tabla.contenido = [UTType.tiff.identifier: tiff]
        tabla.cuenta += 1
        utilidad.revisar()
        await utilidad.terminarPendiente()
        #expect(utilidad.entradas.first?.ancho == 3_000 && utilidad.nota == nil)
    }

    @Test("Con el teclado se elige, se copia, se fija y se borra")
    func teclado() async {
        let utilidad = await abrir()
        for texto in ["tres", "dos", "uno"] { await copiar(utilidad, texto) }
        utilidad.mirar(.pantalla)
        #expect(utilidad.elegida == utilidad.entradas[0].id)
        #expect(utilidad.tecla(TeclaUtilidad(.abajo)) && utilidad.elegida == utilidad.entradas[1].id)
        #expect(utilidad.tecla(TeclaUtilidad(.letra("p"), comando: true)) && utilidad.entradas[1].fijada)
        #expect(utilidad.tecla(TeclaUtilidad(.borrar, comando: true)))
        await utilidad.terminarPendiente()
        #expect(utilidad.entradas.map(\.texto) == ["uno", "tres"] && utilidad.elegida == utilidad.entradas[1].id, "la elegida pasa a la de al lado")
        #expect(!utilidad.tecla(TeclaUtilidad(.letra("a"))), "las letras son para buscar")
        #expect(!utilidad.tecla(TeclaUtilidad(.letra("7"), comando: true)))
        #expect(utilidad.tecla(TeclaUtilidad(.letra("2"), comando: true)))
        await utilidad.terminarPendiente()
        #expect(tabla.puesto?.texto == "tres")
        utilidad.busqueda = "UN"
        #expect(utilidad.visibles.map(\.texto) == ["uno"] && utilidad.elegida == utilidad.visibles[0].id)
        #expect(!utilidad.tecla(TeclaUtilidad(.borrar, comando: true)), "con algo escrito, ⌘⌫ es del buscador")
    }

    @Test("Unos ajustes de otra versión conservan lo que dicen")
    func ajustesIncompletos() throws {
        let leidos = try JSONDecoder().decode(AjustesPortapapeles.self, from: Data(#"{"excluidas":["a"],"pausado":true,"nuevo":3}"#.utf8))
        #expect(leidos.excluidas == ["a"] && leidos.pausado && leidos.maximo == 200 && leidos.dias == 30)
    }

    @Test("Excluir una app borra lo suyo y no vuelve a guardarlo")
    func excluir() async throws {
        let utilidad = await abrir()
        await copiar(utilidad, "de notas")
        utilidad.excluir(try #require(utilidad.entradas.first?.app))
        await utilidad.terminarPendiente()
        await copiar(utilidad, "otra de notas")
        #expect(utilidad.entradas.isEmpty)
        #expect(await abrir().ajustes.excluidas == ["com.prueba.notas"])
    }
}

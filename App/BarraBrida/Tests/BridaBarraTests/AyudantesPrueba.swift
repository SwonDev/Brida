import AppKit
import Foundation
import GestorModelosCore
@testable import BarraBrida

enum Fixture {
    static func url(_ nombre: String, _ extension_: String = "json") -> URL {
        let candidatas = [
            Bundle.module.url(forResource: nombre, withExtension: extension_, subdirectory: "Fixtures"),
            Bundle.module.url(forResource: nombre, withExtension: extension_),
        ]
        guard let url = candidatas.compactMap({ $0 }).first else {
            fatalError("Falta la fixture \(nombre).\(extension_) en el bundle de pruebas")
        }
        return url
    }

    static func datos(_ nombre: String, _ extension_: String = "json") -> Data {
        (try? Data(contentsOf: url(nombre, extension_))) ?? Data()
    }
}

/// Las letras de Brida, desde el código: en la app las lleva quien contiene a la barra, y sin ellas se mediría
/// un panel que nadie ve.
enum LetrasDePrueba {
    private static let registradas: Bool = {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let carpeta = app.appendingPathComponent("Sources/GestorModelos/Resources/Fuentes")
        let archivos = (try? FileManager.default.contentsOfDirectory(at: carpeta, includingPropertiesForKeys: nil)) ?? []
        for letra in archivos where ["ttf", "otf"].contains(letra.pathExtension) {
            CTFontManagerRegisterFontsForURL(letra as CFURL, .process, nil)
        }
        return !archivos.isEmpty
    }()

    @MainActor
    static func registrar() {
        precondition(registradas, "No están las letras de Brida")
        FuentesBarra.registrar()
    }
}

struct RutasDePrueba {
    let home: URL
    let rutas: RutasBarra

    init() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-barra-\(UUID().uuidString)", isDirectory: true)
        let estado = home.appendingPathComponent(".local/state/modelos-motores", isDirectory: true)
        let minimax = home.appendingPathComponent(".minimax", isDirectory: true)
        let config = home.appendingPathComponent(".config/modelos-locales", isDirectory: true)
        try FileManager.default.createDirectory(at: estado, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: minimax, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        for nombre in ["descargas", "vigilante", "detectados", "estado", "versiones", "disco",
                       "cuentas", "hardware", "memoria-modelos"] {
            try FileManager.default.copyItem(at: Fixture.url(nombre),
                                             to: estado.appendingPathComponent("\(nombre).json"))
        }
        // Las frases del servicio, para que sus avisos salgan en el idioma de la persona.
        let servicio = home.appendingPathComponent(".local/lib/gestor_modelos", isDirectory: true)
        let raiz = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { ruta, _ in ruta.deletingLastPathComponent() }
        try FileManager.default.createDirectory(at: servicio, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: servicio.appendingPathComponent("frases"),
            withDestinationURL: raiz.appendingPathComponent("backend/gestor_modelos/frases"))
        try FileManager.default.copyItem(at: Fixture.url("catalogo"),
                                         to: minimax.appendingPathComponent("modelos-locales.json"))
        try FileManager.default.copyItem(at: Fixture.url("wired-medido"),
                                         to: minimax.appendingPathComponent("wired-medido.json"))
        try FileManager.default.copyItem(at: Fixture.url("instancias"),
                                         to: config.appendingPathComponent("instancias.json"))
        try FileManager.default.copyItem(at: Fixture.url("medidas", "jsonl"),
                                         to: estado.appendingPathComponent("medidas.jsonl"))
        try FileManager.default.copyItem(at: Fixture.url("recomendaciones"),
                                         to: estado.appendingPathComponent("recomendaciones.json"))
        // Estas pruebas ya preparan un HOME y fixtures propios; no heredan el
        // GESTOR_PRUEBA compartido de la ejecución de la suite.
        rutas = RutasBarra(home: home, entorno: [:])
        try FileManager.default.createDirectory(at: rutas.catalogoImagen.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Fixture.url("modelos-imagen"), to: rutas.catalogoImagen)
    }

    func limpiar() {
        try? FileManager.default.removeItem(at: home)
    }
}

struct ProcesosFake: ProcesosBarra {
    var inicios: [Int32: Int64] = [:]
    var huellas: [Int32: Double] = [:]
    var pids: [Int: Int32] = [:]
    var wired: Double = 60.5
    var total: Int = 128
    var presion: Int? = 1
    var vivos: Set<Int32> = []
    /// La memoria en uso de todo el Mac.
    var usada: Double?
    var swapUsada: Double?
    var swapTotal: Double?
    var mapeados: [Int32: [String: UInt64]] = [:]
    var aplicaciones: [ProcesoExternoBarra] = []
    /// Sin árbol, un proceso no tiene hijos.
    var arboles: [Int32: Set<Int32>] = [:]
    /// Dueño de cada socket de archivo, por ruta.
    var sockets: [String: Int32] = [:]

    func arbol(_ pid: Int32) -> Set<Int32> { arboles[pid] ?? [pid] }
    func duenoDelSocket(_ ruta: String) -> Int32? { sockets[ruta] }
    func pesosMapeados(_ pid: Int32) -> [String: UInt64]? { mapeados[pid] }
    func externos() -> [ProcesoExternoBarra] { aplicaciones }
    func inicio(_ pid: Int32) -> Int64? { inicios[pid] }
    func huellaGib(_ pid: Int32, motor: String?) -> Double? { huellas[pid] }
    func pidsEnEscucha(_ puertos: Set<Int>) -> [Int: Int32] {
        pids.filter { puertos.contains($0.key) }
    }
    var wiredGib: Double { wired }
    var memoriaUsadaGib: Double? { usada }
    var ramTotalGib: Double { Double(total) }
    var ramTotalGibEntera: Int { total }
    var swapUsadaGib: Double? { swapUsada }
    var swapTotalGib: Double? { swapTotal }
    func vivo(_ pid: Int32) -> Bool { vivos.contains(pid) || inicios[pid] != nil }
}

struct RedFake: RedBarra {
    var escuchando: Set<Int> = []
    var saludPorPuerto: [Int: SaludBarra] = [:]
    var slotsPorPuerto: [Int: SlotsBarra] = [:]
    var imagenes: Set<Int> = []

    func escucha(_ puerto: Int) -> Bool { escuchando.contains(puerto) }
    func salud(_ puerto: Int) async -> SaludBarra? { saludPorPuerto[puerto] }
    func slots(_ puerto: Int) async -> SlotsBarra? { slotsPorPuerto[puerto] }
    func modelosImagen(_ puerto: Int) async -> Bool { imagenes.contains(puerto) }
}

/// Sistema que no abre nada.
@MainActor
final class SistemaBarraFalso: SistemaBarra {
    func abrirBrida() throws {}
    let trabajaEnBrida = false
    func trabajarEnBrida(modelo: String) async throws {}
    let ompInstalado = true
    func abrirOMP(modelo: String, preparado: RespuestaInstalarPieza) async throws -> AperturaPrograma.Sitio { .tern }
    func abrirURL(_ url: URL) throws {}
    func cerrarPanel() {}
}

/// Tres programas de los que trae macOS, para que salgan con su icono.
let programasDePrueba = [
    ProgramaMemoriaBarra(ruta: "/System/Applications/Photos.app", nombre: "Fotos", gib: 3.4),
    ProgramaMemoriaBarra(ruta: "/System/Applications/Notes.app", nombre: "Notas", gib: 1.6),
    ProgramaMemoriaBarra(ruta: "/System/Applications/Utilities/Terminal.app", nombre: "Terminal", gib: 0.9),
]

/// Un motor como lo cuenta el servicio.
func motorDePrueba(_ id: String, version: String?, disponible: String? = nil, situacion: String?, porque: String? = nil,
                   estado: String = "al día") -> MotorCatalogo {
    let campos: [String: Any] = [
        "id": id, "version_instalada": version ?? NSNull(), "version_disponible": disponible ?? NSNull(), "origen_oficial": NSNull(),
        "sha256": NSNull(), "estado": estado, "salud": NSNull(), "modelos_compatibles": [String](),
        "situacion": situacion ?? NSNull(), "situacion_detalle": porque ?? NSNull(),
    ]
    do {
        return try JSONDecoder().decode(MotorCatalogo.self, from: JSONSerialization.data(withJSONObject: campos))
    } catch {
        fatalError("motor de prueba ilegible: \(error)")
    }
}

/// El servicio contesta como el de verdad: lo que dijo de sus motores un Mac real, en el idioma que se pida.
actor ServicioDePrueba: EjecutorBarraProtocolo {
    private(set) var vecesMotores = 0
    private(set) var vecesMedidas = 0
    var falla = false
    /// Lo que ha dado cada modelo en este Mac: `[modelo: [motor: tok/s]]`.
    let dado: [String: [String: Double]]

    init(dado: [String: [String: Double]] = [:]) { self.dado = dado }

    func fallar(_ falla: Bool) { self.falla = falla }

    func ejecutar(_ accion: AccionBarra) async throws -> ResultadoBarra { ResultadoBarra(codigo: 0, salida: "", error: "") }
    func prepararReinicioServidor(instancia: String) async throws -> ResultadoPreparacionReinicioBarra { throw ErrorEjecutorBarra.noArranco }
    func confirmarReinicioServidor(instancia: String, huella: String, forzar: Bool) async throws -> ResultadoBarra { throw ErrorEjecutorBarra.noArranco }
    func loQueSeApaga(alCargar id: String) async -> [LoQueSeApagaBarra] { [] }
    func prepararQuitar(_ id: String) async throws -> PreparacionQuitarBarra { throw ErrorEjecutorBarra.noArranco }

    func motores() async throws -> [MotorCatalogo] {
        vecesMotores += 1
        guard !falla else { throw ErrorEjecutorBarra.tiempoAgotado }
        let porIdioma = try JSONDecoder().decode([String: RespuestaMotores].self, from: Fixture.datos("motores-servicio"))
        return porIdioma[IdiomaApp.codigoActivoEnProceso]?.motores ?? []
    }

    func medidas() async throws -> RespuestaMedidas {
        vecesMedidas += 1
        guard !falla else { throw ErrorEjecutorBarra.tiempoAgotado }
        let json = dado.mapValues { motores in
            Dictionary(uniqueKeysWithValues: motores.map { ($0.key, ["benchmark": ["estado": "ok", "tok_s_mediana": $0.value] as [String: Any]]) })
        }
        return try JSONDecoder().decode(RespuestaMedidas.self, from: JSONSerialization.data(withJSONObject: json))
    }
}

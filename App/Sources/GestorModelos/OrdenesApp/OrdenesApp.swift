//
//  OrdenesApp.swift — lo que la app hace en Swift, disponible como orden sin ventana
//
//  Las conexiones de los harnesses, las preferencias y lo que guarda la persona viven en la app, no en el backend.
//  El Asistente las usa con `backend/bin/brida-app`, que abre este mismo binario con `--orden`: corre el código de la app, responde
//  con JSON y sale antes de crear ninguna ventana.
//

import BarraBrida
import Foundation
import GestorModelosCore

struct ErrorOrdenApp: Error, LocalizedError {
    let mensaje: String
    var errorDescription: String? { mensaje }
}

/// Sobre qué carpeta personal y qué preferencias trabaja una orden.
struct ContextoOrdenApp {
    let hogar: URL
    let defaults: UserDefaults
    let conector: ConectorHarnesses
    let carpetas: CarpetasPersonales
    /// Las preferencias tal como han quedado guardadas, si leerlas de `defaults` no basta.
    var guardadas: (() -> UserDefaults)?
    /// Dice a la Brida abierta que vuelva a leer sus preferencias.
    var avisar: () -> Void = {}
    /// Le dice que vuelva a leer lo que guarda la persona.
    var avisarPersonal: () -> Void = {}
    /// Cómo se llama cada modelo instalado, por su id.
    var modelos: @MainActor () throws -> [String: String] = NombresDeModelosInstalados.leer
    /// Con qué se abre un programa en ese terminal; sin decirlo, con los de `hogar`.
    var abre: (@MainActor (TerminalElegido) -> AperturaPrograma)?
    var cliente = BackendCliente()
    /// El terminal de Trabajar; nil si esta copia de Brida no lo lleva.
    var motorTrabajar: (any MotorTerminal)?

    @MainActor
    func apertura(_ terminal: TerminalElegido) -> AperturaPrograma {
        abre?(terminal) ?? AperturaPrograma(localizador: LocalizadorHarness(hogar: hogar), terminal: terminal)
    }

    static func delProceso(entorno: [String: String] = ProcessInfo.processInfo.environment) -> ContextoOrdenApp {
        let cuenta = URL(fileURLWithPath: CuentaSistema.actual.carpetaPersonal, isDirectory: true)
        let pedido = entorno["HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
        let hogar = (AlmacenBrida.hogarConfiguracionHarness() ?? pedido ?? cuenta).standardizedFileURL
        return AlmacenBrida.hogarConfiguracionHarness() == nil && hogar.path != cuenta.standardizedFileURL.path
            ? deOtraCarpeta(hogar, entorno: entorno)
            : ContextoOrdenApp(hogar: hogar, defaults: DefaultsDePrueba.paraProceso(),
                               conector: conector(hogar: hogar, entorno: entorno), carpetas: .deLaCuenta(),
                               avisar: AvisoPreferencias.publicar, avisarPersonal: AvisoPersonal.publicar)
    }

    /// macOS no mira `HOME` para las preferencias: con otra carpeta personal hay que decirle el archivo, o se
    /// cambiarían las de la cuenta. La ruta va sin enlaces: si pasa por uno, como `/var`, macOS se queda con el nombre
    /// y escribe en las preferencias de la cuenta.
    static func deOtraCarpeta(_ hogar: URL, entorno: [String: String]) -> ContextoOrdenApp {
        let conector = conector(hogar: hogar, entorno: entorno), carpetas = CarpetasPersonales.de(hogar, entorno: entorno)
        let real: String?
        do { real = try hogar.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath } catch { real = nil }
        guard let real else {
            return ContextoOrdenApp(hogar: hogar, defaults: PreferenciasEnMemoria(), conector: conector, carpetas: carpetas)
        }
        let dominio = real + "/Library/Preferences/brida-app"
        let defaults = DefaultsDePrueba.fijo(dominio)
        // En un dominio que es un archivo, el proceso que cambia un valor sigue leyendo el de antes.
        return ContextoOrdenApp(
            hogar: hogar, defaults: defaults, conector: conector, carpetas: carpetas,
            guardadas: { PreferenciasEnMemoria(valores: defaults.persistentDomain(forName: dominio) ?? [:]) })
    }

    static func conector(hogar: URL, entorno: [String: String], almacen: AlmacenPerfilesHarness? = nil) -> ConectorHarnesses {
        let rutas = RutasBarra(home: hogar, entorno: entorno)
        let control = ResolvedorEjecutables.rutaModelosControl().map { URL(filePath: $0) }
            ?? ResolvedorEjecutables.ordenPropia("modelos-control")
        return ConectorHarnesses(almacen: almacen ?? AlmacenPerfilesHarness(hogar: hogar),
                                 localizador: LocalizadorHarness(hogar: hogar, entorno: entorno),
                                 catalogoModelos: rutas.catalogo, control: control, carpetaEstado: rutas.estadoDir)
    }
}

/// Una orden aún no tiene ventana ni bucle de la app: espera aquí la respuesta.
@MainActor
func esperar<Valor>(_ trabajo: @escaping @MainActor () async throws -> Valor) throws -> Valor {
    var resultado: Result<Valor, any Error>?
    Task { do { resultado = .success(try await trabajo()) } catch { resultado = .failure(error) } }
    while true {
        if let resultado { return try resultado.get() }
        RunLoop.main.run(mode: .default, before: .now + 0.05)
    }
}

/// Los modelos que enseña el Inventario, leídos como él.
enum NombresDeModelosInstalados {
    static func leer() throws -> [String: String] { try esperar { try await consultar() } }

    private static func consultar() async throws -> [String: String] {
        let cliente = BackendCliente()
        async let estado = cliente.estadoApp()
        async let motores = cliente.motores()
        async let ejecutables = cliente.modelosEjecutables()
        let filas = InventarioModelos.construir(FuentesInventario(
            estado: try await estado, motores: try await motores.motores, ejecutables: try await ejecutables.modelos))
        return Dictionary(filas.map { fila in
            (fila.modelo.idBackend, PresentacionEvento.nombreDeModelo(nombre: fila.modelo.nombre, id: fila.modelo.id))
        }, uniquingKeysWith: { primero, _ in primero })
    }
}

enum OrdenesApp {
    static let argumento = "--orden"

    static func ejecutarSiSePide(_ argumentos: [String] = CommandLine.arguments) {
        guard argumentos.dropFirst().first == argumento else { return }
        var contexto = ContextoOrdenApp.delProceso()
        contexto.motorTrabajar = PiezasTerminal.deEstaApp.map { MotorBrida(piezas: $0) }
        // El Asistente puede preguntar por una preferencia antes de que se abra la versión nueva.
        PreferenciasCivitai.conservarLoQueSeVeia(en: contexto.defaults)
        IdiomaApp(almacen: PreferenciasIdiomaUsuario(defaults: contexto.defaults)).activarParaProceso()
        let salida = responder(Array(argumentos.dropFirst(2)), en: contexto) {
            FileHandle.standardInput.readDataToEndOfFile()
        }
        FileHandle.standardOutput.write(salida.datos + Data("\n".utf8))
        exit(salida.codigo)
    }

    static func responder(
        _ orden: [String], en contexto: ContextoOrdenApp, entrada: () -> Data = { Data() }
    ) -> (datos: Data, codigo: Int32) {
        do {
            let respuesta: any Encodable = switch orden {
            case ["harness", "ver", "--json"]: try OrdenHarnesses.ver(contexto.conector)
            case ["harness", "preparar", "--json-stdin"]:
                try OrdenHarnesses.preparar(JSONDecoder().decode(OrdenHarnesses.Pedido.self, from: entrada()), contexto.conector)
            case ["harness", "aplicar", "--json-stdin"]:
                try OrdenHarnesses.aplicar(JSONDecoder().decode(OrdenHarnesses.Pedido.self, from: entrada()), contexto.conector)
            case ["harness", "abrir", "--json-stdin"]: try abrir(entrada(), en: contexto)
            case ["trabajar", "ver", "--json"]: try esperar { try await OrdenTrabajar.ver(contexto) }
            case ["trabajar", "abrir", "--json-stdin"]:
                try prepararTrabajo(entrada(), en: contexto)
            case ["preferencias", "ver", "--json"]: OrdenPreferencias.ver(contexto.defaults)
            case ["preferencias", "cambiar", "--json-stdin"]:
                try OrdenPreferencias.cambiar(
                    JSONDecoder().decode(OrdenPreferencias.Pedido.self, from: entrada()), contexto)
            case ["preferencias", "activar-modo-seguro", "--json"]: try OrdenPreferencias.activarModoSeguro(contexto)
            case ["personal", "ver", "--json-stdin"]:
                try OrdenPersonal.ver(JSONDecoder().decode(OrdenPersonal.Pedido.self, from: entrada()), contexto)
            case ["personal", "preparar", "--json-stdin"]:
                try OrdenPersonal.preparar(JSONDecoder().decode(OrdenPersonal.Pedido.self, from: entrada()), contexto)
            case ["personal", "aplicar", "--json-stdin"]:
                try OrdenPersonal.aplicar(JSONDecoder().decode(OrdenPersonal.Pedido.self, from: entrada()), contexto)
            default: throw ErrorOrdenApp(mensaje: TextosZona02a.t("orden-app.desconocida"))
            }
            return (try codificar(respuesta), 0)
        } catch is DecodingError {
            return (fallo(TextosZona02a.t("orden-app.entrada")), 2)
        } catch let error as LocalizedError where error.errorDescription != nil {
            return (fallo(error.localizedDescription), 1)
        } catch {
            return (fallo(ErrorLegible.causa(error)), 1)
        }
    }

    private static func abrir(_ entrada: Data, en contexto: ContextoOrdenApp) throws -> OrdenHarnesses.Apertura {
        let pedido = try JSONDecoder().decode(OrdenHarnesses.PedidoAbrir.self, from: entrada)
        return try esperar { try await OrdenHarnesses.abrir(pedido, contexto) }
    }

    private static func prepararTrabajo(_ entrada: Data, en contexto: ContextoOrdenApp) throws -> OrdenTrabajar.Preparado {
        let pedido = try JSONDecoder().decode(OrdenTrabajar.Pedido.self, from: entrada)
        return try esperar { try await OrdenTrabajar.abrir(pedido, contexto) }
    }

    private static func fallo(_ mensaje: String) -> Data {
        do { return try codificar(["error": ["mensaje": mensaje]]) } catch { return Data(#"{"error":{"mensaje":"error"}}"#.utf8) }
    }

    private static func codificar(_ respuesta: any Encodable) throws -> Data {
        let codificador = JSONEncoder()
        codificador.keyEncodingStrategy = .convertToSnakeCase
        codificador.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try codificador.encode(respuesta)
    }
}

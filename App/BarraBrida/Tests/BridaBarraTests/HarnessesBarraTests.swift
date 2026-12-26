// portabilidad: fixture sintético — hogar temporal con un harness y modelos inventados
import Foundation
import GestorModelosCore
import Testing
@testable import BarraBrida

@MainActor
@Suite("La barra conecta los harnesses recién instalados", .estadoDePruebaPropio)
struct HarnessesBarraTests {
    private static let perfil = ".config/brida/harnesses/codex/estado/brida.config.toml"

    @Test("Con un modelo claro, lo conecta sin abrir Brida y lo cuenta")
    func conecta() async throws {
        let (vm, prueba, _) = try preparar(modelos: ["modelo-a"])
        defer { prueba.limpiar() }
        await vm.refrescar()
        #expect(FileManager.default.fileExists(atPath: prueba.home.appending(path: Self.perfil).path))
        #expect(vm.mensaje?.texto.contains("Codex") == true)
        #expect(vm.instantanea?.avisos.contains { $0.claveHarness != nil } == false)
    }

    @Test("Con una configuración ajena no la toca: sale un aviso que lleva a Conectar y se puede descartar")
    func avisa() async throws {
        let (vm, prueba, sistema) = try preparar(modelos: ["modelo-a", "modelo-b"])
        defer { prueba.limpiar() }
        let ajena = prueba.home.appending(path: Self.perfil)
        try FileManager.default.createDirectory(at: ajena.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "model = \"mio\"\n".write(to: ajena, atomically: true, encoding: .utf8)
        await vm.refrescar()
        let aviso = try #require(vm.instantanea?.avisos.first { $0.claveHarness != nil })
        #expect(aviso.texto.contains("Codex"))
        #expect(try String(contentsOf: ajena, encoding: .utf8) == "model = \"mio\"\n")
        // La cifra de avisos es la del vigilante: la misma que enseña la app.
        #expect(aviso.severidad == "info")
        let boton = AvisosBarraVista.accion(aviso)
        #expect(boton == TextosBrida.texto("harness.barra.abrir", respaldo: "Ver en Programas"))

        vm.abrirHarnesses()
        let enlace = try #require(sistema.abiertas.first)
        #expect(enlace.absoluteString == "brida://seccion/harnesses?pestana=conectar")
        #expect(EnlaceGeneracionBrida.esAbrirDesdeBarra(enlace))

        await vm.descartarAvisoHarness(try #require(aviso.claveHarness))
        #expect(vm.instantanea?.avisos.contains { $0.claveHarness != nil } == false)
    }

    @Test("El aviso se ve sin desplegar nada: la frase general lo dice")
    func fraseGeneral() async throws {
        let (vm, prueba, _) = try preparar(modelos: ["modelo-a"], conConector: false)
        defer { prueba.limpiar() }
        await vm.refrescar()
        let aviso = AvisoBarra(AvisoHarness(id: "ajena:codex", texto: "Codex ya tiene una configuración tuya."))
        let instantanea = try #require(vm.instantanea).reemplazarAvisos([aviso])
        let global = EstadoGlobalBarra.resolver(estado: .viva(instantanea), instantanea: instantanea, obsoleta: false, indicador: nil)
        #expect(global.frase == aviso.texto)
    }

    @Test("Una copia que no es la instalada no toca nada")
    func sinConector() async throws {
        let (vm, prueba, _) = try preparar(modelos: ["modelo-a"], conConector: false)
        defer { prueba.limpiar() }
        await vm.refrescar()
        #expect(!FileManager.default.fileExists(atPath: prueba.home.appending(path: Self.perfil).path))
        #expect(vm.mensaje == nil)
    }

    @Test("Con «En Brida», el menú de un modelo abre Trabajar, tenga o no OMP")
    func trabajarEnBrida() async throws {
        let (vm, prueba, sistema) = try preparar(modelos: ["modelo-a"])
        defer { prueba.limpiar() }
        let modelo = ModeloBarra(
            id: "modelo-a", nombre: "Modelo A", identificadorCompleto: "modelo-a", motor: nil, motorElegido: nil, servidorPropio: true,
            activo: true, trabajando: false, ramGib: nil, usuarios: [], contexto: nil, contextoMax: nil, vision: false, opcionesContexto: [],
            razonamiento: "auto", razonamientoForzar: false, nivelesRazonamiento: [], motores: [], tokS: nil)
        #expect(vm.opcionOMP(modelo).titulo.contains("OMP"))
        sistema.trabajaEnBrida = true
        let opcion = vm.opcionOMP(modelo)
        #expect(!opcion.titulo.contains("OMP"))
        opcion.pulsar()
        for _ in 0..<200 where sistema.trabajos.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(sistema.trabajos == ["modelo-a"])
    }

    private func preparar(modelos: [String], conConector: Bool = true) throws -> (BarraVM, RutasDePrueba, SistemaEnlacesFalso) {
        let prueba = try RutasDePrueba()
        let bin = prueba.home.appending(path: ".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: bin.appending(path: "codex").path, contents: Data("#!/bin/sh\n".utf8),
                                       attributes: [.posixPermissions: 0o755])
        let fichas = Dictionary(uniqueKeysWithValues: modelos.map { ($0, ["contexto": 40_000]) })
        let catalogo = prueba.home.appending(path: "catalogo-de-prueba.json")
        try JSONSerialization.data(withJSONObject: ["modelos": fichas]).write(to: catalogo)
        let sistema = SistemaEnlacesFalso()
        let conector = ConectorHarnesses(almacen: AlmacenPerfilesHarness(hogar: prueba.home),
                                         localizador: LocalizadorHarness(hogar: prueba.home, entorno: [:]),
                                         catalogoModelos: catalogo, control: bin.appending(path: "codex"),
                                         carpetaEstado: prueba.home)
        let vm = BarraVM(lector: LectorBarra(rutas: prueba.rutas, procesos: ProcesosFake(), red: RedFake()),
                         ejecutor: EjecutorBarra(binario: prueba.rutas.control, entorno: [:]),
                         sistema: sistema, preferencias: PreferenciasEnMemoriaBarra(),
                         conector: conConector ? conector : nil, wiredDirecto: { nil })
        return (vm, prueba, sistema)
    }
}

@MainActor
private final class SistemaEnlacesFalso: SistemaBarra {
    private(set) var abiertas: [URL] = []
    func abrirBrida() throws {}
    var trabajaEnBrida = false
    private(set) var trabajos: [String] = []
    func trabajarEnBrida(modelo: String) async throws { trabajos.append(modelo) }
    let ompInstalado = true
    func abrirOMP(modelo: String, preparado: RespuestaInstalarPieza) async throws -> AperturaPrograma.Sitio { .tern }
    func abrirURL(_ url: URL) throws { abiertas.append(url) }
    func cerrarPanel() {}
}

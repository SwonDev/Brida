//
//  TrabajarEnOMPBarraTests.swift — «Trabajar con … en OMP» hace lo mismo que «Abrir» en Programas
//

import Foundation
import GestorModelosCore
import Testing
@testable import BarraBrida

@Suite("Trabajar con un modelo desde la barra", .estadoDePruebaPropio)
@MainActor
struct TrabajarEnOMPBarraTests {
    /// Contesta a `base preparar omp` cuando se le deja.
    private actor Servicio: EjecutorBarraProtocolo {
        private let salida: String
        private var libre: Bool
        private(set) var pedido: [[String]] = []

        init(_ salida: String, libre: Bool = true) {
            self.salida = salida
            self.libre = libre
        }

        func soltar() { libre = true }

        func ejecutar(_ accion: AccionBarra) async throws -> ResultadoBarra {
            guard case .prepararOMP = accion, let argumentos = accion.argumentos else { throw CancellationError() }
            pedido.append(argumentos)
            while !libre { await Task.yield() }
            return ResultadoBarra(codigo: 0, salida: salida, error: "")
        }
        func prepararReinicioServidor(instancia: String) async throws -> ResultadoPreparacionReinicioBarra { throw CancellationError() }
        func confirmarReinicioServidor(instancia: String, huella: String, forzar: Bool) async throws -> ResultadoBarra { throw CancellationError() }
        func loQueSeApaga(alCargar id: String) async -> [LoQueSeApagaBarra] { [] }
        func prepararQuitar(_ id: String) async throws -> PreparacionQuitarBarra { throw CancellationError() }
    }

    /// Lo que se le pide a cada terminal, sin abrir ninguno.
    @MainActor
    private final class Terminales {
        var tern: [[String]] = []
        var macOS: [URL] = []
        var cierres = 0
    }

    private let hogar = FileManager.default.temporaryDirectory.appending(path: "barra-omp-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let terminales = Terminales()
    private var deTern: URL { hogar.appending(path: "Library/Application Support/Tern/omp/bin/omp") }
    private var guion: URL { hogar.appending(path: "guiones/omp.command") }
    private var listo: String { #"{"version_contrato":1,"estado":"ok","pieza":"omp","ejecutable":"\#(deTern.path)","error":null}"# }

    private func instalarOMP() throws {
        try FileManager.default.createDirectory(at: deTern.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: deTern)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: deTern.path)
    }

    private func barra(_ servicio: Servicio, terminal: TerminalElegido = .tern, contesta: Bool = true) -> BarraVM {
        let (terminales, hogar) = (terminales, hogar)
        var tern = TerminalTern()
        tern.localizar = { URL(filePath: "/Aplicaciones/Tern.app") }
        tern.enMarcha = { true }
        tern.ordenar = { _, argumentos in
            await MainActor.run { terminales.tern.append(argumentos) }
            return contesta
        }
        tern.mostrar = { _, _ in true }
        let sistema = SistemaRealBarra(apertura: {
            AperturaPrograma(localizador: LocalizadorHarness(hogar: hogar, entorno: [:]), carpeta: hogar.appending(path: "guiones"),
                             terminal: terminal, tern: tern, lanzar: { terminales.macOS.append($0); return true })
        }, cerrar: { terminales.cierres += 1 })
        return BarraVM(ejecutor: servicio, sistema: sistema, preferencias: PreferenciasEnMemoriaBarra(), wiredDirecto: { nil })
    }

    private var modelo: ModeloBarra {
        ModeloBarra(id: "it's:raro", nombre: "Raro", identificadorCompleto: "it's:raro", motor: "llamacpp", motorElegido: nil,
                    servidorPropio: false, activo: true, trabajando: false, ramGib: nil, usuarios: [], contexto: nil, contextoMax: nil,
                    vision: false, opcionesContexto: [], razonamiento: "auto", razonamientoForzar: false, nivelesRazonamiento: [],
                    motores: [], tokS: nil)
    }

    private func esperar(_ condicion: () async -> Bool) async {
        for _ in 0..<400 { if await condicion() { return }; try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test("Prepara OMP, lo abre en una pestaña de Tern con ese modelo y se nota mientras tanto")
    func enTern() async throws {
        defer { try? FileManager.default.removeItem(at: hogar) }
        try instalarOMP()
        let servicio = Servicio(listo, libre: false), vm = barra(servicio)
        let opcion = vm.opcionOMP(modelo)
        #expect(opcion.titulo == "Trabajar con Raro en OMP")
        opcion.pulsar()
        #expect(vm.accionEnCurso == opcion.titulo)
        opcion.pulsar()
        await esperar { await !servicio.pedido.isEmpty }
        #expect(terminales.cierres == 0, "el panel sigue a la vista mientras prepara")
        await servicio.soltar()
        await esperar { vm.accionEnCurso == nil }
        #expect(await servicio.pedido == [["base", "preparar", "omp", "--json"]], "un segundo clic no lo abre dos veces")
        let trabajo = hogar.appending(path: "Brida/Programas").path
        #expect(terminales.tern == [["new", "tab", "--cwd", trabajo, "--", "/bin/zsh", guion.path]])
        #expect(terminales.macOS.isEmpty)
        #expect(terminales.cierres == 1)
        let orden = try String(contentsOf: guion, encoding: .utf8)
        #expect(orden.contains("export PATH='\(deTern.deletingLastPathComponent().path)'"), "con el ejecutable que dice Brida")
        #expect(orden.contains("--model='local-mcode/it'\\''s:raro'"))
        #expect(try String(contentsOf: hogar.appending(path: "guiones/omp.yml"), encoding: .utf8).contains("setupWizard: false"))
    }

    @Test("Respeta el terminal elegido, y si Tern no contesta usa el de macOS y lo dice")
    func enMacOS() async throws {
        defer { try? FileManager.default.removeItem(at: hogar) }
        try instalarOMP()
        for (terminal, frase) in [(TerminalElegido.macos, "OMP se abre en la carpeta"), (.tern, "Tern no responde")] {
            (terminales.tern, terminales.macOS, terminales.cierres) = ([], [], 0)
            let vm = barra(Servicio(listo), terminal: terminal, contesta: false)
            vm.opcionOMP(modelo).pulsar()
            await esperar { vm.mensaje != nil }
            #expect(vm.mensaje?.texto.hasPrefix(frase) == true)
            #expect(vm.mensaje?.tono == .informacion)
            #expect(terminales.macOS == [guion])
            #expect(terminales.cierres == (terminal == .macos ? 1 : 0), "el motivo se lee en el panel")
            #expect(terminales.tern.isEmpty == (terminal == .macos))
        }
    }

    @Test("Si no se puede preparar, el motivo queda en el panel y no se abre nada")
    func falla() async throws {
        defer { try? FileManager.default.removeItem(at: hogar) }
        try instalarOMP()
        let vm = barra(Servicio(#"{"version_contrato":1,"estado":"error","pieza":"omp","error":{"codigo":"sin_modelos","mensaje":"No se han podido pasar tus modelos"}}"#))
        vm.opcionOMP(modelo).pulsar()
        await esperar { vm.mensaje != nil }
        #expect(vm.mensaje?.texto == "No se han podido pasar tus modelos")
        #expect(vm.mensaje?.tono == .error)
        #expect(vm.accionEnCurso == nil)
        #expect(terminales.tern.isEmpty && terminales.macOS.isEmpty && terminales.cierres == 0)
    }

    @Test("Sin OMP se ofrece instalarlo, y vale también el que mantiene Tern")
    func sinOMP() throws {
        defer { try? FileManager.default.removeItem(at: hogar) }
        let vm = barra(Servicio(listo))
        #expect(vm.opcionOMP(modelo).titulo == "Instalar OMP para trabajar con Raro")
        #expect(EnlaceGeneracionBrida.enlaceConectarHarnesses.map(EnlaceGeneracionBrida.esAbrirDesdeBarra) == true)
        try instalarOMP()
        #expect(vm.opcionOMP(modelo).titulo == "Trabajar con Raro en OMP")
    }

    @Test("Prepararlo tiene en la barra el plazo que necesita")
    func plazo() {
        #expect(AccionBarra.prepararOMP(nombre: "Raro").plazo >= OrdenBackend.basePreparar(pieza: "omp").tiempoMaximo ?? .zero)
    }
}

//
//  ProgramasMemoriaBarraTests.swift — los tres programas que más gastan y los textos que no se cortan
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Synchronization
import Testing
@testable import BarraBrida

@Suite("Los programas que más memoria gastan", .estadoDePruebaPropio)
@MainActor
struct ProgramasMemoriaBarraTests {
    private func proceso(_ pid: Int32, _ gib: Double, _ ejecutable: String, de responsable: String? = nil) -> ProcesoMemoriaBarra {
        ProcesoMemoriaBarra(pid: pid, bytes: UInt64(gib * 1_073_741_824), ejecutable: ejecutable, responsable: responsable)
    }

    @Test("Los auxiliares cuentan con su programa, y lo de macOS que no se puede cerrar no sale")
    func reparto() {
        let navegador = "/Applications/Navegador.app"
        let safari = "/System/Applications/Safari.app"
        let mayores = RepartoProgramasMemoria.mayores([
            proceso(1, 0.5, "\(navegador)/Contents/MacOS/Navegador"),
            proceso(2, 1.5, "\(navegador)/Contents/Frameworks/Auxiliar.app/Contents/MacOS/Auxiliar"),
            proceso(3, 0.2, "\(safari)/Contents/MacOS/Safari"),
            // Las páginas de Safari cuelgan de launchd: solo macOS sabe de quién son.
            proceso(4, 2.5, "/System/Library/Frameworks/WebKit.framework/XPCServices/Paginas", de: "\(safari)/Contents/MacOS/Safari"),
            proceso(5, 9, "/usr/libexec/demonio"),
            proceso(6, 1, "/opt/servidor/bin/servidor"),
            proceso(7, 0.4, "/Applications/Notas.app/Contents/MacOS/Notas"),
            // Una app de macOS que nadie abre ni puede cerrar.
            proceso(8, 5, "/System/Library/CoreServices/WallpaperAgent.app/Contents/MacOS/WallpaperAgent"),
        ], nombreDeApp: { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent })
        #expect(mayores.map(\.nombre) == ["Safari", "Navegador", "Programas en segundo plano"])
        #expect(mayores.map { ($0.gib * 10).rounded() / 10 } == [2.7, 2, 1])
    }

    @Test("Ningún nombre técnico, y cada nombre una sola vez con toda su memoria")
    func sinNombresTecnicos() {
        let homebrew = "/opt/homebrew/Cellar/python@3.12/3.12.16/Frameworks/Python.framework/Versions/3.12/Resources/Python.app/Contents/MacOS/Python"
        let mayores = RepartoProgramasMemoria.mayores([
            proceso(1, 3, "/Applications/Navegador.app/Contents/MacOS/Navegador"),
            // La versión que se estaba usando al actualizarse, en otra carpeta.
            proceso(2, 1, "/private/var/folders/x/Navegador.app/Contents/MacOS/Navegador"),
            proceso(3, 1, "/opt/entorno/bin/python3.13"), proceso(4, 1, homebrew), proceso(5, 1, homebrew, de: homebrew),
            proceso(6, 0.5, "/usr/local/bin/node"), proceso(7, 0.5, "/opt/claude.exe"),
            proceso(8, 0.5, "/Library/Application Support/Empresa/agente auxiliar"),
            proceso(9, 0.5, "/Library/Application Support/Empresa/empresa_agent.app/Contents/MacOS/empresa_agent"),
            proceso(10, 0.5, "/Library/PrivilegedHelperTools/com.empresa.auxiliar"),
        ], nombreDeApp: { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent })
        #expect(mayores.map(\.nombre) == ["Programas en segundo plano", "Navegador"])
        #expect(mayores.map(\.gib) == [5.5, 4])
        #expect(mayores.last?.ruta == "/Applications/Navegador.app", "el icono es el de la que más gasta")
    }

    @Test("Un motor de modelos sale con su nombre, también si corre dentro de Python", arguments: [
        ("/opt/motores/llama-server", [], "llama.cpp"), ("/opt/motores/splash/1.9.1/engine/splash", [], "Splash"),
        ("/opt/entorno/bin/python3.13", ["python3.13", "-m", "mlx_lm.server"], "MLX-LM"),
        ("/opt/entorno/bin/python3.13", ["python3.13", "/opt/motores/mflux/servidor.py"], "MFLUX"),
        ("/opt/entorno/bin/python3.13", ["python3.13", "tarea.py"], nil),
    ] as [(String, [String], String?)])
    func motores(ejecutable: String, argumentos: [String], nombre: String?) {
        let proceso = ProcesoMemoriaBarra(pid: 1, bytes: 1 << 30, ejecutable: ejecutable, responsable: nil, argumentos: argumentos)
        #expect(RepartoProgramasMemoria.motor(proceso) == nombre)
    }

    @Test("Una aplicación de modelos que ya tiene su fila no sale otra vez entre los demás programas")
    func ajenoUnaSolaVez() {
        var cuenta = CuentaMemoriaBarra(procesos: ProcesosFake(
            huellas: [60: 6.5, 61: 0.4, 62: 0.2],
            aplicaciones: [ProcesoExternoBarra(pid: 60, aplicacion: .lmStudio, llevaModelo: true),
                           ProcesoExternoBarra(pid: 61, aplicacion: .ollama, llevaModelo: false),
                           ProcesoExternoBarra(pid: 62, aplicacion: .lmStudio, llevaModelo: false)]))
        let filas = cuenta.externos()
        #expect(filas.map(\.nombre) == ["LM Studio"])
        #expect(cuenta.pidsContados == [60, 62], "Ollama no tiene fila: ese sí puede salir debajo")
    }

    @Test("Solo se leen con el panel abierto, y sin los procesos de los modelos")
    func soloConElPanelAbierto() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let lecturas = Mutex<[Set<Int32>]>([])
        let procesos = ProcesosFake(huellas: [4242: 35.6], pids: [8811: 4242], vivos: [4242], arboles: [4242: [4242, 4250]])
        let red = RedFake(escuchando: [8811], saludPorPuerto: [8811: SaludBarra(modelo: "inkling-2-mini", enVuelo: false)])
        let vm = BarraVM(lector: LectorBarra(rutas: prueba.rutas, procesos: procesos, red: red),
                         ejecutor: EjecutorBarra(binario: prueba.rutas.control, entorno: [:]), sistema: SistemaBarraFalso(),
                         preferencias: PreferenciasEnMemoriaBarra(), wiredDirecto: { nil },
                         leerProgramas: { contados in lecturas.withLock { $0.append(contados) }; return programasDePrueba })
        await vm.refrescar()
        await vm.refrescar()
        #expect(lecturas.withLock { $0 }.isEmpty && vm.programas == nil, "con el panel cerrado no se recorre ningún proceso")
        vm.alAbrirPanel()
        for _ in 0..<200 where vm.programas == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(vm.programas == programasDePrueba)
        #expect(lecturas.withLock { $0 } == [[4242, 4250]], "el motor y sus hijos ya se cuentan arriba")
        vm.alCerrarPanel()
        await vm.refrescar()
        #expect(lecturas.withLock { $0 }.count == 1)
    }

    @Test("La lectura de este Mac es creíble")
    func lecturaReal() throws {
        let mac = ProcesosSistemaBarra(entorno: [:])
        let usada = try #require(mac.memoriaUsadaGib)
        #expect(usada > 1 && usada <= mac.ramTotalGib)
        let programas = mac.programas(sin: [])
        #expect(programas.count <= ProgramaMemoriaBarra.cuantos)
        #expect(programas.allSatisfy { !$0.nombre.isEmpty && !$0.nombre.hasSuffix(".app") && $0.gib > 0 })
        #expect(Set(programas.map(\.nombre)).count == programas.count && !programas.contains { RepartoProgramasMemoria.esTecnico($0.nombre) })
        #expect(programas.map(\.gib) == programas.map(\.gib).sorted(by: >))
    }
}

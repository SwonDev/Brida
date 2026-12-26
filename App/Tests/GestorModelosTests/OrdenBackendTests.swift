//
//  OrdenBackendTests.swift — allowlist cerrada y seguimiento de trabajos por id
//

import Foundation
import GestorModelosCore
import Testing

@Suite("OrdenBackend — allowlist cerrada", .estadoDePruebaPropio)
struct OrdenBackendTests {
    @Test("Las órdenes de la tabla se reconocen y regeneran sus argumentos")
    func formasExactas() {
        let formas: [[String]] = [
            ["estado-app", "--json"], ["base", "estado", "--json"],
            ["base", "estado-version", "python-app", "3.12.16", "--json"],
            ["medidas", "--json"], ["benchmark-multimedia", "--json"],
            ["catalogo-recomendados", "--json"], ["gguf-locales", "--json"],
            ["benchmark-multimedia", "ejecutar", "--json-stdin"],
            ["cuentas"], ["motores", "--json"],
            ["explorar", "--json-stdin"], ["asistir", "--json-stdin"],
            ["planificar", #"{"version_contrato":1}"#, "--json"],
            ["cuenta", "vincular", "--json-stdin"],
            ["cuenta", "desvincular", "hf", "--json"],
            ["cuenta", "comprobar", "civitai", "--json"],
            ["modelo", "cargar", "id-1", "--json"],
            ["modelo", "liberar", "id-1", "--json"],
            ["plan", "ejecutar", "p-1", "--json"],
            ["ejecutar-plan", "p-1", "--json"],
            ["trabajo", "estado", "j-1", "--json"],
            ["trabajo", "cancelar", "j-1", "--json"],
            ["trabajo", "iniciar", "--json-stdin"],
            ["vlm-servicio", "estado", "--json"],
            ["vlm-servicio", "iniciar", "--json-stdin"],
            ["vlm-servicio", "parar", "--json"],
            ["motor-instalar", "m-1", "--json"],
            ["motor-instalar", "confirmar", "--json-stdin"],
            ["motor-instalar", "estado", "j-1", "--json"],
            ["mantenimiento", "iniciar", "--json-stdin"],
            ["generaciones", "restaurar", "--json-stdin"],
            ["ajuste", "contexto", "id-1", "8192", "--json"],
            ["ajuste", "imponer", "id-1", "on", "--json"],
            ["ajuste", "activar", "org/repo", "--json"],
            ["describir-imagen", "ruta", "--json"],
        ]
        for argv in formas {
            let orden = OrdenBackend(argv: argv)
            #expect(orden != nil, "Forma no reconocida: \(argv)")
            #expect(orden?.argumentos == argv, "Argumentos divergentes: \(argv)")
        }
    }

    @Test("El arranque del VLM usa JSON por stdin y nunca argv libre")
    func entradaVLMProtegida() throws {
        let orden = try #require(OrdenBackend(argv: ["vlm-servicio", "iniciar", "--json-stdin"]))
        #expect(orden.usaStdinJSON)
        #expect(orden.limiteStdin == 8 * 1024)
        #expect(orden.argumentos == ["vlm-servicio", "iniciar", "--json-stdin"])
        #expect(OrdenBackend(argv: ["vlm-servicio", "iniciar", "modelo-ajeno", "--json"]) == nil)
    }

    @Test("Restaurar generaciones es una orden cerrada con JSON por stdin")
    func restaurarGeneracionesProtegido() throws {
        let argv = ["generaciones", "restaurar", "--json-stdin"]
        let orden = try #require(OrdenBackend(argv: argv))
        #expect(orden == .generacionesRestaurar)
        #expect(orden.argumentos == argv)
        #expect(orden.usaStdinJSON)
        #expect(orden.limiteStdin == 64 * 1024)
        #expect(OrdenBackend(argv: ["generaciones", "restaurar", "--json"]) == nil)
    }

    @Test("Fuera de la allowlist y denylist se rechaza")
    func rechazos() {
        let rechazadas = [
            ["sincronizar"], ["modelos-sincronizar"], ["reparar"], ["ignorar"],
            ["descargar-modelo"], ["actualizar-motores"], ["verificar"],
            ["probar-pendientes"], ["recomendaciones", "--refrescar"],
            ["benchmark-multimedia", "--json", "--modalidad", "imagen"],
            ["ssh", "host", "cmd"], ["/bin/sh", "-c", "id"], ["osascript", "-e", "x"],
            ["cuenta", "vincular"], ["cuenta", "desvincular", "otro", "--json"],
            ["modelo", "ejecutar", "x", "--json"], ["trabajo", "estado", "j-1"],
        ]
        for argv in rechazadas { #expect(OrdenBackend(argv: argv) == nil) }
        #expect(OrdenBackend.esDenegada(["sincronizar"]))
        #expect(OrdenBackend.esDenegada(["/bin/sh", "-c", "id"]))
    }

    @Test("El runner rechaza órdenes dinámicas fuera de la lista sin ejecutarlas")
    func runnerRechaza() async throws {
        let doble = try DobleBackend()
        defer { doble.limpiar() }
        let runner = BackendProcessRunner(configuracion: doble.configuracion)
        await #expect(throws: RunnerError.ordenDenegada) {
            try await runner.ejecutar(argv: ["sincronizar"])
        }
        await #expect(throws: RunnerError.ordenDesconocida) {
            try await runner.ejecutar(argv: ["modelo", "fabricar", "x", "--json"])
        }
        #expect(FileManager.default.fileExists(atPath: doble.marcador + ".iniciado") == false)
    }

    @Test("Una orden denegada nunca devuelve el token en el error")
    func secretoNoFiltradoEnError() async throws {
        let doble = try DobleBackend()
        defer { doble.limpiar() }
        let runner = BackendProcessRunner(configuracion: doble.configuracion)
        let centinela = "tok-sentinel-no-debe-aparecer"
        do {
            _ = try await runner.ejecutar(argv: ["cuenta", "vincular", centinela])
            Issue.record("La orden con diálogo debió rechazarse")
        } catch {
            #expect(String(describing: error).contains(centinela) == false)
            #expect(String(reflecting: error).contains(centinela) == false)
        }
    }

    @Test("Formas de sistema y rechazo de alias inexistentes en el CLI")
    func formasSistemaYAlias() {
        let aceptadas: [[String]] = [
            ["sistema", "motores", "--json"], ["sistema", "harnesses", "--json"],
            ["sistema", "actividad", "--json"], ["sistema", "cuentas"],
        ]
        for argv in aceptadas {
            #expect(OrdenBackend(argv: argv)?.argumentos == argv, "Forma sistema rechazada: \(argv)")
        }
        for argv in [
            ["motor", "instalar", "sd-cpp", "--json"], ["sistema", "motores"],
            ["mantenimiento", "estado", "j-1", "--json"],
            ["mantenimiento", "cancelar", "j-1", "--json"],
            ["sistema", "cuenta", "vincular", "--json-stdin"],
        ] {
            #expect(OrdenBackend(argv: argv) == nil, "Alias inexistente aceptado: \(argv)")
        }
    }

    @Test("Seguimiento `modelo`, `descargas`, `plan ejecutar`, `motor instalar` y `trabajo` por id, consultado solo bajo demanda")
    func seguimientoPorId() async throws {
        let doble = try DobleBackend(jobId: "desc-91")
        defer { doble.limpiar() }
        let runner = BackendProcessRunner(configuracion: doble.configuracion)
        let iniciada = try await runner.ejecutar(.modeloDescargar("modelo-1"))
        #expect(iniciada.jobId == "desc-91")
        let registrados = await runner.trabajosRegistrados()
        #expect(registrados.count == 1)
        #expect(registrados.first?.familia == "B4/B5")
        let consultado = try #require(await runner.consultarTrabajo(jobId: "desc-91"))
        #expect(consultado.jobId == "desc-91")
        #expect(consultado.ultimaConsulta.timeIntervalSinceNow > -60)
        #expect(consultado.terminal == false)
    }

    @Test("Una consulta genérica no reclasifica un trabajo `motor instalar` ni `trabajo`")
    func consultaNoReclasificaFamilia() async throws {
        let doble = try DobleBackend(jobId: "inst-1")
        defer { doble.limpiar() }
        let runner = BackendProcessRunner(configuracion: doble.configuracion)
        _ = try await runner.ejecutar(.motorInstalarPropuesta("sd-cpp"))
        #expect(await runner.trabajosRegistrados().first?.familia == "B9")

        // Misma instancia: la consulta `trabajo estado` (sin familia) no debe borrar
        // `motor instalar`.
        let consultado = try #require(await runner.consultarTrabajo(jobId: "inst-1"))
        #expect(consultado.familia == "B9")
        #expect(await runner.trabajosRegistrados().first?.familia == "B9")
    }
}

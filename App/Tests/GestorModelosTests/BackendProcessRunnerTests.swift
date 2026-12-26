//
//  BackendProcessRunnerTests.swift — evidencia de argv, entorno, stdin, plazo,
//  cancelación, tope de salida, contrato y ausencia de shell (Swift Testing)
//

import Foundation
import GestorModelosCore
import Testing

@Suite("BackendProcessRunner — ejecución segura", .estadoDePruebaPropio)
struct BackendProcessRunnerTests {
    @Test("Cada orden transmite el idioma activo de la App", .estadoDePruebaPropio)
    func idiomaActivoPorOrden() async throws {
        let doble = try DobleBackend()
        defer { doble.limpiar() }

        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: "es"), activar: true)
        defer { idioma.seleccion = .sistema }
        var configuracion = doble.configuracion
        configuracion.binarioConversion = doble.binario
        configuracion.entornoBase["LANG"] = "en_US.UTF-8"
        configuracion.entornoBase["LC_ALL"] = "en_US.UTF-8"
        configuracion.entornoBase["BRIDA_IDIOMA_ORDEN"] = "en"
        let runner = BackendProcessRunner(configuracion: configuracion)

        for (seleccion, orden, esperado) in [
            (SeleccionIdiomaApp.espanol, OrdenBackend.estadoApp, "es"),
            (SeleccionIdiomaApp.ingles, OrdenBackend.conversionFormatos, "en"),
            (SeleccionIdiomaApp.chinoSimplificado, OrdenBackend.estadoApp, "zh-Hans"),
        ] {
            idioma.seleccion = seleccion
            let respuesta = try await runner.ejecutar(orden)
            let salida = try JSONDecoder().decode(SalidaDoble.self, from: respuesta.datos)
            #expect(salida.diagnostico.entorno["BRIDA_IDIOMA_ORDEN"] == esperado)
            #expect(salida.diagnostico.argv == orden.argumentos)
        }
    }

    @Test("Argumentos como array, ruta absoluta y sin shell")
    func argumentosSinShell() async throws {
        let doble = try DobleBackend()
        defer { doble.limpiar() }
        let runner = BackendProcessRunner(configuracion: doble.configuracion)
        let respuesta = try await runner.ejecutar(.estadoApp)
        let salida = try JSONDecoder().decode(SalidaDoble.self, from: respuesta.datos)
        #expect(salida.diagnostico.argv == ["estado-app", "--json"])
        #expect(salida.diagnostico.argv0 == doble.binario.path)
        #expect(salida.diagnostico.argv.contains { $0 == "-c" || $0.contains("/bin/sh") } == false)
        #expect(respuesta.contrato?.versionContrato.valor == 1)
        #expect(respuesta.contrato?.error == .ninguno)
    }

    @Test("Entorno mínimo explícito: HOME y /usr/sbin presentes, secreto fuera")
    func entornoAcotado() async throws {
        let doble = try DobleBackend()
        defer { doble.limpiar() }
        let runner = BackendProcessRunner(configuracion: doble.configuracion)
        let respuesta = try await runner.ejecutar(.motores)
        let salida = try JSONDecoder().decode(SalidaDoble.self, from: respuesta.datos)
        let entorno = salida.diagnostico.entorno
        // El HOME que viaja es el aislado de la propia prueba, nunca una ruta fija de la cuenta.
        #expect(entorno["HOME"] == doble.casaAislada.path)
        #expect(entorno["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin")
        #expect(entorno["PATH"] == EntornoProceso.rutaFija)
        #expect(entorno["PATH"]?.contains("/usr/sbin") == true)
        #expect(entorno["PATH"]?.contains("/opt/homebrew/bin") == false)
        #expect(entorno["SECRETO_TOKEN"] == nil)
        #expect(Set(entorno.keys).isSubset(of: Set(EntornoProceso.clavesPermitidas)))
    }

    @Test("El idioma heredado nunca se reenvía si la orden no fija idioma")
    func idiomaHeredadoSeDescartaSinOrden() {
        let entorno = EntornoProceso.construir(
            desde: ["BRIDA_IDIOMA_ORDEN": "en", "LC_ALL": "es_ES.UTF-8"],
            idiomaOrden: nil
        )
        #expect(entorno["BRIDA_IDIOMA_ORDEN"] == nil)
    }

    @Test("El token viaja por stdin JSON y jamás se refleja en argv, entorno ni salida")
    func secretoSoloPorStdin() async throws {
        let doble = try DobleBackend()
        defer { doble.limpiar() }
        let runner = BackendProcessRunner(configuracion: doble.configuracion)
        let json = #"{"version_contrato":1,"proveedor":"hf","token":"tok-super-secreto"}"#
        let respuesta = try await runner.ejecutar(.cuentaVincular, jsonStdin: Data(json.utf8))
        let salida = try JSONDecoder().decode(SalidaDoble.self, from: respuesta.datos)
        #expect(salida.diagnostico.argv == ["cuenta", "vincular", "--json-stdin"])
        // El doble solo informa del tamaño recibido: prueba que la Pipe entregó datos.
        #expect(salida.diagnostico.stdinBytes == json.utf8.count)
        #expect(respuesta.datos.contains(Data("tok-super-secreto".utf8)) == false)
        #expect(respuesta.errorEstandar.contains(Data("tok-super-secreto".utf8)) == false)
        #expect(salida.diagnostico.argv.joined(separator: " ").contains("tok-super-secreto") == false)
        #expect(salida.diagnostico.entorno.values.contains { $0.contains("tok-super-secreto") } == false)
    }

    @Test("Ningún flujo con el secreto toca disco: raíz vacía antes y después")
    func secretoNoPersiste() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("gm-raiz-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: raiz.path).isEmpty)
        let doble = try DobleBackend(raizTrabajo: raiz)
        defer { doble.limpiar() }
        let runner = BackendProcessRunner(configuracion: doble.configuracion)
        let json = #"{"version_contrato":1,"proveedor":"hf","token":"tok-persistencia"}"#
        let datos = Data(json.utf8)
        let respuesta = try await runner.ejecutar(.cuentaVincular, jsonStdin: datos)
        #expect(respuesta.datos.contains(datos) == false)
        #expect(respuesta.errorEstandar.contains(datos) == false)
        let restos = try FileManager.default.contentsOfDirectory(atPath: raiz.path)
        #expect(restos.isEmpty, "Quedaron ficheros con el secreto: \(restos)")
    }

    @Test("La mejora de prompts conserva su plazo, gracia y eventos tipados de progreso")
    func mejoraPromptPlazoYProgreso() async throws {
        #expect(OrdenBackend.mejoraPrompt.tiempoMaximo == .seconds(900))
        #expect(OrdenBackend.mejoraPrompt.graciaTerminacion == .seconds(12))
        let doble = try DobleBackend(modo: "progreso")
        defer { doble.limpiar() }
        let runner = BackendProcessRunner(configuracion: doble.configuracion)
        let eventos = CapturaProgreso()
        let entrada = Data(#"{"version_contrato":1,"operacion":"modelo_estado"}"#.utf8)
        let respuesta = try await runner.ejecutar(.mejoraPrompt, jsonStdin: entrada) { evento in
            eventos.agregar(evento)
        }
        #expect(respuesta.codigoSalida == 0)
        #expect(eventos.valores == [ProgresoBackend(fase: "descargando", bytes: 128, total: 512)])
    }

    @Test("cancelar la mejora de prompts termina el proceso backend")
    func cancelarMejoraPrompt() async throws {
        let doble = try DobleBackend(modo: "timeout", retardo: 300, limiteTiempo: .seconds(900), relojManual: true)
        defer { doble.limpiar() }
        let runner = BackendProcessRunner(configuracion: doble.configuracion)
        let entrada = Data(#"{"version_contrato":1,"operacion":"preparar_modelo"}"#.utf8)
        // El target de pruebas aísla en MainActor por defecto. Desacoplar
        // permite que el backend escriba su marcador aunque haya carga paralela.
        let tarea = Task.detached { try await runner.ejecutar(.mejoraPrompt, jsonStdin: entrada) }
        #expect(await doble.esperarInicio())
        tarea.cancel()
        await #expect(throws: RunnerError.cancelado) { try await tarea.value }
        #expect(FileManager.default.fileExists(atPath: doble.marcador + ".terminado"))
    }

    @Test("Stdin rechazado en órdenes que no lo declaran y JSON inválido")
    func stdinSoloJSON() async throws {
        let doble = try DobleBackend()
        defer { doble.limpiar() }
        let runner = BackendProcessRunner(configuracion: doble.configuracion)
        let datos = Data(#"{"version_contrato":1}"#.utf8)
        await #expect(throws: RunnerError.stdinNoPermitido) {
            try await runner.ejecutar(.estadoApp, jsonStdin: datos)
        }
        await #expect(throws: RunnerError.stdinNoEsJSON) {
            try await runner.ejecutar(.cuentaVincular, jsonStdin: Data("no-json".utf8))
        }
        await #expect(throws: RunnerError.stdinExcesivo) {
            try await runner.ejecutar(.cuentaVincular, jsonStdin: Data(repeating: 0x78, count: 5000))
        }
    }

    @Test("Plazo excedido: tiempoAgotado y proceso rematado")
    func tiempoAgotado() async throws {
        // Reloj inyectado: el plazo se dispara solo tras confirmar que el hijo arrancó.
        let doble = try DobleBackend(
            modo: "timeout", retardo: 300, limiteTiempo: .seconds(30), relojManual: true
        )
        defer { doble.limpiar() }
        let runner = BackendProcessRunner(configuracion: doble.configuracion)
        // `Task.detached`: el target de pruebas aísla en MainActor por defecto
        // (Package.swift). Con `Task {}` el arranque del doble hereda el
        // MainActor y, con la suite cargada, puede no llegar antes del techo de
        // `esperarInicio`; desacoplado no compite con el actor principal.
        let tarea = Task.detached { try await runner.ejecutar(.estadoApp) }
        #expect(await doble.esperarInicio())
        await doble.reloj.disparar()
        await #expect(throws: RunnerError.tiempoAgotado) { try await tarea.value }
        #expect(doble.procesoVivo() == false)
    }

    @Test("Cancelación cooperativa: SIGTERM y salida limpia")
    func cancelacion() async throws {
        // Reloj inyectado: el plazo nunca se dispara solo, así que la cancelación no compite con
        // un deadline real (con un plazo de 30 s, la carga del equipo lo hacía vencer antes de cancelar).
        let doble = try DobleBackend(modo: "timeout", retardo: 300, limiteTiempo: .seconds(30), relojManual: true)
        defer { doble.limpiar() }
        let runner = BackendProcessRunner(configuracion: doble.configuracion)
        // `Task.detached`: el target de pruebas aísla en MainActor por defecto
        // (Package.swift). Con `Task {}` el arranque del doble hereda el
        // MainActor y, con la suite cargada, puede no llegar antes del techo de
        // `esperarInicio`; desacoplado no compite con el actor principal.
        let tarea = Task.detached { try await runner.ejecutar(.estadoApp) }
        #expect(await doble.esperarInicio())
        #expect(doble.fueLanzado())
        tarea.cancel()
        await #expect(throws: RunnerError.cancelado) { try await tarea.value }
        #expect(FileManager.default.fileExists(atPath: doble.marcador + ".terminado"))
    }

    @Test("Salida por encima del tope se rechaza")
    func salidaExcesiva() async throws {
        let doble = try DobleBackend(modo: "salida_excesiva", bytes: 100_000, limiteBytes: 1024)
        defer { doble.limpiar() }
        let runner = BackendProcessRunner(configuracion: doble.configuracion)
        await #expect(throws: RunnerError.salidaExcesiva) { try await runner.ejecutar(.estadoApp) }
    }

    @Test("Contrato inválido: versión distinta, error ausente y JSON roto")
    func contratoInvalido() async throws {
        for modo in ["version_incorrecta", "sin_error", "json_invalido"] {
            let doble = try DobleBackend(modo: modo)
            defer { doble.limpiar() }
            let runner = BackendProcessRunner(configuracion: doble.configuracion)
            await #expect(throws: RunnerError.contratoInvalido) { try await runner.ejecutar(.estadoApp) }
        }
    }
}

private final class CapturaProgreso: @unchecked Sendable {
    nonisolated(unsafe) private let lock = NSLock()
    nonisolated(unsafe) private var eventos: [ProgresoBackend] = []
    nonisolated var valores: [ProgresoBackend] {
        lock.lock()
        defer { lock.unlock() }
        return eventos
    }
    nonisolated func agregar(_ evento: ProgresoBackend) {
        lock.lock()
        eventos.append(evento)
        lock.unlock()
    }
}

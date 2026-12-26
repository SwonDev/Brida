//
//  RestoTests.swift — regresiones
//
//  Pruebas puras o con doble de backend: no lanzan `top`, micrófono ni red.
//

import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import GestorModelos

// MARK: - Fase terminal del Autopiloto

@Suite("El trabajo sale de enCurso", .estadoDePruebaPropio)
struct CorreccionesExploradorTests {
    /// Sobre mínimo de `estadoTrabajo`. `error` y `version_contrato` son obligatorios.
    nonisolated private func sobre(_ estado: String, jobId: String = "j1") -> Result<RespuestaRunner, RunnerError> {
        let json = """
        {"version_contrato":1,"job_id":"\(jobId)","tipo":"verificar_modelo","estado":"\(estado)",\
        "progreso":null,"red":null,"lee_llavero":null,"propagacion":null,"cancelable":true,"error":null}
        """
        return .success(RespuestaRunner(
            orden: .trabajoEstado(jobId), codigoSalida: 0, datos: Data(json.utf8)
        ))
    }

    @Test @MainActor
    func completadoPoneFaseListo() async throws {
        let ejecutor = EjecutorDoble { orden in
            guard case .trabajoEstado = orden else { return nil }
            return self.sobre("completado")
        }
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor))
        almacen.asistente.jobAutopiloto = "j1"
        almacen.asistente.faseAutopiloto = .enCurso
        await almacen.consultarProgresoAutopiloto()
        #expect(almacen.asistente.faseAutopiloto == .listo)
        #expect(almacen.asistente.mensajeAutopiloto != nil)
    }

    @Test @MainActor
    func fallidoPoneFaseError() async throws {
        let ejecutor = EjecutorDoble { orden in
            guard case .trabajoEstado = orden else { return nil }
            return self.sobre("fallido")
        }
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor))
        almacen.asistente.jobAutopiloto = "j1"
        almacen.asistente.faseAutopiloto = .enCurso
        await almacen.consultarProgresoAutopiloto()
        guard case .error = almacen.asistente.faseAutopiloto else {
            Issue.record("El fallo terminal no pasó a .error")
            return
        }
    }

    @Test("Con un plan aplicándose, otro clic ni prepara otro encima ni dice que la confirmación no vale") @MainActor
    func otroClicNoTapaElPlanEnMarcha() async {
        for fase in [EstadoAsistente.FaseAutopiloto.preparando, .aplicando, .enCurso] {
            let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in
                Issue.record("se ha pedido algo al servicio")
                return nil
            }))
            almacen.asistente.faseAutopiloto = fase
            await almacen.repararAutopiloto(ObjetivoAutopiloto(tipo: "motor", id: "mtplx"), causaId: "rollback")
            await almacen.aplicarPlanAutopiloto(confirmacion: nil)
            #expect(almacen.asistente.faseAutopiloto == fase && almacen.asistente.mensajeAutopiloto == nil)
        }
    }

    @Test @MainActor
    func ejecutandoConservaEnCurso() async throws {
        let ejecutor = EjecutorDoble { orden in
            guard case .trabajoEstado = orden else { return nil }
            return self.sobre("ejecutando")
        }
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor))
        almacen.asistente.jobAutopiloto = "j1"
        almacen.asistente.faseAutopiloto = .enCurso
        await almacen.consultarProgresoAutopiloto()
        #expect(almacen.asistente.faseAutopiloto == .enCurso)
    }

    @Test
    func estadosTerminales() {
        #expect(AlmacenApp.estadoTerminal(.completado))
        #expect(AlmacenApp.estadoTerminal(.fallido))
        #expect(AlmacenApp.estadoTerminal(.cancelado))
        #expect(AlmacenApp.estadoTerminal(.error))
        #expect(!AlmacenApp.estadoTerminal(.ejecutando))
        #expect(!AlmacenApp.estadoTerminal(.cancelando))
        #expect(!AlmacenApp.estadoTerminal(.aceptado))
    }

    @Test @MainActor
    func descartarCancelaTrabajoVivo() async throws {
        let cancelados = Mutex<Int>(0)
        let ejecutor = EjecutorDoble { orden in
            guard case .trabajoCancelar = orden else { return nil }
            cancelados.withLock { $0 += 1 }
            let json = """
            {"version_contrato":1,"job_id":"j1","tipo":"verificar_modelo","estado":"cancelado",\
            "progreso":null,"red":null,"lee_llavero":null,"propagacion":null,"cancelable":true,"error":null}
            """
            return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8)))
        }
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor))
        almacen.asistente.jobAutopiloto = "j1"
        almacen.asistente.faseAutopiloto = .enCurso
        await almacen.descartarPlanAutopiloto()
        #expect(cancelados.withLock { $0 } == 1)
        #expect(almacen.asistente.jobAutopiloto == nil)
        #expect(almacen.asistente.faseAutopiloto == .inactivo)
    }

    @Test @MainActor
    func descartarNoCancelaTrabajoTerminal() async throws {
        let cancelados = Mutex<Int>(0)
        let ejecutor = EjecutorDoble { orden in
            guard case .trabajoCancelar = orden else { return nil }
            cancelados.withLock { $0 += 1 }
            return nil
        }
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor))
        almacen.asistente.jobAutopiloto = "j1"
        let json = """
        {"version_contrato":1,"job_id":"j1","tipo":"verificar_modelo","estado":"completado",\
        "progreso":null,"red":null,"lee_llavero":null,"propagacion":null,"cancelable":true,"error":null}
        """
        almacen.asistente.progresoAutopiloto = try JSONDecoder().decode(
            RespuestaTrabajo.self, from: Data(json.utf8)
        )
        await almacen.descartarPlanAutopiloto()
        #expect(cancelados.withLock { $0 } == 0)
    }
}

// MARK: - WAV de Haru

@Suite("WAV de Haru dentro de Application Support", .estadoDePruebaPropio)
struct CorreccionesGaleriaTests {
    @Test
    func directorioEsLaRaizDeLaInstancia() throws {
        // La salida va bajo la raíz de datos de la instancia. En un proceso de pruebas esa raíz
        // es un temporal propio: nunca debe caer en el Application Support del usuario.
        let dir = try #require(ReproductorSalidaVoz.directorioSalida())
        let raiz = AlmacenBrida.base()
        let soporte = try #require(
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        )
        #expect(dir.path.hasPrefix(raiz.path + "/"))
        #expect(dir.lastPathComponent == "voz-tiempo-real")
        #expect(!dir.path.hasPrefix(soporte.appendingPathComponent("Brida").path))
    }
}

// MARK: - Ruta de evidencia

@Suite("Evidencia validada", .estadoDePruebaPropio)
struct RutaDeEvidenciaTests {
    @Test
    func rutaArbitrariaSeRechaza() {
        #expect(ModoMedicion.evidenciaValida("/tmp/evidencia.json") == nil)
        #expect(ModoMedicion.evidenciaValida("evidencia.json") == nil)
        #expect(ModoMedicion.evidenciaValida("/volumen-simulado/AI/evidencia-p3/../escape.json") == nil)
    }

    @Test
    func rutaPermitidaSeAcepta() throws {
        // La base permitida es la carpeta de evidencia de la instancia (aislada en pruebas).
        let base = AlmacenBrida.base().appendingPathComponent("evidencia", isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath().path
        let url = try #require(ModoMedicion.evidenciaValida(base + "/medicion.json"))
        #expect(url.path == base + "/medicion.json")
    }

    @Test
    func escrituraEsAtomica() throws {
        // Escribe bajo la raíz de la instancia (temporal en pruebas), nunca en el almacén real.
        let dir = AlmacenBrida.base().appendingPathComponent("evidencia", isDirectory: true)
        let url = dir.appendingPathComponent("c33-atomica.json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let datos = try JSONEncoder().encode(EvidenciaCPU(
            unidad: "P3", modo: "reposo", pid: 1, fecha: "hoy", muestras: 2,
            resumen: nil, incrementalReposo: nil, cumpleReposo: nil, cumpleActivo: nil, nota: "prueba"
        ))
        try datos.write(to: url, options: .atomic)
        let leido = try Data(contentsOf: url)
        #expect(leido == datos)
    }
}

// MARK: - Panel de privacidad

@Suite("Datos de la app sin ~/Library/Preferences", .estadoDePruebaPropio)
struct DatosSinPreferenciasTests {
    @Test
    func mideSoloContenedorPermitido() throws {
        // Escribe en la raíz de la instancia (temporal en pruebas), nunca en el almacén real.
        let dir = AlmacenBrida.base()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fichero = dir.appendingPathComponent("c33-privacidad.bin")
        try Data(repeating: 1, count: 128).write(to: fichero, options: .atomic)
        defer { try? FileManager.default.removeItem(at: fichero) }
        #expect(PrivacidadAjustesVista.Datos.bytesDatosApp() >= 128)
    }
}

// MARK: - TMPDIR del hijo

@Suite("TMPDIR en DiscoTrabajo con fallback", .estadoDePruebaPropio)
struct CorreccionesAjustesTests {
    @Test
    func usaAlmacenamientoCuandoEstaMontado() {
        let valor = EntornoProceso.temporalPorDefecto(volumen: "/Volumes/Simulado", existe: { _ in true })
        #expect(valor == "/Volumes/Simulado/AI/.tmp")
    }

    @Test
    func fallbackDocumentado() {
        // Sin volumen o sin la carpeta .tmp, el hijo no recibe un temporal con el que escribir en el disco interno.
        #expect(EntornoProceso.temporalPorDefecto(volumen: "/Volumes/Simulado", existe: { _ in false }) == "/dev/null")
        #expect(EntornoProceso.temporalPorDefecto(volumen: nil, existe: { _ in true }) == "/dev/null")
    }
}

// MARK: - Int64 → Int sin trampa

@Suite("Formateo de bytes Int64", .estadoDePruebaPropio)
struct CorreccionesBarraTests {
    @Test
    func valorInt64ExtremoNoCaptura() {
        let texto = FormatoNumeros.bytes(Int64.max)
        #expect(texto.contains("TB"))
    }

    @Test
    func valorNegativoSeZanja() {
        #expect(FormatoNumeros.bytes(Int64.min) == "0 B")
    }
}

// MARK: - Bandera compartida

@Suite("Medición cancelable", .estadoDePruebaPropio)
struct CorreccionesCierreTests {
    @Test
    func banderaMarcaYEscape() {
        let bandera = Bandera()
        #expect(!bandera.valor)
        bandera.marcar()
        #expect(bandera.valor)
    }
}

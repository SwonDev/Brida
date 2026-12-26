//
//  SaludEntradaTests.swift — puente y guardado privado del diagnóstico exportable
//
//  Comportamiento de `BackendCliente` sobre el contrato saneado de
//  `diagnostico_exportable`. El puente se ejerce con `BackendProcessRunner` y un
//  binario falso que imita `modelos-control`: sobre de error con salida 1,
//  documento válido con salida 0 y salida que no cumple el contrato. El guardado
//  escribe los bytes exactos con 0600 fuera del hilo principal, conserva el
//  destino previo si falla, detecta la discrepancia, sobrescribe y no sigue un
//  enlace simbólico. Cancelar el panel no escribe.
//

import Darwin
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Puente y guardado del diagnóstico", .serialized, .estadoDePruebaPropio)
@MainActor
struct SaludEntradaTests {
    // Documento con la forma que emite `diagnostico_exportable`, ya saneado.
    private static let documentoJSON = """
    {"version_contrato":1,"tipo":"diagnostico_salud","error":null,
     "generado":"2026-12-07T20:00:05Z","aplicacion":{"sistema":"macOS 27.2","arquitectura":"arm64"},
     "resumen":{"estado":"critico","puntuacion":71,"cobertura":0.88,
                "capturado":"2026-12-07T20:00:00Z","proxima_comprobacion":"2026-12-07T20:15:00Z"},
     "pesos":{"motores":30,"almacenamiento":25,"espacio":20,"backend_vigilante":15,"modelos":10},
     "comprobaciones":[{"id":"espacio:1","categoria":"espacio","estado":"critico","peso":20,
                        "causa":{"codigo":"espacio_critico","resumen":"El espacio libre no cubre la próxima operación."},
                        "reparable":false,
                        "evidencias":[{"tipo":"espacio","valor":"Volumen local 1","libre_gib":4.4,"total_gib":1000.0}]}],
     "errores":[],"capacidades":{"motores_instalados":4},"truncado":false,"omitidos":[]}
    """

    // Sobre mínimo que emite el CLI cuando la orden falla: sin DTO, con `error`,
    // y salida 1 (convención de `modelos-control`).
    private static let sobreErrorJSON = """
    {"version_contrato":1,"estado":"error",
     "error":{"codigo":"instantanea_invalida","mensaje":"La instantánea de salud no es un objeto"}}
    """

    /// Ejecutor doble que registra la orden y el stdin, y devuelve bytes fijos.
    nonisolated private final class EjecutorSaludDoble: EjecutorBackend, @unchecked Sendable {
        let datos: Data
        private(set) var ordenes: [OrdenBackend] = []
        private(set) var entradas: [Data] = []

        init(datos: Data) { self.datos = datos }

        func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
            ordenes.append(orden)
            if let jsonStdin { entradas.append(jsonStdin) }
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
        }
    }

    private struct BinarioFalso {
        let raiz: URL
        let binario: URL
    }

    // MARK: - Utilidades

    private func exportacion(_ json: String = documentoJSON) throws -> ExportacionSalud {
        let datos = Data(json.utf8)
        let documento = try JSONDecoder().decode(DocumentoSaludExportable.self, from: datos)
        return ExportacionSalud(documento: documento, datos: datos)
    }

    private func carpetaTemporal() throws -> URL {
        let url = LimpiezaTemporalPruebas.base
            .appendingPathComponent("salud-b5-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func contenido(_ url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
    }

    private func permisos(_ url: URL) throws -> Int {
        var info = stat()
        guard stat(url.path, &info) == 0 else { throw CocoaError(.fileReadNoSuchFile) }
        return Int(info.st_mode & 0o777)
    }

    /// Instala un `modelos-control` falso que ignora el stdin y escribe `salida`
    /// (en hex, para no pelear con las comillas del shell) y sale con `codigo`.
    private func binarioFalso(salida: Data, codigo: Int32) throws -> BinarioFalso {
        let raiz = LimpiezaTemporalPruebas.base
            .appendingPathComponent("salud-b5-bin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        let binario = raiz.appendingPathComponent("modelos-control-falso")
        let hex = salida.map { String(format: "%02x", $0) }.joined()
        let guion = """
        #!/usr/bin/python3
        import sys
        sys.stdin.buffer.read()
        sys.stdout.buffer.write(bytes.fromhex("\(hex)"))
        sys.exit(\(codigo))
        """
        try guion.write(to: binario, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binario.path)
        return BinarioFalso(raiz: raiz, binario: binario)
    }

    private func cliente(_ falso: BinarioFalso) -> BackendCliente {
        let runner = BackendProcessRunner(
            configuracion: .init(
                binario: falso.binario,
                binarioConversion: falso.binario,
                entornoBase: ["PATH": "/usr/bin:/bin", "HOME": falso.raiz.path],
                limiteTiempo: .seconds(10),
                limiteBytesSalida: 512 * 1024
            ),
            modoSeguro: { false }
        )
        return BackendCliente(ejecutor: runner)
    }

    // MARK: - Orden y contrato

    @Test("Las tres órdenes son exactamente las de `salud` y no admiten otras formas")
    func ordenCerrada() {
        let ordenes: [(String, OrdenBackend)] = [
            ("estado", .saludEstado), ("comprobar", .saludComprobar), ("exportar", .saludExportar),
        ]
        for (nombre, orden) in ordenes {
            let forma = ["salud", nombre, "--json-stdin"]
            #expect(OrdenBackend(argv: forma) == orden)
            #expect(orden.argumentos == forma)
            #expect(orden.usaStdinJSON)
            #expect(orden.limiteStdin == 4 * 1024)
            #expect(OrdenBackend(argv: ["salud", nombre]) == nil)
            #expect(OrdenBackend(argv: ["salud", nombre, "--json"]) == nil)
            #expect(OrdenBackend(argv: ["salud", nombre, "extra", "--json-stdin"]) == nil)
        }
        #expect(OrdenBackend(argv: ["salud", "reparar", "--json-stdin"]) == nil)
    }

    @Test("El cliente envía solo version_contrato por stdin y devuelve los bytes saneados")
    func clientePidePorStdin() async throws {
        let doble = EjecutorSaludDoble(datos: Data(Self.documentoJSON.utf8))
        let exportacion = try await BackendCliente(ejecutor: doble).exportarSalud()
        #expect(doble.ordenes == [.saludExportar])
        let entrada = try #require(doble.entradas.first)
        let objeto = try #require(try JSONSerialization.jsonObject(with: entrada) as? [String: Any])
        #expect(objeto.count == 1)
        #expect(objeto["version_contrato"] as? Int == 1)
        #expect(exportacion.datos == Data(Self.documentoJSON.utf8))
        #expect(exportacion.documento.resumen.estado == "critico")
        #expect(exportacion.documento.comprobaciones.first?.causa?.codigo == "espacio_critico")
    }

    @Test("Con el runner real, un documento válido con salida 0 se acepta")
    func runnerConDocumentoValido() async throws {
        let falso = try binarioFalso(salida: Data(Self.documentoJSON.utf8), codigo: 0)
        defer { LimpiezaTemporalPruebas.vaciarOIndicar(falso.raiz, prefijo: "salud-b5-bin-") }
        let exportacion = try await cliente(falso).exportarSalud()
        #expect(exportacion.datos == Data(Self.documentoJSON.utf8))
        #expect(exportacion.documento.tipo == "diagnostico_salud")
        #expect(exportacion.documento.resumen.puntuacion == 71)
    }

    @Test("Con el runner real, un sobre de error con salida 1 se convierte en error tipado")
    func runnerConErrorTipado() async throws {
        let falso = try binarioFalso(salida: Data(Self.sobreErrorJSON.utf8), codigo: 1)
        defer { LimpiezaTemporalPruebas.vaciarOIndicar(falso.raiz, prefijo: "salud-b5-bin-") }
        await #expect(throws: ErrorBackend.fallo(
            codigo: "instantanea_invalida",
            mensaje: "La instantánea de salud no es un objeto"
        )) {
            _ = try await cliente(falso).exportarSalud()
        }
    }

    @Test("Con el runner real, una salida que no cumple el contrato se rechaza")
    func runnerConSalidaInvalida() async throws {
        let falso = try binarioFalso(salida: Data("esto no es JSON".utf8), codigo: 0)
        defer { LimpiezaTemporalPruebas.vaciarOIndicar(falso.raiz, prefijo: "salud-b5-bin-") }
        await #expect(throws: RunnerError.contratoInvalido) {
            _ = try await cliente(falso).exportarSalud()
        }
    }

    @Test("Una salida distinta de 0 y 1 se rechaza aunque el sobre sea válido")
    func runnerConCodigoAjeno() async throws {
        let falso = try binarioFalso(salida: Data(Self.documentoJSON.utf8), codigo: 2)
        defer { LimpiezaTemporalPruebas.vaciarOIndicar(falso.raiz, prefijo: "salud-b5-bin-") }
        await #expect(throws: ErrorBackend.self) {
            _ = try await cliente(falso).exportarSalud()
        }
    }

    @Test("Un documento de otro tipo o con versión ajena se rechaza como datos no válidos")
    func documentoAjeno() async throws {
        // Otro tipo: el DTO decodifica, pero no es una exportación de salud.
        await #expect(throws: ErrorBackend.datosNoValidos(
            "El diagnóstico recibido no es del Centro de salud."
        )) {
            _ = try await BackendCliente(
                ejecutor: EjecutorSaludDoble(datos: Data(
                    Self.documentoJSON.replacingOccurrences(of: "diagnostico_salud", with: "otra_cosa").utf8
                ))
            ).exportarSalud()
        }
        // Versión ajena: la decodificación estricta del contrato falla.
        await #expect(throws: ErrorBackend.datosNoValidos(
            "El diagnóstico recibido no cumple el contrato."
        )) {
            _ = try await BackendCliente(
                ejecutor: EjecutorSaludDoble(datos: Data(
                    Self.documentoJSON.replacingOccurrences(of: "\"version_contrato\":1",
                                                            with: "\"version_contrato\":2").utf8
                ))
            ).exportarSalud()
        }
    }

    // MARK: - Estado y comprobación (salida real de `salud`)

    private func entrada(_ doble: EjecutorSaludDoble) throws -> [String: Any] {
        let datos = try #require(doble.entradas.first)
        return try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
    }

    @Test("`salud estado` envía solo version_contrato y decodifica la salida real de `salud`")
    func estadoReal() async throws {
        let doble = EjecutorSaludDoble(datos: try Fixture.datos("salud_estado"))
        let instantanea = try await BackendCliente(ejecutor: doble).estadoSalud()
        #expect(doble.ordenes == [.saludEstado])
        #expect(try entrada(doble).count == 1)
        #expect(instantanea.estado == "critico")
        #expect(instantanea.puntuacion == 66)
        #expect(instantanea.cobertura == 0.8)
        #expect(instantanea.capturado == "2026-12-08T10:00:00Z")
        #expect(instantanea.adelantada == nil)
        #expect(instantanea.comprobaciones.count == 5)
        let causa = try #require(instantanea.comprobaciones.first?.causa)
        #expect(causa.codigo == "espacio_critico")
        #expect(causa.resumen == "El espacio libre no cubre la próxima operación.")
        #expect(instantanea.comprobaciones.map(\.categoria).contains("backend"))
    }

    @Test("Sin revisión previa `salud` responde parcial, sin puntuación y sin comprobaciones")
    func estadoSinRevision() async throws {
        let doble = EjecutorSaludDoble(datos: try Fixture.datos("salud_estado_sin_revision"))
        let instantanea = try await BackendCliente(ejecutor: doble).estadoSalud()
        #expect(instantanea.estado == "parcial")
        #expect(instantanea.puntuacion == nil)
        #expect(instantanea.cobertura == 0)
        #expect(instantanea.comprobaciones.isEmpty)
    }

    @Test("`salud comprobar` envía forzar (sí o no) sin más claves y lee si se adelantó la revisión")
    func comprobarReal() async throws {
        let doble = EjecutorSaludDoble(datos: try Fixture.datos("salud_comprobar"))
        let cliente = BackendCliente(ejecutor: doble)
        let forzada = try await cliente.comprobarSalud(forzar: true)
        _ = try await cliente.comprobarSalud()
        #expect(doble.ordenes == [.saludComprobar, .saludComprobar])
        #expect(doble.entradas.count == 2)
        let primera = try JSONSerialization.jsonObject(with: doble.entradas[0]) as? [String: Any]
        let segunda = try JSONSerialization.jsonObject(with: doble.entradas[1]) as? [String: Any]
        #expect(primera?["version_contrato"] as? Int == 1)
        #expect(primera?["forzar"] as? Bool == true)
        #expect(segunda?["forzar"] as? Bool == false)
        #expect(segunda?.count == 2, "solo version_contrato y forzar: la orden rechaza cualquier otra clave")
        #expect(forzada.adelantada == false)
        #expect(forzada.puntuacion == 66)
    }

    @Test("Una revisión aplazada llega con su motivo y la orden tiene su propio plazo")
    func comprobarAplazada() async throws {
        var objeto = try #require(JSONSerialization.jsonObject(with: try Fixture.datos("salud_comprobar")) as? [String: Any])
        objeto["aplazada"] = ["codigo": "modelo_trabajando", "mensaje": "Hay un modelo trabajando."]
        let doble = EjecutorSaludDoble(datos: try JSONSerialization.data(withJSONObject: objeto))
        let instantanea = try await BackendCliente(ejecutor: doble).comprobarSalud(forzar: true)
        #expect(instantanea.aplazada?.codigo == "modelo_trabajando")
        #expect(instantanea.aplazada?.mensaje == "Hay un modelo trabajando.")
        #expect(OrdenBackend.saludComprobar.tiempoMaximo == .seconds(120))
    }

    @Test("Con el runner real, el error tipado de `salud` en estado y comprobar llega como ErrorBackend")
    func errorTipadoEstadoYComprobar() async throws {
        let falso = try binarioFalso(salida: try Fixture.datos("salud_error_entrada"), codigo: 1)
        defer { LimpiezaTemporalPruebas.vaciarOIndicar(falso.raiz, prefijo: "salud-b5-bin-") }
        let esperado = ErrorBackend.fallo(codigo: "entrada", mensaje: "propiedades no admitidas: sobra")
        await #expect(throws: esperado) { _ = try await cliente(falso).estadoSalud() }
        await #expect(throws: esperado) { _ = try await cliente(falso).comprobarSalud(forzar: true) }
    }

    @Test("Una instantánea con salida ajena o con la forma de otro documento se rechaza")
    func instantaneaInvalida() async throws {
        let falso = try binarioFalso(salida: try Fixture.datos("salud_estado"), codigo: 2)
        defer { LimpiezaTemporalPruebas.vaciarOIndicar(falso.raiz, prefijo: "salud-b5-bin-") }
        await #expect(throws: ErrorBackend.self) { _ = try await cliente(falso).estadoSalud() }
        // El documento exportable no es una instantánea: le faltan `capturado` y `proxima_comprobacion` en la raíz.
        await #expect(throws: ErrorBackend.datosNoValidos("El diagnóstico recibido no cumple el contrato.")) {
            _ = try await BackendCliente(ejecutor: EjecutorSaludDoble(datos: Data(Self.documentoJSON.utf8)))
                .estadoSalud()
        }
    }

    // MARK: - Contrato canónico de la causa

    @Test("Un documento real de `diagnostico_exportable` (causa con codigo y resumen) se acepta tal cual")
    func documentoRealB4() async throws {
        let bytes = try Fixture.datos("salud_diagnostico_real")
        let exportacion = try await BackendCliente(
            ejecutor: EjecutorSaludDoble(datos: bytes)
        ).exportarSalud()
        #expect(exportacion.datos == bytes, "se guardan los bytes exactos, sin reserializar")
        let causas = exportacion.documento.comprobaciones.compactMap(\.causa)
        #expect(!causas.isEmpty, "la fixture real trae causas")
        #expect(causas.allSatisfy { !$0.resumen.isEmpty })
        #expect(causas.map(\.codigo).contains("espacio_critico"))
        // El fixture no debe contener la clave vieja `plantilla` en ninguna causa.
        let texto = String(decoding: bytes, as: UTF8.self)
        #expect(!texto.contains("\"plantilla\""))
    }

    @Test("La salida real de `salud exportar` del CLI de `salud` pasa por el runner real y se decodifica")
    func salidaRealDelCliB3() async throws {
        // Fixture generada con `modelos-control salud exportar --json-stdin` sobre una instantánea sintética.
        let bytes = try Fixture.datos("salud_exportar_cli")
        let falso = try binarioFalso(salida: bytes, codigo: 0)
        defer { LimpiezaTemporalPruebas.vaciarOIndicar(falso.raiz, prefijo: "salud-b5-bin-") }
        let exportacion = try await cliente(falso).exportarSalud()
        #expect(exportacion.datos == bytes, "el runner real entrega los bytes del CLI sin reserializar")
        #expect(exportacion.documento.esExportacionValida)
        #expect(exportacion.documento.resumen.estado == "critico")
        let codigos = exportacion.documento.comprobaciones.compactMap { $0.causa?.codigo }
        #expect(codigos.contains("volumen_inaccesible"), "una causa del catálogo")
        #expect(codigos.contains("otro"), "una causa fuera del catálogo")
    }

    /// Reescribe cada causa del objeto con `cambio` y devuelve los bytes hostiles.
    private func fixtureConCausas(_ nombre: String, _ cambio: (inout [String: Any]) -> Void) throws -> Data {
        var objeto = try Fixture.objeto(nombre)
        var comprobaciones = try #require(objeto["comprobaciones"] as? [[String: Any]])
        var cambiadas = 0
        for indice in comprobaciones.indices {
            guard var causa = comprobaciones[indice]["causa"] as? [String: Any] else { continue }
            cambio(&causa)
            comprobaciones[indice]["causa"] = causa
            cambiadas += 1
        }
        #expect(cambiadas > 0, "la fixture trae causas que reescribir")
        objeto["comprobaciones"] = comprobaciones
        return try Fixture.datos(objeto)
    }

    @Test("Una causa con `plantilla` en vez de `resumen`, o con ambas, o con otra clave, se rechaza")
    func causaEstricta() async throws {
        let noCumple = ErrorBackend.datosNoValidos("El diagnóstico recibido no cumple el contrato.")
        let cambios: [(String, (inout [String: Any]) -> Void)] = [
            ("plantilla sin resumen", { $0["plantilla"] = $0.removeValue(forKey: "resumen") }),
            ("plantilla junto a resumen", { $0["plantilla"] = "Texto libre de la plantilla." }),
            ("clave ajena", { $0["detalle"] = "x" }),
        ]
        for (nombre, cambio) in cambios {
            let exportable = try fixtureConCausas("salud_diagnostico_real", cambio)
            await #expect(throws: noCumple, "exportar: \(nombre)") {
                _ = try await BackendCliente(ejecutor: EjecutorSaludDoble(datos: exportable)).exportarSalud()
            }
            let instantanea = try fixtureConCausas("salud_estado", cambio)
            await #expect(throws: noCumple, "estado: \(nombre)") {
                _ = try await BackendCliente(ejecutor: EjecutorSaludDoble(datos: instantanea)).estadoSalud()
            }
        }
        // Y la forma canónica sola sigue entrando.
        let canonica = try JSONDecoder().decode(
            CausaSalud.self, from: Data(#"{"codigo":"otro","resumen":"El Centro de salud informa de una causa."}"#.utf8))
        #expect(canonica.codigo == "otro")
    }

    // MARK: - Guardado

    @Test("Cancelar el panel no escribe nada y el nombre sugerido no es una ruta")
    func cancelarNoEscribe() async throws {
        var sugerido: String?
        let resultado = await GuardadoDiagnosticoSalud.guardar(try exportacion(), elegirDestino: { nombre in
            sugerido = nombre
            return nil
        })
        #expect(resultado == .cancelado)
        let nombre = try #require(sugerido)
        #expect(nombre.hasPrefix("diagnostico-salud-"))
        #expect(nombre.hasSuffix(".brida.json"))
        #expect(!nombre.contains("/"))
    }

    @Test("Se guardan los bytes exactos, con 0600, y el resultado solo trae el nombre")
    func guardadoPrivadoYExacto() async throws {
        let carpeta = try carpetaTemporal()
        defer { LimpiezaTemporalPruebas.vaciarOIndicar(carpeta, prefijo: "salud-b5-") }
        let exportacion = try exportacion()
        let destino = carpeta.appendingPathComponent("diagnostico.json")
        let resultado = await GuardadoDiagnosticoSalud.guardar(exportacion, elegirDestino: { _ in destino })
        #expect(resultado == .guardado(nombre: "diagnostico.json"))
        let leido = try Data(contentsOf: destino)
        #expect(leido == exportacion.datos)
        #expect(String(decoding: leido, as: UTF8.self) == Self.documentoJSON)
        #expect(try permisos(destino) == 0o600)
        #expect(try contenido(carpeta) == ["diagnostico.json"])
    }

    @Test("Si falla la escritura, el destino previo se conserva y no queda temporal")
    func destinoPrevioSeConservaSiFallaLaEscritura() async throws {
        let carpeta = try carpetaTemporal()
        defer { LimpiezaTemporalPruebas.vaciarOIndicar(carpeta, prefijo: "salud-b5-") }
        let destino = carpeta.appendingPathComponent("ya.json")
        let anterior = Data("anterior\n".utf8)
        try anterior.write(to: destino)
        chmod(carpeta.path, 0o500)
        defer { chmod(carpeta.path, 0o700) }
        await #expect(throws: ErrorEscritura.self) {
            try await EscritorDiagnosticoSalud.escribirAtomicoPrivado(try exportacion().datos, en: destino)
        }
        #expect(try Data(contentsOf: destino) == anterior)
        #expect(try contenido(carpeta) == ["ya.json"])
    }

    @Test("Si la verificación discrepa, no se publica nada y se borra el temporal")
    func discrepanciaNoPublicaNada() async throws {
        let carpeta = try carpetaTemporal()
        defer { LimpiezaTemporalPruebas.vaciarOIndicar(carpeta, prefijo: "salud-b5-") }
        let destino = carpeta.appendingPathComponent("diagnostico.json")
        await #expect(throws: ErrorEscritura.bytesNoCoinciden) {
            try await EscritorDiagnosticoSalud.escribirAtomicoPrivado(
                try exportacion().datos, en: destino, verificar: { _, _ in false }
            )
        }
        #expect(!FileManager.default.fileExists(atPath: destino.path))
        #expect(try contenido(carpeta).isEmpty)
    }

    @Test("La verificación corre sobre el temporal y fuera del hilo principal")
    func verificacionSobreTemporalFueraDelHilo() async throws {
        let carpeta = try carpetaTemporal()
        defer { LimpiezaTemporalPruebas.vaciarOIndicar(carpeta, prefijo: "salud-b5-") }
        let destino = carpeta.appendingPathComponent("diagnostico.json")
        let hilo = CajaDeHilo()
        let ruta = CajaRuta()
        let datos = try exportacion().datos
        try await EscritorDiagnosticoSalud.escribirAtomicoPrivado(datos, en: destino, verificar: { url, esperado in
            hilo.registrar(Thread.isMainThread)
            ruta.registrar(url)
            return try Data(contentsOf: url) == esperado
        })
        #expect(!hilo.enPrincipal, "la E/S no puede correr en el hilo principal")
        #expect(ruta.valor?.lastPathComponent.hasPrefix(".brida-diagnostico-") == true)
        #expect(try Data(contentsOf: destino) == datos)
    }

    @Test("Sobrescribir reemplaza el contenido previo y deja 0600")
    func sobrescritura() async throws {
        let carpeta = try carpetaTemporal()
        defer { LimpiezaTemporalPruebas.vaciarOIndicar(carpeta, prefijo: "salud-b5-") }
        let destino = carpeta.appendingPathComponent("diagnostico.json")
        try Data("contenido anterior".utf8).write(to: destino)
        chmod(destino.path, 0o644)
        let datos = try exportacion().datos
        try await EscritorDiagnosticoSalud.escribirAtomicoPrivado(datos, en: destino)
        #expect(try Data(contentsOf: destino) == datos)
        #expect(try permisos(destino) == 0o600)
        #expect(try contenido(carpeta) == ["diagnostico.json"])
    }

    @Test("Un destino que es enlace simbólico no se sigue ni se reemplaza")
    func enlaceSimbólicoNoSeSigue() async throws {
        let carpeta = try carpetaTemporal()
        defer { LimpiezaTemporalPruebas.vaciarOIndicar(carpeta, prefijo: "salud-b5-") }
        let objetivo = carpeta.appendingPathComponent("objetivo.json")
        let anterior = Data("objetivo intacto".utf8)
        try anterior.write(to: objetivo)
        let enlace = carpeta.appendingPathComponent("enlace.json")
        try FileManager.default.createSymbolicLink(at: enlace, withDestinationURL: objetivo)
        await #expect(throws: ErrorEscritura.destinoEsEnlaceSimbólico) {
            try await EscritorDiagnosticoSalud.escribirAtomicoPrivado(try exportacion().datos, en: enlace)
        }
        #expect(try Data(contentsOf: objetivo) == anterior)
        #expect(try enlace.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
        #expect(try contenido(carpeta) == ["enlace.json", "objetivo.json"])
    }

    @Test("Un fallo al publicar no deja archivo parcial ni temporal")
    func falloAlPublicarNoDejaTemporal() async throws {
        let carpeta = try carpetaTemporal()
        defer { LimpiezaTemporalPruebas.vaciarOIndicar(carpeta, prefijo: "salud-b5-") }
        // El destino es una carpeta: el `rename` final no puede completarse.
        let destino = carpeta.appendingPathComponent("ocupado", isDirectory: true)
        try FileManager.default.createDirectory(at: destino, withIntermediateDirectories: true)
        await #expect(throws: ErrorEscritura.self) {
            try await EscritorDiagnosticoSalud.escribirAtomicoPrivado(try exportacion().datos, en: destino)
        }
        #expect(try contenido(carpeta) == ["ocupado"])
        #expect(try contenido(destino).isEmpty)
    }

    // MARK: - Textos y errores

    @Test("Los textos no muestran rutas y los errores ajenos usan el traductor común")
    func textosSinRutas() {
        for texto in [TextosDiagnosticoSalud.tituloPanel, TextosDiagnosticoSalud.mensajePanel,
                      TextosDiagnosticoSalud.mensajeCancelado, TextosDiagnosticoSalud.mensajeFallo,
                      TextosDiagnosticoSalud.mensajeBytesNoCoinciden,
                      TextosDiagnosticoSalud.mensajeEnlaceSimbólico,
                      TextosDiagnosticoSalud.nombrePorDefecto()] {
            #expect(!texto.contains("/"))
            #expect(!texto.contains("~"))
            #expect(!texto.contains("Users"))
        }
        let crudo = "no se pudo abrir /datos-prueba/estado.json"
        let mostrado = TextosDiagnosticoSalud.mensaje(para: ErrorBackend.fallo(codigo: "backend_caido",
                                                                              mensaje: crudo))
        #expect(!mostrado.contains("/Users"))
        #expect(!mostrado.contains(crudo))
        #expect(mostrado.contains("backend_caido"))
        // Un código que no cumple la regla de `diagnostico_exportable` se
        // descarta por completo.
        let conRuta = TextosDiagnosticoSalud.mensaje(para: ErrorBackend.fallo(
            codigo: "/datos-prueba/estado.json", mensaje: "x"
        ))
        #expect(conRuta == "No se pudo preparar el diagnóstico.")
        #expect(TextosDiagnosticoSalud.mensaje(para: ErrorBackend.datosNoValidos("x"))
            == "El diagnóstico recibido no es válido.")
        // Los errores que no son del guardado se traducen con `ErrorLegible`.
        #expect(TextosDiagnosticoSalud.mensaje(para: RunnerError.modoSeguro).contains("modo seguro"))
        #expect(TextosDiagnosticoSalud.mensaje(para: RunnerError.tiempoAgotado) == "Está tardando demasiado en responder.")
        // Permiso, solo lectura y disco lleno no comparten una frase genérica.
        #expect(TextosDiagnosticoSalud.mensaje(para: ErrorEscritura.noSePudoCrear(EACCES))
            == "Brida no tiene permiso para usar ese archivo.")
        #expect(TextosDiagnosticoSalud.mensaje(para: ErrorEscritura.noSePudoCrear(EROFS))
            == "El volumen es de solo lectura. Elige otra carpeta.")
        #expect(TextosDiagnosticoSalud.mensaje(para: ErrorEscritura.noSePudoCrear(ENOSPC))
            == "No queda espacio en el disco.")
        #expect(TextosDiagnosticoSalud.mensaje(para: ErrorEscritura.bytesNoCoinciden)
            == TextosDiagnosticoSalud.mensajeBytesNoCoinciden)
        #expect(TextosDiagnosticoSalud.mensaje(para: ErrorEscritura.destinoEsEnlaceSimbólico)
            == TextosDiagnosticoSalud.mensajeEnlaceSimbólico)
    }
}

/// Caja segura para registrar la ruta que recibe el verificador inyectado.
nonisolated private final class CajaRuta: @unchecked Sendable {
    private let candado = NSLock()
    private var _valor: URL?

    var valor: URL? {
        candado.lock()
        defer { candado.unlock() }
        return _valor
    }

    func registrar(_ url: URL) {
        candado.lock()
        _valor = url
        candado.unlock()
    }
}

/// Caja con cerrojo para que la prueba de hilo registre el resultado desde el
/// cierre `@Sendable` sin carreras.
nonisolated final class CajaDeHilo: @unchecked Sendable {
    private let candado = NSLock()
    private var _enPrincipal = true

    var enPrincipal: Bool {
        candado.lock()
        defer { candado.unlock() }
        return _enPrincipal
    }

    func registrar(_ valor: Bool) {
        candado.lock()
        _enPrincipal = valor
        candado.unlock()
    }
}

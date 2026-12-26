//
//  TransferenciaTests.swift — pausa, cancelación y ajustes de descarga con dobles
//
//  NUNCA llega a `modelos-control` real: el ejecutor es un doble. Se fijan las
//  órdenes de la allowlist, el cuerpo que se envía al backend (sin secretos fuera
//  de su campo), los textos de motivo que deben coincidir con `descargas.py` y
//  que un error del backend llega a la vista tal cual.
//

import Foundation
import GestorModelosCore
@testable import GestorModelos
import AppKit
import Testing

@Suite("Transferencia y ajustes", .serialized, .estadoCompartidoEnSerie)
struct TransferenciaTests {
    private struct ProcesoPrueba {
        let directorio: URL
        let configuracion: BackendProcessRunner.Configuracion

        func limpiar() { try? FileManager.default.removeItem(at: directorio) }
    }

    nonisolated private static func respuesta(_ orden: OrdenBackend, _ json: String, codigo: Int32 = 0) -> Result<RespuestaRunner, RunnerError> {
        .success(RespuestaRunner(orden: orden, codigoSalida: codigo, datos: Data(json.utf8)))
    }

    private static func procesoPrueba(salida: String, codigo: Int32) throws -> ProcesoPrueba {
        let directorio = FileManager.default.temporaryDirectory
            .appendingPathComponent("g4b-runner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
        let binario = directorio.appendingPathComponent("modelos-control-prueba")
        try Data(salida.utf8).write(to: directorio.appendingPathComponent("salida.json"))
        let script = """
        #!/usr/bin/python3
        import json
        import sys
        if "--json-stdin" in sys.argv:
            recibido = json.load(sys.stdin)
            with open(__file__.rsplit("/", 1)[0] + "/entrada.json", "w", encoding="utf-8") as archivo:
                json.dump(recibido, archivo, ensure_ascii=False)
        with open(__file__.rsplit("/", 1)[0] + "/salida.json", "rb") as respuesta:
            sys.stdout.buffer.write(respuesta.read())
        sys.exit(\(codigo))
        """
        try Data(script.utf8).write(to: binario)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binario.path)
        let configuracion = BackendProcessRunner.Configuracion(
            binario: binario,
            entornoBase: ["HOME": directorio.path, "PATH": "/usr/bin:/bin"],
            limiteTiempo: .seconds(10),
            reenviaAislamientoPrueba: false)
        return ProcesoPrueba(directorio: directorio, configuracion: configuracion)
    }

    private static func almacenDescargas(
        registro: RegistroDescargas,
        responder: @escaping @Sendable (OrdenBackend) -> Result<RespuestaRunner, RunnerError>
    ) -> AlmacenDescargas {
        AlmacenDescargas(cliente: BackendCliente(ejecutor: EjecutorDescargas(registro: registro, responder: responder)))
    }

    private static func descarga(_ json: String) throws -> Descarga {
        try JSONDecoder().decode(Descarga.self, from: Data(json.utf8))
    }

    // MARK: Órdenes de la allowlist

    @Test("Las órdenes de transferencia salen con su argv exacto y vuelven a parsearse")
    func argvDeLasOrdenes() throws {
        #expect(OrdenBackend.trabajoPausar("7c597a7d").argumentos == ["trabajo", "pausar", "7c597a7d", "--json"])
        #expect(OrdenBackend.trabajoReanudar("7c597a7d").argumentos == ["trabajo", "reanudar", "7c597a7d", "--json"])
        #expect(OrdenBackend.descargasAjustes.argumentos == ["descargas-ajustes", "--json"])
        #expect(OrdenBackend.descargasAjustesGuardar.argumentos == ["descargas-ajustes", "--json-stdin"])
        #expect(OrdenBackend.descargaCancelar("7c597a7d").argumentos == ["cancelar-descarga", "7c597a7d"])
        #expect(OrdenBackend(argv: ["trabajo", "pausar", "7c597a7d", "--json"]) == .trabajoPausar("7c597a7d"))
        #expect(OrdenBackend(argv: ["descargas-ajustes", "--json-stdin"]) == .descargasAjustesGuardar)
        #expect(OrdenBackend(argv: ["cancelar-descarga", "7c597a7d"]) == .descargaCancelar("7c597a7d"))
        #expect(OrdenBackend(argv: ["trabajo", "pausar", "7c597a7d", "--json-stdin"]) == nil)
    }

    @Test("Los ajustes y las acciones de pausa usan el contrato común; guardar usa stdin acotado")
    func contratoComunYStdinG4b() {
        #expect(OrdenBackend.descargasAjustes.usaContratoComun)
        #expect(OrdenBackend.descargasAjustesGuardar.usaContratoComun)
        #expect(OrdenBackend.trabajoPausar("x").usaContratoComun)
        #expect(OrdenBackend.trabajoReanudar("x").usaContratoComun)
        #expect(!OrdenBackend.descargaCancelar("x").usaContratoComun)
        #expect(OrdenBackend.descargasAjustesGuardar.usaStdinJSON)
        #expect(OrdenBackend.descargasAjustesGuardar.limiteStdin == 4 * 1024)
        #expect(OrdenBackend.descargasAjustesGuardar.stdinSinVersionContrato)
    }

    @Test("El runner real entrega el ajuste por stdin sin exigir version_contrato")
    func guardarAjustesConRunnerReal() async throws {
        let salida = #"{"version_contrato":1,"estado":"ok","error":null,"ajustes":{"hf_endpoint":"https://mirror.example","espejo_confiable":false,"proxy_http":"","proxy_https":"","descarga_limite_mib_s":0}}"#
        let proceso = try Self.procesoPrueba(salida: salida, codigo: 0)
        defer { proceso.limpiar() }
        let cliente = BackendCliente(ejecutor: BackendProcessRunner(configuracion: proceso.configuracion))

        let ajustes = try await cliente.guardarAjusteDescarga(.hfEndpoint("https://mirror.example"))
        let entrada = try Data(contentsOf: proceso.directorio.appendingPathComponent("entrada.json"))
        let cuerpo = try #require(JSONSerialization.jsonObject(with: entrada) as? [String: String])

        #expect(ajustes.hfEndpoint == "https://mirror.example")
        #expect(cuerpo == ["hf_endpoint": "https://mirror.example"])
    }

    @Test("El runner real conserva el error del backend aunque el proceso cierre con código 1")
    @MainActor
    func errorBackendVisibleConRunnerReal() async throws {
        let motivo = "el espejo debe ser https://servidor sin ruta, credenciales ni puerto"
        let salida = #"{"version_contrato":1,"estado":"error","error":{"codigo":"ajuste","mensaje":"el espejo debe ser https://servidor sin ruta, credenciales ni puerto"}}"#
        let proceso = try Self.procesoPrueba(salida: salida, codigo: 1)
        defer { proceso.limpiar() }
        let cliente = BackendCliente(ejecutor: BackendProcessRunner(configuracion: proceso.configuracion))
        let almacen = AlmacenAjustesDescargas(cliente: cliente)

        await almacen.cargar()

        #expect(almacen.fase == .error(motivo))
    }

    @Test("La URL del espejo HTTPS solo admite el puerto 443")
    func espejoHTTPSPuerto443() {
        #expect(AlmacenAjustesDescargas.urlHTTPS("https://mirror.example") == "https://mirror.example")
        #expect(AlmacenAjustesDescargas.urlHTTPS("https://mirror.example:443") == "https://mirror.example:443")
        #expect(AlmacenAjustesDescargas.urlHTTPS("https://mirror.example:8443") == nil)
    }

    @Test("La cola presenta el nombre del modelo y mantiene el identificador fuera del título")
    func nombrePresentableEnCola() throws {
        let fila = try Self.descarga(#"{"id":"a","entrada":"hf:org/Modelo","resumen":"org/Modelo.gguf","estado":"en cola"}"#)
        #expect(PresentacionDescargas.titulo(fila) == NombreModelo.presentable("org/Modelo.gguf"))
        #expect(PresentacionDescargas.titulo(fila) == "Modelo")
    }

    @Test("La cola conserva sus siete columnas cuando el ancho de contenido es 800 pt")
    @MainActor
    func columnasCompactasDeCola() {
        let columnas = ColumnasColaDescargas.para(anchoDisponible: 800)
        #expect(columnas.map(\.clave) == [.modelo, .origen, .progreso, .velocidad, .restante, .estado, .acciones])
        #expect(GeometriaTablaBrida.anchoMinimo(columnas.map(\.ancho), espacio: 12) <= 800)
        #expect(ColumnasColaDescargas.anchoAcciones == 200)
        #expect(ColumnasColaDescargas.para(anchoDisponible: 773).count == 3)
        #expect(ColumnasColaDescargas.para(anchoDisponible: 774).count == 7)
        // Con sitio, «Hugging Face» cabe en una línea.
        let holgada = ColumnasColaDescargas.para(anchoDisponible: 1_000).first { $0.clave == .origen }?.ancho
        #expect(holgada == .fijo(ColumnasColaDescargas.anchoOrigen))
    }

    @Test("La semilla de capturas decodifica sus seis trabajos de muestra")
    func semillaDecodifica() {
        let semilla = SemillaCapturaDescargas.cola(en: ["app", "--descargas-semilla=real"])
        #expect(semilla?.filas.count == 6)
        #expect(SemillaCapturaDescargas.cola(en: ["app"]) == nil)
    }

    @Test("El argumento de semilla llega al almacén: la cola es la muestra, sin leer el backend ni observar")
    @MainActor
    func semillaLlegaAlAlmacen() async {
        let registro = RegistroDescargas()
        let almacen = AlmacenDescargas(
            cliente: BackendCliente(ejecutor: EjecutorDescargas(registro: registro) { orden in
                Self.respuesta(orden, "[]")
            }),
            firmador: FirmaBrida.compartida,
            argumentos: ["app", "--descargas-semilla=real"])
        await almacen.cargarCola()
        #expect(almacen.cola.count == 6)
        #expect(almacen.faseCola == .listo)
        // Una vuelta del observador no debe sustituir la muestra por la cola viva.
        almacen.alMostrarVista(escenaActiva: true)
        #expect(almacen.observador == nil)
        await almacen.refrescarColaSilenciosa()
        #expect(almacen.cola.count == 6)
        #expect(almacen.velocidades["c1a0e4f2"] == 52.0 * 1_048_576)
        #expect(await registro.instantanea().isEmpty)
    }

    @Test("Sin el argumento, el almacén lee la cola del backend")
    @MainActor
    func sinSemillaLeeElBackend() async {
        let registro = RegistroDescargas()
        let almacen = AlmacenDescargas(
            cliente: BackendCliente(ejecutor: EjecutorDescargas(registro: registro) { orden in
                Self.respuesta(orden, "[]")
            }),
            firmador: FirmaBrida.compartida,
            argumentos: ["app"])
        await almacen.cargarCola()
        #expect(await registro.instantanea().contains(.descargas))
        #expect(almacen.faseCola == .vacio)
    }

    // MARK: Motivo de pausa (lo que envía el backend, tal cual)

    @Test("Una descarga pausable no muestra motivo; la pausada se puede reanudar")
    func pausableSinMotivo() throws {
        let pausada = try Self.descarga(#"{"id":"a","entrada":{"origen":"hf","repo":"org/m"},"estado":"pausada","pausable":true}"#)
        #expect(pausada.pausable)
        #expect(pausada.motivoPausa == nil)
        let bajando = try Self.descarga(#"{"id":"b","entrada":{"origen":"hf","repo":"org/m"},"estado":"descargando","pausable":true}"#)
        #expect(bajando.motivoPausa == nil)
    }

    @Test("El motivo del backend se muestra tal cual llega")
    func motivoDelBackendTalCual() throws {
        let fila = try Self.descarga(#"{"id":"c","entrada":"civitai:16014","estado":"descargando","pausable":false,"motivo_no_pausable":"Civitai no admite pausar una descarga en curso"}"#)
        #expect(fila.origen == .civitai)
        #expect(fila.motivoPausa == "Civitai no admite pausar una descarga en curso")
    }

    @Test("Sin motivo en la cola, la app no inventa reglas: texto neutro")
    func sinMotivoTextoNeutro() throws {
        let fila = try Self.descarga(#"{"id":"d","entrada":{"origen":"hf","repo":"org/m"},"estado":"en cola","pausable":false}"#)
        #expect(fila.motivoPausa == "El servicio local no indica el motivo de no pausar")
    }

    @Test("Sin el campo pausable la fila no se considera pausable")
    func pausableAusenteEsFalso() throws {
        let fila = try Self.descarga(#"{"id":"f","entrada":"hf:org/m","estado":"descargando"}"#)
        #expect(fila.pausable == false)
    }

    // MARK: Pausa y cancelación

    @Test("Pausar relee la cola en silencio y conserva la fase visible")
    @MainActor
    func pausarRefrescaEnSilencio() async throws {
        let registro = RegistroDescargas()
        let store = Self.almacenDescargas(registro: registro) { orden in
            if orden == .trabajoPausar("7c597a7d") { return Self.respuesta(orden, #"{"version_contrato":1,"estado":"ok","id":"7c597a7d","mensaje":"pausada"}"#) }
            return .failure(.codigoSalida(1))
        }
        store.faseCola = .listo
        let fila = try Self.descarga(#"{"id":"7c597a7d","entrada":"hf:org/m","estado":"descargando","pausable":true}"#)
        await store.pausarOReanudar(fila)
        let ordenes = await registro.instantanea()
        #expect(ordenes.contains(.trabajoPausar("7c597a7d")))
        #expect(ordenes.last == .descargas)
        #expect(store.faseCola == .listo)
        #expect(store.avisoTransferencia == nil)
    }

    @Test("Reanudar una fila pausada relee en silencio")
    @MainActor
    func reanudarPausada() async throws {
        let registro = RegistroDescargas()
        let store = Self.almacenDescargas(registro: registro) { orden in
            if orden == .descargas { return .failure(.codigoSalida(1)) }
            return Self.respuesta(orden, #"{"version_contrato":1,"estado":"ok","id":"x","mensaje":"reanudada"}"#)
        }
        store.faseCola = .listo
        let fila = try Self.descarga(#"{"id":"x","entrada":"hf:org/m","estado":"pausada","pausable":true}"#)
        await store.pausarOReanudar(fila)
        #expect(await registro.instantanea().contains(.trabajoReanudar("x")))
        #expect(store.faseCola == .listo)
    }

    @Test("Quitar de la lista pide cada una al servicio, y una que falla no detiene a las demás")
    @MainActor
    func quitarDeLaLista() async throws {
        #expect(OrdenBackend(argv: ["trabajo", "quitar", "a", "--json"]) == .trabajoQuitar("a"))
        let registro = RegistroDescargas()
        let store = Self.almacenDescargas(registro: registro) { orden in
            switch orden {
            case .trabajoQuitar("a"):
                Self.respuesta(orden, #"{"version_contrato":1,"estado":"error","error":{"codigo":"estado","mensaje":"no está"}}"#)
            case .descargas: Self.respuesta(orden, "[]")
            default: Self.respuesta(orden, #"{"version_contrato":1,"estado":"ok","error":null,"id":"b","mensaje":"quitada"}"#)
            }
        }
        let filas = try ["a", "b"].map { try Self.descarga(#"{"id":"\#($0)","entrada":"hf:org/m","estado":"fallido"}"#) }
        await store.quitarDeLaLista(filas)
        let pedidas = await registro.instantanea()
        #expect(pedidas.prefix(2) == [.trabajoQuitar("a"), .trabajoQuitar("b")] && pedidas.contains(.descargas))
        #expect(store.avisoTransferencia?.contains("no está") == true)
    }

    @Test("Un fallo se explica en una frase, y el de hace días no pide atención como si fuera de hoy")
    @MainActor
    func fallosViejos() async throws {
        let mensaje = "el disco no responde: revisa la conexión; no descargo ni doy de alta nada hasta que vuelva"
        func fila(_ fecha: Date) throws -> Descarga {
            try Self.descarga(#"{"id":"x","entrada":"hf:org/m","estado":"fallido","mensaje":"\#(mensaje)","actualizado":\#(fecha.timeIntervalSince1970)}"#)
        }
        let vieja = try fila(Date().addingTimeInterval(-9 * 86_400)), nueva = try fila(Date())
        #expect(PresentacionDescargas.causa(vieja) == "El disco no responde: revisa la conexión.")
        #expect(!PresentacionDescargas.esReciente(vieja) && PresentacionDescargas.esReciente(nueva))
        #expect(PresentacionDescargas.recuentoTerminadas([vieja, nueva]) == "2 fallidas")
        // Un solo botón por fila; el Asistente y «Quitar» están en el detalle.
        for descarga in [vieja, nueva] {
            let fila = EscenaArbol(FilaDescargaTabla(
                descarga: descarga, columnas: ColumnasColaDescargas.paraTerminadas(anchoDisponible: 1_100), compacta: false,
                seleccionada: false, progreso: .sinDato, tabla: "descargas-terminadas", seleccionar: {}, pausar: {}, cancelar: {},
                reintentar: {}, quitar: {}), ancho: 1_100, alto: 120)
            defer { fila.cerrar() }
            func acciones() -> [String] {
                fila.descendientes().filter { $0.responds(to: NSSelectorFromString("accessibilityCustomActions")) }
                    .flatMap { ($0.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction]) ?? [] }.map(\.name)
            }
            #expect(await fila.esperar(3) { acciones().contains("Reintentar descarga") }, "\(acciones())")
            #expect(!(fila.textos + acciones()).contains { $0.contains("Asistente") })
        }
        var quitada = false
        let detalle = EscenaArbol(InspectorDetalleTrabajo(descarga: vieja, quitar: { quitada = true }, cerrar: {})
            .environment(GestorVentanasFicha(restauracion: RestauracionBrida(defaults: DefaultsDePrueba.nuevo()))), ancho: 420, alto: 900)
        defer { detalle.cerrar() }
        #expect(await detalle.esperar { detalle.textos.contains { $0.contains("Asistente") } })
        #expect(detalle.pulsar("Quitar de la lista") && quitada)
    }

    @Test("Un rechazo del backend llega a la vista con su motivo, sin fingir éxito")
    func rechazoVisible() async throws {
        let registro = RegistroDescargas()
        let motivo = "Civitai no admite pausar una descarga en curso"
        let store = Self.almacenDescargas(registro: registro) { orden in
            Self.respuesta(orden, #"{"estado":"error","error":{"codigo":"estado","mensaje":"\#(motivo)"}}"#)
        }
        let fila = try Self.descarga(#"{"id":"16","entrada":"civitai:16014","estado":"descargando","pausable":false}"#)
        await store.pausarOReanudar(fila)
        #expect(store.avisoTransferencia == motivo)
    }

    @Test("Cancelar relee la cola en silencio")
    @MainActor
    func cancelarEnCola() async throws {
        let registro = RegistroDescargas()
        let store = Self.almacenDescargas(registro: registro) { orden in
            if orden == .descargas { return .failure(.codigoSalida(1)) }
            return Self.respuesta(orden, "Descarga cancelada")
        }
        store.faseCola = .listo
        let fila = try Self.descarga(#"{"id":"9f","entrada":"hf:org/m","estado":"en cola","pausable":false}"#)
        await store.cancelarEnCola(fila)
        let ordenes = await registro.instantanea()
        #expect(ordenes.first == .descargaCancelar("9f"))
        #expect(ordenes.last == .descargas)
        #expect(store.faseCola == .listo)
    }

    // MARK: Ajustes de descarga

    @Test("La lectura de ajustes toma solo sus claves y las demás se ignoran")
    func lecturaAjustes() async throws {
        let json = #"""
        {"version_contrato":1,"estado":"ok","ajustes":{"descarga_limite_mib_s":128,"prometheus_http":true,
        "espejo_confiable":true,"proxy_https":"https://proxy.example:8443","prometheus_archivo":false,
        "hf_endpoint":"https://mirror.example.org","imagen_alta_automatica":false,"proxy_http":"",
        "reparar_modelos_solo":false}}
        """#
        let registro = RegistroDescargas()
        let cliente = BackendCliente(ejecutor: EjecutorDescargas(registro: registro) { orden in
            Self.respuesta(orden, json)
        })
        let ajustes = try await cliente.ajustesDescargas()
        #expect(ajustes.hfEndpoint == "https://mirror.example.org")
        #expect(ajustes.espejoConfiable)
        #expect(ajustes.proxyHttps == "https://proxy.example:8443")
        #expect(ajustes.proxyHttp == "")
        #expect(ajustes.limiteMiBs == 128)
        #expect(ajustes.repararModelosSolo == false)
    }

    @Test("La presencia de la credencial llega como booleano; sin el campo es desconocida")
    @MainActor
    func presenciaCredencial() async throws {
        let json = #"{"estado":"ok","ajustes":{"proxy_http":"http://proxy.example:8080","proxy_http_credencial":true,"proxy_https_credencial":false}}"#
        let cliente = BackendCliente(ejecutor: EjecutorDescargas(registro: RegistroDescargas()) { orden in
            Self.respuesta(orden, json)
        })
        let almacen = AlmacenAjustesDescargas(cliente: cliente)
        await almacen.cargar()
        #expect(almacen.credencialGuardada(.proxyHttp) == true)
        #expect(almacen.credencialGuardada(.proxyHttps) == false)
        let antiguo = try JSONDecoder().decode(AjustesDescargas.self, from: Data(#"{"proxy_http":""}"#.utf8))
        #expect(antiguo.proxyHttpCredencial == nil)
        #expect(antiguo.proxyHttpsCredencial == nil)
    }

    @Test("La semilla de capturas da ajustes de muestra sin llamar al backend")
    @MainActor
    func semillaAjustesSinBackend() async {
        let registro = RegistroDescargas()
        let almacen = AlmacenAjustesDescargas(
            cliente: BackendCliente(ejecutor: EjecutorDescargas(registro: registro) { orden in
                Self.respuesta(orden, #"{"estado":"ok","ajustes":{}}"#)
            }),
            argumentos: ["app", "--descargas-semilla=real"])
        await almacen.cargar()
        #expect(almacen.fase == .listo)
        #expect(almacen.credencialGuardada(.proxyHttp) == true)
        #expect(almacen.credencialGuardada(.proxyHttps) == false)
        #expect(await registro.instantanea().isEmpty)
    }

    @Test("La semilla backend lee los ajustes y la presencia de credencial del sandbox")
    @MainActor
    func semillaBackendLeeAjustes() async {
        let registro = RegistroDescargas()
        let respuesta = #"{"version_contrato":1,"estado":"ok","error":null,"ajustes":{"hf_endpoint":"https://huggingface.co","espejo_confiable":false,"proxy_http":"http://proxy.example:8080","proxy_https":"","descarga_limite_mib_s":0,"proxy_http_credencial":true,"proxy_https_credencial":false}}"#
        let cliente = BackendCliente(ejecutor: EjecutorDescargas(registro: registro) { orden in
            Self.respuesta(orden, respuesta)
        })
        let almacen = AlmacenAjustesDescargas(
            cliente: cliente,
            argumentos: ["app", "--descargas-semilla=backend"])

        await almacen.cargar()

        #expect(almacen.fase == .listo)
        #expect(almacen.credencialGuardada(.proxyHttp) == true)
        #expect(await registro.instantanea() == [.descargasAjustes])
    }

    @Test("La semilla de confianza habilita el diálogo con un espejo sintético")
    @MainActor
    func semillaConfianzaEspejo() async {
        let registro = RegistroDescargas()
        let almacen = AlmacenAjustesDescargas(
            cliente: BackendCliente(ejecutor: EjecutorDescargas(registro: registro) { orden in
                Self.respuesta(orden, #"{"estado":"ok","ajustes":{}}"#)
            }),
            argumentos: ["app", "--descargas-semilla=confianza"])
        await almacen.cargar()
        #expect(almacen.esOficial == false)
        #expect(almacen.ajustes?.hfEndpoint == "https://mirror.example.org")
        #expect(almacen.ajustes?.espejoConfiable == false)
        #expect(await registro.instantanea().isEmpty)
    }

    @Test("Cada cambio viaja solo con su clave; la confianza exige la confirmación")
    func cuerpoDeCadaCambio() throws {
        let limite = try CambioAjusteDescarga.limiteMiBs(512).cuerpoJSON()
        #expect(try JSONSerialization.jsonObject(with: limite) as? [String: Int] == ["descarga_limite_mib_s": 512])

        let sinConfirmar = try CambioAjusteDescarga.espejoConfiable(true, confirmado: false).cuerpoJSON()
        let objetoSin = try #require(JSONSerialization.jsonObject(with: sinConfirmar) as? [String: Any])
        #expect(objetoSin["espejo_confiable"] as? Bool == true)
        #expect(objetoSin["confirmar_espejo"] as? Bool == false)

        let confirmado = try CambioAjusteDescarga.espejoConfiable(true, confirmado: true).cuerpoJSON()
        let objetoCon = try #require(JSONSerialization.jsonObject(with: confirmado) as? [String: Any])
        #expect(objetoCon["confirmar_espejo"] as? Bool == true)

        let reparar = try CambioAjusteDescarga.repararModelosSolo(false).cuerpoJSON()
        #expect(try JSONSerialization.jsonObject(with: reparar) as? [String: Bool] == ["reparar_modelos_solo": false])

        let quitar = try CambioAjusteDescarga.proxyHttp("").cuerpoJSON()
        #expect(try JSONSerialization.jsonObject(with: quitar) as? [String: String] == ["proxy_http": ""])
    }

    @Test("La credencial viaja codificada en la URL y el host no cambia")
    func credencialCodificada() async throws {
        let registro = RegistroDescargas()
        let json = #"{"version_contrato":1,"estado":"ok","ajustes":{"proxy_http":"http://proxy.example:8080"}}"#
        let cliente = BackendCliente(ejecutor: EjecutorDescargas(registro: registro) { orden in
            Self.respuesta(orden, json)
        })
        let almacen = AlmacenAjustesDescargas(cliente: cliente)
        await almacen.cargar()
        let guardada = await almacen.guardarCredencial(.proxyHttp, usuario: "usu@x", clave: "cl:ave/1")
        #expect(guardada)
        let cuerpo = try #require(await registro.entradas().last ?? nil)
        let objeto = try #require(JSONSerialization.jsonObject(with: cuerpo) as? [String: String])
        #expect(objeto["proxy_http"] == "http://usu%40x:cl%3Aave%2F1@proxy.example:8080")
        #expect(almacen.credencialesEnviadas.contains(.credencialHttp))
    }

    @Test("Quitar la credencial conserva la URL del proxy y actualiza su presencia")
    @MainActor
    func quitarCredencialDeProxy() async throws {
        let registro = RegistroDescargas()
        let inicial = #"{"estado":"ok","ajustes":{"proxy_http":"http://proxy.example:8080","proxy_http_credencial":true}}"#
        let final = #"{"estado":"ok","ajustes":{"proxy_http":"http://proxy.example:8080","proxy_http_credencial":false}}"#
        let cliente = BackendCliente(ejecutor: EjecutorDescargas(registro: registro) { orden in
            let json = orden == .descargasAjustes ? inicial : final
            return Self.respuesta(orden, json)
        })
        let almacen = AlmacenAjustesDescargas(cliente: cliente)
        await almacen.cargar()
        #expect(almacen.credencialGuardada(.proxyHttp) == true)

        #expect(await almacen.quitarCredencial(.proxyHttp))

        #expect(almacen.credencialGuardada(.proxyHttp) == false)
        let cuerpo = try #require(await registro.entradas().last ?? nil)
        let objeto = try #require(JSONSerialization.jsonObject(with: cuerpo) as? [String: String])
        #expect(objeto == ["proxy_http": "http://proxy.example:8080"])
        #expect(!String(decoding: cuerpo, as: UTF8.self).contains("usu%40x"))
    }

    @Test("Un mirror no público se rechaza sin llamar al backend")
    func mirrorInvalidoSinEnvio() async throws {
        let registro = RegistroDescargas()
        let cliente = BackendCliente(ejecutor: EjecutorDescargas(registro: registro) { orden in
            Self.respuesta(orden, #"{"version_contrato":1,"estado":"ok","ajustes":{}}"#)
        })
        let almacen = AlmacenAjustesDescargas(cliente: cliente)
        let aceptado = await almacen.aplicarEspejo("http://mirror.example.org")
        #expect(aceptado == false)
        #expect(almacen.errores[.espejo] != nil)
        #expect(await registro.instantanea().isEmpty)
    }

    @Test("Un límite fuera de rango se rechaza en local")
    func limiteFueraDeRango() async {
        let registro = RegistroDescargas()
        let cliente = BackendCliente(ejecutor: EjecutorDescargas(registro: registro) { orden in
            Self.respuesta(orden, #"{"estado":"ok","ajustes":{}}"#)
        })
        let almacen = AlmacenAjustesDescargas(cliente: cliente)
        #expect(await almacen.aplicarLimite("2000") == false)
        #expect(await almacen.aplicarLimite("abc") == false)
        #expect(await registro.instantanea().isEmpty)
    }

    @Test("Un error de validación del backend queda en su campo")
    func errorDelBackendEnSuCampo() async {
        let registro = RegistroDescargas()
        let cliente = BackendCliente(ejecutor: EjecutorDescargas(registro: registro) { orden in
            Self.respuesta(orden, #"{"estado":"error","error":{"codigo":"valor","mensaje":"el proxy no admite ruta"}}"#)
        })
        let almacen = AlmacenAjustesDescargas(cliente: cliente)
        #expect(await almacen.aplicarProxy(.proxyHttp, texto: "http://proxy.example:8080") == false)
        #expect(almacen.errores[.proxyHttp] == "el proxy no admite ruta")
        #expect(almacen.errores[.proxyHttps] == nil)
    }

    // MARK: Pulido: rechazo por la ruta real, distintivo y relectura silenciosa

    @Test("Un rechazo de pausa con rc=1 llega a la vista por el runner real")
    @MainActor
    func rechazoVisibleConRunnerReal() async throws {
        let motivo = "Civitai no admite pausar una descarga en curso"
        let salida = #"{"version_contrato":1,"estado":"error","error":{"codigo":"estado","mensaje":"Civitai no admite pausar una descarga en curso"}}"#
        let proceso = try Self.procesoPrueba(salida: salida, codigo: 1)
        defer { proceso.limpiar() }
        let almacen = AlmacenDescargas(
            cliente: BackendCliente(ejecutor: BackendProcessRunner(configuracion: proceso.configuracion)),
            firmador: FirmaBrida.compartida,
            argumentos: ["app"])
        let fila = try Self.descarga(#"{"id":"16","entrada":"civitai:16014","estado":"descargando","pausable":false}"#)

        await almacen.pausarOReanudar(fila)

        #expect(almacen.avisoTransferencia == motivo)
    }

    @Test("Un error de red real sin semilla deja la cola en error y sin distintivo de demostración")
    @MainActor
    func errorDeRedRealSinDistintivo() async {
        let almacen = AlmacenDescargas(
            cliente: BackendCliente(ejecutor: EjecutorDescargas(registro: RegistroDescargas()) { _ in .failure(.codigoSalida(1)) }),
            firmador: FirmaBrida.compartida,
            argumentos: ["Brida", "--seccion=descargas"])

        await almacen.cargarCola()

        guard case .error = almacen.faseCola else {
            Issue.record("La cola debía quedar en error y quedó en \(almacen.faseCola)")
            return
        }
        // La cabecera de Descargas toma el distintivo de este valor: sin semilla, nunca aparece.
        #expect(!almacen.conSemilla)
    }

    @Test("Con semilla de descargas la cabecera sí declara datos de demostración")
    @MainActor
    func semillaDeDescargasActivaElDistintivo() async {
        let almacen = AlmacenDescargas(
            cliente: BackendCliente(ejecutor: EjecutorDescargas(registro: RegistroDescargas()) { _ in .failure(.codigoSalida(1)) }),
            firmador: FirmaBrida.compartida,
            argumentos: ["Brida", "--seccion=descargas", "--descargas-semilla=real"])

        await almacen.cargarCola()

        #expect(almacen.conSemilla)
        #expect(almacen.faseCola == .listo)
    }

    @Test("El fallo de red simulado no marca la captura como datos de demostración")
    func falloDeRedSimuladoSinDistintivo() {
        #expect(!ArgumentosCaptura.hayDatosDemostracion(en: ["Brida", "--seccion=descargas", "--fallo-red=descargas"]))
        #expect(ArgumentosCaptura.hayDatosDemostracion(en: ["Brida", "--descargas-semilla=real"]))
    }

    @Test("Una relectura silenciosa fallida avisa de forma discreta y conserva la tabla")
    @MainActor
    func relecturaFallidaAvisaSinPerderFilas() async throws {
        let registro = RegistroDescargas()
        let almacen = Self.almacenDescargas(registro: registro) { _ in .failure(.codigoSalida(1)) }
        let fila = try Self.descarga(#"{"id":"r1","entrada":"hf:org/m","estado":"descargando","pausable":true}"#)
        almacen.cola = [fila]
        almacen.faseCola = .listo

        await almacen.refrescarColaSilenciosa()

        #expect(almacen.cola.map(\.id) == ["r1"])
        #expect(almacen.faseCola == .listo)
        #expect(almacen.avisoRelectura != nil)
        #expect(almacen.avisoTransferencia == nil)
    }

    @Test("Una relectura correcta retira el aviso silencioso")
    @MainActor
    func relecturaCorrectaRetiraAviso() async {
        let registro = RegistroDescargas()
        let almacen = Self.almacenDescargas(registro: registro) { orden in Self.respuesta(orden, "[]") }
        almacen.avisoRelectura = "No se pudo actualizar la cola. Ves lo último que se sabía."

        await almacen.refrescarColaSilenciosa()

        #expect(almacen.avisoRelectura == nil)
    }

    @Test("La semilla de capturas abre el campo de credencial solo con su bandera y su semilla")
    func semillaCredencialEnEdicion() {
        let base = ["Brida", "--descargas-semilla=real"]
        #expect(SemillaCapturaAjustesDescargas.campoCredencialEnEdicion(en: base + ["--descargas-credencial=editar"]) == .proxyHttp)
        #expect(SemillaCapturaAjustesDescargas.campoCredencialEnEdicion(en: base) == nil)
        #expect(SemillaCapturaAjustesDescargas.campoCredencialEnEdicion(en: ["Brida", "--descargas-credencial=editar"]) == nil)
        #expect(SemillaCapturaAjustesDescargas.credencialDeMuestra(en: base) == (usuario: "", clave: ""))
        #expect(SemillaCapturaAjustesDescargas.credencialDeMuestra(en: base + ["--descargas-credencial=editar"]).clave.isEmpty == false)
    }
}

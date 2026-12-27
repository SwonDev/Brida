//
//  ServidorMotorControlTests.swift: arrancar, parar y reiniciar servidores de motor
//
//  Las pruebas de almacén usan un doble en memoria con la forma real del backend. La prueba de vía
//  real lanza `modelos-control` con su paquete bajo una carpeta aislada y el motor de prueba: el
//  cliente, el runner y el contrato se ejercitan como en la app. Ninguna prueba toca launchd ni un
//  servicio real.
//

import Darwin
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

nonisolated private func decodifica<T: Decodable>(_ tipo: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(tipo, from: Data(json.utf8))
}

nonisolated private func jsonInstancia(_ nombre: String, activa: Bool, enVuelo: Int = 0) -> String {
    let motor = activa ? "\"llama.cpp\"" : "null"
    return """
    {"instancia":"\(nombre)","nombre":"Nombre \(nombre)","puerto":8790,"servicio":"ai.ejemplo.\(nombre)",\
    "simulada":false,"activa":\(activa),"motor":\(motor),"en_vuelo":\(enVuelo)}
    """
}

/// Doble del cliente: cada respuesta es JSON con la forma que devuelve `modelos-control servidor-motor`.
nonisolated final class ClienteServidoresFalso: ClienteServidoresMotor, @unchecked Sendable {
    var instancias: [String]
    var enVuelo: Int
    var respuestaConfirmar: String?
    private(set) var entradas: [EntradaConfirmarServidorMotor] = []

    init(instancias: [String], enVuelo: Int = 0) {
        self.instancias = instancias
        self.enVuelo = enVuelo
    }

    func estadoServidoresMotor() async throws -> RespuestaEstadoServidorMotor {
        try decodifica(RespuestaEstadoServidorMotor.self, """
        {"version_contrato":1,"estado":"ok","error":null,"instancias":[\(instancias.joined(separator: ","))]}
        """)
    }

    func prepararServidorMotor(accion: AccionServidorMotor, instancia: String) async throws
        -> RespuestaPrepararServidorMotor {
        let activa = instancias.contains { $0.contains("\"instancia\":\"\(instancia)\"") && $0.contains("\"activa\":true") }
        return try decodifica(RespuestaPrepararServidorMotor.self, """
        {"version_contrato":1,"estado":"ok","error":null,"preparacion":{"instancia":"\(instancia)",\
        "nombre":"Nombre \(instancia)","puerto":8790,"servicio":"ai.ejemplo.\(instancia)","simulada":false,\
        "activa":\(activa),"motor":"llama.cpp","en_vuelo":\(enVuelo),"accion":"\(accion.rawValue)",\
        "huella":"h-\(accion.rawValue)"}}
        """)
    }

    func confirmarServidorMotor(_ entrada: EntradaConfirmarServidorMotor) async throws
        -> RespuestaConfirmarServidorMotor {
        entradas.append(entrada)
        let json = respuestaConfirmar ?? """
        {"version_contrato":1,"estado":"ok","error":null,"resultado":{"instancia":"\(entrada.instancia)",\
        "nombre":"Nombre \(entrada.instancia)","puerto":8790,"servicio":null,"simulada":false,"activa":true,\
        "motor":null,"en_vuelo":0,"accion":"\(entrada.accion.rawValue)","cambio":true}}
        """
        return try decodifica(RespuestaConfirmarServidorMotor.self, json)
    }
}

@Suite("Servidores de motor: órdenes y contratos", .estadoDePruebaPropio)
struct ServidorMotorOrdenesTests {
    @Test("Las tres órdenes salen con el argv exacto que acepta el backend")
    func argumentosExactos() {
        #expect(OrdenBackend.servidorMotorEstado.argumentos == ["servidor-motor", "estado", "--json"])
        #expect(OrdenBackend.servidorMotorPreparar(accion: "parar", instancia: "mcode").argumentos
                == ["servidor-motor", "preparar", "parar", "mcode", "--json"])
        #expect(OrdenBackend.servidorMotorConfirmar.argumentos == ["servidor-motor", "confirmar", "--json-stdin"])
    }

    @Test("Solo confirmar lleva stdin, con versión de contrato y tope de 4 KB")
    func stdin() throws {
        #expect(OrdenBackend.servidorMotorConfirmar.usaStdinJSON)
        #expect(OrdenBackend.servidorMotorConfirmar.limiteStdin == 4 * 1024)
        #expect(!OrdenBackend.servidorMotorEstado.usaStdinJSON)
        #expect(!OrdenBackend.servidorMotorPreparar(accion: "arrancar", instancia: "omp").usaStdinJSON)

        let datos = try JSONEncoder().encode(
            EntradaConfirmarServidorMotor(accion: .parar, instancia: "mcode", huella: "h", forzar: true))
        let objeto = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(objeto["version_contrato"] as? Int == 1, "la orden declara el contrato")
        #expect(objeto["forzar"] as? Bool == true)
    }

    @Test("Decodifica el estado real del backend, con su nombre visible")
    func decodificaEstado() throws {
        let respuesta = try decodifica(RespuestaEstadoServidorMotor.self, """
        {"version_contrato":1,"estado":"ok","error":null,"instancias":[\(jsonInstancia("mcode", activa: true, enVuelo: 2))]}
        """)
        #expect(respuesta.instancias?.first?.enVuelo == 2)
        #expect(respuesta.instancias?.first?.activa == true)
        #expect(respuesta.instancias?.first?.nombre == "Nombre mcode")
        #expect(respuesta.error == nil)
    }

    @Test("Un rechazo de confirmar llega como dato, sin campo cambio")
    func decodificaRechazo() throws {
        let respuesta = try decodifica(RespuestaConfirmarServidorMotor.self, """
        {"version_contrato":1,"estado":"error","error":{"codigo":"en_vuelo","mensaje":"hay 2"},
         "resultado":{"instancia":"mcode","nombre":"Nombre mcode","puerto":8790,"servicio":null,
           "simulada":false,"activa":true,"motor":"llama.cpp","en_vuelo":2,"accion":"parar"}}
        """)
        #expect(respuesta.error?.codigo == "en_vuelo")
        #expect(respuesta.resultado?.cambio == nil)
        #expect(respuesta.resultado?.enVuelo == 2)
    }
}

@Suite("Servidores de motor: regla de confirmación", .estadoDePruebaPropio)
struct ReglaControlServidorTests {
    @Test("Arrancar nunca pide confirmación")
    func arrancarNoPide() {
        #expect(!ReglaControlServidorMotor.requiereConfirmacion(accion: .arrancar, enVuelo: 5))
    }

    @Test("Parar o reiniciar pide confirmación solo con peticiones en curso")
    func pararSoloConEnVuelo() {
        #expect(!ReglaControlServidorMotor.requiereConfirmacion(accion: .parar, enVuelo: 0))
        #expect(ReglaControlServidorMotor.requiereConfirmacion(accion: .parar, enVuelo: 1))
        #expect(ReglaControlServidorMotor.requiereConfirmacion(accion: .reiniciar, enVuelo: 3))
    }

    @Test("Una sola petición se lee en singular")
    func singular() {
        #expect(ReglaControlServidorMotor.peticiones(1) == "1 petición")
        #expect(ReglaControlServidorMotor.peticiones(2) == "2 peticiones")
    }
}

@MainActor
@Suite("Servidores de motor: almacén", .estadoDePruebaPropio)
struct AlmacenControlServidoresTests {
    private func primera(_ almacen: AlmacenControlServidores) -> InstanciaServidorMotor {
        almacen.instancias[0]
    }

    @Test("Carga las instancias y pasa a listo")
    func carga() async {
        let almacen = AlmacenControlServidores(cliente: ClienteServidoresFalso(instancias: [jsonInstancia("mcode", activa: true)]))
        await almacen.cargar()
        #expect(almacen.fase == .listo)
        #expect(almacen.instancias.count == 1)
        #expect(almacen.instancias.first?.nombre == "Nombre mcode")
    }

    @Test("Arrancar sin peticiones ejecuta de una vez, con la huella preparada")
    func arrancarDirecto() async {
        let cliente = ClienteServidoresFalso(instancias: [jsonInstancia("omp", activa: false)])
        let almacen = AlmacenControlServidores(cliente: cliente)
        await almacen.cargar()
        await almacen.pedir(.arrancar, instancia: primera(almacen))
        #expect(almacen.pendiente == nil)
        #expect(cliente.entradas.map(\.huella) == ["h-arrancar"])
        #expect(cliente.entradas.first?.forzar == false)
        #expect(cliente.entradas.first?.versionContrato == 1)
        #expect(almacen.avisoEsError == false)
        #expect(almacen.enCurso == nil)
    }

    @Test("Parar con peticiones en curso deja la confirmación pendiente sin actuar")
    func pararConEnVueloPide() async {
        let cliente = ClienteServidoresFalso(instancias: [jsonInstancia("mcode", activa: true, enVuelo: 2)], enVuelo: 2)
        let almacen = AlmacenControlServidores(cliente: cliente)
        await almacen.cargar()
        await almacen.pedir(.parar, instancia: primera(almacen))
        #expect(almacen.pendiente == ConfirmacionServidorMotor(accion: .parar, instancia: "mcode",
                                                               nombre: "Nombre mcode",
                                                               enVuelo: 2, huella: "h-parar"))
        #expect(cliente.entradas.isEmpty)
    }

    @Test("Confirmar la pendiente envía forzar y limpia la confirmación")
    func confirmarPendiente() async {
        let cliente = ClienteServidoresFalso(instancias: [jsonInstancia("mcode", activa: true, enVuelo: 2)], enVuelo: 2)
        let almacen = AlmacenControlServidores(cliente: cliente)
        await almacen.cargar()
        await almacen.pedir(.parar, instancia: primera(almacen))
        let aceptada = almacen.aceptarPendiente()
        #expect(aceptada?.enVuelo == 2)
        if let aceptada { await almacen.ejecutarAceptada(aceptada) }
        #expect(almacen.pendiente == nil)
        #expect(cliente.entradas.first?.forzar == true)
        #expect(cliente.entradas.first?.accion == .parar)
    }

    @Test("Cancelar la confirmación no envía nada")
    func cancelar() async {
        let cliente = ClienteServidoresFalso(instancias: [jsonInstancia("mcode", activa: true, enVuelo: 1)], enVuelo: 1)
        let almacen = AlmacenControlServidores(cliente: cliente)
        await almacen.cargar()
        await almacen.pedir(.reiniciar, instancia: primera(almacen))
        almacen.cancelarPendiente()
        #expect(almacen.pendiente == nil)
        #expect(cliente.entradas.isEmpty)
    }

    @Test("Un rechazo por huella se muestra como aviso de error")
    func rechazoHuella() async {
        let cliente = ClienteServidoresFalso(instancias: [jsonInstancia("omp", activa: false)])
        cliente.respuestaConfirmar = """
        {"version_contrato":1,"estado":"error","error":{"codigo":"huella","mensaje":"cambió"},"resultado":null}
        """
        let almacen = AlmacenControlServidores(cliente: cliente)
        await almacen.cargar()
        await almacen.pedir(.arrancar, instancia: primera(almacen))
        #expect(almacen.avisoEsError)
        #expect(almacen.aviso == "El estado cambió desde que se preparó. Vuelve a intentarlo.")
    }

    @Test("Sin cambio, el aviso dice que ya estaba así y no que se hizo")
    func sinCambio() async {
        let cliente = ClienteServidoresFalso(instancias: [jsonInstancia("omp", activa: false)])
        cliente.respuestaConfirmar = """
        {"version_contrato":1,"estado":"ok","error":null,"resultado":{"instancia":"omp","nombre":"Nombre omp",\
        "puerto":8790,"servicio":null,"simulada":false,"activa":false,"motor":null,"en_vuelo":0,\
        "accion":"parar","cambio":false}}
        """
        let almacen = AlmacenControlServidores(cliente: cliente)
        await almacen.cargar()
        await almacen.pedir(.parar, instancia: primera(almacen))
        #expect(almacen.avisoEsError == false)
        #expect(almacen.aviso == "Nombre omp ya estaba parado.")
    }

    @Test("Un error de stdin del runner dice su causa, no un texto genérico")
    func errorDeRunner() {
        let texto = AlmacenControlServidores.texto(RunnerError.stdinNoEsJSON)
        #expect(texto.contains("no pudo enviar la orden"))
        #expect(!texto.contains("No se pudo completar la acción"))
    }
}

/// Vía real: `modelos-control` con el paquete bajo prueba, en una carpeta aislada y con el motor
/// simulado. Es la misma cadena que usa la app (BackendCliente → BackendProcessRunner → CLI).
@Suite("Servidores de motor: vía real contra el CLI", .estadoDePruebaPropio)
struct ServidoresMotorViaRealTests {
    // Si faltan los binarios, la cadena real no se puede montar con el árbol vivo: se omite de forma
    // visible, no en silencio.
    @Test("Preparar y confirmar arrancan y paran el motor simulado por la cadena real",
          .disabled(if: ProcessInfo.processInfo.environment["FUSION_CONTROL"] != nil,
                    "fusión en curso: se ejecuta tras promover el backend"),
          .enabled(if: EntornoRealServidorMotor.paqueteDisponible,
                   "falta backend/gestor_modelos o backend/bin con modelos-control y mcode-servidor en el repo o el borrador; no se lee ~/.local"))
    func prepararConfirmarParar() async throws {
        let entorno = try #require(await EntornoRealServidorMotor.preparar(),
            "sin paquete del gestor, BRIDA_TMP o puerto de prueba libre: la vía real no se omite")
        defer { entorno.limpiar() }

        let cliente = BackendCliente(ejecutor: BackendProcessRunner(configuracion: .init(
            binario: entorno.control,
            entornoBase: entorno.entorno,
            limiteTiempo: .seconds(40),
            reenviaAislamientoPrueba: true)))

        let estadoInicial = try await cliente.estadoServidoresMotor()
        #expect(estadoInicial.error == nil)
        #expect(estadoInicial.instancias?.map(\.instancia) == ["simulado"], "en pruebas no se listan servicios reales")
        #expect(estadoInicial.instancias?.first?.activa == false)
        #expect(estadoInicial.instancias?.first?.nombre == "Motor de prueba")

        let arranque = try await cliente.prepararServidorMotor(accion: .arrancar, instancia: "simulado")
        let huella = try #require(arranque.preparacion?.huella)
        let confirmado = try await cliente.confirmarServidorMotor(
            EntradaConfirmarServidorMotor(accion: .arrancar, instancia: "simulado", huella: huella, forzar: false))
        #expect(confirmado.error == nil)
        #expect(confirmado.resultado?.cambio == true)
        let trasArranque = try await cliente.estadoServidoresMotor()
        #expect(trasArranque.instancias?.first?.activa == true,
                "log del motor simulado: \(entorno.diagnosticoLog)")

        let parada = try await cliente.prepararServidorMotor(accion: .parar, instancia: "simulado")
        let huellaParada = try #require(parada.preparacion?.huella)
        let parado = try await cliente.confirmarServidorMotor(
            EntradaConfirmarServidorMotor(accion: .parar, instancia: "simulado", huella: huellaParada, forzar: false))
        #expect(parado.error == nil)
        let trasParar = try await cliente.estadoServidoresMotor()
        #expect(trasParar.instancias?.first?.activa == false)
    }

    @Test("La vía real delega el candado en el resolvedor único y un override de red falla igual")
    func viaRealDelegaResolvedorUnico() {
        let entorno = ["BRIDA_PUERTO_LOCK_DIR": "/Volumes/__volumen_sintetico__/tmp/candados-red01"]
        let sonda: @Sendable (String) -> Bool? = { _ in false }
        let viaReal = EntornoRealServidorMotor.resolucionCandados(entorno: entorno, sonda: sonda)
        let comun = BloquePuertosSwift.resolverCarpetaCandados(entorno: entorno, sonda: sonda)
        #expect(viaReal.error?.contains("volumen de red") == true)
        #expect(viaReal == comun, "la vía real no comparte el contrato del resolvedor único")
    }

    @Test("preparar() rechaza una carpeta de candado 0755 y un enlace, sin tocarlas")
    func prepararRechazaCandadoInseguro() async throws {
        let base = try carpetaDePrueba("test-preparar")
        defer { try? FileManager.default.removeItem(atPath: base) }

        let abierta = base + "/abierta"
        try FileManager.default.createDirectory(
            atPath: abierta, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o755])
        let real = base + "/real"
        let enlace = base + "/enlace"
        try FileManager.default.createDirectory(
            atPath: real, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        try FileManager.default.createSymbolicLink(atPath: enlace, withDestinationPath: real)

        let sonda: @Sendable (String) -> Bool? = { _ in true }

        // Carpeta existente con permisos abiertos: preparar() no la usa ni la corrige.
        let conAbierta = await EntornoRealServidorMotor.preparar(
            entorno: ["BRIDA_TMP": base, "BRIDA_PUERTO_LOCK_DIR": abierta], sonda: sonda)
        #expect(conAbierta == nil)
        let modo = try FileManager.default.attributesOfItem(atPath: abierta)[.posixPermissions] as? NSNumber
        #expect(modo?.intValue == 0o755, "la carpeta 0755 se corrigió en silencio")
        #expect(!FileManager.default.fileExists(atPath: abierta + "/bloque-9390.lock"))

        // Carpeta configurada mediante un enlace: se rechaza el enlace y el destino queda intacto.
        let conEnlace = await EntornoRealServidorMotor.preparar(
            entorno: ["BRIDA_TMP": base, "BRIDA_PUERTO_LOCK_DIR": enlace], sonda: sonda)
        #expect(conEnlace == nil)
        var info = stat()
        #expect(lstat(enlace, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK,
                "el enlace se sustituyó o se siguió")
        #expect(!FileManager.default.fileExists(atPath: real + "/bloque-9390.lock"))

        // Control: con una carpeta 0700 válida, preparar() sí llega a abrir el candado. Sin este caso,
        // la prueba no distinguiría el rechazo por permisos de un fallo posterior del entorno.
        let valida = base + "/valida"
        try FileManager.default.createDirectory(
            atPath: valida, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        if let entornoValido = await EntornoRealServidorMotor.preparar(
            entorno: ["BRIDA_TMP": base, "BRIDA_PUERTO_LOCK_DIR": valida], sonda: sonda) {
            entornoValido.limpiar()
        }
        #expect(FileManager.default.fileExists(atPath: valida + "/bloque-9390.lock"),
                "la carpeta válida no llegó a la apertura del candado: la prueba no discrimina")
    }
}

/// Contador de llamadas de un gancho de prueba (el gancho es un cierre escapable).
nonisolated final class ContadorGancho: @unchecked Sendable {
    var n = 0
    /// Identidad (dispositivo, inodo, modo, tamaño) del objeto que el gancho creó; se toma justo después de crearlo.
    var identidad: String?
}

/// Identidad de un objeto del sistema de archivos (dispositivo, inodo, modo y tamaño), para comprobar que no se tocó.
nonisolated private func identidadObjeto(_ ruta: String) -> String? {
    var info = stat()
    guard lstat(ruta, &info) == 0 else { return nil }
    return "\(info.st_dev):\(info.st_ino):\(String(info.st_mode & 0o7777, radix: 8)):\(info.st_size)"
}

/// Carrera de creación y archivo en la ruta del candado. Son pruebas de rechazo: `preparar()` falla antes de
/// copiar el paquete instalado, así que no leen la Brida del usuario.
@Suite("Candado de servidor: carrera de creación y archivo en la ruta", .estadoDePruebaPropio)
struct CarrerasCandadoPrepararTests {
    private let sonda: @Sendable (String) -> Bool? = { _ in true }

    @Test("Un archivo regular en la ruta del candado se rechaza y no se toca")
    func archivoRegularSeRechaza() async throws {
        let base = try carpetaDePrueba("carrera-archivo")
        defer { try? FileManager.default.removeItem(atPath: base) }
        let archivo = base + "/candado-es-archivo"
        try Data("contenido".utf8).write(to: URL(fileURLWithPath: archivo))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: archivo)
        let antes = try #require(identidadObjeto(archivo))

        // Con 0700 el único motivo posible es que no es un directorio: el helper lo dice con ese texto.
        let motivo = BloquePuertosSwift.prepararCarpetaCompartida(archivo)
        try #require(motivo?.contains("no es un directorio") == true, "motivo: \(motivo ?? "ninguno")")

        let conArchivo = await EntornoRealServidorMotor.preparar(
            entorno: ["BRIDA_TMP": base, "BRIDA_PUERTO_LOCK_DIR": archivo], sonda: sonda)
        #expect(conArchivo == nil)
        #expect(identidadObjeto(archivo) == antes, "el archivo cambió de inodo, modo o tamaño")
        #expect(try String(contentsOfFile: archivo, encoding: .utf8) == "contenido", "el contenido cambió")
    }

    @Test("Un directorio 0755 que otro proceso crea entre lstat y createDirectory se rechaza sin tocarlo")
    func carreraConDirectorioAbiertoSeRechaza() async throws {
        let base = try carpetaDePrueba("carrera-dir-abierto")
        defer { try? FileManager.default.removeItem(atPath: base) }
        let candado = base + "/candado"
        #expect(identidadObjeto(candado) == nil, "la ruta objetivo ya existía antes de la llamada")

        let gancho = ContadorGancho()
        let rival: () -> Void = {
            gancho.n += 1
            try? FileManager.default.createDirectory(
                atPath: candado, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
            chmod(candado, 0o755)
            gancho.identidad = identidadObjeto(candado)
        }
        let motivo = BloquePuertosSwift.prepararCarpetaCompartida(candado, antesDeCrear: rival)
        #expect(gancho.n == 1, "el gancho se ejecutó \(gancho.n) veces; la prueba no llegó a la carrera")
        // `#require`: si el helper no rechaza, la prueba se para aquí y no llega a `preparar()` (que copiaría el paquete instalado).
        try #require(motivo?.contains("0700") == true, "motivo: \(motivo ?? "ninguno")")
        let antes = try #require(identidadObjeto(candado))
        #expect(antes.contains(":755:"), "el directorio rival cambió de modo: \(antes)")
        #expect(antes == gancho.identidad, "el directorio rival se sustituyó por otro objeto: \(antes) != \(gancho.identidad ?? "ninguna")")

        // Con la vía real: la misma carrera, con un candado nuevo.
        let otro = base + "/candado-real"
        let ganchoReal = ContadorGancho()
        let conGancho = await EntornoRealServidorMotor.preparar(
            entorno: ["BRIDA_TMP": base, "BRIDA_PUERTO_LOCK_DIR": otro], sonda: sonda,
            antesDeCrearCandado: {
                ganchoReal.n += 1
                try? FileManager.default.createDirectory(
                    atPath: otro, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
                chmod(otro, 0o755)
                ganchoReal.identidad = identidadObjeto(otro)
            })
        #expect(conGancho == nil)
        #expect(ganchoReal.n == 1, "el gancho de preparar() se ejecutó \(ganchoReal.n) veces")
        #expect(identidadObjeto(otro)?.contains(":755:") == true, "el directorio 0755 se corrigió o se reemplazó")
        #expect(identidadObjeto(otro) == ganchoReal.identidad, "el directorio rival de la vía real se sustituyó")
        #expect(!FileManager.default.fileExists(atPath: otro + "/bloque-9390.lock"),
                "se creó el candado en un directorio ajeno")
    }

    @Test("Un archivo que otro proceso crea en la carrera se rechaza y conserva su contenido")
    func carreraConArchivoSeRechaza() async throws {
        let base = try carpetaDePrueba("carrera-archivo-carrera")
        defer { try? FileManager.default.removeItem(atPath: base) }
        // En el helper el motivo es el tipo de objeto: sin esa guarda, `open` fallaría igualmente (ENOTDIR) y
        // `preparar()` devolvería nil sin que la prueba lo notara. Se comprueba el motivo en el helper.
        let aparte = base + "/candado-helper"
        let motivo = BloquePuertosSwift.prepararCarpetaCompartida(aparte, antesDeCrear: {
            try? Data("intruso".utf8).write(to: URL(fileURLWithPath: aparte))
            chmod(aparte, 0o600)
        })
        try #require(motivo?.contains("no es un directorio") == true, "motivo: \(motivo ?? "ninguno")")

        let candado = base + "/candado"
        let gancho = ContadorGancho()
        let conIntruso = await EntornoRealServidorMotor.preparar(
            entorno: ["BRIDA_TMP": base, "BRIDA_PUERTO_LOCK_DIR": candado], sonda: sonda,
            antesDeCrearCandado: {
                gancho.n += 1
                try? Data("intruso".utf8).write(to: URL(fileURLWithPath: candado))
                chmod(candado, 0o600)
                gancho.identidad = identidadObjeto(candado)
            })
        #expect(conIntruso == nil)
        #expect(gancho.n == 1, "el gancho se ejecutó \(gancho.n) veces; la prueba no llegó a la carrera")
        let antes = try #require(identidadObjeto(candado))
        #expect(antes.contains(":600:"), "el archivo cambió de modo: \(antes)")
        #expect(antes == gancho.identidad, "el archivo rival se sustituyó por otro objeto: \(antes) != \(gancho.identidad ?? "ninguna")")
        #expect(try String(contentsOfFile: candado, encoding: .utf8) == "intruso", "el contenido cambió")
        #expect(!FileManager.default.fileExists(atPath: candado + "/bloque-9390.lock"))
    }

    @Test("Un enlace simbólico en la ruta del candado se rechaza por preparar() sin seguirlo")
    func enlaceSeRechazaPorPreparar() async throws {
        let base = try carpetaDePrueba("carrera-enlace")
        defer { try? FileManager.default.removeItem(atPath: base) }
        let real = base + "/real"
        try FileManager.default.createDirectory(
            atPath: real, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let enlace = base + "/enlace"
        try FileManager.default.createSymbolicLink(atPath: enlace, withDestinationPath: real)
        let antes = try #require(identidadObjeto(enlace))

        let conEnlace = await EntornoRealServidorMotor.preparar(
            entorno: ["BRIDA_TMP": base, "BRIDA_PUERTO_LOCK_DIR": enlace], sonda: sonda)
        #expect(conEnlace == nil)
        #expect(identidadObjeto(enlace) == antes, "el enlace cambió al rechazarlo")
        #expect(!FileManager.default.fileExists(atPath: real + "/bloque-9390.lock"),
                "se siguió el enlace y se creó el candado en el destino")
    }

    @Test("Control: sin carrera, la misma llamada crea la carpeta 0700 una sola vez")
    func controlSinCarrera() throws {
        let base = try carpetaDePrueba("carrera-control")
        defer { try? FileManager.default.removeItem(atPath: base) }
        let carpeta = base + "/valida"
        let gancho = ContadorGancho()
        #expect(BloquePuertosSwift.prepararCarpetaCompartida(carpeta, antesDeCrear: { gancho.n += 1 }) == nil)
        #expect(gancho.n == 1, "el gancho se ejecutó \(gancho.n) veces")
        #expect(identidadObjeto(carpeta)?.contains(":700:") == true)
    }
}

/// Prepara la vía real sin tocar el estado del usuario: superposición del paquete canónico con los
/// archivos probados dentro de `BRIDA_TMP/pruebas-gestor/`, bloque de puertos propio y motor simulado.
nonisolated struct EntornoRealServidorMotor {
    // Bloque propio de diez puertos (los ajustes de motor usan 8890-8899, ver AjustesMotorTests):
    // compartir el rango con otra suite deja el puerto libre entre la sonda y el arranque del motor,
    // y el backend ve un estado cambiado antes de la huella (fallo intermitente en la suite
    // completa).
    private static let bloquePruebaBase = 9390
    let control: URL
    let entorno: [String: String]
    private let sandbox: URL
    /// Cerrojo entre procesos del bloque 9390-9399: se toma al preparar y se suelta al limpiar.
    private let bloque: BloquePuertosSwift

    var diagnosticoLog: String {
        ["log", "err"].map { tipo in
            let ruta = sandbox.appendingPathComponent("estado/servidor-simulado.\(tipo)")
            return (try? String(contentsOf: ruta, encoding: .utf8)) ?? "(sin \(tipo))"
        }.joined(separator: "\n")
    }

    /// `true` si hay paquete y binarios del repositorio para la vía real (ver `paqueteDelGestor`).
    static var paqueteDisponible: Bool { paqueteDelGestor() != nil }

    /// `antesDeCrearCandado` es solo de pruebas: llega hasta `prepararCarpetaCompartida` para simular una carrera.
    static func preparar(
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        sonda: @Sendable (String) -> Bool? = localidadPorStatfs,
        antesDeCrearCandado: (() -> Void)? = nil
    ) async -> EntornoRealServidorMotor? {
        let resolucionTemporal = BloquePuertosSwift.resolverRaizTemporalPruebas(entorno: entorno, sonda: sonda)
        guard resolucionTemporal.error == nil else { return nil }
        let tmp = resolucionTemporal.ruta
        // El candado del bloque 9390-9399 es el de toda la máquina (el mismo que el backend y las
        // demás suites): se toma el bloque entero antes de sondear un puerto y se suelta al limpiar,
        // así dos ejecuciones no eligen el mismo puerto entre la sonda y el arranque del motor.
        // La carpeta se prepara solo por la vía estricta del candado (0700, directorio real del
        // usuario, sin enlaces): aquí no se crea con un `createDirectory` que ignore el error.
        let resolucionCandado = resolucionCandados(entorno: entorno, sonda: sonda)
        guard resolucionCandado.error == nil else { return nil }
        let carpetaCandado = resolucionCandado.ruta
        let bloque: BloquePuertosSwift
        do {
            bloque = try await BloquePuertosSwift.reservar(base: bloquePruebaBase, esperaSegundos: 30,
                                                            carpeta: carpetaCandado,
                                                            antesDeCrear: antesDeCrearCandado)
        } catch {
            return nil
        }
        guard let (lib, bin) = paqueteDelGestor(), let puerto = puertoLibre() else {
            bloque.liberar()
            return nil
        }

        let sandbox = URL(fileURLWithPath: tmp)
            .appendingPathComponent("pruebas-gestor/aislados/r417-swift-\(getpid())-\(UUID().uuidString.prefix(6))")
        let servidorSimulado: URL
        do {
            servidorSimulado = try prepararBinarioServidorSimulado(
                origen: URL(fileURLWithPath: bin).appendingPathComponent("mcode-servidor"), en: sandbox)
        } catch {
            retirarSandbox(sandbox)
            bloque.liberar()
            return nil
        }
        // HOME aislado: `mcode-servidor` inserta `$HOME/.local/lib` al arrancar el motor de prueba, así que
        // ese HOME tiene su propio paquete y el hijo nunca importa el del usuario.
        let casa = sandbox.appendingPathComponent("home")
        let libCopia = casa.appendingPathComponent(".local/lib")
        do {
            try FileManager.default.createDirectory(at: libCopia, withIntermediateDirectories: true)
            // El paquete sale del backend del repositorio (`paqueteDelGestor`), nunca de ~/.local: se copia entero
            // al sandbox, así que el hijo solo ve los `.py` de esta prueba.
            let destino = libCopia.appendingPathComponent("gestor_modelos")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: lib), to: destino)
            guard FileManager.default.fileExists(atPath: destino.appendingPathComponent("servidor_motor_control.py").path)
            else {
                retirarSandbox(sandbox)
                bloque.liberar()
                return nil
            }
            let entorno = [
                "HOME": casa.path,
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                "BRIDA_TMP": tmp,
                "GESTOR_PRUEBA": sandbox.path,
                "GESTOR_LIB": libCopia.path,
                "GESTOR_SERVIDOR_SIMULADO_BIN": servidorSimulado.path,
                "GESTOR_SIMULADO_PUERTO": String(puerto),
                "GESTOR_PUERTOS_PRUEBA_BASE": String(bloquePruebaBase),
                // Sin esto pregunta por la GPU a `system_profiler`, que en un Mac virtual tarda más que el plazo de arranque.
                "BRIDA_HARDWARE_GPU": "40,metal4",
            ]
            return EntornoRealServidorMotor(control: URL(fileURLWithPath: bin).appendingPathComponent("modelos-control"),
                                            entorno: entorno, sandbox: sandbox, bloque: bloque)
        } catch {
            retirarSandbox(sandbox)
            bloque.liberar()
            return nil
        }
    }

    func limpiar() {
        let pidfile = sandbox.appendingPathComponent("estado/servidor-simulado.pid")
        if let texto = try? String(contentsOf: pidfile, encoding: .utf8), let pid = Int32(texto.trimmingCharacters(in: .whitespaces)) {
            kill(pid, SIGTERM)
            if !esperarMuerteDeProceso(pid) {
                kill(pid, SIGKILL)
                if !esperarMuerteDeProceso(pid) {
                    Issue.record("el servidor simulado \(pid) sigue activo después de SIGKILL")
                }
            }
        }
        Self.retirarSandbox(sandbox)
        bloque.liberar()
    }

    private static func retirarSandbox(_ sandbox: URL) {
        do {
            try FileManager.default.removeItem(at: sandbox)
        } catch {
            if FileManager.default.fileExists(atPath: sandbox.path) {
                Issue.record("No se pudo retirar el sandbox del servidor simulado: \(error)")
            }
        }
    }

    /// `(paquete, bin)` del gestor: los de las variables de fusión si están definidas y, si no, los de `backend/`
    /// junto a estas pruebas (repo o borrador); nunca ~/.local. `paquete` es la carpeta que contiene los `.py`.
    /// `nil` si falta una pieza imprescindible; la vía real entonces se omite con motivo.
    static func paqueteDelGestor() -> (String, String)? {
        let raiz = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        // FUSION_LIB y FUSION_CONTROL señalan otra biblioteca y otro CLI a la prueba.
        var candidatos: [(String, String)] = []
        let entorno = ProcessInfo.processInfo.environment
        if let lib = entorno["FUSION_LIB"], !lib.isEmpty, let control = entorno["FUSION_CONTROL"], !control.isEmpty {
            candidatos.append(((lib as NSString).appendingPathComponent("gestor_modelos"),
                               (control as NSString).deletingLastPathComponent))
        }
        candidatos += [
            (raiz.appendingPathComponent("backend/gestor_modelos").path,
             raiz.appendingPathComponent("backend/bin").path),
        ]
        for (paquete, bin) in candidatos {
            guard FileManager.default.fileExists(atPath: paquete + "/servidor_motor_control.py"),
                  FileManager.default.isExecutableFile(atPath: bin + "/modelos-control"),
                  FileManager.default.isExecutableFile(atPath: bin + "/mcode-servidor") else { continue }
            return (paquete, bin)
        }
        return nil
    }

    /// Copia el servidor real del repo a la carpeta temporal y fija el intérprete Python del arnés en el shebang.
    /// El runner de la app usa un PATH cerrado que incluye Python del sistema 3.9; el backend actual necesita el
    /// Python elegido por el arnés. El código ejecutado sigue siendo el del CLI del repo y la copia se limpia con
    /// el sandbox de esta suite.
    static func prepararBinarioServidorSimulado(origen: URL, en sandbox: URL) throws -> URL {
        guard let python = ProcessInfo.processInfo.environment["PATH"]?
            .split(separator: ":")
            .map({ URL(fileURLWithPath: String($0), isDirectory: true).appendingPathComponent("python3") })
            .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let contenido = try String(contentsOf: origen, encoding: .utf8)
        guard let salto = contenido.firstIndex(of: "\n") else { throw CocoaError(.fileReadCorruptFile) }
        let destino = sandbox.appendingPathComponent("mcode-servidor-prueba")
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        let corregido = "#!\(python.path)\n" + contenido[contenido.index(after: salto)...]
        try Data(corregido.utf8).write(to: destino)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: destino.path)
        return destino
    }

    /// Resolución del candado de la vía real: delega en el resolvedor único de `BloquePuertosSwift`, para
    /// que un `BRIDA_PUERTO_LOCK_DIR` de red falle igual que en la reserva común y no se elija en silencio
    /// otra carpeta. La vía real no mantiene un resolvedor paralelo.
    static func resolucionCandados(
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        sonda: @Sendable (String) -> Bool? = localidadPorStatfs
    ) -> BloquePuertosSwift.ResolucionCarpetaPuertos {
        BloquePuertosSwift.resolverCarpetaCandados(entorno: entorno, sonda: sonda)
    }

    /// Un puerto del bloque dedicado (`bloquePruebaBase`) en el que nadie escuche ahora.
    private static func puertoLibre() -> Int? {
        for puerto in stride(from: bloquePruebaBase + 9, through: bloquePruebaBase, by: -1) {
            let descriptor = socket(AF_INET, SOCK_STREAM, 0)
            guard descriptor >= 0 else { continue }
            defer { close(descriptor) }
            var direccion = sockaddr_in()
            direccion.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            direccion.sin_family = sa_family_t(AF_INET)
            direccion.sin_port = in_port_t(UInt16(puerto).bigEndian)
            direccion.sin_addr.s_addr = inet_addr("127.0.0.1")
            let libre = withUnsafePointer(to: &direccion) { puntero in
                puntero.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
                }
            }
            if libre { return puerto }
        }
        return nil
    }
}

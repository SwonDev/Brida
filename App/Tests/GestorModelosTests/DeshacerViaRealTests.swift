//
//  DeshacerViaRealTests.swift — vía real de mover modelo y perfiles
//
//  Usa `BackendCliente` sobre un ejecutor que devuelve las respuestas JSON del
//  contrato del backend, y registra las órdenes enviadas. Así se comprueba el
//  camino real del almacén (no un doble de la pila) hasta el backend.
//

import Foundation
import Darwin
import CryptoKit
import Testing
@testable import GestorModelos
import GestorModelosCore

private actor ContadorSec {
    var valor = 0
    func siguiente() -> Int { defer { valor += 1 }; return valor }
}

private actor RegistroOrdenesDeshacer {
    private(set) var entradas: [(OrdenBackend, [String: Any])] = []
    func anotar(_ orden: OrdenBackend, _ datos: Data?) {
        let json = datos.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        entradas.append((orden, json))
    }
    func destinos() -> [String] { entradas.compactMap { $0.1["destino"] as? String } }
    func cantidad(_ orden: OrdenBackend) -> Int { entradas.filter { $0.0 == orden }.count }
    func total() -> Int { entradas.count }
}

/// Devuelve, en orden, las respuestas del backend y anota cada orden recibida.
private struct EjecutorAnotador: EjecutorBackend, Sendable {
    let respuestas: [String]
    let registro: RegistroOrdenesDeshacer
    private let indice = ContadorSec()

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        await registro.anotar(orden, jsonStdin)
        let n = await indice.siguiente()
        let texto = respuestas[min(n, respuestas.count - 1)]
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(texto.utf8))
    }
}

private func sobreGestion(_ operacion: String, _ datos: String) -> String {
    """
    {"version_contrato": 1, "estado": "ok", "operacion": "\(operacion)", "error": null, "datos": \(datos)}
    """
}

private func impactoMover(raiz: String, destino: String, token: String) -> String {
    """
    {"id": "modelo-r604", "operacion": "mover", "modo": null, "raiz": "\(raiz)", "protegido": false,
     "bytes_total": 1024, "bytes_liberables": 0, "archivos_n": 1, "compartidos": [],
     "unidades": [{"tipo": "carpeta", "ruta": "\(raiz)", "revision": null, "exclusiva": true, "archivos_n": 1}],
     "excluidas": [], "consumidores": {"motores": [], "harnesses": [], "configuraciones": [],
     "modelos": [], "cargado": false, "trabajando": false}, "bloqueos": [], "reciclar": [],
     "borrar_n": 0, "conservar_n": 1, "requiere_nombre": false,
     "destino": {"ruta": "\(destino)", "paquete": null, "libre": null, "total": null,
     "necesario": null, "ya_copiado": null, "reanuda": false, "mismo_volumen": true, "piezas": []},
     "paquete": null, "motor": null, "token": "\(token)", "expira_en": "2030-01-01T00:00:00Z"}
    """
}

private let inventarioR604 = """
{"bytes_total": 1024, "volumen": {"ruta": "/sandbox/AI", "total": null, "libre": null},
 "modelos": [{"id": "modelo-r604", "bytes_total": 1024, "bytes_liberables": 0, "protegido": false}],
 "nota": null}
"""

private func trabajoR604(_ job: String) -> String {
    """
    {"version_contrato": 1, "job_id": "\(job)", "tipo": "mover", "estado": "completado",
     "paso": null, "progreso": null, "cancelable": false, "id_modelo": "modelo-r604", "error": null}
    """
}

private func inicioR604(_ job: String) -> String {
    sobreGestion("mover", "{\"id\": \"modelo-r604\", \"job_id\": \"\(job)\", \"tipo\": \"mover\"}")
}

private let perfilesJsonR604 = """
{"version_contrato": 1, "estado": "ok", "error": null, "perfiles":
 [{"id": "modelo-r604", "nombre": "Modelo R6", "motor": "omlx", "modalidad": "texto",
   "perfil": {"temperatura": 0.2, "top_p": 0.9, "top_k": 0, "repeticion": 1.0, "min_p": 0.0,
   "semilla": -1, "presencia": 0.0, "frecuencia": 0.0, "contexto": 32768, "max_tokens": 4096,
   "sistema": "", "plantilla": "", "origen_plantilla": "motor", "origen": "recomendado",
   "origen_contexto": "recomendado", "motor": "omlx", "contexto_modelo": 32768},
   "personalizado": false, "activo": false}],
 "presets": [], "limites": {}, "descartados": []}
"""

private func perfilGuardadoJson(_ temperatura: Double) -> String {
    """
    {"version_contrato": 1, "estado": "ok", "error": null, "perfil":
     {"temperatura": \(temperatura), "top_p": 0.9, "top_k": 0, "repeticion": 1.0, "min_p": 0.0,
      "semilla": -1, "presencia": 0.0, "frecuencia": 0.0, "contexto": 32768, "max_tokens": 4096,
      "sistema": "", "plantilla": "", "origen_plantilla": "motor", "origen": "manual",
      "origen_contexto": "recomendado", "motor": "omlx", "contexto_modelo": 32768}}
    """
}

@Suite("Vía real de mover y perfiles", .serialized, .estadoDePruebaPropio)
struct DeshacerViaRealTests {
    /// Raíz temporal del arnés, fuera de `/private` para conservar la forma de ruta del contrato, y de `/Volumes`: el
    /// servicio daría por desconectado un disco que la prueba no declara.
    private static let tmpArnes = baseTemporal().resolvingSymlinksInPath().path

    @Test("Mover modelo deshace y rehace en el backend, verificando la ubicación antes de cada paso")
    func moverModeloViaReal() async throws {
        let origen = "/sandbox/AI/antes"
        let carpetaOrigen = "/sandbox/AI"
        let destino = "/sandbox/AI/despues"
        let unidadDestino = "/sandbox/AI/despues/antes"
        let registro = RegistroOrdenesDeshacer()
        let ejecutor = EjecutorAnotador(respuestas: [
            sobreGestion("inventario", inventarioR604),                                        // carga
            inicioR604("job-ida"),                                      // confirmar: inicia el trabajo
            trabajoR604("job-ida"),
            sobreGestion("inventario", inventarioR604),                                        // tras confirmar
            sobreGestion("impacto", impactoMover(raiz: unidadDestino, destino: carpetaOrigen, token: "tok-vuelta")), // deshacer
            inicioR604("job-vuelta"),
            trabajoR604("job-vuelta"),
            sobreGestion("inventario", inventarioR604),
            sobreGestion("impacto", impactoMover(raiz: origen, destino: destino, token: "tok-ida2")),   // rehacer
            inicioR604("job-ida2"),
            trabajoR604("job-ida2"),
            sobreGestion("inventario", inventarioR604),
        ], registro: registro)
        let pila = PilaDeshacer()
        let gestion = AlmacenGestion(cliente: BackendCliente(ejecutor: ejecutor), deshacer: pila)
        await gestion.cargarInventario()

        let decodificador = JSONDecoder()
        decodificador.keyDecodingStrategy = .convertFromSnakeCase
        let impacto = try #require(
            try decodificador.decode(SobreGestion<ImpactoGestion>.self,
                from: Data(sobreGestion("impacto", impactoMover(raiz: origen, destino: destino,
                                                                token: "tok-ida")).utf8)).datos)
        let solicitud = SolicitudGestionModelo(operacion: .mover, modeloId: "modelo-r604",
                                               nombre: "Modelo R6", modo: nil, destino: destino,
                                               paquete: nil, impacto: impacto)
        await gestion.confirmar(solicitud)
        #expect(gestion.resultado?.correcto == true)
        #expect(pila.conteoDeshacer == 1)
        #expect(pila.tituloDeshacer == "Deshacer mover modelo")
        #expect(pila.tipoDeshacer == .mover)

        #expect(await pila.deshacer())
        #expect(gestion.resultado?.correcto == true)
        #expect(await registro.destinos().last == carpetaOrigen)

        #expect(await pila.rehacer())
        #expect(await registro.destinos().last == destino)
        #expect(pila.conteoDeshacer == 1)
    }

    @Test("Mover no tiene efecto si el backend confirma que el modelo ya no está donde se esperaba")
    func moverSinPrecheckNoTocaDisco() async throws {
        let registro = RegistroOrdenesDeshacer()
        // La comprobación informa de otra raíz: no se debe iniciar ningún trabajo.
        let ejecutor = EjecutorAnotador(respuestas: [
            sobreGestion("impacto", impactoMover(raiz: "/otro/sitio", destino: "/sandbox/AI/antes", token: "tok")),
        ], registro: registro)
        let gestion = AlmacenGestion(cliente: BackendCliente(ejecutor: ejecutor))
        let correcto = await gestion.moverModeloVerificado(
            id: "modelo-r604", nombre: "Modelo R6", desde: ["/sandbox/AI/despues"], hacia: "/sandbox/AI/antes")
        #expect(!correcto)
        #expect(await registro.total() == 1)
        #expect(gestion.resultado?.correcto == false)
        #expect(gestion.resultado?.detalle.contains("ya no está") == true)
    }

    @Test("Guardar perfil deshace reescribiendo el perfil anterior por la vía real")
    func perfilesViaReal() async throws {
        let registro = RegistroOrdenesDeshacer()
        let ejecutor = EjecutorAnotador(respuestas: [
            perfilesJsonR604,
            perfilGuardadoJson(0.8),
            perfilGuardadoJson(0.2),
        ], registro: registro)
        let pila = PilaDeshacer()
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor),
                                 lector: LectorLocalDoble(), ahora: { Date() },
                                 firmador: FirmadorFalsoBrida(), deshacer: pila)
        await almacen.cargarPerfiles()
        let antes = try #require(almacen.perfiles.valor)
        let error = await almacen.guardarPerfil(id: "modelo-r604", perfil: PerfilInferenciaBrida(temperatura: 0.8))
        #expect(error == nil)
        #expect(pila.tituloDeshacer == "Deshacer guardar perfil")
        #expect(pila.tipoDeshacer == .perfiles)

        #expect(await pila.deshacer())
        #expect(await registro.cantidad(.perfilesGuardar) == 2)
        #expect(almacen.perfiles.valor == antes)
        #expect(almacen.perfiles.detalle == nil)
    }

    @Test("Si el backend rechaza deshacer un perfil, la lista no cambia y el error queda visible")
    func perfilesFalloVisible() async throws {
        let registro = RegistroOrdenesDeshacer()
        let ejecutor = EjecutorAnotador(respuestas: [
            perfilesJsonR604,
            perfilGuardadoJson(0.8),
            "{\"version_contrato\": 1, \"estado\": \"ok\"}",
        ], registro: registro)
        let pila = PilaDeshacer()
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor),
                                 lector: LectorLocalDoble(), ahora: { Date() },
                                 firmador: FirmadorFalsoBrida(), deshacer: pila)
        await almacen.cargarPerfiles()
        _ = await almacen.guardarPerfil(id: "modelo-r604", perfil: PerfilInferenciaBrida(temperatura: 0.8))
        let guardado = almacen.perfiles.valor

        // La siguiente respuesta no es un perfil válido: el backend falla al restaurar.
        #expect(await pila.deshacer() == false)
        #expect(almacen.perfiles.valor == guardado)
        #expect(pila.conteoDeshacer == 1)
        #expect(pila.avisoRechazo != nil)
    }

    @Test("El contrato se cumple contra el CLI real del borrador en sandbox aislado")
    func contratoRealCLI() async throws {
        let raiz = URL(fileURLWithPath: "\(Self.tmpArnes)/pruebas-gestor/r604-contrato-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        defer { _ = borrarCarpetaAislada(raiz) }
        let (paqueteRuta, binariosRuta) = try #require(
            EntornoRealServidorMotor.paqueteDelGestor(), "falta el backend del repo o de la fusión")
        let paquete = URL(fileURLWithPath: paqueteRuta, isDirectory: true)
        let binarios = URL(fileURLWithPath: binariosRuta, isDirectory: true)
        let binario = binarios.appendingPathComponent("modelos-control")
        let home = raiz.appendingPathComponent("home", isDirectory: true)
        let lib = home.appendingPathComponent(".local/lib", isDirectory: true)
        try FileManager.default.createDirectory(at: lib, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: paquete, to: lib.appendingPathComponent("gestor_modelos"))
        var entorno = ProcessInfo.processInfo.environment
        entorno["GESTOR_LIB"] = lib.path
        entorno["GESTOR_PRUEBA"] = raiz.path
        entorno["HOME"] = home.path
        entorno["LANG"] = "es_ES.UTF-8"
        // El aislamiento de prueba solo se reenvía si la carpeta está bajo BRIDA_TMP/pruebas-gestor.
        entorno["BRIDA_TMP"] = raiz.deletingLastPathComponent().deletingLastPathComponent().path
        let configuracion = BackendProcessRunner.Configuracion(
            binario: binario,
            entornoBase: entorno, limiteTiempo: .seconds(20), reenviaAislamientoPrueba: true)
        let cliente = BackendCliente(ejecutor: BackendProcessRunner(configuracion: configuracion))

        let respuesta = try await cliente.perfiles()
        #expect(respuesta.error == nil)
        #expect(respuesta.versionContrato == 1)

        let impacto = try await cliente.gestionImpacto(.mover, id: "modelo-que-no-existe",
                                                       destino: raiz.appendingPathComponent("destino").path)
        // El CLI real devuelve el fallo dentro del sobre, con error explícito.
        #expect(!impacto.correcto)
    }

    @Test("Mover, deshacer y rehacer cambian el archivo físico y conservan su SHA-256")
    func moverFisicoEnSandbox() async throws {
        let base = URL(fileURLWithPath: "\(Self.tmpArnes)/pruebas-gestor")
            .appendingPathComponent("r604-mover-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        // La copia aislada de `mcode-servidor` hereda su marca de inmutable: hay que retirarla antes de borrar.
        defer {
            if !borrarCarpetaAislada(base) {
                Issue.record("Quedó sin borrar la carpeta aislada \(base.lastPathComponent)")
            }
        }
        let (paqueteRuta, binariosRuta) = try #require(
            EntornoRealServidorMotor.paqueteDelGestor(), "falta el backend del repo o de la fusión")
        let paquete = URL(fileURLWithPath: paqueteRuta, isDirectory: true)
        let binariosRepo = URL(fileURLWithPath: binariosRuta, isDirectory: true)
        let home = base.appendingPathComponent("home", isDirectory: true)
        let biblioteca = home.appendingPathComponent(".local/lib", isDirectory: true)
        try FileManager.default.createDirectory(at: biblioteca, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: paquete, to: biblioteca.appendingPathComponent("gestor_modelos"))
        // `modelos-control` regenera el catálogo con la orden vecina al paquete: las del mismo backend del repo.
        let backendRepo = binariosRepo.deletingLastPathComponent()
        for pieza in ["bin", "python-control", "python-desarrollo.sh"] {
            try FileManager.default.copyItem(at: backendRepo.appendingPathComponent(pieza),
                                             to: biblioteca.appendingPathComponent(pieza))
        }

        let raizModelos = base.appendingPathComponent("AI", isDirectory: true)
        let carpetaModelo = raizModelos.appendingPathComponent("models/r604-fixture", isDirectory: true)
        let carpetaDestino = raizModelos.appendingPathComponent("destino", isDirectory: true)
        try FileManager.default.createDirectory(at: carpetaModelo, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: carpetaDestino, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: raizModelos, withIntermediateDirectories: true)
        let origen = carpetaModelo.appendingPathComponent("modelo.gguf")
        let destino = carpetaDestino.appendingPathComponent("r604-fixture/modelo.gguf")
        let contenido = Data((0..<4096).map { UInt8(($0 * 31) % 251) })
        try contenido.write(to: origen, options: .atomic)
        let hashEsperado = SHA256.hash(data: contenido).map { String(format: "%02x", $0) }.joined()
        let catalogo = try JSONSerialization.data(withJSONObject: ["modelos": ["r604-fixture": [
            "motor": "llamacpp", "pesos": origen.path
        ]]])
        try catalogo.write(to: base.appendingPathComponent("catalogo.json"), options: .atomic)
        let registroPropio = try JSONSerialization.data(withJSONObject: ["r604-fixture": [
            "motor": "llamacpp", "pesos": origen.path
        ]])
        try registroPropio.write(to: base.appendingPathComponent("overrides.json"), options: .atomic)

        // El proceso de prueba reenvía solo una allowlist. Este lanzador local añade la raíz de datos de prueba
        // validada dentro de GESTOR_PRUEBA y hace exec del CLI real del repo, sin tocar el NVMe del usuario.
        let cliRepo = binariosRepo.appendingPathComponent("modelos-control")
        let lanzador = base.appendingPathComponent("modelos-control-r604")
        let codigoLanzador = """
        #!/bin/sh
        GESTOR_PRUEBA_RAIZ='\(raizModelos.path)' exec '\(cliRepo.path)' "$@"
        """
        try Data(codigoLanzador.utf8).write(to: lanzador)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lanzador.path)

        let entorno: [String: String] = [
            "GESTOR_LIB": biblioteca.path,
            "GESTOR_PRUEBA": base.path,
            "HOME": home.path,
            "LANG": "es_ES.UTF-8",
            "PATH": "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "BRIDA_TMP": Self.tmpArnes,
            "PYTHONDONTWRITEBYTECODE": "1"
        ]
        let configuracion = BackendProcessRunner.Configuracion(
            binario: lanzador,
            entornoBase: entorno,
            limiteTiempo: .seconds(30),
            reenviaAislamientoPrueba: true)
        let cliente = BackendCliente(ejecutor: BackendProcessRunner(configuracion: configuracion))
        let pila = PilaDeshacer()
        let almacen = AlmacenGestion(cliente: cliente, deshacer: pila)
        await almacen.cargarInventario()

        await almacen.preparar(.mover, id: "r604-fixture", nombre: "Fixture mover", destino: carpetaDestino.path)
        let solicitud = try #require(almacen.solicitud)
        await almacen.confirmar(solicitud)
        #expect(almacen.resultado?.correcto == true)
        #expect(!FileManager.default.fileExists(atPath: origen.path))
        #expect(FileManager.default.fileExists(atPath: destino.path))
        #expect(try hashArchivo(destino) == hashEsperado)
        #expect(pila.tituloDeshacer == "Deshacer mover modelo")

        // El backend debe rechazar una reversión si el destino original apareció
        // tras el movimiento; la pila, el archivo movido y su contenido se conservan.
        try FileManager.default.createDirectory(at: carpetaModelo, withIntermediateDirectories: true)
        try Data("obstrucción externa de prueba".utf8).write(to: origen, options: .atomic)
        #expect(await pila.deshacer() == false)
        #expect(FileManager.default.fileExists(atPath: destino.path))
        #expect(try hashArchivo(destino) == hashEsperado)
        #expect(try String(contentsOf: origen, encoding: .utf8) == "obstrucción externa de prueba")
        #expect(almacen.resultado?.correcto == false)
        #expect(pila.conteoDeshacer == 1)
        #expect(pila.conteoRehacer == 0)
        #expect(pila.avisoRechazo != nil)
        try FileManager.default.removeItem(at: origen)
        try FileManager.default.removeItem(at: carpetaModelo)

        let deshizo = await pila.deshacer()
        #expect(deshizo, "\(almacen.resultado?.detalle ?? pila.avisoRechazo ?? "sin detalle")")
        #expect(FileManager.default.fileExists(atPath: origen.path))
        #expect(!FileManager.default.fileExists(atPath: destino.path))
        #expect(try hashArchivo(origen) == hashEsperado)

        let rehizo = await pila.rehacer()
        #expect(rehizo, "\(almacen.resultado?.detalle ?? pila.avisoRechazo ?? "sin detalle")")
        #expect(!FileManager.default.fileExists(atPath: origen.path))
        #expect(FileManager.default.fileExists(atPath: destino.path))
        #expect(try hashArchivo(destino) == hashEsperado)
    }

    @Test("Sin retirar la marca de inmutable, la carpeta aislada no se puede borrar")
    func removeItemNoBorraConMarcaInmutable() throws {
        let base = carpetaAisladaDePrueba("r604-limpieza-premisa")
        try crearBinarioInmutable(en: base)
        try? FileManager.default.removeItem(at: base)
        #expect(FileManager.default.fileExists(atPath: base.path),
                "la carpeta aislada debe sobrevivir a un borrado que no retira la marca")
        #expect(borrarCarpetaAislada(base))
    }

    @Test("La carpeta aislada se borra con la marca de inmutable y sin tocar la copia fuente")
    func carpetaAisladaSeBorraSinTocarLaFuente() throws {
        let base = carpetaAisladaDePrueba("r604-limpieza")
        let fuente = carpetaAisladaDePrueba("r604-fuente")
        let binarios = base.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binarios, withIntermediateDirectories: true)
        try crearBinarioInmutable(en: fuente)
        defer { borrarCarpetaAislada(fuente) }
        let copia = binarios.appendingPathComponent("mcode-servidor")
        let binarioFuente = fuente.appendingPathComponent(".local/bin/mcode-servidor")
        let marcasFuente = marcasDe(binarioFuente)
        try FileManager.default.copyItem(at: binarioFuente, to: copia)
        // El fixture sintético lleva `uchg` y `copyItem` lo hereda: reproduce la marca sin leer el HOME real.
        if marcasFuente & UInt32(UF_IMMUTABLE) != 0 {
            #expect(marcasDe(copia) & UInt32(UF_IMMUTABLE) != 0, "la copia debe heredar la marca de inmutable")
        }
        #expect(borrarCarpetaAislada(base), "la carpeta aislada debe desaparecer")
        #expect(!FileManager.default.fileExists(atPath: base.path))
        // La copia fuente sintética no se modifica.
        #expect(FileManager.default.fileExists(atPath: binarioFuente.path))
        #expect(marcasDe(binarioFuente) == marcasFuente, "la copia fuente no debe cambiar de marcas")
    }

    @Test("La carpeta aislada se borra aunque la prueba falle a mitad")
    func carpetaAisladaSeBorraAunqueLaPruebaFalle() throws {
        // Aserción que falla: `#expect` deja constancia y el cuerpo sigue, así que el `defer` limpia igual.
        let baseAsercion = carpetaAisladaDePrueba("r604-limpieza-asercion")
        try crearBinarioInmutable(en: baseAsercion)
        func cuerpoConAsercionQueFalla() {
            defer { borrarCarpetaAislada(baseAsercion) }
            #expect(false, "aserción que falla a propósito")
        }
        withKnownIssue("la aserción de dentro falla a propósito") { cuerpoConAsercionQueFalla() }
        #expect(!FileManager.default.fileExists(atPath: baseAsercion.path))

        // Lanzamiento (lo que hace `try #require` cuando no puede seguir): el `defer` limpia igual.
        let baseLanzamiento = carpetaAisladaDePrueba("r604-limpieza-lanzamiento")
        try crearBinarioInmutable(en: baseLanzamiento)
        func cuerpoQueLanza() throws {
            defer { borrarCarpetaAislada(baseLanzamiento) }
            throw FalloDePrueba()
        }
        #expect(throws: FalloDePrueba.self) { try cuerpoQueLanza() }
        #expect(!FileManager.default.fileExists(atPath: baseLanzamiento.path))
    }

    @Test("Un enlace dentro de la carpeta aislada no redirige la retirada de la marca fuera de ella")
    func enlaceDentroNoRedirigeLaRetiradaDeMarca() throws {
        let base = carpetaAisladaDePrueba("r604-limpieza-enlace")
        try crearBinarioInmutable(en: base)
        // Archivo de fuera de la carpeta aislada, con la marca de inmutable.
        let fuera = base.deletingLastPathComponent().appendingPathComponent("fuera-\(UUID().uuidString)")
        try Data("archivo de fuera".utf8).write(to: fuera)
        let marcasFuera = marcasDe(fuera) | UInt32(UF_IMMUTABLE)
        Darwin.lchflags(fuera.path, marcasFuera)
        defer {
            Darwin.lchflags(fuera.path, marcasDe(fuera) & ~UInt32(UF_IMMUTABLE))
            try? FileManager.default.removeItem(at: fuera)
        }
        // Enlace dentro de la carpeta aislada que apunta a ese archivo, con la marca en el propio enlace.
        let enlace = base.appendingPathComponent("enlace-fuera")
        try FileManager.default.createSymbolicLink(at: enlace, withDestinationURL: fuera)
        Darwin.lchflags(enlace.path, marcasDe(enlace) | UInt32(UF_IMMUTABLE))
        #expect(marcasDe(enlace) & UInt32(UF_IMMUTABLE) != 0, "el enlace debe tener la marca de inmutable")
        #expect(marcasDe(fuera) == marcasFuera)

        #expect(borrarCarpetaAislada(base), "la carpeta aislada debe desaparecer")
        #expect(!FileManager.default.fileExists(atPath: base.path))
        // El archivo de fuera conserva su marca: la operación no salió de la carpeta aislada.
        #expect(FileManager.default.fileExists(atPath: fuera.path))
        #expect(marcasDe(fuera) == marcasFuera, "la marca del archivo de fuera no debe cambiar")
    }
}

private func hashArchivo(_ url: URL) throws -> String {
    SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
}

private struct FalloDePrueba: Error {}

/// Carpeta aislada de una prueba, en el temporal del arnés (`BRIDA_TMP`) o en el de la ejecución.
private func carpetaAisladaDePrueba(_ nombre: String) -> URL {
    let raiz = LimpiezaTemporalPruebas.base.path
    return URL(fileURLWithPath: raiz, isDirectory: true)
        .appendingPathComponent("pruebas-gestor/\(nombre)-\(UUID().uuidString)", isDirectory: true)
}

/// Crea dentro de la carpeta aislada un binario con la marca de inmutable, como la copia de `mcode-servidor`.
private func crearBinarioInmutable(en base: URL) throws {
    let binarios = base.appendingPathComponent(".local/bin", isDirectory: true)
    try FileManager.default.createDirectory(at: binarios, withIntermediateDirectories: true)
    let ruta = binarios.appendingPathComponent("mcode-servidor")
    try Data("binario de prueba".utf8).write(to: ruta)
    var estado = Darwin.stat()
    guard Darwin.lstat(ruta.path, &estado) == 0 else { return }
    Darwin.chflags(ruta.path, estado.st_flags | UInt32(UF_IMMUTABLE))
}

/// Marcas (`st_flags`) de un elemento, sin seguir enlaces.
private func marcasDe(_ url: URL) -> UInt32 {
    var estado = Darwin.stat()
    guard Darwin.lstat(url.path, &estado) == 0 else { return 0 }
    return estado.st_flags
}

/// Borra una carpeta aislada de prueba aunque contenga copias con la marca de inmutable (`uchg`).
///
/// `copyItem` conserva las marcas del origen y `mcode-servidor` llega con `uchg`: sin retirarla antes,
/// `removeItem` falla en silencio y cada ejecución deja su carpeta `r604-mover-*` en el temporal.
/// Solo toca lo que cuelga de `raiz` y nunca sigue enlaces, así que la copia fuente no se modifica.
/// Devuelve `true` si la carpeta ya no existe al terminar.
@discardableResult
private func borrarCarpetaAislada(_ raiz: URL) -> Bool {
    let gestor = FileManager.default
    guard gestor.fileExists(atPath: raiz.path) else { return true }
    retirarInmutable(en: raiz)
    do {
        try gestor.removeItem(at: raiz)
    } catch {
        if gestor.fileExists(atPath: raiz.path) {
            Issue.record("No se pudo retirar la carpeta aislada de prueba \(raiz.lastPathComponent): \(error)")
        }
    }
    return !gestor.fileExists(atPath: raiz.path)
}

/// Quita la marca de inmutable de un elemento y de lo que cuelga de él, sin seguir enlaces: un enlace
/// dentro de la carpeta aislada no puede redirigir la operación fuera de ella. `lchflags` opera sobre
/// el enlace mismo; `chflags` seguiría el enlace y retiraría la marca de su destino.
private func retirarInmutable(en url: URL) {
    var estado = Darwin.stat()
    guard Darwin.lstat(url.path, &estado) == 0 else { return }
    if estado.st_flags & UInt32(UF_IMMUTABLE) != 0 {
        Darwin.lchflags(url.path, estado.st_flags & ~UInt32(UF_IMMUTABLE))
    }
    guard estado.st_mode & UInt16(S_IFMT) == UInt16(S_IFDIR),
          let contenido = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return }
    for nombre in contenido {
        retirarInmutable(en: url.appendingPathComponent(nombre))
    }
}

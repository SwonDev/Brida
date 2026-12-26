//
//  AlmacenBridaTests.swift — contenedor aislado por ranura de captura y política de almacenamiento
//
//  Comprueba que el argumento `--almacen` solo se acepta dentro de la raíz de ranuras y que,
//  sin argumento, la política de producción se resuelve contra una casa temporal inyectada
//  (Application Support/Brida, o el disco troncal si está montado), nunca contra el HOME real.
//  Cada caso usa su propia `BaseSegunTroncal.Memoria`, así la memoria estática no filtra datos
//  entre pruebas.
//

import Darwin
import Foundation
import Testing
@testable import GestorModelosCore

@Suite("Almacén aislado de las ranuras de captura", .estadoDePruebaPropio)
struct AlmacenBridaTests {

    // MARK: Ayudantes de la política (casa temporal, sin HOME real)

    /// Escribe en la casa temporal la configuración de almacenamiento con un troncal elegido.
    private func escribirTroncal(en casa: URL, volumen: URL, uuid: String = "uuid-troncal") throws {
        let url = casa.appendingPathComponent(".config/brida/almacenamiento.json", isDirectory: false)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let configuracion = ConfiguracionAlmacenamiento(
            troncal: AsignacionVolumen(uuid: uuid, nombre: volumen.lastPathComponent, ruta: volumen.path))
        try configuracion.codificar().write(to: url)
    }

    // MARK: Arranque con --almacen

    /// El fallo solo aparece con el argumento o el entorno del propio proceso, no con los inyectados: por
    /// eso se comprueba en un proceso aparte, con `BRIDA_ALMACEN_RUTA` y sin las raíces de `BRIDA_*`.
    @Test("Con un almacén pedido por el proceso, la base se resuelve y no se llama a sí misma")
    func almacenDelProcesoNoRecurre() async {
        await #expect(processExitsWith: .success) {
            unsetenv("BRIDA_BUILDS")
            unsetenv("BRIDA_DATA_ROOT")
            let pedido = AlmacenBrida.prefijoDeRanuras(entorno: [:]) + "/9/almacen"
            setenv("BRIDA_ALMACEN_RUTA", pedido, 1)
            let base = AlmacenBrida.base()
            exit(base.path == pedido && AlmacenBrida.esRutaDeRanuras(pedido) ? EXIT_SUCCESS : EXIT_FAILURE)
        }
    }

    // MARK: Política de producción contra la casa temporal inyectada

    @Test("Sin --almacen y sin troncal, la base es Application Support/Brida de la casa inyectada")
    func basePorOmision() throws {
        let casa = try casaTemporal("casa")
        let soporte = try casaTemporal("soporte")
        defer { limpiarCasas(casa, soporte) }
        let base = AlmacenBrida.base(argumentos: ["Brida"], entorno: [:], enProcesoDePruebas: false,
            resolucion: ResolucionProduccion(carpetaPersonal: casa, soporte: soporte,
                detector: DetectorVolumenesSimulado(volumenes: []),
                memoria: BaseSegunTroncal.Memoria(), dispositivoSistema: dispositivoSistemaAjeno))
        #expect(base.path == soporte.appendingPathComponent(AlmacenBrida.nombrePorOmision).path)
    }

    @Test("Con troncal montado y dispositivo de sistema ajeno, la base es la raíz de datos del volumen")
    func baseConTroncalMontado() throws {
        let casa = try casaTemporal("casa")
        let soporte = try casaTemporal("soporte")
        let volumen = try casaTemporal("volumen")
        defer { limpiarCasas(casa, soporte, volumen) }
        try escribirTroncal(en: casa, volumen: volumen)
        let base = AlmacenBrida.base(argumentos: ["Brida"], entorno: [:], enProcesoDePruebas: false,
            resolucion: ResolucionProduccion(carpetaPersonal: casa, soporte: soporte,
                detector: DetectorVolumenesSimulado(volumenes: [volumenSimulado(volumen, uuid: "uuid-troncal")]),
                memoria: BaseSegunTroncal.Memoria(), dispositivoSistema: dispositivoSistemaAjeno))
        #expect(base.path == volumen.appendingPathComponent("Brida").appendingPathComponent("Datos").path)
    }

    @Test("Con el dispositivo de la propia carpeta de troncal, la base es inerte: el volumen no está montado")
    func baseConTroncalNoMontado() throws {
        let casa = try casaTemporal("casa")
        let soporte = try casaTemporal("soporte")
        let volumen = try casaTemporal("volumen")
        defer { limpiarCasas(casa, soporte, volumen) }
        try escribirTroncal(en: casa, volumen: volumen)
        var info = stat()
        #expect(stat(volumen.path, &info) == 0)
        let base = AlmacenBrida.base(argumentos: ["Brida"], entorno: [:], enProcesoDePruebas: false,
            resolucion: ResolucionProduccion(carpetaPersonal: casa, soporte: soporte,
                detector: DetectorVolumenesSimulado(volumenes: [volumenSimulado(volumen, uuid: "uuid-troncal")]),
                memoria: BaseSegunTroncal.Memoria(), dispositivoSistema: info.st_dev))
        #expect(base.path == BaseSegunTroncal.inerte.path)
    }

    @Test("El troncal que se monta entre resoluciones se nota al vencer la vigencia de la caché")
    func transicionTroncalSeNotaAlVencerLaVigencia() throws {
        let casa = try casaTemporal("casa")
        let soporte = try casaTemporal("soporte")
        let volumen = try casaTemporal("volumen")
        defer { limpiarCasas(casa, soporte, volumen) }
        try escribirTroncal(en: casa, volumen: volumen)
        let memoria = BaseSegunTroncal.Memoria()
        let t0 = Date()
        let porOmision = soporte.appendingPathComponent(AlmacenBrida.nombrePorOmision, isDirectory: true)
        // Paso 1: el troncal está escrito, pero el detector no lo ve montado → raíz inerte.
        let primera = BaseSegunTroncal.resolver(porOmision: porOmision, carpetaPersonal: casa,
            detector: DetectorVolumenesSimulado(volumenes: []),
            dispositivoSistema: dispositivoSistemaAjeno, ahora: t0, memoria: memoria)
        #expect(primera.path == BaseSegunTroncal.inerte.path)
        // Paso 2: el volumen aparece montado y la vigencia (5 s) ya venció → la raíz pasa al volumen.
        let segunda = BaseSegunTroncal.resolver(porOmision: porOmision, carpetaPersonal: casa,
            detector: DetectorVolumenesSimulado(volumenes: [volumenSimulado(volumen, uuid: "uuid-troncal")]),
            dispositivoSistema: dispositivoSistemaAjeno,
            ahora: t0.addingTimeInterval(BaseSegunTroncal.vigenciaSegundos + 1), memoria: memoria)
        #expect(segunda.path == volumen.appendingPathComponent("Brida").appendingPathComponent("Datos").path)
    }

    @Test("Un diario pendiente en la casa temporal se recupera ahí y en ningún otro sitio")
    func diarioPendienteSeRecuperaEnLaCasa() throws {
        let casa = try casaTemporal("casa")
        let soporte = try casaTemporal("soporte")
        let testigo = try casaTemporal("testigo")
        defer { limpiarCasas(casa, soporte, testigo) }
        let diarioURL = casa.appendingPathComponent(".config/brida/almacenamiento-cambio.diario.json")
        let destinoURL = casa.appendingPathComponent(".config/brida/almacenamiento.json")
        let temporalURL = casa.appendingPathComponent(".config/brida/.almacenamiento.json.almac-prueba")
        try FileManager.default.createDirectory(at: diarioURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("contenido pendiente".utf8).write(to: temporalURL)
        // Diario en fase `preparado`: recuperar descarta el temporal y borra el diario.
        let diario = #"{"fase":"preparado","entradas":[{"destino":"\#(destinoURL.path)","temporal":"\#(temporalURL.path)"}]}"#
        try diario.data(using: .utf8)!.write(to: diarioURL)
        let marcaTestigo = testigo.appendingPathComponent("testigo.txt")
        try Data("testigo".utf8).write(to: marcaTestigo)

        let base = AlmacenBrida.base(argumentos: ["Brida"], entorno: [:], enProcesoDePruebas: false,
            resolucion: ResolucionProduccion(carpetaPersonal: casa, soporte: soporte,
                detector: DetectorVolumenesSimulado(volumenes: []),
                memoria: BaseSegunTroncal.Memoria(), dispositivoSistema: dispositivoSistemaAjeno))

        // Se recuperó en la casa temporal: el diario y su temporal ya no existen. Si la resolución
        // no hubiera llegado entera a `recuperar`, el diario de la casa habría quedado.
        #expect(!FileManager.default.fileExists(atPath: diarioURL.path))
        #expect(!FileManager.default.fileExists(atPath: temporalURL.path))
        // En ningún otro sitio: la casa testigo no ganó diario ni cambió su marca.
        #expect(!FileManager.default.fileExists(atPath:
            testigo.appendingPathComponent(".config/brida/almacenamiento-cambio.diario.json").path))
        #expect(try Data(contentsOf: marcaTestigo) == Data("testigo".utf8))
        // Y la resolución siguió el camino normal (sin troncal): la raíz por omisión.
        #expect(base.path == soporte.appendingPathComponent(AlmacenBrida.nombrePorOmision).path)
    }

    @Test("En un proceso de pruebas sin --almacen la raíz es un temporal propio, no Application Support/Brida")
    func procesoDePruebasNoTocaElAlmacenReal() {
        let base = AlmacenBrida.base(argumentos: ["Brida"], entorno: [:], enProcesoDePruebas: true)
        #expect(base.lastPathComponent.hasPrefix("Brida-pruebas-proceso-"))
        #expect(base.path.hasPrefix(FileManager.default.temporaryDirectory.path))
    }

    @Test("El proceso de pruebas se reconoce por el bundle de XCTest, el ayudante o la variable de entorno")
    func reconoceElProcesoDePruebas() {
        #expect(AlmacenBrida.esProcesoDePruebas(argumentos: ["/x/GestorModelosPackageTests.xctest"], entorno: [:]))
        #expect(AlmacenBrida.esProcesoDePruebas(argumentos: ["/usr/bin/swiftpm-testing-helper"], entorno: [:]))
        #expect(AlmacenBrida.esProcesoDePruebas(argumentos: ["Brida"],
                                                entorno: ["XCTestConfigurationFilePath": "/tmp/x.xctestconfiguration"]))
    }

    @Test("--almacen válido aísla el contenedor de la ranura")
    func baseDeRanura() {
        let builds = "/tmp/brida-builds"
        let ruta = "\(builds)/ranuras/2/almacen"
        let entorno = ["BRIDA_BUILDS": builds]
        #expect(AlmacenBrida.base(argumentos: ["Brida", "--almacen=\(ruta)"], entorno: entorno).path == ruta)
        #expect(AlmacenBrida.rutaValida(ruta, entorno: entorno)?.path == ruta)
    }

    @Test("Las apps de ranura aíslan los perfiles bajo su propio almacén")
    func hogarDeHarnessesEnRanura() {
        let builds = "/tmp/brida-builds"
        let almacen = "\(builds)/ranuras/5/almacen"
        let entorno = ["BRIDA_BUILDS": builds]
        let argumentos = ["Brida", "--almacen=\(almacen)"]
        let hogar = AlmacenBrida.hogarConfiguracionHarness(
            argumentos: argumentos,
            entorno: entorno,
            identificadorBundle: "dev.swon.brida.pruebas.5"
        )
        #expect(hogar?.path == "\(almacen)/harness-home")
        #expect(AlmacenBrida.hogarConfiguracionHarness(
            argumentos: argumentos,
            entorno: entorno,
            identificadorBundle: "dev.swon.brida"
        ) == nil)
    }

    @Test("BRIDA_ALMACEN_RUTA conserva el contenedor en órdenes sin argumentos propios")
    func rutaDeEntornoParaOrdenDesatendida() throws {
        let builds = "/tmp/brida-builds"
        let ruta = "\(builds)/ranuras/3/almacen"
        #expect(AlmacenBrida.base(argumentos: ["Brida"], entorno: ["BRIDA_BUILDS": builds, "BRIDA_ALMACEN_RUTA": ruta]).path == ruta)
        #expect(AlmacenBrida.base(argumentos: ["Brida", "--almacen=\(builds)/ranuras/2/almacen"],
                                  entorno: ["BRIDA_BUILDS": builds, "BRIDA_ALMACEN_RUTA": ruta]).path == "\(builds)/ranuras/2/almacen")
        // Una BRIDA_ALMACEN_RUTA fuera de la política se ignora: cae a la resolución inyectada.
        let casa = try casaTemporal("casa")
        let soporte = try casaTemporal("soporte")
        defer { limpiarCasas(casa, soporte) }
        #expect(AlmacenBrida.base(argumentos: ["Brida"],
                                  entorno: ["BRIDA_BUILDS": builds, "BRIDA_ALMACEN_RUTA": "/tmp/almacen"],
                                  enProcesoDePruebas: false,
                                  resolucion: ResolucionProduccion(carpetaPersonal: casa, soporte: soporte,
                                      detector: DetectorVolumenesSimulado(volumenes: []),
                                      memoria: BaseSegunTroncal.Memoria(),
                                      dispositivoSistema: dispositivoSistemaAjeno)).path
                == soporte.appendingPathComponent(AlmacenBrida.nombrePorOmision).path)
    }

    @Test("Una ruta fuera de la política se ignora")
    func rutasRechazadas() throws {
        let builds = "/tmp/brida-builds"
        let entorno = ["BRIDA_BUILDS": builds]
        for ruta in ["/tmp/almacen", "almacen", "\(builds)/ranuras/../escape", builds, "/", "\(builds)/ranurasX/3"] {
            #expect(AlmacenBrida.rutaValida(ruta, entorno: entorno) == nil, "\(ruta)")
        }
        let casa = try casaTemporal("casa")
        let soporte = try casaTemporal("soporte")
        defer { limpiarCasas(casa, soporte) }
        let base = AlmacenBrida.base(argumentos: ["Brida", "--almacen=/tmp/almacen"], entorno: entorno,
                                     enProcesoDePruebas: false,
                                     resolucion: ResolucionProduccion(carpetaPersonal: casa, soporte: soporte,
                                         detector: DetectorVolumenesSimulado(volumenes: []),
                                         memoria: BaseSegunTroncal.Memoria(),
                                         dispositivoSistema: dispositivoSistemaAjeno))
        #expect(base.path == soporte.appendingPathComponent(AlmacenBrida.nombrePorOmision).path)
    }

    @Test("El valor del argumento se lee sin ambigüedad")
    func lecturaDelArgumento() {
        let builds = "/tmp/brida-builds"
        #expect(AlmacenBrida.valor(en: ["Brida", "--almacen=\(builds)/ranuras/3/almacen"], entorno: [:])
                == "\(builds)/ranuras/3/almacen")
        #expect(AlmacenBrida.valor(en: ["Brida", "--seccion=inicio"], entorno: [:]) == nil)
        // Un `--almacen=` vacío no elige contenedor: se usa el de por omisión.
        #expect(AlmacenBrida.valor(en: ["Brida", "--almacen="], entorno: [:]) == nil)
    }
}

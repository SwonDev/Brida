//
//  BibliotecaNvmeTests.swift — la regla única de la biblioteca `AI`
//
//  Tabla común de casos con la misma salida que `test_biblioteca_nvme.py` de Python:
//  troncal, troncal desconectado, troncal de formato no válido, adicional, sin configurar,
//  dos candidatos y volumen de red. Además fija la protección del disco interno sobre las
//  bibliotecas declaradas. La detección lee la tabla de montajes, nunca recorre `/Volumes`
//  ni abre un volumen de red.
//

import Foundation
import Testing
@testable import GestorModelosCore

@Suite("Regla única de la biblioteca `AI`", .estadoDePruebaPropio)
struct BibliotecaNvmeTests {
    /// Falso detector: siempre reporta los mismos montajes.
    struct DetectorFalso: DetectorVolumenes {
        let montajes: [VolumenMontado]
        func montados() -> [VolumenMontado] { montajes }
    }

    private func montaje(_ nombre: String, _ ruta: String, tipo: String = "apfs") -> VolumenMontado {
        VolumenMontado(uuid: "uuid-\(nombre)", nombre: nombre,
                       ruta: URL(fileURLWithPath: ruta).resolvingSymlinksInPath().path,
                       libreBytes: 0, totalBytes: 0, tipo: tipo, externo: true)
    }

    /// Carpeta temporal propia de la prueba, con `AI/` y `DATOS_ANTIGUOS/Brida/`.
    private func escenario() throws -> (raiz: URL, volumen: URL) {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("biblioteca-\(UUID().uuidString)", isDirectory: true)
        let volumen = raiz.appendingPathComponent("Datos", isDirectory: true)
        for sub in ["AI", "DATOS_ANTIGUOS/Brida"] {
            try FileManager.default.createDirectory(at: volumen.appendingPathComponent(sub),
                                                    withIntermediateDirectories: true)
        }
        return (raiz, volumen)
    }

    private func limpiar(_ raiz: URL) {
        try? FileManager.default.removeItem(at: raiz)
    }

    @Test("troncal declarado y conectado: su biblioteca")
    func troncalDeclarado() throws {
        let (raiz, volumen) = try escenario(); defer { limpiar(raiz) }
        let config = raiz.appendingPathComponent("almacenamiento.json")
        try #"{"version": 1, "troncal": {"ruta": "\#(volumen.path)", "uuid": "uuid-Datos", "nombre": "Datos"}}"#
            .write(to: config, atomically: true, encoding: .utf8)
        let detector = DetectorFalso(montajes: [montaje("Datos", volumen.path)])
        #expect(BibliotecaNvme.detectar(configURL: config, detector: detector)
                == volumen.appendingPathComponent("AI"))
    }

    @Test("troncal declarado pero desconectado: falla cerrada, sin sustituto")
    func troncalDesconectado() throws {
        let (raiz, volumen) = try escenario(); defer { limpiar(raiz) }
        let config = raiz.appendingPathComponent("almacenamiento.json")
        try #"{"version": 1, "troncal": {"ruta": "\#(volumen.path)", "uuid": "uuid-Datos", "nombre": "Datos"}}"#
            .write(to: config, atomically: true, encoding: .utf8)
        let detector = DetectorFalso(montajes: [montaje("Otro", volumen.path)])
        #expect(BibliotecaNvme.detectar(configURL: config, detector: detector) == nil)
    }

    @Test("volumen adicional declarado: su biblioteca")
    func adicionalDeclarado() throws {
        let (raiz, volumen) = try escenario(); defer { limpiar(raiz) }
        let config = raiz.appendingPathComponent("almacenamiento.json")
        try #"{"version": 1, "adicionales": [{"volumen": {"ruta": "\#(volumen.path)", "uuid": "uuid-Datos", "nombre": "Datos"}, "tipos": ["modelos"]}]}"#
            .write(to: config, atomically: true, encoding: .utf8)
        let detector = DetectorFalso(montajes: [montaje("Datos", volumen.path)])
        #expect(BibliotecaNvme.detectar(configURL: config, detector: detector)
                == volumen.appendingPathComponent("AI"))
    }

    @Test("sin configurar: el único montaje con AI de la tabla de montajes")
    func sinConfigurar() throws {
        let (raiz, volumen) = try escenario(); defer { limpiar(raiz) }
        let detector = DetectorFalso(montajes: [montaje("Datos", volumen.path)])
        #expect(BibliotecaNvme.detectar(configURL: raiz.appendingPathComponent("nada.json"),
                                        raizVolumenes: raiz.path, detector: detector)
                == volumen.appendingPathComponent("AI"))
    }

    @Test("dos candidatos: falla cerrada")
    func dosCandidatos() throws {
        let (raiz, _) = try escenario()
        let otro = raiz.appendingPathComponent("Otro")
        try FileManager.default.createDirectory(at: otro.appendingPathComponent("AI"),
                                                withIntermediateDirectories: true)
        defer { limpiar(raiz) }
        let detector = DetectorFalso(montajes: [montaje("Datos", raiz.appendingPathComponent("Datos").path),
                                                montaje("Otro", otro.path)])
        #expect(BibliotecaNvme.detectar(configURL: raiz.appendingPathComponent("nada.json"),
                                        raizVolumenes: raiz.path, detector: detector) == nil)
    }

    @Test("volumen de red: no se elige sin declararlo, sí el local")
    func volumenDeRed() throws {
        let (raiz, volumen) = try escenario(); defer { limpiar(raiz) }
        let detector = DetectorFalso(montajes: [
            montaje("Datos", volumen.path),
            VolumenMontado(uuid: "red:smbfs://10.0.0.2/Datos", nombre: "Datos",
                           ruta: volumen.path, libreBytes: 0, totalBytes: 0, tipo: "smbfs", externo: true),
        ])
        #expect(BibliotecaNvme.detectar(configURL: raiz.appendingPathComponent("nada.json"),
                                        raizVolumenes: raiz.path, detector: detector)
                == volumen.appendingPathComponent("AI"))
    }

    @Test("troncal de red declarado: sí se elige")
    func troncalRedDeclarado() throws {
        let (raiz, volumen) = try escenario(); defer { limpiar(raiz) }
        let config = raiz.appendingPathComponent("almacenamiento.json")
        try #"{"version": 1, "troncal": {"ruta": "\#(volumen.path)", "uuid": "red:smbfs://10.0.0.2/Datos", "nombre": "Datos"}}"#
            .write(to: config, atomically: true, encoding: .utf8)
        let detector = DetectorFalso(montajes: [
            VolumenMontado(uuid: "red:smbfs://10.0.0.2/Datos", nombre: "Datos",
                           ruta: volumen.path, libreBytes: 0, totalBytes: 0, tipo: "smbfs", externo: true),
        ])
        #expect(BibliotecaNvme.detectar(configURL: config, raizVolumenes: raiz.path, detector: detector)
                == volumen.appendingPathComponent("AI"))
    }

    @Test("adicional de red declarado: sí se elige")
    func adicionalRedDeclarado() throws {
        let (raiz, volumen) = try escenario(); defer { limpiar(raiz) }
        let config = raiz.appendingPathComponent("almacenamiento.json")
        try #"{"version": 1, "adicionales": [{"volumen": {"ruta": "\#(volumen.path)", "uuid": "red:smbfs://10.0.0.2/Datos", "nombre": "Datos"}, "tipos": ["modelos"]}]}"#
            .write(to: config, atomically: true, encoding: .utf8)
        let detector = DetectorFalso(montajes: [
            VolumenMontado(uuid: "red:smbfs://10.0.0.2/Datos", nombre: "Datos",
                           ruta: volumen.path, libreBytes: 0, totalBytes: 0, tipo: "smbfs", externo: true),
        ])
        #expect(BibliotecaNvme.detectar(configURL: config, raizVolumenes: raiz.path, detector: detector)
                == volumen.appendingPathComponent("AI"))
    }

    @Test("volumen sin AI ni marcador: no se elige (datos antiguos no se crean)")
    func sinMarcadores() throws {
        let (raiz, volumen) = try escenario(); defer { limpiar(raiz) }
        try FileManager.default.removeItem(at: volumen.appendingPathComponent("AI"))
        let detector = DetectorFalso(montajes: [montaje("Datos", volumen.path)])
        #expect(BibliotecaNvme.detectar(configURL: raiz.appendingPathComponent("nada.json"),
                                        raizVolumenes: raiz.path, detector: detector) == nil)
    }

    @Test("volumen sin DATOS_ANTIGUOS/Brida: la regla única no lo encuentra")
    func sinDatosAntiguos() throws {
        let (raiz, volumen) = try escenario(); defer { limpiar(raiz) }
        try FileManager.default.removeItem(at: volumen.appendingPathComponent("DATOS_ANTIGUOS"))
        let detector = DetectorFalso(montajes: [montaje("Datos", volumen.path)])
        #expect(BibliotecaNvme.detectar(configURL: raiz.appendingPathComponent("nada.json"),
                                        raizVolumenes: raiz.path, detector: detector)
                == volumen.appendingPathComponent("AI"))
    }

    @Test("troncal de formato no válido: falla cerrada, sin caer a candidatos")
    func troncalFormatoInvalido() throws {
        let (raiz, volumen) = try escenario(); defer { limpiar(raiz) }
        let detector = DetectorFalso(montajes: [montaje("Datos", volumen.path)])
        // Una cadena en vez de objeto: sin el chequeo de formato, la configuración tolerante
        // dejaría el troncal en nil y la detección caería al candidato local.
        let invalida = raiz.appendingPathComponent("invalida.json")
        try #"{"version": 1, "troncal": "Datos"}"#.write(to: invalida, atomically: true, encoding: .utf8)
        #expect(BibliotecaNvme.detectar(configURL: invalida, raizVolumenes: raiz.path, detector: detector) == nil)
        // Un objeto sin los campos requeridos (uuid/nombre/ruta): también inválido.
        let incompleta = raiz.appendingPathComponent("incompleta.json")
        try #"{"version": 1, "troncal": {"nombre": "Datos"}}"#.write(to: incompleta, atomically: true, encoding: .utf8)
        #expect(BibliotecaNvme.detectar(configURL: incompleta, raizVolumenes: raiz.path, detector: detector) == nil)
    }

    @Test("con el disco interno protegido: la biblioteca externa se conserva y la del disco del Mac se excluye")
    func proteccionDiscoInterno() throws {
        let externo = VolumenMontado(uuid: "uuid-Externo", nombre: "Externo", ruta: "/Volumes/Externo",
                                     libreBytes: 0, totalBytes: 0, tipo: "apfs", externo: true)
        let sistema = VolumenMontado(uuid: "uuid-Sistema", nombre: "Macintosh HD", ruta: "/",
                                     libreBytes: 0, totalBytes: 0, tipo: "apfs", externo: false)
        var config = ConfiguracionAlmacenamiento()
        config.protegerDiscoInterno = true
        config.adicionales = [VolumenAdicional(
            volumen: AsignacionVolumen(uuid: "uuid-Externo", nombre: "Externo", ruta: "/Volumes/Externo"),
            tipos: [.modelos])]
        // Espejo de `bajo_disco_interno`: lo que cuelga de /Volumes es externo y se conserva;
        // la decisión es solo de texto, sin statfs sobre un montaje de red.
        #expect(BibliotecaNvme.bibliotecasDeclaradas(config: config, montajes: [externo, sistema]).map(\.path)
                == ["/Volumes/Externo/AI"])
        // El troncal en el disco del Mac (<casa>/Brida/AI) se excluye con la protección activa.
        config.troncal = AsignacionVolumen(uuid: "uuid-Sistema", nombre: "Macintosh HD", ruta: "/")
        #expect(BibliotecaNvme.bibliotecasDeclaradas(config: config, montajes: [externo, sistema]).map(\.path)
                == ["/Volumes/Externo/AI"])
    }

    @Test("Un disco que solo conserva una biblioteca anterior o los motores no se propone como almacén")
    func discoSoloConservado() {
        let externo = VolumenMontado(uuid: "uuid-Externo", nombre: "Externo", ruta: "/Volumes/Externo",
                                     libreBytes: 0, totalBytes: 0, tipo: "apfs", externo: true)
        let config = ConfiguracionAlmacenamiento(adicionales: [VolumenAdicional(
            volumen: AsignacionVolumen(uuid: "uuid-Externo", nombre: "Externo", ruta: "/Volumes/Externo"), tipos: [],
            bibliotecas: [BibliotecaAnterior(raiz: "/Volumes/Externo/AI")])])
        #expect(BibliotecaNvme.bibliotecasDeclaradas(config: config, montajes: [externo]).isEmpty)
    }

    @Test("almacenamiento.json ilegible o que no es JSON: se trata como configuración vacía")
    func configIlegibleONoJSONSeTrataComoVacia() throws {
        let (raiz, volumen) = try escenario(); defer { limpiar(raiz) }
        let detector = DetectorFalso(montajes: [montaje("Datos", volumen.path)])
        // No es JSON: mismo caso que test_config_ilegible_o_no_json_se_trata_como_vacia en Python.
        let noJSON = raiz.appendingPathComponent("almacenamiento.json")
        try "esto no es json".write(to: noJSON, atomically: true, encoding: .utf8)
        #expect(ConfiguracionAlmacenamiento.cargar(de: noJSON) == ConfiguracionAlmacenamiento())
        #expect(BibliotecaNvme.detectar(configURL: noJSON, raizVolumenes: raiz.path, detector: detector)
                == volumen.appendingPathComponent("AI"))
        // Existe pero no se puede leer: también se trata como vacía (no falla ni elige el troncal).
        try #"{"version": 1, "troncal": {"ruta": "\#(volumen.path)", "uuid": "uuid-otro", "nombre": "Otro"}}"#
            .write(to: noJSON, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: noJSON.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: noJSON.path) }
        #expect(ConfiguracionAlmacenamiento.cargar(de: noJSON) == ConfiguracionAlmacenamiento())
        #expect(BibliotecaNvme.detectar(configURL: noJSON, raizVolumenes: raiz.path, detector: detector)
                == volumen.appendingPathComponent("AI"))
    }
}
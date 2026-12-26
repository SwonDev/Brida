//
//  AlmacenamientoContratoRaizTests.swift — la raíz de modelos de la app y la del backend son la misma
//
//  La app deriva la raíz con `RaizModelos` (y la escribe como `nvme` en `raices.json`); el backend, con
//  `almacenamiento_config.raiz_modelos`. Esta prueba ejecuta el módulo REAL del backend y compara lo que deriva
//  cada lado con el troncal en el disco interno, en la biblioteca y en otro volumen. Sin el arreglo el backend
//  derivaba `/AI` (volumen de sistema, solo lectura) y la prueba falla.
//

import Foundation
import Testing
@testable import GestorModelosCore

@Suite("Contrato de la raíz de modelos (app ↔ backend)", .fueraDelGrupoCooperativo, .estadoDePruebaPropio)
nonisolated struct AlmacenamientoContratoRaizTests {

    /// Los tres casos: troncal en el disco interno, en la biblioteca y en otro volumen.
    static let casos: [(nombre: String, raiz: String, casa: String)] = [
        ("disco interno", "/", "/Users/prueba"),
        ("DiscoTrabajo", "/" + "Volumes/DiscoTrabajo", "/Users/prueba"),
        ("otro volumen", "/Volumes/Otro disco", "/Users/prueba"),
    ]

    @Test("La regla de la app deriva la raíz de modelos de los tres casos")
    func reglaDeLaApp() {
        let casa = URL(fileURLWithPath: "/Users/prueba", isDirectory: true)
        #expect(RaizModelos.modelos(raizVolumen: "/", carpetaPersonal: casa)?.path == "/Users/prueba/Brida/AI")
        #expect(RaizModelos.modelos(raizVolumen: "/" + "Volumes/DiscoTrabajo", carpetaPersonal: casa)?.path
                == "/" + "Volumes/DiscoTrabajo/AI")
        #expect(RaizModelos.modelos(raizVolumen: "/Volumes/Otro disco", carpetaPersonal: casa)?.path
                == "/Volumes/Otro disco/AI")
        #expect(RaizModelos.datos(raizVolumen: "/", carpetaPersonal: casa)?.path == "/Users/prueba/Brida/Datos")
        #expect(RaizModelos.datos(raizVolumen: "/Volumes/Otro disco", carpetaPersonal: casa)?.path
                == "/Volumes/Otro disco/Brida/Datos")
        #expect(RaizModelos.raizEscribible(raizVolumen: "/", carpetaPersonal: casa)?.path == "/Users/prueba")
        #expect(RaizModelos.raizEscribible(raizVolumen: "/Volumes/Otro disco", carpetaPersonal: casa)?.path
                == "/Volumes/Otro disco")
    }

    @Test("La regla de la app nunca deriva una ruta en la raíz del sistema")
    func nuncaEnLaRaizDelSistema() {
        let casa = URL(fileURLWithPath: "/Users/prueba", isDirectory: true)
        // El volumen de sistema tampoco da una ruta en su raíz: usa la carpeta personal, que no cuelga de `/`.
        for derivado in [RaizModelos.modelos(raizVolumen: "/", carpetaPersonal: casa),
                          RaizModelos.datos(raizVolumen: "/", carpetaPersonal: casa),
                          RaizModelos.raizEscribible(raizVolumen: "/", carpetaPersonal: casa)] {
            #expect(derivado != nil)
            #expect(derivado.map { !RaizModelos.cuelgaDeLaRaizDelSistema($0.path) } == true)
        }
        for raiz in ["/Users", "/Volumes", "/System", "/private", "/etc", "relativa"] {
            #expect(RaizModelos.modelos(raizVolumen: raiz, carpetaPersonal: casa) == nil, "raíz \(raiz)")
            #expect(RaizModelos.datos(raizVolumen: raiz, carpetaPersonal: casa) == nil, "raíz \(raiz)")
            #expect(RaizModelos.raizEscribible(raizVolumen: raiz, carpetaPersonal: casa) == nil, "raíz \(raiz)")
        }
        // Con el troncal en el disco interno y una carpeta personal que cuelga de la raíz del sistema, tampoco.
        for invalida in ["/", "/Users"] {
            let casaInvalida = URL(fileURLWithPath: invalida, isDirectory: true)
            #expect(RaizModelos.modelos(raizVolumen: "/", carpetaPersonal: casaInvalida) == nil)
            #expect(RaizModelos.datos(raizVolumen: "/", carpetaPersonal: casaInvalida) == nil)
            #expect(RaizModelos.raizEscribible(raizVolumen: "/", carpetaPersonal: casaInvalida) == nil)
        }
        #expect(RaizModelos.cuelgaDeLaRaizDelSistema("/AI"))
        #expect(!RaizModelos.cuelgaDeLaRaizDelSistema("/Users/prueba/Brida/AI"))
    }

    private struct CasoBiblioteca: Decodable {
        let ruta: String
        let rechazo: String?
        let rechazo_protegido: String?
    }

    @Test("Una carpeta vale como biblioteca en la app cuando vale en el backend")
    func mismaReglaDeBiblioteca() throws {
        let casos = try JSONDecoder().decode([CasoBiblioteca].self, from: Data(contentsOf:
            URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/bibliotecas.json")))
        #expect(casos.count > 8)
        for caso in casos {
            #expect(RaizModelos.rechazo(biblioteca: caso.ruta)?.rawValue == caso.rechazo, "\(caso.ruta)")
            #expect(RaizModelos.rechazo(biblioteca: caso.ruta, protegido: true)?.rawValue == caso.rechazo_protegido, "\(caso.ruta)")
        }
    }

    @Test("El backend real deriva lo mismo que la app en los tres casos, y `nvme` es esa raíz")
    func contratoConElBackendReal() throws {
        let revisados = Self.candidatosBackend().map { "[\($0.descripcion)] \($0.url.path)" }
        let modulo = try #require(Self.moduloBackend(),
                                  Comment(rawValue:
                                    "sin almacenamiento_config.py — revisados → "
                                    + revisados.joined(separator: " ; ")
                                    + ". Solución: exporta BRIDA_BACKEND_ROOT, GESTOR_APP_ROOT o BRIDA_BORRADOR_ROOT, "
                                    + "o corre las pruebas desde el repo o un borrador (árbol con backend/gestor_modelos)"))
        let python = URL(fileURLWithPath: "/opt/homebrew/bin/python3.12")
        try #require(FileManager.default.isExecutableFile(atPath: python.path), "falta el intérprete del backend")
        let casos = Self.casos
        let codigo = """
        import importlib.util, json, sys
        spec = importlib.util.spec_from_file_location("almacenamiento_config_contrato", sys.argv[1])
        modulo = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(modulo)
        salida = {}
        for nombre, raiz, casa in json.loads(sys.argv[2]):
            salida[nombre] = {
                "modelos": str(modulo.raiz_modelos(raiz, casa) or ""),
                "datos": str(modulo.raiz_datos(raiz, casa) or ""),
                "escribible": str(modulo.raiz_escribible(raiz, casa) or ""),
            }
        print(json.dumps(salida, sort_keys=True))
        """
        let entrada = try JSONSerialization.data(withJSONObject: casos.map { [$0.nombre, $0.raiz, $0.casa] })
        let proceso = Process()
        proceso.executableURL = python
        proceso.arguments = ["-I", "-B", "-c", codigo,
                            modulo.appendingPathComponent("almacenamiento_config.py").path,
                            String(decoding: entrada, as: UTF8.self)]
        let entorno = ProcessInfo.processInfo.environment
        let homeAislado = try #require(entorno["HOME"], "la suite necesita HOME temporal explícito")
        let temporalAislada = try #require(entorno["TMPDIR"], "la suite necesita TMPDIR temporal explícito")
        proceso.environment = ["HOME": homeAislado,
                               "TMPDIR": temporalAislada,
                               "PATH": "/usr/bin:/bin"]
        let salida = Pipe()
        let error = Pipe()
        proceso.standardOutput = salida
        proceso.standardError = error
        try proceso.run()
        let datos = salida.fileHandleForReading.readDataToEndOfFile()
        let errorDatos = error.fileHandleForReading.readDataToEndOfFile()
        proceso.waitUntilExit()
        #expect(proceso.terminationStatus == 0, "el backend falló: \(String(decoding: errorDatos, as: UTF8.self))")
        let derivado = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: [String: String]],
                                      "salida sin la forma esperada: \(String(decoding: datos, as: UTF8.self))")
        for (nombre, raiz, casa) in casos {
            let casaURL = URL(fileURLWithPath: casa, isDirectory: true)
            let esperado = try #require(derivado[nombre], "falta el caso \(nombre)")
            #expect(esperado["modelos"] == RaizModelos.modelos(raizVolumen: raiz, carpetaPersonal: casaURL)?.path,
                    "\(nombre): la raíz de modelos no coincide")
            #expect(esperado["datos"] == RaizModelos.datos(raizVolumen: raiz, carpetaPersonal: casaURL)?.path,
                    "\(nombre): la raíz de datos no coincide")
            #expect(esperado["escribible"] == RaizModelos.raizEscribible(raizVolumen: raiz, carpetaPersonal: casaURL)?.path,
                    "\(nombre): la carpeta escribible no coincide")
            // Nunca una ruta en la raíz del sistema: `/AI` tiene un solo componente.
            #expect((esperado["modelos"] ?? "").split(separator: "/").count >= 2,
                    "\(nombre): la raíz de modelos cuelga de la raíz del sistema")
            // Lo que la app escribe como `nvme` en `raices.json` es la raíz que deriva el backend.
            let volumen = VolumenMontado(uuid: "uuid-\(nombre)", nombre: nombre, ruta: raiz, libreBytes: 1,
                                         totalBytes: 2, tipo: "APFS", externo: raiz != "/")
            let contenido = try RaicesBackend.contenido(
                existente: nil, raizModelos: volumen.raizModelos(carpetaPersonal: casaURL).path)
            let objeto = try #require(try JSONSerialization.jsonObject(with: contenido) as? [String: String])
            #expect(objeto["nvme"] == esperado["modelos"], "\(nombre): `nvme` no es la raíz del backend")
        }
    }

    /// Rutas candidatas al backend REAL (el módulo `almacenamiento_config.py`).
    ///
    /// Orden: `BRIDA_BACKEND_ROOT`, el walk-up acotado desde el propio archivo de prueba (`backend/`
    /// está junto a `App/`), `GESTOR_APP_ROOT` (la raíz del repo o `App/`) y `BRIDA_BORRADOR_ROOT`.
    /// Nunca inspecciona la instalación del usuario.
    static func candidatosBackend() -> [(descripcion: String, url: URL)] {
        let entorno = ProcessInfo.processInfo.environment
        var candidatas: [(descripcion: String, url: URL)] = []
        if let indicada = entorno["BRIDA_BACKEND_ROOT"], !indicada.isEmpty {
            let url = URL(fileURLWithPath: indicada, isDirectory: true)
            candidatas.append(("BRIDA_BACKEND_ROOT", url))
        }
        // Ancestros del archivo de prueba: el repositorio contiene backend/ junto a App/.
        var cursor = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<8 {
            candidatas.append(("ancestro de la prueba",
                               cursor.appendingPathComponent("backend/gestor_modelos", isDirectory: true)))
            let padre = cursor.deletingLastPathComponent()
            if padre.path == cursor.path || padre.path == "/" { break }
            cursor = padre
        }
        if let appRoot = entorno["GESTOR_APP_ROOT"], !appRoot.isEmpty {
            let raiz = URL(fileURLWithPath: appRoot, isDirectory: true)
            // La variable apunta a la raíz del repo (o a App/): se prueba ambas lecturas.
            candidatas.append(("GESTOR_APP_ROOT",
                               raiz.appendingPathComponent("backend/gestor_modelos", isDirectory: true)))
            candidatas.append(("GESTOR_APP_ROOT (como App/)",
                               raiz.deletingLastPathComponent()
                                   .appendingPathComponent("backend/gestor_modelos", isDirectory: true)))
        }
        if let borrador = entorno["BRIDA_BORRADOR_ROOT"], !borrador.isEmpty {
            let url = URL(fileURLWithPath: borrador, isDirectory: true)
            candidatas.append(("BRIDA_BORRADOR_ROOT",
                               url.appendingPathComponent("backend/gestor_modelos", isDirectory: true)))
        }
        return candidatas
    }

    /// Módulo real del backend: la primera candidata con `almacenamiento_config.py`.
    static func moduloBackend() -> URL? {
        let gestor = FileManager.default
        return candidatosBackend().first {
            gestor.fileExists(atPath: $0.url.appendingPathComponent("almacenamiento_config.py").path)
        }?.url
    }
}

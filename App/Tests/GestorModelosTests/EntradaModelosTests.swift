//
//  EntradaModelosTests — clasificador de entradas para «soltar o pegar modelos»
//
//  Casos válidos, rechazos con motivos y un fuzz determinista: nunca debe
//  lanzar ni devolver un motivo vacío.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Entradas de modelos", .estadoDePruebaPropio)
struct EntradaModelosTests {

    // MARK: - Temporal

    private func temporal(_ nombre: String = "brida-entrada-\(UUID().uuidString)") -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(nombre, isDirectory: true)
    }

    // MARK: - Enlaces válidos

    @Test("Enlace https de Hugging Face")
    func enlaceHF() {
        let resultado = EntradaModelos.analizar("https://huggingface.co/org/modelo")
        guard case .success(let destino) = resultado,
              case .hfURL(let url) = destino else {
            Issue.record("se esperaba .hfURL, llegó \(resultado)")
            return
        }
        #expect(url.host?.lowercased() == "huggingface.co")
        #expect(url.path == "/org/modelo")

        // Enlaces profundos a archivos, normalizados tras el host.
        let resultadoProfundo = EntradaModelos.analizar(
            "https://huggingface.co/org/modelo/tree/main")
        guard case .success(let destinoProfundo) = resultadoProfundo,
              case .hfURL = destinoProfundo
        else {
            Issue.record("se esperaba .hfURL para enlace profundo, llegó \(resultadoProfundo)")
            return
        }

        // Esquema y host insensibles a mayúsculas.
        let resultadoMayusculas = EntradaModelos.analizar("HTTPS://HUGGINGFACE.CO/org/modelo")
        guard case .success(let destinoMayusculas) = resultadoMayusculas,
              case .hfURL = destinoMayusculas
        else {
            Issue.record("se esperaba .hfURL con mayúsculas, llegó \(resultadoMayusculas)")
            return
        }

        // Entrada recortada: espacios y saltos de línea alrededor.
        let resultadoRecortada = EntradaModelos.analizar("  https://huggingface.co/org/modelo\n")
        guard case .success(let destinoRecortada) = resultadoRecortada,
              case .hfURL = destinoRecortada
        else {
            Issue.record("se esperaba .hfURL tras recortar, llegó \(resultadoRecortada)")
            return
        }
    }

    @Test("Enlace https de Civitai")
    func enlaceCivitai() {
        let resultado = EntradaModelos.analizar("https://civitai.com/models/1234")
        guard case .success(let destino) = resultado,
              case .civitaiURL(let url) = destino
        else {
            Issue.record("se esperaba .civitaiURL, llegó \(resultado)")
            return
        }
        #expect(url.host?.lowercased() == "civitai.com")
        #expect(EntradaModelos.modeloCivitai(de: url) == "1234")

        // Id de varios dígitos.
        let resultadoGrande = EntradaModelos.analizar("https://civitai.com/models/123456789")
        guard case .success(let destinoGrande) = resultadoGrande,
              case .civitaiURL = destinoGrande
        else {
            Issue.record("se esperaba .civitaiURL con id grande, llegó \(resultadoGrande)")
            return
        }
    }

    @Test("Archivo local .gguf y .safetensors")
    func archivoLocalValido() throws {
        let carpeta = temporal()
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let urlGguf = carpeta.appendingPathComponent("modelo.gguf")
        try Data().write(to: urlGguf)
        let urlSafetensors = carpeta.appendingPathComponent("modelo.safetensors")
        try Data().write(to: urlSafetensors)

        let destino = EntradaModelos.analizar(urlGguf.path)
        guard case .success(let destino) = destino, case .archivoLocal = destino else {
            Issue.record("se esperaba .archivoLocal para .gguf, llegó \(destino)")
            return
        }
        if case .archivoLocal(let archivo) = destino {
            #expect(archivo.pathExtension.lowercased() == "gguf")
        }

        let destino2 = EntradaModelos.analizar(urlSafetensors.path)
        guard case .success(let destino2) = destino2, case .archivoLocal = destino2 else {
            Issue.record("se esperaba .archivoLocal para .safetensors, llegó \(destino2)")
            return
        }
        if case .archivoLocal(let archivo2) = destino2 {
            #expect(archivo2.pathExtension.lowercased() == "safetensors")
        }
    }

    @Test("Carpeta MLX válida")
    func carpetaMLXValida() throws {
        let carpeta = temporal("brida-mlx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        try Data().write(to: carpeta.appendingPathComponent("config.json"))
        try Data().write(to: carpeta.appendingPathComponent("modelo.safetensors"))

        let destino = EntradaModelos.analizar(carpeta.path)
        guard case .success(let destino) = destino, case .carpetaMLX = destino else {
            Issue.record("se esperaba .carpetaMLX, llegó \(destino)")
            return
        }
        if case .carpetaMLX(let mlx) = destino {
            #expect(mlx.path == carpeta.resolvingSymlinksInPath().path
                    || mlx.path == carpeta.path)
        }
    }

    @Test("file:// URL se reinterpreta como ruta")
    func urlDeArchivo() throws {
        let carpeta = temporal()
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("modelo.gguf")
        try Data().write(to: archivo)

        let destino = EntradaModelos.analizar("file://\(archivo.path)")
        guard case .success(let destino) = destino, case .archivoLocal = destino else {
            Issue.record("se esperaba .archivoLocal para file://, llegó \(destino)")
            return
        }
    }

    // MARK: - Rechazos de URL

    @Test("Enlaces inválidos rechaza con motivo", arguments: [
        ("http://huggingface.co/org/modelo", ErrorEntradaModelos.esquemaNoPermitido("http")),
        ("javascript:alert(1)", ErrorEntradaModelos.esquemaNoPermitido("javascript")),
        ("ftp://huggingface.co/org/modelo", ErrorEntradaModelos.esquemaNoPermitido("ftp")),
        ("file://server/path/x.gguf", ErrorEntradaModelos.hostNoPermitido("server")),
        ("https://evil.com/org/modelo", ErrorEntradaModelos.hostNoPermitido("evil.com")),
        ("https://huggingface.co.evil.com/org/modelo", ErrorEntradaModelos.hostNoPermitido("huggingface.co.evil.com")),
        ("https://huggingface.co/org", ErrorEntradaModelos.urlInvalida("falta el repositorio tras el host")),
        ("https://huggingface.co/org/modelo?foo=bar", ErrorEntradaModelos.urlInvalida("parámetros de consulta no admitidos")),
        ("https://huggingface.co/org/modelo#frag", ErrorEntradaModelos.urlInvalida("fragmento no admitido")),
        ("https://user@huggingface.co/org/modelo", ErrorEntradaModelos.urlInvalida("contiene información de usuario")),
        ("https://huggingface.co:8080/org/modelo", ErrorEntradaModelos.urlInvalida("puerto no estándar (:8080)")),
        ("https://huggingface.co/org/../modelo", ErrorEntradaModelos.urlInvalida("segmento de ruta no válido")),
        ("https://civitai.com/models/", ErrorEntradaModelos.urlInvalida("se espera «/models/<id>»")),
        ("https://civitai.com/models/abc", ErrorEntradaModelos.urlInvalida("el id del modelo no es numérico")),
        ("https://civitai.com/models/123/extra", ErrorEntradaModelos.urlInvalida("se espera «/models/<id>»")),
        ("https://civitai.com/modelo/1234", ErrorEntradaModelos.urlInvalida("se espera «/models/<id>»")),
        ("https://civitai.com/models/1234/5678", ErrorEntradaModelos.urlInvalida("se espera «/models/<id>»")),
    ])
    func enlacesInvalidos(caso: (String, ErrorEntradaModelos)) {
        let (texto, errorEsperado) = caso
        let destino = EntradaModelos.analizar(texto)
        guard case .failure(let error) = destino else {
            Issue.record("se esperaba \(errorEsperado) para «\(texto)», llegó \(destino)")
            return
        }
        #expect(error == errorEsperado)
        #expect(!error.motivo.isEmpty)
    }

    @Test("Entradas con errores de forma", arguments: [
        ("", ErrorEntradaModelos.vacio),
        ("   \n  ", ErrorEntradaModelos.vacio),
        (String(repeating: "a", count: EntradaModelos.longitudMaxima + 1), ErrorEntradaModelos.longitudExcedida),
        ("models/foo.gguf", ErrorEntradaModelos.rutaInvalida),
        ("~/models/foo.gguf", ErrorEntradaModelos.rutaInvalida),
        ("huggingface.co/org/modelo", ErrorEntradaModelos.rutaInvalida),
        ("/\0", ErrorEntradaModelos.rutaInvalida),
    ])
    func entradasConError(caso: (String, ErrorEntradaModelos)) {
        let (texto, errorEsperado) = caso
        let destino = EntradaModelos.analizar(texto)
        guard case .failure(let error) = destino else {
            Issue.record("se esperaba \(errorEsperado) para «\(texto)», llegó \(destino)")
            return
        }
        #expect(error == errorEsperado)
        #expect(!error.motivo.isEmpty)
    }

    // MARK: - Rutas inválidas y archivos

    @Test("Rutas inválidas: inexistente, sin extensión válida, tipo no permitido")
    func rutasInvalidas() throws {
        let carpeta = temporal()
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }

        // Inexistente.
        let inexistente = EntradaModelos.analizar(carpeta.appendingPathComponent("no-existe.gguf").path)
        guard case .failure(let error) = inexistente else {
            Issue.record("se esperaba .rutaNoExiste, llegó \(inexistente)")
            return
        }
        #expect(error == .rutaNoExiste)

        // Tipo no permitido: extensión .txt.
        let txt = carpeta.appendingPathComponent("notas.txt")
        try Data().write(to: txt)
        let destinoTxt = EntradaModelos.analizar(txt.path)
        guard case .failure(let errorTxt) = destinoTxt else {
            Issue.record("se esperaba .tipoNoPermitido, llegó \(destinoTxt)")
            return
        }
        #expect(errorTxt == .tipoNoPermitido(".txt"))

        // Sin extensión.
        let sinExt = carpeta.appendingPathComponent("modelo")
        try Data().write(to: sinExt)
        let destinoSin = EntradaModelos.analizar(sinExt.path)
        guard case .failure(let errorSin) = destinoSin else {
            Issue.record("se esperaba .tipoNoPermitido «(sin extensión)», llegó \(destinoSin)")
            return
        }
        #expect(errorSin == .tipoNoPermitido("(sin extensión)"))

        // Enlace simbólico a archivo permitido: se acepta (resuelve dentro).
        let enlace = carpeta.appendingPathComponent("vista.gguf")
        try FileManager.default.createSymbolicLink(at: enlace, withDestinationURL: txt.appendingPathExtension("gguf"))
        _ = try Data().write(to: txt.appendingPathExtension("gguf"))
        let destinoEnlace = EntradaModelos.analizar(enlace.path)
        guard case .success(let destinoEnlace) = destinoEnlace, case .archivoLocal = destinoEnlace else {
            Issue.record("se esperaba .archivoLocal para enlace a .gguf, llegó \(destinoEnlace)")
            return
        }

        // Enlace simbólico a un blob sin extensión (patrón de Hugging Face): se
        // acepta — la extensión la dice la ruta visible, no el blob.
        let blob = carpeta.appendingPathComponent("blob-sin-extension")
        try Data().write(to: blob)
        let enlaceBlob = carpeta.appendingPathComponent("modelo.gguf")
        try FileManager.default.createSymbolicLink(at: enlaceBlob, withDestinationURL: blob)
        let destinoBlob = EntradaModelos.analizar(enlaceBlob.path)
        guard case .success(let destinoBlob) = destinoBlob, case .archivoLocal = destinoBlob else {
            Issue.record("se esperaba .archivoLocal para enlace a blob, llegó \(destinoBlob)")
            return
        }
    }

    // MARK: - Carpetas MLX: faltantes y saltos

    @Test("Carpeta sin config.json se rechaza")
    func carpetaSinConfig() throws {
        let carpeta = temporal()
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        try Data().write(to: carpeta.appendingPathComponent("modelo.safetensors"))

        let destino = EntradaModelos.analizar(carpeta.path)
        guard case .failure(let error) = destino else {
            Issue.record("se esperaba .faltaConfigJSON, llegó \(destino)")
            return
        }
        #expect(error == .faltaConfigJSON)
    }

    @Test("Carpeta MLX sin pesos se rechaza")
    func carpetaSinPesos() throws {
        let carpeta = temporal()
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        try Data().write(to: carpeta.appendingPathComponent("config.json"))

        let destino = EntradaModelos.analizar(carpeta.path)
        guard case .failure(let error) = destino else {
            Issue.record("se esperaba .faltaPesos, llegó \(destino)")
            return
        }
        #expect(error == .faltaPesos)
    }

    @Test("config.json como enlace simbólico fuera de la carpeta se rechaza")
    func configSaltaFuera() throws {
        let carpeta = temporal()
        let fuera = temporal("brida-outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fuera, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: carpeta)
            try? FileManager.default.removeItem(at: fuera)
        }
        try Data().write(to: fuera.appendingPathComponent("config.json"))
        try FileManager.default.createSymbolicLink(
            at: carpeta.appendingPathComponent("config.json"),
            withDestinationURL: fuera.appendingPathComponent("config.json"))
        try Data().write(to: carpeta.appendingPathComponent("modelo.safetensors"))

        let destino = EntradaModelos.analizar(carpeta.path)
        guard case .failure(let error) = destino else {
            Issue.record("se esperaba .symlinkFueraDeRuta, llegó \(destino)")
            return
        }
        #expect(error == .symlinkFueraDeRuta("config.json"))
    }

    @Test("Pesos como enlace simbólico fuera se rechaza")
    func pesoSaltaFuera() throws {
        let carpeta = temporal()
        let fuera = temporal("brida-outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fuera, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: carpeta)
            try? FileManager.default.removeItem(at: fuera)
        }
        try Data().write(to: carpeta.appendingPathComponent("config.json"))
        try Data().write(to: fuera.appendingPathComponent("modelo.safetensors"))
        try FileManager.default.createSymbolicLink(
            at: carpeta.appendingPathComponent("modelo.safetensors"),
            withDestinationURL: fuera.appendingPathComponent("modelo.safetensors"))

        let destino = EntradaModelos.analizar(carpeta.path)
        guard case .failure(let error) = destino else {
            Issue.record("se esperaba .symlinkFueraDeRuta, llegó \(destino)")
            return
        }
        #expect(error == .symlinkFueraDeRuta("modelo.safetensors"))
    }

    // MARK: - Rechazo determinismo

    @Test("El análisis es determinista para las mismas entradas")
    func determinismo() {
        let entradas = [
            "https://huggingface.co/org/modelo",
            "https://civitai.com/models/1234",
            "javascript:alert(1)",
            "/tmp/definitely-missing-fuzz.gguf",
            "models/foo.gguf",
        ]
        for texto in entradas {
            let uno = EntradaModelos.analizar(texto)
            let dos = EntradaModelos.analizar(texto)
            #expect(uno == dos, "no determinista para «\(texto)»")
        }
    }

    // MARK: - Fuzz determinista

    private struct XorShift64 {
        var state: UInt64
        mutating func siguiente() -> UInt64 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state
        }
        mutating func elegido<T>(_ opciones: [T]) -> T {
            opciones[Int(siguiente() % UInt64(opciones.count))]
        }
    }

    @Test func fuzzDeterminista() {
        var rng = XorShift64(state: 2026_11_25)

        let esquemas = ["https://", "HTTPS://", "http://", "https:", "ftp://", "file://", "file:", "javascript:", "", "brida://"]
        let hosts = ["huggingface.co", "civitai.com", "evil.com", "HUGGINGFACE.CO", "huggingface.co.evil.com", "localhost", "", "huggingface.co:443", "huggingface.co:8080"]
        let rutas = ["/org/modelo", "/org/modelo/tree/main", "/models/1234", "/models/999999999", "/", "/org", "/org/../x", "/org/./x", "/modelo", "/"]
        let rutasFicheros = ["/tmp/fuzz-modelo-missing.gguf", "/tmp/fuzz-modelo-missing.safetensors", "/tmp/fuzz-missing", "/Users/me/x.gguf", "/definitely-missing-fuzz.txt", "/definitely-missing-fuzz.gguf", "/tmp"]
        let ruido = ["@", "?", "#", "&", "=", "%", " ", "\n", "\t", "ñ", "€", "_", ".", ",", "|", "\0"]

        var entradas: [String] = []
        for _ in 0..<2_500 {
            var partes: [String] = []
            if rng.siguiente() % 3 != 0 {
                partes.append(rng.elegido(esquemas))
            }
            if rng.siguiente() % 4 == 0 {
                partes.append(rng.elegido(hosts))
            }
            if rng.siguiente() % 3 != 0 {
                partes.append(rng.elegido(rng.siguiente() % 2 == 0 ? rutas : rutasFicheros))
            }
            if rng.siguiente() % 3 == 0 {
                partes.append(rng.elegido(ruido))
            }
            if rng.siguiente() % 7 == 0 {
                partes.append(rng.elegido(ruido))
            }
            let texto = partes.joined()
            entradas.append(texto)
        }

        // Cincuenta entradas largas de más de 4096 caracteres: solo el tope las rechaza.
        let largas = (0..<50).map { i -> String in
            let prefijo = "https://huggingface.co/org/"
            let relleno = String(repeating: "a", count: EntradaModelos.longitudMaxima + 1 + i)
            return prefijo + relleno
        }
        entradas.append(contentsOf: largas)

        for texto in entradas {
            // 1. No lanza: el clasificador solo devuelve un Result.
            let destino = EntradaModelos.analizar(texto)

            // 2. Determinista.
            let destino2 = EntradaModelos.analizar(texto)
            #expect(destino == destino2, "no determinista para «\(texto)»")

            // 3. Los rechazos siempre tienen motivo no vacío.
            if case .failure(let error) = destino {
                #expect(!error.motivo.isEmpty, "motivo vacío para «\(texto)»")
            }

            // 4. Ninguna entrada válida usa un fragmento ni una consulta.
            if case .success(let destino) = destino {
                switch destino {
                case .hfURL(let url):
                    #expect(url.host?.lowercased() == "huggingface.co")
                    #expect(url.query == nil || url.query?.isEmpty == true)
                case .civitaiURL(let url):
                    #expect(url.host?.lowercased() == "civitai.com")
                    #expect(EntradaModelos.modeloCivitai(de: url) != nil)
                case .archivoLocal(let url):
                    #expect(url.isFileURL)
                case .carpetaMLX(let url):
                    #expect(url.isFileURL)
                }
            }
        }
    }
}

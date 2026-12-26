//
//  GLTFKit2VersionTests.swift — guarda del pin de GLTFKit2
//
//  Las pruebas de carga comprueban que un GLB/OBJ/USDZ carga, pero no detectan que
//  se revierta la versión de la dependencia: con el pin 0.5.10 una carga válida
//  pasaría igual. Esta prueba protege ese criterio: la versión y la revisión fijadas
//  en App/Package.swift y App/Package.resolved deben estar coordinadas entre sí y
//  corresponder a la última publicada de GLTFKit2.
//
import Testing
import Foundation

@Suite("GLTFKit2 — coordinación del pin entre los manifiestos", .estadoDePruebaPropio)
struct GLTFKit2VersionTests {

    /// Última publicada de GLTFKit2: versión y revisión (commit de la etiqueta anotada).
    /// El proyecto marca todas sus versiones como pre-release (incluida la 0.5.10 previa),
    /// así que se sigue la última publicada mientras el proyecto no publique una estable.
    static let versionEsperada = "0.5.15"
    static let revisionEsperada = "e69e354c4f31ea07b7816b8cbe2ddb28e897d073"

    @Test("Package.swift y Package.resolved fijan la misma versión y revisión de GLTFKit2")
    func pinCoordinado() throws {
        // Raíz del paquete: se localiza subiendo desde este fichero hasta Package.swift.
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        var raiz: URL?
        while true {
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent("Package.swift").path) {
                raiz = dir
                break
            }
            let padre = dir.deletingLastPathComponent()
            if padre.path == dir.path { break }
            dir = padre
        }
        guard let raiz else {
            Issue.record("No se encontró Package.swift subiendo desde el fichero de prueba")
            return
        }

        let manifiesto = try String(contentsOf: raiz.appendingPathComponent("Package.swift"), encoding: .utf8)
        let lockdata = try Data(contentsOf: raiz.appendingPathComponent("Package.resolved"))

        // Versión del manifiesto: la dependencia GLTFKit2 usa exact: "0.5.15".
        let patron = try NSRegularExpression(pattern: #"GLTFKit2\.git",\s*exact:\s*"([^"]+)"#)
        let alcance = NSRange(manifiesto.startIndex..<manifiesto.endIndex, in: manifiesto)
        guard let match = patron.firstMatch(in: manifiesto, options: [], range: alcance),
              let grupo = Range(match.range(at: 1), in: manifiesto) else {
            Issue.record("Package.swift no fija una versión exacta para GLTFKit2")
            return
        }
        let versionManifiesto = String(manifiesto[grupo])

        // Versión y revisión del lockfile: el pin de GLTFKit2.
        let json = try JSONSerialization.jsonObject(with: lockdata)
        let pins = (json as? [String: Any])?["pins"] as? [[String: Any]] ?? []
        let pin = pins.first { ($0["location"] as? String)?.contains("GLTFKit2") == true }
        let estado = pin?["state"] as? [String: Any]
        let versionLock = estado?["version"] as? String
        let revisionLock = estado?["revision"] as? String

        // Coordinación entre los dos ficheros: misma versión.
        #expect(versionManifiesto == versionLock)
        // El pin debe ser la última publicada esperada (versión y revisión coordinadas).
        #expect(versionManifiesto == GLTFKit2VersionTests.versionEsperada)
        #expect(revisionLock == GLTFKit2VersionTests.revisionEsperada)
    }
}
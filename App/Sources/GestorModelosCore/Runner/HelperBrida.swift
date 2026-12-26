import Foundation

enum HelperBrida {
    /// Única ruta de la puerta Rust: va dentro del bundle, junto al backend empaquetado.
    static func ruta(
        bundleURL: URL?,
        esEjecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> URL? {
        guard let bundleURL, bundleURL.isFileURL else { return nil }
        let bundle = bundleURL.standardizedFileURL.resolvingSymlinksInPath()
        guard bundle.path.hasPrefix("/") else { return nil }

        let candidata = bundle.appendingPathComponent("Contents/Helpers/brida", isDirectory: false)
        var esDirectorio: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidata.path, isDirectory: &esDirectorio),
              !esDirectorio.boolValue,
              esEjecutable(candidata.path) else { return nil }

        let resuelta = candidata.resolvingSymlinksInPath().standardizedFileURL
        guard resuelta.path.hasPrefix(bundle.path + "/Contents/Helpers/") else { return nil }
        return resuelta
    }
}

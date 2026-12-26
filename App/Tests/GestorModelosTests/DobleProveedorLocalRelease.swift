//
//  DobleProveedorLocalRelease.swift — proveedor local de pruebas
//
//  Doble de pruebas: lee el appcast y los artefactos de una carpeta, sin red. Vive
//  en el target de pruebas porque ningún flujo de producción lo consume. Exige
//  archivos regulares, topes de tamaño, descarga a un temporal en el mismo
//  directorio y tamaño exacto para los artefactos declarados.
//

import Foundation

extension ManifiestoRelease {
    /// Los bytes que publica el emisor: la forma canónica JCS con la firma incluida.
    nonisolated func bytesPublicados() throws -> Data {
        try CanonicalizacionJCS.canonico(CanonicalizacionJCS.objeto(JSONEncoder().encode(self)))
    }
}
@testable import GestorModelos

nonisolated struct ProveedorReleaseLocal: ProveedorManifiestoRelease {
    let carpeta: URL

    init(carpeta: URL) { self.carpeta = carpeta.standardizedFileURL }

    func leerManifiesto() async throws -> Data {
        let url = carpeta.appendingPathComponent(ManifiestoRelease.nombreAppcast)
        guard VerificadorManifiestoRelease.tamanoRegular(url) != nil,
              let datos = try? Data(contentsOf: url),
              datos.count <= ManifiestoRelease.tope else {
            throw ErrorActualizacionBrida.respuestaInvalida
        }
        return datos
    }

    /// El doble tampoco entrega huellas sin verificar: falla cerrado como el real.
    func ultimoRelease(_ configuracion: ConfiguracionActualizacionBrida) async throws -> ReleaseBrida {
        throw ErrorActualizacionBrida.sinVerificacion
    }

    func datos(_ url: URL) async throws -> Data {
        guard let archivo = rutaLocal(url),
              VerificadorManifiestoRelease.tamanoRegular(archivo) != nil,
              let datos = try? Data(contentsOf: archivo),
              datos.count <= ManifiestoRelease.tope else {
            throw ErrorActualizacionBrida.respuestaInvalida
        }
        return datos
    }

    func descargar(_ url: URL, a destino: URL) async throws {
        guard let archivo = rutaLocal(url) else { throw ErrorActualizacionBrida.destinoNoAdmitido }
        try copiar(archivo, a: destino, maximo: ProveedorAppcastGitHub.topeGenerico, exacto: false)
    }

    func descargarArtefacto(_ nombre: String, a destino: URL,
                            en verificado: ManifiestoVerificado) async throws {
        guard let artefacto = verificado.manifiesto.artefactos.first(where: { $0.nombre == nombre }),
              VerificadorManifiestoRelease.nombrePermitido(artefacto.nombre),
              let archivo = rutaLocal(carpeta.appendingPathComponent(artefacto.nombre)) else {
            throw ErrorActualizacionBrida.destinoNoAdmitido
        }
        try copiar(archivo, a: destino, maximo: artefacto.tamano, exacto: true)
    }

    private func rutaLocal(_ url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        let ruta = url.standardizedFileURL
        return ruta.path.hasPrefix(carpeta.path + "/") ? ruta : nil
    }

    /// Copia por bloques a un temporal hermano del destino, comprueba el tamaño y
    /// publica con un movimiento atómico; nunca deja un archivo parcial en el destino.
    private func copiar(_ origen: URL, a destino: URL, maximo: Int, exacto: Bool) throws {
        let gestor = FileManager.default
        try gestor.createDirectory(at: destino.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
        let temporal = destino.deletingLastPathComponent()
            .appendingPathComponent(".\(destino.lastPathComponent).tmp-\(UUID().uuidString)")
        defer { try? gestor.removeItem(at: temporal) }
        guard VerificadorManifiestoRelease.tamanoRegular(origen) != nil,
              let lectura = try? FileHandle(forReadingFrom: origen) else {
            throw ErrorActualizacionBrida.respuestaInvalida
        }
        defer { try? lectura.close() }
        gestor.createFile(atPath: temporal.path, contents: nil,
                          attributes: [.posixPermissions: 0o600])
        guard let escritura = try? FileHandle(forWritingTo: temporal) else {
            throw ErrorActualizacionBrida.respuestaInvalida
        }
        defer { try? escritura.close() }
        var total = 0
        while true {
            let trozo = try lectura.read(upToCount: 1 << 20) ?? Data()
            if trozo.isEmpty { break }
            total += trozo.count
            if total > maximo { throw ErrorManifiestoRelease.tamanoNoCoincide }
            try escritura.write(contentsOf: trozo)
        }
        if exacto, total != maximo { throw ErrorManifiestoRelease.tamanoNoCoincide }
        try escritura.close()
        if gestor.fileExists(atPath: destino.path) {
            _ = try gestor.replaceItemAt(destino, withItemAt: temporal,
                                         backupItemName: nil, options: [])
        } else {
            try gestor.moveItem(at: temporal, to: destino)
        }
    }
}

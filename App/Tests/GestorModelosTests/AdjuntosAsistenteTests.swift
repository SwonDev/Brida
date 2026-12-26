//
//  AdjuntosAsistenteTests.swift — pruebas focales del selector.
//
//  Cubren los casos negativos: enlace simbólico rechazado, tamaño excedido,
//  tipo no permitido, cancelación sin efectos, varios adjuntos en un lote y
//  entrega de metadatos sin ruta al contrato del caso.
//

import Foundation
import Testing
@testable import GestorModelosCore

@Suite("Selector de adjuntos del Asistente", .estadoDePruebaPropio)
struct AdjuntosAsistenteTests {
    private func carpeta(_ nombre: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("a24-02-\(nombre)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func archivo(_ carpeta: URL, _ nombre: String, _ bytes: Int,
                         contenido: String? = nil) throws -> URL {
        let url = carpeta.appendingPathComponent(nombre)
        let datos = contenido.map { Data($0.utf8) } ?? Data(repeating: 0x41, count: bytes)
        try datos.write(to: url)
        return url
    }

    private func esparcido(_ carpeta: URL, _ nombre: String, bytes: Int) throws -> URL {
        let url = carpeta.appendingPathComponent(nombre)
        FileManager.default.createFile(atPath: url.path, contents: Data())
        let mango = try FileHandle(forWritingTo: url)
        defer { try? mango.close() }
        try mango.truncate(atOffset: UInt64(bytes))
        return url
    }

    private func instantanea(_ carpeta: URL) throws -> [String: String] {
        let nombres = try FileManager.default.contentsOfDirectory(atPath: carpeta.path).sorted()
        var firma: [String: String] = [:]
        for nombre in nombres {
            let url = carpeta.appendingPathComponent(nombre)
            let valores = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let contenido = (try? Data(contentsOf: url)).map { "\($0.hashValue)" } ?? "sin-lectura"
            firma[nombre] = "\(valores.fileSize ?? -1)-\(valores.contentModificationDate?.timeIntervalSince1970 ?? 0)-\(contenido)"
        }
        return firma
    }

    private func dice(_ estado: EstadoAdjuntosAsistente, _ texto: String) -> Bool {
        estado.errores.contains { $0.mensaje.contains(texto) }
    }

    // MARK: Límites y tipos

    @Test("Los límites por omisión se enseñan antes de adjuntar")
    func limitesVisibles() {
        let limites = LimitesAdjuntosAsistente.predeterminados
        #expect(limites.maxArchivos == 8)
        #expect(limites.resumen(locale: Locale(identifier: "es")).contains("8 archivos"))
        #expect(limites.resumen(locale: Locale(identifier: "es")).contains("33,6 MB"))
        #expect(limites.resumen(locale: Locale(identifier: "es")).contains("100,7 MB"))
    }

    @Test("Un tipo fuera de la lista no se adjunta y dice cuál es el tipo admitido")
    func tipoNoPermitido() throws {
        let base = try carpeta("tipo")
        defer { try? FileManager.default.removeItem(at: base) }
        let zip = try archivo(base, "paquete.zip", 20)
        var estado = EstadoAdjuntosAsistente()
        estado.agregar(archivos: [zip])
        #expect(estado.adjuntos.isEmpty)
        #expect(dice(estado, "no es un tipo admitido"))
        #expect(dice(estado, "paquete.zip"))
        #expect(dice(estado, "log"))
    }

    @Test("Un archivo por encima del máximo se rechaza con su tamaño real")
    func tamanoExcedido() throws {
        let base = try carpeta("tamano")
        defer { try? FileManager.default.removeItem(at: base) }
        let grande = try archivo(base, "grande.log", 11)
        var estado = EstadoAdjuntosAsistente(
            limites: LimitesAdjuntosAsistente(maxArchivos: 4, maxBytesArchivo: 10, maxBytesTotal: 30))
        estado.agregar(archivos: [grande])
        #expect(estado.adjuntos.isEmpty)
        #expect(dice(estado, "«grande.log» ocupa 11 B"))
        #expect(dice(estado, "máximo por archivo es 10 B"))
    }

    @Test("Los límites por omisión también rechazan un archivo real de 33 MB")
    func tamanoPorOmision() throws {
        let base = try carpeta("33m")
        defer { try? FileManager.default.removeItem(at: base) }
        let grande = try esparcido(base, "vuelco.log", bytes: 33 * 1024 * 1024)
        var estado = EstadoAdjuntosAsistente()
        estado.agregar(archivos: [grande])
        #expect(estado.adjuntos.isEmpty)
        #expect(dice(estado, "máximo por archivo"))
    }

    @Test("El total y la cantidad se aplican antes de añadir")
    func totalYCantidad() throws {
        let base = try carpeta("total")
        defer { try? FileManager.default.removeItem(at: base) }
        let uno = try archivo(base, "uno.log", 8)
        let dos = try archivo(base, "dos.log", 8)
        let tres = try archivo(base, "tres.log", 8)
        var estado = EstadoAdjuntosAsistente(
            limites: LimitesAdjuntosAsistente(maxArchivos: 2, maxBytesArchivo: 64, maxBytesTotal: 10))
        estado.agregar(archivos: [uno, dos])
        #expect(estado.adjuntos.count == 1)
        #expect(dice(estado, "máximo total es 10 B"))

        var segundo = EstadoAdjuntosAsistente(
            limites: LimitesAdjuntosAsistente(maxArchivos: 2, maxBytesArchivo: 64, maxBytesTotal: 100))
        segundo.agregar(archivos: [uno, dos, tres])
        #expect(segundo.adjuntos.count == 2)
        #expect(dice(segundo, "Ya hay 2 adjuntos"))
    }

    // MARK: Enlaces simbólicos y escrituras

    @Test("Un enlace simbólico se rechaza y no se anexionan sus bytes")
    func enlaceSimbolicoRechazado() throws {
        let base = try carpeta("symlink")
        defer { try? FileManager.default.removeItem(at: base) }
        let destino = try archivo(base, "real.log", 0, contenido: "contenido real\n")
        let enlace = base.appendingPathComponent("atajo.log")
        try FileManager.default.createSymbolicLink(at: enlace, withDestinationURL: destino)
        var estado = EstadoAdjuntosAsistente()
        estado.agregar(archivos: [enlace])
        #expect(estado.adjuntos.isEmpty)
        #expect(dice(estado, "enlace simbólico y no se sigue"))
        #expect(try String(contentsOf: destino, encoding: .utf8) == "contenido real\n")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: enlace.path) == destino.path)
    }

    @Test("Validar no escribe en el archivo, ni en su carpeta, ni cambia su huella")
    func ceroEscrituras() throws {
        let base = try carpeta("escrituras")
        defer { try? FileManager.default.removeItem(at: base) }
        let log = try archivo(base, "sin-tocar.log", 30, contenido: "linea uno\nlinea dos\n")
        let antes = try instantanea(base)
        var estado = EstadoAdjuntosAsistente()
        estado.agregar(archivos: [log])
        estado.pegar(texto: "texto pegado")
        #expect(estado.adjuntos.count == 2)
        #expect(try instantanea(base) == antes)
        #expect(try String(contentsOf: log, encoding: .utf8) == "linea uno\nlinea dos\n")
    }

    // MARK: Cancelación

    @Test("Cancelar no toca la selección previa ni crea un error")
    func cancelacionSinEfectos() throws {
        let base = try carpeta("cancelar")
        defer { try? FileManager.default.removeItem(at: base) }
        let log = try archivo(base, "antes.log", 12)
        var estado = EstadoAdjuntosAsistente()
        estado.agregar(archivos: [log])
        let metadatos = estado.metadatosCaso
        estado.cancelar()
        #expect(estado.adjuntos.count == 1)
        #expect(estado.metadatosCaso == metadatos)
        #expect(estado.errores.isEmpty)
        #expect(estado.cancelado)
        estado.agregar(archivos: [])
        #expect(!estado.cancelado)
    }

    // MARK: Varios adjuntos y contrato del caso

    @Test("Varios adjuntos en un lote: tipos, tamaños, IDs opacos y fuente de archivo")
    func variosAdjuntos() throws {
        let base = try carpeta("varios")
        defer { try? FileManager.default.removeItem(at: base) }
        let texto = try archivo(base, "error.txt", 0, contenido: "boom\n")
        let log = try archivo(base, "app.log", 0, contenido: "trace\n")
        let config = try archivo(base, "ajustes.json", 0, contenido: "{}")
        let pdf = try archivo(base, "informe.pdf", 0, contenido: "%PDF-1.4\n")
        let captura = try archivo(base, "pantalla.png", 0, contenido: "png")
        var estado = EstadoAdjuntosAsistente()
        estado.agregar(archivos: [texto, log, config, pdf, captura])

        #expect(estado.adjuntos.count == 5)
        #expect(estado.errores.isEmpty)
        #expect(estado.adjuntos.map(\.tipo) == [.texto, .log, .configuracion, .informeCierre, .captura])
        #expect(estado.adjuntos.map(\.nombre) == ["error.txt", "app.log", "ajustes.json",
                                                  "informe.pdf", "pantalla.png"])
        #expect(estado.bytesTotales == 5 + 6 + 2 + 9 + 3)
        let ids = Set(estado.adjuntos.map(\.id))
        #expect(ids.count == 5)
        for id in ids { #expect(id.wholeMatch(of: /ad_[0-9a-f]{16}/) != nil) }
        #expect(estado.adjuntos.first?.fuente == .archivo(texto))
    }

    @Test("Los metadatos del caso son cuatro campos, sin ruta ni contenido")
    func metadatosDelCaso() throws {
        let base = try carpeta("contrato")
        defer { try? FileManager.default.removeItem(at: base) }
        let log = try archivo(base, "evidencia.log", 0, contenido: "fallo\n")
        var estado = EstadoAdjuntosAsistente()
        estado.agregar(archivos: [log])
        let datos = try JSONEncoder().encode(estado.metadatosCaso)
        let json = try #require(JSONSerialization.jsonObject(with: datos) as? [[String: Any]])
        #expect(json.count == 1)
        #expect(Set(json[0].keys) == ["id", "tipo", "nombre", "bytes"])
        #expect(json[0]["tipo"] as? String == "log")
        #expect(json[0]["bytes"] as? Int == 6)
        let plano = String(decoding: datos, as: UTF8.self)
        #expect(!plano.contains("/"))
        #expect(!plano.contains(base.path))
        #expect(plano.contains("evidencia.log"))
    }

    // MARK: Portapapeles

    @Test("Pegar guarda texto como adjunto de texto, sin archivo")
    func pegarTexto() {
        var estado = EstadoAdjuntosAsistente()
        estado.pegar(texto: "  error: no arranca\n")
        #expect(estado.adjuntos.count == 1)
        let adjunto = estado.adjuntos[0]
        #expect(adjunto.tipo == .texto)
        #expect(adjunto.nombre == "Texto pegado.txt")
        #expect(adjunto.bytes == Data("  error: no arranca\n".utf8).count)
        #expect(adjunto.fuente == .pegado(Data("  error: no arranca\n".utf8)))
        #expect(adjunto.metadatosCaso.tipo == "texto")
    }

    @Test("Un portapapeles vacío se explica y no añade nada")
    func portapapelesVacio() {
        var estado = EstadoAdjuntosAsistente()
        estado.pegar(texto: "  \n\t ")
        #expect(estado.adjuntos.isEmpty)
        #expect(dice(estado, "El portapapeles no tiene texto"))
    }

    @Test("El texto pegado respeta el máximo por archivo")
    func textoDemasiadoGrande() {
        var estado = EstadoAdjuntosAsistente(
            limites: LimitesAdjuntosAsistente(maxArchivos: 2, maxBytesArchivo: 4, maxBytesTotal: 20))
        estado.pegar(texto: "12345")
        #expect(estado.adjuntos.isEmpty)
        #expect(dice(estado, "supera el máximo de 4 B"))
    }

    @Test("Quitar descarta primero cualquier aviso y deja el resto intacto")
    func quitar() throws {
        let base = try carpeta("quitar")
        defer { try? FileManager.default.removeItem(at: base) }
        let uno = try archivo(base, "uno.log", 4)
        let dos = try archivo(base, "dos.log", 4)
        let zip = try archivo(base, "tres.zip", 4)
        var estado = EstadoAdjuntosAsistente()
        estado.agregar(archivos: [uno, dos])
        estado.agregar(archivos: [zip])
        #expect(estado.errores.count == 1)
        estado.quitar(id: estado.adjuntos[0].id)
        #expect(estado.adjuntos.count == 1)
        #expect(estado.errores.isEmpty)
        #expect(estado.cancelado == false)
    }
}

import CoreGraphics
import Foundation
import GestorModelosCore
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import GestorModelos

@Suite("Galería: tableros y etiquetas", .estadoDePruebaPropio)
struct OrganizacionGaleriaTests {
    @Test("Un nombre vacío no crea tablero y uno largo se recorta")
    func nombreDeTablero() {
        var estado = OrganizacionGaleria()
        #expect(estado.crearTablero(nombre: "   ") == nil)
        #expect(estado.tableros.isEmpty)
        let id = estado.crearTablero(nombre: String(repeating: "x", count: 200))
        #expect(id != nil)
        #expect(estado.tableros.first?.nombre.count == OrganizacionGaleria.longitudMaximaNombre)
    }

    @Test("Los nombres de tablero duplicados no crean chips indistinguibles")
    func rechazaTablerosDuplicados() {
        var estado = OrganizacionGaleria()
        #expect(estado.crearTablero(nombre: "Retratos", id: "uno") == "uno")
        #expect(estado.crearTablero(nombre: " retratos ", id: "dos") == nil)
        #expect(estado.tableros.map(\.id) == ["uno"])
    }

    @Test("Añadir no repite elementos y conserva el orden de llegada")
    func añadirSinDuplicados() {
        var estado = OrganizacionGaleria()
        let id = estado.crearTablero(nombre: "Campaña", id: "t1") ?? ""
        estado.añadir(["b", "a"], alTablero: id)
        estado.añadir(["a", "c"], alTablero: id)
        #expect(estado.tableros.first?.jobIds == ["b", "a", "c"])
        estado.añadir(["z"], alTablero: "no-existe")
        #expect(estado.tableros.count == 1)
    }

    @Test("Borrar un tablero conserva las etiquetas y las versiones de sus elementos")
    func borrarTableroNoBorraElementos() {
        var estado = OrganizacionGaleria()
        let id = estado.crearTablero(nombre: "Pruebas", id: "t1") ?? ""
        estado.añadir(["job-1", "job-2"], alTablero: id)
        estado.etiquetar(["job-1"], con: "retrato")
        estado.borrarTablero(id)
        #expect(estado.tableros.isEmpty)
        #expect(estado.jobIds(delTablero: id).isEmpty)
        #expect(estado.etiquetasDe("job-1") == ["retrato"])
    }

    @Test("Las etiquetas no distinguen mayúsculas y no se repiten por elemento")
    func etiquetasInsensiblesAMayusculas() {
        var estado = OrganizacionGaleria()
        estado.etiquetar(["a", "b"], con: "Retrato")
        estado.etiquetar(["a"], con: "retrato ")
        estado.etiquetar(["b"], con: "   ")
        #expect(estado.etiquetasDe("a") == ["Retrato"])
        #expect(estado.jobIds(conEtiqueta: "RETRATO") == ["a", "b"])
        #expect(estado.todasLasEtiquetas == ["Retrato"])
        estado.quitarEtiqueta("retrato", de: ["a", "b"])
        #expect(estado.etiquetasDe("a").isEmpty)
        #expect(estado.jobIds(conEtiqueta: "Retrato").isEmpty)
    }

    @Test("La etiqueta acepta una almohadilla y no la duplica en el chip")
    func normalizaAlmohadilla() {
        var estado = OrganizacionGaleria()
        let aplicada = estado.etiquetar(["job"], con: "  ##retrato  ")
        #expect(aplicada)
        #expect(estado.etiquetasDe("job") == ["retrato"])
        #expect(estado.todasLasEtiquetas == ["retrato"])
        let etiquetaVaciaAplicada = estado.etiquetar(["job"], con: "##")
        #expect(!etiquetaVaciaAplicada)
    }

    @Test("La grafía de etiquetas equivalentes no depende del orden del diccionario")
    func grafiaCanonicaDeterminista() {
        for _ in 0..<50 {
            var estado = OrganizacionGaleria()
            estado.etiquetar(["z"], con: "retrato")
            estado.etiquetar(["a"], con: "Retrato")
            #expect(estado.todasLasEtiquetas == ["Retrato"])
        }
    }

    @Test("Cien elementos en un tablero se leen sin perder ninguno")
    func cienElementos() {
        var estado = OrganizacionGaleria()
        let id = estado.crearTablero(nombre: "Lote", id: "lote") ?? ""
        let ids = (1...100).map { "job-\($0)" }
        estado.añadir(ids, alTablero: id)
        estado.añadir(ids, alTablero: id)
        #expect(estado.jobIds(delTablero: id).count == 100)
        #expect(estado.tablerosQueContienen("job-100").map(\.id) == ["lote"])
    }

    @MainActor
    @Test("Tableros, etiquetas y versiones sobreviven a un reinicio")
    func persistenciaEntreArranques() throws {
        let defaults = DefaultsDePrueba.nuevo()

        let primera = AlmacenOrganizacionGaleria(almacenamiento: defaults)
        primera.cargar()
        let id = try #require(primera.crearTablero(nombre: "Selección"))
        primera.añadir(["job-1"], alTablero: id)
        primera.etiquetar(["job-1"], con: "final")

        let segunda = AlmacenOrganizacionGaleria(almacenamiento: defaults)
        segunda.cargar()
        #expect(segunda.estado.tableros.map(\.nombre) == ["Selección"])
        #expect(segunda.estado.jobIds(delTablero: id) == ["job-1"])
        #expect(segunda.estado.etiquetasDe("job-1") == ["final"])
    }
}

@Suite("Galería: borrar un tablero pide confirmación una vez", .estadoDePruebaPropio)
@MainActor
struct BorrarTableroConfirmacionTests {
    @Test("Pedir borrar no borra hasta confirmar; cancelar lo deja y confirmar lo quita una sola vez")
    func borrarTableroPideConfirmacion() throws {
        let organizacion = AlmacenOrganizacionGaleria(almacenamiento: DefaultsDePrueba.nuevo())
        let almacen = AlmacenGaleria(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
                                     organizacion: organizacion)
        let id = try #require(almacen.organizacion.crearTablero(nombre: "Borrador"))
        almacen.filtroOrganizacion = .tablero(id)

        almacen.pedirBorrarTablero(id)
        almacen.pedirBorrarTablero(id)
        #expect(almacen.tableroPendienteBorrar == id)
        #expect(almacen.organizacion.estado.tableros.map(\.id) == [id])

        almacen.cancelarBorradoTablero()
        #expect(almacen.tableroPendienteBorrar == nil)
        #expect(almacen.organizacion.estado.tableros.map(\.id) == [id])

        almacen.pedirBorrarTablero(id)
        almacen.confirmarBorradoTablero()
        almacen.confirmarBorradoTablero()
        #expect(almacen.tableroPendienteBorrar == nil)
        #expect(almacen.organizacion.estado.tableros.isEmpty)
        #expect(almacen.filtroOrganizacion == .todas)
    }
}

@Suite("Galería: la hoja de texto cierra su capa, nunca la app", .estadoDePruebaPropio)
@MainActor
struct HojaTextoGaleriaTests {
    @Test("Cerrar una hoja quita solo su capa; la capa de debajo sigue montada")
    func cerrarQuitaSoloSuCapa() {
        let superposiciones = SuperposicionesBrida()
        let debajo = UUID()
        let hoja = UUID()
        let cerrarDebajo: @MainActor @Sendable () -> Void = { superposiciones.quitar(debajo) }
        let cerrarHoja: @MainActor @Sendable () -> Void = { superposiciones.quitar(hoja) }
        superposiciones.mostrar(.init(id: debajo, tipo: .hoja, titulo: "Galería",
                                      contenido: AnyView(EmptyView()), cerrar: cerrarDebajo), en: nil)
        superposiciones.mostrar(.init(id: hoja, tipo: .hoja, titulo: "Nuevo tablero",
                                      contenido: AnyView(EmptyView()), cerrar: cerrarHoja), en: nil)
        #expect(superposiciones.capas.map(\.id) == [debajo, hoja])

        CerrarBrida(capa: hoja)()

        #expect(superposiciones.capas.map(\.id) == [debajo])
    }

    @Test("Un cierre sin capa asociada no quita ninguna capa")
    func cierreSinCapaNoQuitaNada() {
        let superposiciones = SuperposicionesBrida()
        let id = UUID()
        let cerrar: @MainActor @Sendable () -> Void = { superposiciones.quitar(id) }
        superposiciones.mostrar(.init(id: id, tipo: .hoja, titulo: "Nuevo tablero",
                                      contenido: AnyView(EmptyView()), cerrar: cerrar), en: nil)

        CerrarBrida(capa: nil)()

        #expect(superposiciones.capas.map(\.id) == [id])
    }
}

@Suite("Galería: cien tarjetas en la rejilla y miniaturas acotadas", .estadoDePruebaPropio)
struct GaleriaCienTarjetasTests {
    private func carpetaTemporal() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("rejilla-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func escribirPNG(en url: URL, ancho: Int, alto: Int) throws {
        guard let contexto = CGContext(data: nil, width: ancho, height: alto, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let imagen = contexto.makeImage(),
              let destino = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw Fallo() }
        contexto.setFillColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1)
        contexto.fill(CGRect(x: 0, y: 0, width: ancho, height: alto))
        CGImageDestinationAddImage(destino, imagen, nil)
        guard CGImageDestinationFinalize(destino) else { throw Fallo() }
    }

    private struct Fallo: Error {}

    @Test("Cien tarjetas llegan a la rejilla y los filtros de tablero y etiqueta la recorren entera")
    @MainActor func cienTarjetasEnLaRejilla() async throws {
        let base = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: base) }
        let instantanea = AlmacenInstantaneaSeccion<InstantaneaGaleria>(
            url: base.appendingPathComponent("galeria.json"))
        let filas = (1...100).map { indice in
            InstantaneaGaleria.Fila(ElementoGaleria(
                jobId: "job-\(indice)", tipo: "imagen", modo: "txt2img", motorId: "comfyui",
                motorVersion: "1", estado: "completado", fecha: "2026-12-01",
                carpeta: "/tmp/job-\(indice)", bytes: 1024, salidas: [], duracionS: nil, benchmark: false))
        }
        try await instantanea.escribir(InstantaneaGaleria(elementos: filas, total: 100),
                                       ahora: Date(timeIntervalSince1970: 0), generacion: 1)
        let defaults = DefaultsDePrueba.nuevo()
        let organizacion = AlmacenOrganizacionGaleria(almacenamiento: defaults)
        let almacen = AlmacenGaleria(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
                                     instantanea: instantanea, organizacion: organizacion)
        await almacen.preparar()
        #expect(almacen.elementos.count == 100)

        #expect(almacen.elementosVisibles.count == 100)

        let tablero = try #require(almacen.organizacion.crearTablero(nombre: "Cien"))
        almacen.organizacion.añadir((1...100).map { "job-\($0)" }, alTablero: tablero)
        almacen.filtroOrganizacion = .tablero(tablero)
        #expect(almacen.elementosVisibles.count == 100)

        almacen.organizacion.etiquetar(["job-7"], con: "retrato")
        almacen.filtroOrganizacion = .etiqueta("retrato")
        #expect(almacen.elementosVisibles.map(\.jobId) == ["job-7"])
        almacen.limpiarFiltros()
        #expect(almacen.filtroOrganizacion == .todas)
        #expect(almacen.elementosVisibles.count == 100)
    }

    @Test("La miniatura se decodifica al lado pedido y no carga la imagen completa")
    func miniaturaAcotada() throws {
        let base = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: base) }
        let url = base.appendingPathComponent("grande.png")
        try escribirPNG(en: url, ancho: 2400, alto: 1600)

        let lista = try #require(GaleriaGeneraciones.miniatura(url, lado: 144))
        #expect(lista.width <= 144 && lista.height <= 144)
        #expect(lista.bytesPerRow * lista.height <= 144 * 144 * 4)

        let rejilla = try #require(GaleriaGeneraciones.miniatura(url, lado: 400))
        #expect(rejilla.width <= 400 && rejilla.height <= 400)
        #expect(rejilla.bytesPerRow * rejilla.height <= 400 * 400 * 4)
    }
}

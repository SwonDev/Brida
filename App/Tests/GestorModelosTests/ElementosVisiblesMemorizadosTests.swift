import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// `elementosVisibles` se memoriza. Estas pruebas siembran la Galería por sus caminos reales
/// (semilla de volumen o listado del backend) y comprueban que cada cambio que altera el resultado
/// lo invalida: texto, duración, recarga, organización, etiqueta y borrado.
@Suite("Galería: elementos visibles memorizados", .estadoDePruebaPropio)
@MainActor
struct ElementosVisiblesMemorizadosTests {
    private func almacen(organizacion: AlmacenOrganizacionGaleria? = nil) -> AlmacenGaleria {
        let org = organizacion ?? AlmacenOrganizacionGaleria(almacenamiento: DefaultsDePrueba.nuevo())
        return AlmacenGaleria(organizacion: org)
    }

    private func sembrar(_ almacen: AlmacenGaleria, tarjetas n: Int) async {
        await almacen.recargar(argumentos: ["--seccion=galeria", "--volumen=generaciones",
                                            "--volumen-n=\(n)"])
    }

    private func ids(_ almacen: AlmacenGaleria) -> [String] {
        almacen.elementosVisibles.map(\.jobId)
    }

    @Test("El filtro de texto devuelve solo las coincidencias, en su orden")
    func filtroDeTexto() async {
        let almacen = almacen()
        await sembrar(almacen, tarjetas: 3)
        let todas = almacen.elementos.map(\.jobId)
        almacen.filtroTexto = "00001"
        #expect(ids(almacen) == [todas[1]])
        almacen.filtroTexto = "  "
        #expect(ids(almacen) == todas)
    }

    @Test("Una recarga con más elementos sustituye el resultado memorizado")
    func recargaInvalida() async {
        let almacen = almacen()
        await sembrar(almacen, tarjetas: 2)
        #expect(ids(almacen).count == 2)
        await sembrar(almacen, tarjetas: 3)
        #expect(ids(almacen).count == 3)
    }

    @Test("La duración mínima invalida el resultado memorizado")
    func duracionInvalida() async {
        let almacen = almacen()
        await sembrar(almacen, tarjetas: 3)
        let antes = ids(almacen)
        almacen.filtroDuracionMinima = 5
        let esperadas = almacen.elementos
            .filter { ($0.duracionS ?? $0.metricas?.duracionS ?? 0) >= 5 }
            .map(\.jobId)
        #expect(ids(almacen) == esperadas)
        almacen.filtroDuracionMinima = nil
        #expect(ids(almacen) == antes)
    }

    @Test("Crear un tablero y añadirle una generación invalida el filtro por tablero")
    func tableroInvalida() async throws {
        let almacen = almacen()
        await sembrar(almacen, tarjetas: 2)
        let jobs = almacen.elementos.map(\.jobId)
        let tablero = try #require(almacen.organizacion.crearTablero(nombre: "Favoritas"))
        almacen.filtroOrganizacion = .tablero(tablero)
        #expect(ids(almacen).isEmpty)
        almacen.organizacion.añadir([jobs[1]], alTablero: tablero)
        #expect(ids(almacen) == [jobs[1]])
    }

    @Test("Quitar una generación y borrar el tablero invalidan el filtro")
    func quitarYBorrarTableroInvalidan() async throws {
        let almacen = almacen()
        await sembrar(almacen, tarjetas: 2)
        let job = try #require(almacen.elementos.first?.jobId)
        let tablero = try #require(almacen.organizacion.crearTablero(nombre: "Lectura"))
        almacen.organizacion.añadir([job], alTablero: tablero)
        almacen.filtroOrganizacion = .tablero(tablero)
        #expect(ids(almacen) == [job])

        almacen.organizacion.quitar([job], delTablero: tablero)
        #expect(ids(almacen).isEmpty)

        almacen.organizacion.añadir([job], alTablero: tablero)
        #expect(ids(almacen) == [job])
        almacen.organizacion.borrarTablero(tablero)
        #expect(ids(almacen).isEmpty)
    }

    @Test("Etiquetar y quitar la etiqueta invalida el filtro por etiqueta")
    func etiquetaInvalida() async {
        let almacen = almacen()
        await sembrar(almacen, tarjetas: 3)
        let jobs = almacen.elementos.map(\.jobId)
        almacen.filtroOrganizacion = .etiqueta("revisar")
        #expect(ids(almacen).isEmpty)
        #expect(almacen.organizacion.etiquetar([jobs[0], jobs[2]], con: "revisar"))
        #expect(ids(almacen) == [jobs[0], jobs[2]])
        almacen.organizacion.quitarEtiqueta("revisar", de: [jobs[2]])
        #expect(ids(almacen) == [jobs[0]])
    }

    @Test("Cambiar el orden vuelve a leer las filas en el orden del contrato")
    func ordenInvalida() async throws {
        let recibidaAntiguo = SeñalPrueba()
        let cliente = BackendCliente(ejecutor: EjecutorIntentsFalso { orden, stdin in
            guard orden == .generacionesListar else {
                throw DobleAlmacenError.sinRespuesta(orden)
            }
            let entrada = try JSONSerialization.jsonObject(with: stdin ?? Data()) as? [String: Any]
            let ordenSolicitado = entrada?["orden"] as? String ?? "reciente"
            if ordenSolicitado == "antiguo" { recibidaAntiguo.marcar() }
            let jobIds = ordenSolicitado == "antiguo" ? ["dos", "uno"] : ["uno", "dos"]
            return Data(listadoJSON(jobIds).utf8)
        })
        let almacen = AlmacenGaleria(cliente: cliente, firmador: FirmadorFalsoBrida(),
                                     indexadorSpotlight: IndexadorGaleriaDoble())
        await almacen.recargar()
        #expect(ids(almacen) == ["uno", "dos"])

        almacen.orden = "antiguo"
        // La señal es la sincronización; sin techo de pared: bajo la carga de la suite
        // completa la recarga (una tarea MainActor) puede tardar más que cualquier plazo
        // fijo. La aserción final exige el reordenado del contrato, que solo puede venir
        // de una lectura nueva con `orden=antiguo`.
        #expect(await recibidaAntiguo.esperar())
        _ = await esperarConPlazo(cada: .milliseconds(5)) { ids(almacen) == ["dos", "uno"] }
        #expect(ids(almacen) == ["dos", "uno"])
    }

    @Test("Borrar una generación invalida el resultado memorizado")
    func borradoInvalida() async throws {
        let listado = listadoJSON(["uno", "dos"])
        let cliente = BackendCliente(ejecutor: EjecutorIntentsFalso { orden, stdin in
            let texto = stdin.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            switch orden {
            case .generacionesListar:
                return Data(listado.utf8)
            case .generacionesBorrar:
                return Data((texto.contains("\"confirmacion\"") ? borrado("uno") : preparado("uno")).utf8)
            default:
                throw DobleAlmacenError.sinRespuesta(orden)
            }
        })
        let almacen = AlmacenGaleria(cliente: cliente, firmador: FirmadorFalsoBrida(),
                                     indexadorSpotlight: IndexadorGaleriaDoble())
        await almacen.recargar()
        #expect(ids(almacen) == ["uno", "dos"])

        await almacen.prepararBorrado(ids: ["uno"])
        let huella = try #require(almacen.solicitudBorrado?.huella)
        await almacen.ejecutarBorrado(.trasClicExplicito(
            accion: AccionFirmableBrida.generacionesBorrar.rawValue, huella: huella))
        #expect(ids(almacen) == ["dos"])
    }

    // MARK: Respuestas del backend para el borrado y el listado

    nonisolated private func elemento(_ jobId: String) -> String {
        "{\"job_id\":\"\(jobId)\",\"tipo\":\"imagen\",\"estado\":\"completado\","
            + "\"fecha\":\"2026-11-30\",\"salidas\":[],\"modelo\":null}"
    }

    nonisolated private func listadoJSON(_ jobIds: [String]) -> String {
        "{\"version_contrato\":1,\"ambito\":\"galeria\",\"elementos\":["
            + jobIds.map { elemento($0) }.joined(separator: ",")
            + "],\"total\":\(jobIds.count),\"siguiente_cursor\":null,"
            + "\"papelera_disponible\":true,\"red\":{\"usa\":false},"
            + "\"lee_llavero\":false,\"error\":null}"
    }

    nonisolated private func preparado(_ jobId: String) -> String {
        "{\"version_contrato\":1,\"estado\":\"preparado\",\"operacion_id\":\"op-r616\","
            + "\"elementos\":[{\"job_id\":\"\(jobId)\",\"tipo\":\"imagen\"}],"
            + "\"confirmacion\":{\"requerida\":true,\"huella\":\"sha256:r616\",\"confirmado\":false},"
            + "\"restaurable\":true}"
    }

    nonisolated private func borrado(_ jobId: String) -> String {
        "{\"version_contrato\":1,\"estado\":\"borrado\",\"borrados\":[\"\(jobId)\"]}"
    }
}

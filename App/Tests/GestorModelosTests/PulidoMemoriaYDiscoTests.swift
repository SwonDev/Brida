//
//  PulidoMemoriaYDiscoTests — memoria sin doble recuento, disco obsoleto con la
//  biblioteca desmontada, estado y versión de motores, nombre de descargas de
//  Civitai y texto de Ajustes.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Pulido", .estadoDePruebaPropio)
@MainActor
struct PulidoMemoriaYDiscoTests {
    // MARK: Bloqueo 2: gráfica de memoria

    @Test("Los tramos de memoria no se solapan, suman la RAM y ninguno es negativo")
    func memoriaSumaLaRAM() {
        let casos: [(ram: Double, wired: Double, modelos: Double)] = [
            (128, 78.6, 75.6),   // el caso de la captura: los modelos están dentro de lo reservado
            (128, 20, 75.6),     // modelos mayores que lo reservado
            (128, 200, 10),      // reservada mayor que la RAM
            (128, 0, 0),
            (0, 0, 0),
            (64, 64, 64),
            (128, -3, -1),       // lecturas absurdas
        ]
        for caso in casos {
            let t = DatosPanel.segmentosMemoria(ramTotal: caso.ram, usada: caso.wired, modelos: caso.modelos)
            #expect(t.modelos >= 0 && t.resto >= 0 && t.libre >= 0, "ningún tramo es negativo: \(caso)")
            #expect(abs(t.modelos + t.resto + t.libre - max(0, caso.ram)) < 1e-9,
                    "la suma es la RAM: \(caso)")
        }
        let real = DatosPanel.segmentosMemoria(ramTotal: 128, usada: 78.6, modelos: 75.6)
        #expect(abs(real.modelos - 75.6) < 1e-9)
        #expect(abs(real.resto - 3.0) < 1e-9)
        #expect(abs(real.libre - 49.4) < 1e-9)
    }

    @Test("Los puntos de Inicio salen de ese reparto y suman la RAM del sistema")
    func puntosDeInicio() throws {
        let estado = try Fixture.decodificar(RespuestaEstadoApp.self, "real_estado_app")
        let ram = 128.0
        let t = DatosPanel.segmentosMemoria(ramTotal: ram, usada: 78.6, modelos: estado.modelos.compactMap(\.ramGib).reduce(0, +))
        #expect(abs(t.modelos + t.resto + t.libre - ram) < 1e-9)
    }

    // MARK: Bloqueo 1: disco obsoleto

    @Test("Con DiscoTrabajo desmontado el disco es obsoleto, lleva la hora y no dice «ahora»")
    func discoObsoleto() {
        let lectura = Date(timeIntervalSince1970: 1_795_000_000)
        let marca = MarcaFrescura(capturado: lectura, fuente: "disco", tipo: .archivoGuardado)
        let desmontado = DatosPanel.presentacionDisco(
            discoLibre: 669.8, discoTotal: 1907.5, marca: marca, desmontado: true,
            formatoHora: { _ in "21:14" })
        #expect(desmontado.obsoleto)
        #expect(desmontado.detalle == "Desconectado · visto por última vez 21:14")
        #expect(desmontado.frescura == nil)
        #expect(!desmontado.detalle.contains("ahora"))

        let montado = DatosPanel.presentacionDisco(
            discoLibre: 669.8, discoTotal: 1907.5, marca: marca, desmontado: false)
        #expect(!montado.obsoleto)
        #expect(montado.frescura == marca)
        #expect(montado.detalle.hasPrefix("libres de"))

        let sinLectura = DatosPanel.presentacionDisco(
            discoLibre: 0, discoTotal: 0, marca: nil, desmontado: true)
        #expect(sinLectura.valor == "Sin dato")
        #expect(sinLectura.detalle == "Desconectado · nunca se ha mirado")
    }

    @Test("Planificar y confirmar descargas se deshabilitan con DiscoTrabajo desmontado y dan su motivo")
    func accionesDeshabilitadas() {
        let estado = EstadoCondiciones(activas: [.almacenamientoDesmontado])
        #expect(estado.motivoBloqueo(para: .descargar) == "El disco principal está desconectado.")
        #expect(estado.motivoBloqueo(para: .instalarMotor) == "El disco principal está desconectado.")
        #expect(estado.motivoBloqueo(para: .actuarSobreModelos) == nil)
    }

    // MARK: Bloqueo 3: motores

    private func motor(instalada: String, disponible: String?, estado: String, pendiente: Bool?) throws -> FilaMotor {
        let json = """
        {"id":"llamacpp","version_instalada":"\(instalada)","version_disponible":\(disponible.map { "\"\($0)\"" } ?? "null"),
         "origen_oficial":"ggml-org/llama.cpp","sha256":null,"estado":"\(estado)","salud":null,
         "modelos_compatibles":[],"actualizacion_pendiente":\(pendiente.map { $0 ? "true" : "false" } ?? "null")}
        """
        return FilaMotor(try JSONDecoder().decode(MotorCatalogo.self, from: Data(json.utf8)))
    }

    @Test("Actualización pendiente: insignia, «b12680 → b12681» en minúsculas y texto completo aparte")
    func motorConActualizacion() throws {
        let fila = try motor(instalada: "B12680", disponible: "B12681",
                             estado: "b12680 → b12681 (la actualización espera a que no haya modelos cargados)",
                             pendiente: true)
        #expect(fila.actualizacionDisponible)
        #expect(fila.versionInstalada == "b12680")
        #expect(fila.textoVersion == "b12680 → b12681")
        let tooltip = try #require(fila.textoActualizacion)
        #expect(tooltip.contains("Actualización disponible"))
        #expect(tooltip.contains("Instalada: b12680"))
        #expect(tooltip.contains("Disponible: b12681"))
    }

    @Test("Sin actualización la columna Versión muestra solo la instalada")
    func motorAlDia() throws {
        let fila = try motor(instalada: "b12681", disponible: "b12681", estado: "al día", pendiente: false)
        #expect(!fila.actualizacionDisponible)
        #expect(fila.textoVersion == "b12681")
        #expect(fila.textoActualizacion == nil)
    }

    @Test("El texto histórico «a → b» no basta: sin bandera ni versión nueva no hay actualización")
    func motorSaltoEnElEstado() throws {
        let fila = try motor(instalada: "b12680", disponible: nil, estado: "b12680 → b12681 (nueva)", pendiente: nil)
        #expect(!fila.actualizacionDisponible)
        #expect(fila.textoVersion == "b12680")
        #expect(fila.textoActualizacion == nil)
    }

    // MARK: Menores

    @Test("Descargas de Civitai con el id numérico como resumen usan el archivo guardado")
    func tituloDescargaCivitai() throws {
        func descarga(resumen: String, destino: String?) throws -> Descarga {
            let ruta = destino.map { "\"\($0)\"" } ?? "null"
            let json = """
            {"id":"d1","entrada":{"origen":"civitai","modelo":"16014","version":"28907"},
             "resumen":{"que":"\(resumen)","bytes":18986312},"estado":"completado","mensaje":null,
             "bytes_total":18986312,"bytes_hechos":18986312,"creado":null,"actualizado":null,
             "archivo_destino":\(ruta),"ident":null,"archivos":[]}
            """
            return try JSONDecoder().decode(Descarga.self, from: Data(json.utf8))
        }
        let conArchivo = try descarga(resumen: "16014",
                                      destino: "/volumen-simulado/AI/imagen/loras/SD 1.5/animeoutlineV4_16.safetensors")
        #expect(PresentacionDescargas.titulo(conArchivo) == "animeoutlineV4_16")
        #expect(PresentacionDescargas.titulo(try descarga(resumen: "16014", destino: nil)) == "Civitai · modelo 16014")
        #expect(PresentacionDescargas.titulo(try descarga(resumen: "Detail Tweaker LoRA", destino: nil)) == "Detail Tweaker LoRA")
    }

    @Test("Ajustes · Contenido describe el estado real de «Contenido para adultos»")
    func textoContenido() {
        #expect(AjustesContenidoVista.descripcion(adultos: true).contains("Muestra"))
        #expect(AjustesContenidoVista.descripcion(adultos: true).contains("de Civitai"))
        #expect(!AjustesContenidoVista.descripcion(adultos: false).contains("Muestra"))
        #expect(AjustesContenidoVista.descripcion(adultos: false).contains("no muestra"))
    }

    @Test("No queda ningún ProgressView nativo en las fuentes de la app")
    func sinGiradorNativo() throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        let enumerador = try #require(FileManager.default.enumerator(at: raiz, includingPropertiesForKeys: nil))
        for case let url as URL in enumerador where url.pathExtension == "swift" {
            let texto = try String(contentsOf: url, encoding: .utf8)
            #expect(!texto.contains("ProgressView("), "\(url.lastPathComponent) usa ProgressView")
        }
    }

    @Test("La tarjeta de Civitai lleva creador, descargas y «me gusta» en una línea fija, sin banda de hover")
    func tarjetaConLineaFija() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos/TarjetaCivitai.swift")
        let texto = try String(contentsOf: url, encoding: .utf8)
        #expect(texto.contains("lineaComunidad"))
        #expect(!texto.contains("bandaHover"))
    }

    @Test("El plan de Civitai acepta el id de archivo numérico y muestra la carpeta de destino")
    func planConIdNumerico() throws {
        let json = """
        {"id":12345,"nombre":"a.safetensors","ruta":"/volumen-simulado/AI/imagen/loras/SD 1.5/a.safetensors",
         "formato":null,"cuantizacion":null,"bytes":10,"sha256":null,"pickle_scan":null,"virus_scan":null,"principal":true}
        """
        let archivo = try JSONDecoder().decode(ArchivoPlan.self, from: Data(json.utf8))
        #expect(archivo.id == "12345")
        let texto = try JSONDecoder().decode(ArchivoPlan.self, from: Data(json.replacingOccurrences(of: "12345", with: "\"abc\"").utf8))
        #expect(texto.id == "abc")
        #expect(VistaPlanCatalogo.carpeta(archivo.ruta) == "/volumen-simulado/AI/imagen/loras/SD 1.5")
        #expect(VistaPlanCatalogo.carpeta(nil) == "Sin dato")
    }
}

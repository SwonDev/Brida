import Darwin
import Foundation
import Testing
@testable import GestorModelosCore

/// Detector propio de la prueba: los volúmenes se declaran a mano. En el producto no hay montajes sintéticos
/// ni se lee el número de ranura; cada prueba y cada E2E inyecta el suyo.
private struct DetectorAlmacenamientoE2E: DetectorVolumenes {
    let volumenes: [VolumenMontado]
    func montados() -> [VolumenMontado] { volumenes }
}

@Suite("Recorrido E2E con detector inyectado", .estadoDePruebaPropio)
struct AlmacenamientoE2ETests {
    @Test("Mover troncal, reanudar tras corte, verificar hashes y recuperar un adicional desconectado")
    func moverReanudarYReconectar() throws {
        // El temporal del arnés (`TMPDIR`): los volúmenes simulados viven dentro de él.
        let baseTemporal = FileManager.default.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let raiz = baseTemporal.appendingPathComponent("almacenamiento-e2e-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let origen = raiz.appendingPathComponent("volumen-origen", isDirectory: true)
        let destino = raiz.appendingPathComponent("volumen-troncal", isDirectory: true)
        let adicional = raiz.appendingPathComponent("volumen-adicional", isDirectory: true)
        try FileManager.default.createDirectory(at: origen, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destino, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: adicional, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: origen.appendingPathComponent("modelos", isDirectory: true),
                                                withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: origen.appendingPathComponent("brida", isDirectory: true),
                                                withIntermediateDirectories: true)
        func montado(_ uuid: String, _ nombre: String, _ ruta: URL) -> VolumenMontado {
            VolumenMontado(uuid: uuid, nombre: nombre, ruta: ruta.path, libreBytes: 900_000,
                           totalBytes: 1_000_000, tipo: "Simulado", externo: true)
        }
        // `dispositivoSistema` inyectado: el temporal puede caer en cualquier disco y la prueba no lo supone.
        let detector = DetectorAlmacenamientoE2E(volumenes: [montado("sim-troncal", "Troncal", destino),
                                                            montado("sim-video", "Vídeos", adicional)])
        #expect(VerificacionMontaje.comprobar(ruta: destino.path, uuidEsperado: "sim-troncal",
                                              detector: detector, dispositivoSistema: dev_t(-1)) == .montado)
        #expect(VerificacionMontaje.comprobar(ruta: destino.path, uuidEsperado: "otro",
                                              detector: detector, dispositivoSistema: dev_t(-1))
                == .otroVolumen(uuidEncontrado: "sim-troncal"))
        try Data("modelo de prueba".utf8).write(to: origen.appendingPathComponent("modelos/pesos.bin"), options: .atomic)
        try Data("configuración".utf8).write(to: origen.appendingPathComponent("brida/config.json"), options: .atomic)

        let plan = try MigracionAlmacenamiento.planificar(origen: origen, destino: destino,
                                                         espacioLibreDestino: 1_000_000)
        #expect(plan.espacioSuficiente)
        struct Interrupcion: Error {}
        #expect(throws: Interrupcion.self) {
            try MigracionAlmacenamiento.ejecutar(plan, origen: origen, destino: destino,
                                                tras: { if $0 == 1 { throw Interrupcion() } })
        }
        let temporalIncompleto = destino.appendingPathComponent(".pesos.bin.copia-550E8400-E29B-41D4-A716-446655440000")
        try Data("copia parcial".utf8).write(to: temporalIncompleto)
        try MigracionAlmacenamiento.ejecutar(plan, origen: origen, destino: destino)
        #expect(!FileManager.default.fileExists(atPath: temporalIncompleto.path))
        for archivo in plan.archivos {
            #expect(try MigracionAlmacenamiento.sha256(de: origen.appendingPathComponent(archivo.ruta))
                    == MigracionAlmacenamiento.sha256(de: destino.appendingPathComponent(archivo.ruta)))
            #expect(FileManager.default.fileExists(atPath: origen.appendingPathComponent(archivo.ruta).path))
        }

        let troncal = AsignacionVolumen(uuid: "sim-troncal", nombre: "Troncal simulado", ruta: destino.path)
        let volumenVideo = AsignacionVolumen(uuid: "sim-video", nombre: "Vídeos simulados", ruta: adicional.path)
        let configuracion = ConfiguracionAlmacenamiento(
            troncal: troncal,
            adicionales: [VolumenAdicional(volumen: volumenVideo, tipos: [.video])])
        let soloTroncal = DetectorAlmacenamientoE2E(volumenes: [montado("sim-troncal", "Troncal", destino)])
        #expect(configuracion.estadoTroncal(entre: soloTroncal.montados()).map {
            if case .montado = $0 { true } else { false }
        } == true)
        #expect(configuracion.estadosAdicionales(entre: soloTroncal.montados()) == [.desconectado(volumenVideo)])
        let vuelvenAmbos = soloTroncal.montados() + [montado("sim-video", "Vídeos", adicional)]
        #expect(configuracion.estadosAdicionales(entre: vuelvenAmbos) == [.montado(montado("sim-video", "Vídeos", adicional))])
    }
}

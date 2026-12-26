import Foundation
import Testing
@testable import BarraBrida

/// Autopiloto en la barra: el resumen llega del backend (`autopiloto estado --json`), solo cuentan
/// planes listos, vigentes y con huella, la fuente cachea sin repetir consultas. Los motores de
/// `motores-descubrir` están en `NovedadesBarraTests`.
@Suite("Autopiloto y avisos vigilados en la barra", .estadoDePruebaPropio)
struct AutopilotoBarraTests {
    private func json(_ texto: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(texto.utf8)) as? [String: Any]) ?? [:]
    }

    @Test("Sin planes ni fallos la fila no es accionable")
    func sinNadaNoEsAccionable() {
        let resumen = ResumenAutopilotoBarra.desde(json: json(#"{"planes":[],"intentos_fallidos":[],"error":null}"#))
        #expect(!resumen.accionable)
        #expect(resumen.texto.isEmpty)
    }

    @Test("Solo cuentan planes listos, vigentes y con huella")
    func soloPlanesListosVigentesConHuella() {
        let resumen = ResumenAutopilotoBarra.desde(json: json("""
        {"planes":[
          {"estado":"listo","vigente":true,"huella":"abc"},
          {"estado":"listo","vigente":false,"huella":"abc"},
          {"estado":"listo","vigente":true,"huella":""},
          {"estado":"listo","vigente":true},
          {"estado":"bloqueado","vigente":true,"huella":"abc"}
        ],"intentos_fallidos":[],"error":null}
        """))
        #expect(resumen.planesListos == 1)
        #expect(resumen.texto == "1 arreglo listo para revisar")
    }

    @Test("Los intentos fallidos también hacen accionable la fila")
    func intentosFallidos() {
        let resumen = ResumenAutopilotoBarra.desde(json: json(
            #"{"planes":[],"intentos_fallidos":[{"objetivo":"a"},{"objetivo":"b"}],"error":null}"#))
        #expect(resumen.intentosFallidos == 2)
        #expect(resumen.accionable)
        #expect(resumen.texto == "2 arreglos fallaron")
    }

    @Test("Una respuesta con error no muestra nada")
    func errorNoMuestraNada() {
        let resumen = ResumenAutopilotoBarra.desde(json: json(
            #"{"planes":[{"estado":"listo","vigente":true,"huella":"abc"}],"error":"sin raíz"}"#))
        #expect(!resumen.accionable)
    }

}

/// Reloj controlable para la caché de la fuente.
private final class RelojPrueba: @unchecked Sendable {
    var momento: Date
    init(_ momento: Date) { self.momento = momento }
}

@Suite("Fuente del resumen de Autopiloto", .estadoDePruebaPropio)
struct FuenteAutopilotoBarraTests {
    /// Binario falso: cuenta sus llamadas y devuelve el JSON indicado.
    private func binarioFalso(respuesta: String) throws -> (url: URL, contador: URL, carpeta: URL) {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("fuente-autopiloto-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let contador = carpeta.appendingPathComponent("llamadas.txt")
        let salida = carpeta.appendingPathComponent("salida.json")
        try respuesta.write(to: salida, atomically: true, encoding: .utf8)
        let script = carpeta.appendingPathComponent("modelos-control")
        let codigo = """
        #!/bin/sh
        echo x >> "\(contador.path)"
        cat "\(salida.path)"
        """
        try codigo.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (script, contador, carpeta)
    }

    private func llamadas(_ contador: URL) -> Int {
        (try? String(contentsOf: contador, encoding: .utf8))?.split(separator: "\n").count ?? 0
    }

    @Test("Consulta al backend y cachea dentro del intervalo")
    func cacheaDentroDelIntervalo() async throws {
        let fixture = #"{"planes":[{"estado":"listo","vigente":true,"huella":"h1"}],"intentos_fallidos":[],"error":null}"#
        let falso = try binarioFalso(respuesta: fixture)
        defer { try? FileManager.default.removeItem(at: falso.carpeta) }
        let reloj = RelojPrueba(Date(timeIntervalSince1970: 1_000_000))
        let fuente = FuenteAutopilotoBarra(
            ejecutor: EjecutorBarra(binario: falso.url, entorno: [:]),
            intervalo: 120,
            ahora: { reloj.momento })

        #expect(await fuente.resumen().planesListos == 1)
        reloj.momento.addTimeInterval(60)
        #expect(await fuente.resumen().planesListos == 1)
        #expect(llamadas(falso.contador) == 1)

        reloj.momento.addTimeInterval(120)
        _ = await fuente.resumen()
        #expect(llamadas(falso.contador) == 2)
    }

    @Test("Si el backend falla se conserva el último resumen conocido")
    func conservaUltimoSiFalla() async throws {
        let fixture = #"{"planes":[{"estado":"listo","vigente":true,"huella":"h1"}],"intentos_fallidos":[],"error":null}"#
        let falso = try binarioFalso(respuesta: fixture)
        defer { try? FileManager.default.removeItem(at: falso.carpeta) }
        let reloj = RelojPrueba(Date(timeIntervalSince1970: 1_000_000))
        let fuente = FuenteAutopilotoBarra(
            ejecutor: EjecutorBarra(binario: falso.url, entorno: [:]),
            intervalo: 120,
            ahora: { reloj.momento })
        #expect(await fuente.resumen().planesListos == 1)

        try "no es json".write(to: falso.carpeta.appendingPathComponent("salida.json"),
                               atomically: true, encoding: .utf8)
        reloj.momento.addTimeInterval(121)
        #expect(await fuente.resumen().planesListos == 1)
    }
}

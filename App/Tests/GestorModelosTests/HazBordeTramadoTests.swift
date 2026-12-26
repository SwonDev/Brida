import CoreGraphics
import Foundation
import Testing
import GestorModelosCore
@testable import GestorModelos

@Suite("Haz de borde tramado", .estadoDePruebaPropio)
struct HazBordeTramadoTests {
    @Test("Los umbrales solo usan señales de la tarea")
    func umbralesDeEstado() {
        #expect(SenalesEstadoHaz().estado == .calmado)
        #expect(SenalesEstadoHaz(latencia: 8).estado == .calmado)
        #expect(SenalesEstadoHaz(latencia: 8.01).estado == .confuso)
        #expect(SenalesEstadoHaz(aplazado: true).estado == .confuso)
        #expect(SenalesEstadoHaz(ocupado: true).estado == .confuso)
        #expect(SenalesEstadoHaz(truncado: true).estado == .confuso)
        #expect(SenalesEstadoHaz(reintentosConsecutivos: 2).estado == .frustrado)
        #expect(SenalesEstadoHaz(erroresConsecutivos: 3).estado == .frustrado)
        #expect(SenalesEstadoHaz(cancelacionesMismaSolicitud: 2).estado == .frustrado)
        #expect(SenalesEstadoHaz(erroresConsecutivos: 3, ultimaSenal: 100).estado(en: 109.9) == .frustrado)
        #expect(SenalesEstadoHaz(erroresConsecutivos: 3, ultimaSenal: 100).estado(en: 110) == .calmado)
    }

    @Test("El haz de Estudio sigue el trabajo real hasta un estado final")
    func estadosTrabajoEstudio() {
        #expect(EstadoTrabajo.aceptado.hazBordeActivo)
        #expect(EstadoTrabajo.ejecutando.hazBordeActivo)
        #expect(EstadoTrabajo.cancelando.hazBordeActivo)
        #expect(!EstadoTrabajo.completado.hazBordeActivo)
        #expect(!EstadoTrabajo.fallido.hazBordeActivo)
        #expect(!EstadoTrabajo.cancelado.hazBordeActivo)
    }

    @Test("El prompt principal de imagen presenta el haz durante el trabajo")
    func hazEnPromptPrincipalDeEstudio() throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fuente = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/GestorModelos/VistaEstudio+Imagen.swift"), encoding: .utf8)
        let inicio = try #require(fuente.range(of: "indicacion: TextosZona02c.t(\"estudio.describe-imagen\")"))
        let fin = try #require(fuente.range(of: "etiquetaAccesible:", range: inicio.lowerBound..<fuente.endIndex))
        let campo = String(fuente[inicio.lowerBound..<fin.lowerBound])

        #expect(campo.contains("actividad: almacen.trabajoEnCurso"))
        #expect(campo.contains("senales: almacen.senalesHazBorde"))
        let franja = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/GestorModelos/Estudio/FranjaCrearEstudio.swift"), encoding: .utf8)
        #expect(franja.contains(".hazBordeTramado(actividad: actividad, senales: senales)"))
    }

    @Test("El haz del chat se limita al envío y al arranque del modelo")
    func estadosChat() {
        #expect(EstadoInteraccionChatVLM.iniciando.hazActivo)
        #expect(EstadoInteraccionChatVLM.enviando.hazActivo)
        #expect(!EstadoInteraccionChatVLM.aplazado("espera").hazActivo)
        #expect(!EstadoInteraccionChatVLM.error("fallo").hazActivo)
    }

    @Test("El tramado conserva grosor, densidad y movimiento sobrios")
    func parametrosVisuales() {
        #expect(EstadoHazBorde.calmado.duracion > EstadoHazBorde.frustrado.duracion)
        #expect(EstadoHazBorde.calmado.duracion > EstadoHazBorde.confuso.duracion)
        #expect(EstadoHazBorde.calmado.longitud < EstadoHazBorde.confuso.longitud)
        #expect(EstadoHazBorde.calmado.intensidad < EstadoHazBorde.confuso.intensidad)
        #expect(EstadoHazBorde.calmado.duracion > 2.8)
        #expect(EstadoHazBorde.calmado.grosor == 2)
        #expect(EstadoHazBorde.frustrado.grosor == 2)
        // Con menos, la cabeza no cierra la trama y solo quedan puntos sueltos.
        #expect(EstadoHazBorde.calmado.intensidad > 0.8)
        #expect(EstadoHazBorde.calmado.nivelesTramado == 6)
        #expect(EstadoHazBorde.frustrado.nivelesTramado == 5)
        #expect(EstadoHazBorde.frustrado.intensidad < 1)
    }

    @Test("El drawable del haz usa un texel por punto")
    func resolucionDrawablePorPunto() {
        #expect(ResolucionDrawableHaz.para(CGSize(width: 1440, height: 900)) == CGSize(width: 1440, height: 900))
        #expect(ResolucionDrawableHaz.para(CGSize(width: 812.4, height: 484.2)) == CGSize(width: 813, height: 485))
    }

    @Test("El medidor registra la cadencia y cuenta intervalos perdidos")
    func cadenciaYTirones() {
        var estable = MedidorCadenciaHaz(ritmoHz: 60, duracionObjetivo: 10)
        for indice in 0...600 {
            _ = estable.registrar(instante: Double(indice) / 60)
        }
        let resumenEstable = estable.resumen()
        #expect(resumenEstable?.fotogramas == 601)
        #expect(abs((resumenEstable?.fps ?? 0) - 60) < 0.01)
        #expect(resumenEstable?.tirones == 0)

        var conTiron = MedidorCadenciaHaz(ritmoHz: 60, duracionObjetivo: 10)
        for indice in 0...600 where indice != 300 {
            _ = conTiron.registrar(instante: Double(indice) / 60)
        }
        #expect(conTiron.resumen()?.tirones == 1)
    }

    @Test("El motor Metal se prepara antes de conectar CADisplayLink")
    @MainActor
    func ordenaPreparacionDelMotorAntesDelDisplayLink() {
        var pasos: [String] = []
        var inicioDiferido: (@MainActor () -> Void)?
        var presentacionPrecalentada: (@MainActor () -> Void)?

        OrdenConexionVistaEfecto.instalar(
            prepararMotor: { pasos.append("motor") },
            precalentarMotor: { pasos.append("primer-dibujo") },
            diferir: { inicioDiferido = $0 },
            esperarPresentacion: { presentacionPrecalentada = $0 },
            conectarCiclo: { pasos.append("display-link") }
        )

        #expect(pasos == ["motor"])
        inicioDiferido?()
        #expect(pasos == ["motor", "primer-dibujo"])
        presentacionPrecalentada?()
        #expect(pasos == ["motor", "primer-dibujo", "display-link"])
    }

    @Test("Cada corrida de medición conserva la extensión pedida y numera la corrida")
    func destinoCorridaConservaExtension() {
        let salida = URL(fileURLWithPath: "/tmp/medicion-haz/FX-01-r6/haz.json")
        let destino = MedicionHazArchivo.destinoCorrida(salida, numero: 3)
        #expect(destino.lastPathComponent == "haz-corrida-3.json")
        #expect(destino.deletingLastPathComponent() == salida.deletingLastPathComponent())
    }

    @Test("La medición exige --medir-haz, BRIDA_TMP local y una salida dentro de ella")
    func rutaMedicionPedida() throws {
        let base = try #require(BloquePuertosSwift.raizTemporalPruebas)
        let carpeta = base + "/pruebas-gestor/medicion-haz-\(getpid())-\(UUID().uuidString.prefix(6))"
        try FileManager.default.createDirectory(atPath: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: carpeta) }
        let salida = carpeta + "/haz.json"
        let entorno = ["BRIDA_TMP": carpeta]
        let local: @Sendable (String) -> Bool? = { _ in true }

        // Sin `--medir-haz` no se toca nada, aunque haya BRIDA_TMP.
        #expect(ProgramadorDisplayLinkEfecto.rutaMedicionPedida(
            entorno: entorno, argumentos: [], sonda: local) == nil)
        // Con el argumento y una salida dentro de BRIDA_TMP, se acepta.
        #expect(ProgramadorDisplayLinkEfecto.rutaMedicionPedida(
            entorno: entorno, argumentos: ["--medir-haz=\(salida)"], sonda: local)?.path == salida)
        // Sin BRIDA_TMP no hay ruta válida.
        #expect(ProgramadorDisplayLinkEfecto.rutaMedicionPedida(
            entorno: [:], argumentos: ["--medir-haz=\(salida)"], sonda: local) == nil)
        // BRIDA_TMP en red: se ignora en silencio.
        #expect(ProgramadorDisplayLinkEfecto.rutaMedicionPedida(
            entorno: entorno, argumentos: ["--medir-haz=\(salida)"], sonda: { _ in false }) == nil)
        // Una salida fuera de BRIDA_TMP se rechaza.
        #expect(ProgramadorDisplayLinkEfecto.rutaMedicionPedida(
            entorno: entorno, argumentos: ["--medir-haz=/tmp/fuera.json"], sonda: local) == nil)
    }

    @Test("La fase del shader conserva el avance con relojes absolutos")
    func faseShaderMantienePrecision() {
        let estado = EstadoHazBorde.calmado
        let inicio = 1_820_000_000.0
        let a = estado.faseShader(en: inicio)
        let b = estado.faseShader(en: inicio + 0.5)
        let avance = b >= a ? b - a : b + Float(estado.duracion) - a

        #expect(a >= 0 && Double(a) < estado.duracion)
        #expect(avance > 0.499 && avance < 0.501)
    }
}

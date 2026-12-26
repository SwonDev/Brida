//
//  PararEnUsoTests.swift — parar o reiniciar un modelo que alguien usa: se pregunta, y solo se corta a quien se aceptó
//

import Foundation
import SwiftUI
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

/// El servicio con un modelo en uso. Cada vez que mira, dice a quién se cortaría; si lo usa alguien más que lo aceptado, se niega.
actor ServicioEnUso: EjecutorBackend {
    static let codex = CorteModelo(programa: "codex", contesta: true, mensaje: "Codex está recibiendo una respuesta.")
    static let omp = CorteModelo(programa: "omp", contesta: false, mensaje: "OMP lo tiene abierto, sin pedir nada ahora.")

    private var usos: [[CorteModelo]]
    /// Si el uso cambia después de aceptar la orden, es el trabajo quien se niega.
    private let seNiegaElTrabajo: Bool
    private let consecuencia: String
    /// Lo que dice de los modelos que se apagan para que quepa.
    private let apaga: [String]
    private var fallaElTrabajo = false
    private(set) var confirmaciones: [[String: Any]] = []
    private(set) var parado = false

    init(_ usos: [CorteModelo]..., seNiegaElTrabajo: Bool = false, consecuencia: String = "Lo que esté a medias se corta.",
         apaga: [String] = []) {
        self.usos = usos
        self.apaga = apaga
        self.seNiegaElTrabajo = seNiegaElTrabajo
        self.consecuencia = consecuencia
    }

    var cuantas: Int { confirmaciones.count }
    /// A quién aceptaba cortar cada confirmación.
    var permisos: [[String]] {
        confirmaciones.map { ($0["interrumpir"] as? [[String: Any]] ?? []).compactMap { $0["programa"] as? String } }
    }

    private func mirar() -> [CorteModelo] { usos.count > 1 ? usos.removeFirst() : usos[0] }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        func responder(_ objeto: [String: Any], codigo: Int32 = 0) throws -> RespuestaRunner {
            RespuestaRunner(orden: orden, codigoSalida: codigo, datos: try JSONSerialization.data(withJSONObject: objeto))
        }
        let negado = ["codigo": "en-uso", "mensaje": "Lo usa alguien más y no se ha parado."]
        func trabajo(_ estado: String, error: Any = NSNull()) throws -> RespuestaRunner {
            try responder(["version_contrato": 1, "job_id": "c1", "tipo": "carga_modelo", "estado": estado, "paso": NSNull(),
                           "progreso": ["hechos": 3, "total": 3, "unidad": "pasos"], "red": ["usa": false, "proveedores": [String]()],
                           "lee_llavero": false, "propagacion": NSNull(), "cancelable": false, "resultado": NSNull(),
                           "efectos": [String](), "error": error])
        }
        switch orden {
        case .modeloLiberar, .modeloReiniciar:
            let uso = mirar()
            let cortes = try JSONSerialization.jsonObject(with: JSONEncoder().encode(uso))
            let accion = if case .modeloLiberar = orden { "liberar" } else { "reiniciar" }
            return try responder([
                "version_contrato": 1, "accion": accion, "estado": "preparado", "cambios": [String](), "efectos": [String](),
                "propagacion_remota": false, "requiere_confirmacion": true, "error": NSNull(),
                "pierden": uso.map(\.mensaje) + (uso.isEmpty ? [] : [consecuencia]) + apaga,
                "consecuencia": uso.isEmpty ? NSNull() : consecuencia as Any,
                "confirmacion": ["requerida": true, "confirmado": false, "huella": "h-\(uso.map(\.mensaje))", "interrumpir": cortes]])
        case .modeloLiberarConfirmar, .modeloReiniciarConfirmar:
            let entrada = try #require(jsonStdin)
            let cuerpo = try #require(JSONSerialization.jsonObject(with: entrada) as? [String: Any])
            confirmaciones.append(try #require(cuerpo["confirmacion"] as? [String: Any]))
            let aceptados = permisos.last ?? []
            let deMas = mirar().contains { !aceptados.contains($0.programa ?? "") }
            if deMas, !seNiegaElTrabajo { return try responder(["version_contrato": 1, "estado": "fallo", "error": negado], codigo: 1) }
            fallaElTrabajo = deMas
            parado = !deMas
            return try trabajo("aceptado")
        case .trabajoEstado:
            return try fallaElTrabajo ? trabajo("fallido", error: negado) : trabajo("completado")
        default:
            throw DobleAlmacenError.sinRespuesta(orden)
        }
    }
}

@Suite("Parar un modelo que alguien usa", .serialized, .estadoCompartidoEnSerie)
struct PararEnUsoTests {
    private static let parar = TextosZona02a.t("confirmar.corte.parar")

    private static func flujo(_ servicio: ServicioEnUso) throws -> FlujoAccionesModelo {
        FlujoAccionesModelo(almacen: AlmacenApp(cliente: BackendCliente(ejecutor: servicio), lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
                                                   ahora: Date.init, firmador: FirmadorFalsoBrida()),
                            modelo: try modeloPrueba(activo: true))
    }

    /// Lo que ponen el Inventario y la ficha: la hoja sale con la pregunta y la cierra quien la lleva.
    private struct Anfitrion: View {
        @Bindable var flujo: FlujoAccionesModelo
        var body: some View {
            Color.clear.hojaBrida(item: $flujo.solicitud) { solicitud in
                ConfirmacionAccionVista(solicitud: solicitud) { await flujo.confirmar($0) }
            }
        }
    }

    @Test("La hoja dice a quién se corta y qué pierde, y solo lo para «Parar igualmente»",
          arguments: [ServicioEnUso.codex, ServicioEnUso.omp])
    func preguntaYPara(uso: CorteModelo) async throws {
        let servicio = ServicioEnUso([uso])
        let flujo = try Self.flujo(servicio)
        let vista = VistaPulsable(conCapasDePrueba(Anfitrion(flujo: flujo)), alto: 600)
        defer { vista.cerrar() }
        await flujo.preparar(.liberar)
        try await vista.esperar("la pregunta") { vista.textos.contains(uso.mensaje) && vista.ofrece(Self.parar) }
        #expect(vista.textos.contains("Lo que esté a medias se corta."))
        #expect(await servicio.cuantas == 0)
        try await vista.pulsar(TextosZona02a.t("comun.cancelar"))
        try await vista.esperar("que se cierre") { flujo.solicitud == nil }
        #expect(await servicio.cuantas == 0, "cancelar no para nada")

        await flujo.preparar(.liberar)
        try await vista.pulsar(Self.parar)
        try await vista.esperar("que lo pare") { flujo.resultado?.estado == .aplicado }
        #expect(await servicio.permisos == [[uso.programa ?? ""]])
        #expect(await servicio.parado)
        #expect(flujo.solicitud == nil)
    }

    @Test("Si empieza a contestar entre la pregunta y el clic, no se corta y la misma hoja pregunta por lo de ahora", arguments: [false, true])
    func carrera(seNiegaElTrabajo: Bool) async throws {
        let servicio = ServicioEnUso([ServicioEnUso.omp], [ServicioEnUso.codex], seNiegaElTrabajo: seNiegaElTrabajo)
        let flujo = try Self.flujo(servicio)
        let vista = VistaPulsable(conCapasDePrueba(Anfitrion(flujo: flujo)), alto: 600)
        defer { vista.cerrar() }
        await flujo.preparar(.liberar)
        try await vista.pulsar(Self.parar)
        try await vista.esperar("la pregunta nueva") { vista.textos.contains(ServicioEnUso.codex.mensaje) }
        #expect(await !servicio.parado)
        try await Task.sleep(for: .milliseconds(300))
        #expect(vista.ofrece(Self.parar), "la respuesta a la primera pregunta no cierra la segunda")
        #expect(!vista.textos.contains(ServicioEnUso.omp.mensaje))
        try await vista.pulsar(Self.parar)
        try await vista.esperar("que lo pare") { flujo.resultado?.estado == .aplicado }
        #expect(await servicio.permisos == [["omp"], ["codex"]])
    }

    @Test("Si nadie lo usaba y alguien pide algo antes del clic, tampoco se corta")
    func carreraDesdeLibre() async throws {
        let servicio = ServicioEnUso([], [ServicioEnUso.codex])
        let flujo = try Self.flujo(servicio)
        await flujo.preparar(.liberar)
        #expect(flujo.solicitud?.interrumpir.isEmpty == true)
        await flujo.confirmar(.trasClicExplicito(accion: "modelo.liberar", huella: flujo.solicitud?.huella ?? ""))
        #expect(flujo.solicitud?.interrumpir == [ServicioEnUso.codex])
        #expect(await servicio.permisos == [[]])
        #expect(await !servicio.parado)
    }

    @Test("Si el servicio se niega y la pregunta sería la misma, no la repite: dice por qué", arguments: [[], [ServicioEnUso.omp]])
    func sinRepetir(uso: [CorteModelo]) async throws {
        let servicio = ServicioEnUso(uso, [ServicioEnUso.codex], uso)
        let flujo = try Self.flujo(servicio)
        await flujo.preparar(.liberar)
        await flujo.confirmar(.trasClicExplicito(accion: "modelo.liberar", huella: flujo.solicitud?.huella ?? ""))
        #expect(flujo.solicitud == nil)
        #expect(flujo.resultado?.codigo == ResultadoAccionModelo.codigoEnUso)
        #expect(flujo.resultado?.detalle.contains("no se ha parado") == true)
        #expect(await !servicio.parado)
    }

    @Test("Reiniciar pregunta igual, con su verbo, y dice también qué otro modelo se apaga")
    func reiniciar() async throws {
        let servicio = ServicioEnUso([ServicioEnUso.codex], apaga: ["Se apagará Qwen."])
        let flujo = try Self.flujo(servicio)
        let vista = VistaPulsable(conCapasDePrueba(Anfitrion(flujo: flujo)), alto: 600)
        defer { vista.cerrar() }
        await flujo.preparar(.reiniciar)
        try await vista.esperar("lo que se pierde") { vista.textos.contains("Se apagará Qwen.") }
        #expect(vista.textos.filter { $0 == ServicioEnUso.codex.mensaje }.count == 1)
        try await vista.pulsar(TextosZona02a.t("confirmar.corte.reiniciar"))
        try await vista.esperar("que lo reinicie") { flujo.resultado?.estado == .aplicado }
        #expect(await servicio.permisos == [["codex"]])
    }

    @Test("En un lote no se corta a nadie: ese queda fuera y dice por qué")
    func lote() async throws {
        let servicio = ServicioEnUso([ServicioEnUso.codex])
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("lote-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta); RegistroIdiomaActivo.compartido.restablecer() }
        let almacen = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: carpeta, ejecutor: servicio).almacen
        let filas = try EncendidoInventarioTests.filas(EncendidoInventarioTests.estado())
        almacen.inventario.valor = filas
        let fila = try #require(filas.first { $0.id == "inkling-2-mini" })
        let motor = MotorLoteInventarioReal(almacen: almacen, gestion: AlmacenGestion(cliente: almacen.cliente),
                                            favoritos: AlmacenFavoritos(directorio: carpeta, semillaCaptura: false), filas: filas, origenes: [:])
        let preparado = await motor.preparar(.descargar, ElementoLote(id: fila.id, nombre: "Inkling 2 Mini"), destino: nil)
        #expect(preparado.bloqueo == TextosZona02b.texto("zona02b.lote.en-uso", [ServicioEnUso.codex.mensaje]))
        #expect(await servicio.cuantas == 0)
    }

    @Test("Capturas de la pregunta", .enabled(if: ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_PARAR"] != nil),
          arguments: ["es", "en", "zh-Hans"])
    func capturas(codigo: String) async throws {
        let salida = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_PARAR"]), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        _ = FuentesBrida.registrar()
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigo), activar: true)
        defer { idioma.seleccion = .sistema }
        // Las mismas frases que da el servicio (`idioma.py`).
        let (recibe, abierto, corta, recarga) = switch codigo {
        case "en": ("{} is getting a reply.", "{} has it open, but isn’t asking for anything right now.",
                    "Any reply in progress will be cut off.", "If it’s used again, it will have to load again.")
        case "zh-Hans": ("{}正在接收回复。", "{}已打开它，但目前没有请求。", "正在生成的回复会中断。", "再次使用时需要重新加载。")
        default: ("{} está recibiendo una respuesta.", "{} lo tiene abierto, sin pedir nada ahora.",
                  "Lo que esté a medias se corta.", "Si se vuelve a usar, tendrá que cargarse otra vez.")
        }
        let apaga = switch codigo {
        case "en": "Mistral 5 Nano will be turned off, freeing 60 GB. Next time it’s used, it will have to load again and reread the conversation from the start."
        case "zh-Hans": "将关闭 Mistral 5 Nano，释放 60 GB。下次使用时，它需要重新加载并从头重新读取对话。"
        default: "Se apagará Mistral 5 Nano y quedarán libres 60 GB. Cuando se vuelva a usar tendrá que cargarse otra vez y releer la conversación desde el principio."
        }
        func corte(_ programa: String, _ contesta: Bool) -> CorteModelo {
            CorteModelo(programa: programa, contesta: contesta, mensaje: (contesta ? recibe : abierto).replacingOccurrences(of: "{}", with: programa))
        }
        for (nombre, operacion, cortes) in [("contesta", OperacionModelo.liberar, [corte("Codex", true)]),
                                            ("abierto", .liberar, [corte("OMP", false)]),
                                            ("varios", .reiniciar, [corte("MiniMax Code · OpenCode", true), corte("OMP", false)])] {
            let consecuencia = cortes.contains(where: \.contesta) ? corta : recarga
            let flujo = try Self.flujo(ServicioEnUso(cortes, consecuencia: consecuencia, apaga: operacion == .reiniciar ? [apaga] : []))
            await flujo.preparar(operacion)
            for oscuro in [false, true] {
                let vista = VistaPulsable(conCapasDePrueba(Anfitrion(flujo: flujo).background(Estilo.fondo))
                    .environment(idioma).environment(\.locale, idioma.locale).environment(\.colorScheme, oscuro ? .dark : .light), alto: 420)
                try await vista.esperar("la pregunta") { vista.textos.contains(cortes[0].mensaje) }
                try await vista.fotografiar(oscuro: oscuro, en: salida.appendingPathComponent(
                    "app-\(nombre)-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
                vista.cerrar()
            }
        }
    }
}

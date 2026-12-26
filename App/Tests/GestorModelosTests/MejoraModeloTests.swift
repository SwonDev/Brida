//
//  MejoraModeloTests.swift — activar y quitar una mejora desde la ficha
//
//  El backend es un doble con respuestas como las de `mejora-modelo` y `trabajo estado`: no se prueba ni se baja nada.
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

/// Contesta a preparar, a confirmar y a cada consulta del trabajo, y guarda lo que recibe.
actor ServicioMejoras: EjecutorBackend {
    private(set) var pedidos: [[String: any Sendable]] = []
    private var pasos: [String]
    private let pieza: String
    private let error: String

    /// Sin `bytes`, la pieza ya está en el disco; `sinTamano` es una descarga de la que no se sabe cuánto ocupa.
    init(bytes: Int? = nil, sinTamano: Bool = false, error: String = "null", pasos: [String]) {
        let porBajar = bytes != nil || sinTamano
        self.pieza = "\"repo\":\(porBajar ? #""org/M""# : "null"),\"bytes_a_descargar\":\(sinTamano ? "null" : String(bytes ?? 0))"
        (self.error, self.pasos) = (error, pasos)
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let texto: String
        if case .trabajoEstado = orden {
            texto = pasos.count > 1 ? pasos.removeFirst() : pasos[0]
        } else {
            let datos = try #require(jsonStdin)
            let pedido = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
            let confirmacion = pedido["confirmacion"] as? [String: Any]
            pedidos.append(["orden": orden.argumentos.joined(separator: " "), "clase": pedido["clase"] as? String ?? "",
                            "activar": pedido["activar"] as? Bool ?? false, "firmado": confirmacion?["firma"] != nil,
                            "huella": confirmacion?["huella"] as? String ?? ""])
            texto = confirmacion == nil ? """
            {"version_contrato":1,"estado":"\(error == "null" ? "preparado" : "error")","error":\(error),"modelo_id":"m","clase":"vision",
             "activar":true,"archivo":"mmproj-F16.gguf",\(pieza),
             "efectos":["Brida prueba el modelo sin la mejora y con ella."],
             "confirmacion":{"requerida":true,"huella":"H1","confirmado":false}}
            """ : """
            {"version_contrato":1,"estado":"aceptado","error":null,"job_id":"j1","tipo":"mejora_modelo","cancelable":false}
            """
        }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(texto.utf8))
    }
}

func trabajoMejora(_ estado: String, _ paso: String, error: String = "null") -> String {
    #"{"version_contrato":1,"job_id":"j1","tipo":"mejora_modelo","estado":"\#(estado)","paso":"\#(paso)","cancelable":false,"error":\#(error)}"#
}

@Suite("Mejoras de un modelo", .serialized, .timeLimit(.minutes(15)), .estadoCompartidoEnSerie)
@MainActor
struct MejoraModeloTests {
    private let es = Locale(identifier: "es")

    private func flujo(_ servicio: ServicioMejoras, alTerminar: @escaping () async -> Void = {}) -> FlujoMejoraModelo {
        FlujoMejoraModelo(modelo: "m", cliente: BackendCliente(ejecutor: servicio), firmador: FirmadorFalsoBrida(),
                          pausa: .milliseconds(1), alTerminar: alTerminar)
    }

    private func nota(_ clase: String, _ texto: String) -> AvisoMapa { AvisoMapa(asunto: .mejora(clase), contenido: .nota(texto)) }

    private func motivoFallo(_ flujo: FlujoMejoraModelo) -> String? {
        if case let .fallo(motivo) = flujo.aviso?.contenido { motivo } else { nil }
    }

    @Test("Lo que está en el disco se activa con el clic: sin hoja, firmado y seguido hasta el final")
    func unClic() async throws {
        let servicio = ServicioMejoras(pasos: [trabajoMejora("ejecutando", "Midiendo…"), trabajoMejora("completado", "Mejora activada.")])
        var releido = 0
        let flujo = flujo(servicio) { releido += 1 }
        await flujo.cambiar("vision", activar: true)
        #expect(flujo.descarga == nil && !flujo.ocupado)
        #expect(flujo.aviso == nota("vision", "Mejora activada.") && releido == 1)
        let pedidos = await servicio.pedidos
        #expect(pedidos.map { $0["orden"] as? String } == ["mejora-modelo --json-stdin", "mejora-modelo --json-stdin"])
        #expect(pedidos.map { $0["firmado"] as? Bool } == [false, true])
        #expect(pedidos.last?["huella"] as? String == "H1")
    }

    @Test("Lo que hay que bajar enseña antes lo que ocupa y no pide nada hasta aceptarlo")
    func descarga() async throws {
        let servicio = ServicioMejoras(bytes: 900_000_000, pasos: [trabajoMejora("completado", "Mejora activada.")])
        let flujo = flujo(servicio)
        await flujo.cambiar("vision", activar: true)
        let pendiente = try #require(flujo.descarga)
        #expect(pendiente.preparada.bytesADescargar == 900_000_000)
        #expect(await servicio.pedidos.count == 1)
        #expect(flujo.aviso == nil && !flujo.ocupado)
        await flujo.descargar(pendiente)
        #expect(await servicio.pedidos.last?["firmado"] as? Bool == true)
        #expect(flujo.descarga == nil && flujo.aviso == nota("vision", "Mejora activada."))
    }

    @Test("Si no se sabe cuánto ocupa también pregunta, y lo dice")
    func sinTamano() async throws {
        let servicio = ServicioMejoras(sinTamano: true, pasos: [trabajoMejora("completado", "Mejora activada.")])
        let flujo = flujo(servicio)
        await flujo.cambiar("vision", activar: true)
        let pendiente = try #require(flujo.descarga)
        #expect(await servicio.pedidos.count == 1)
        #expect(pendiente.preparada.tamanoDeLaDescarga == TextosZona02a.t("ficha.mejora.tamano-desconocido"))
    }

    @Test("Quitar tampoco pregunta, aunque el servicio dijera un tamaño")
    func quitar() async throws {
        let servicio = ServicioMejoras(bytes: 5, pasos: [trabajoMejora("completado", "Mejora quitada.")])
        let flujo = flujo(servicio)
        await flujo.cambiar("borrador", activar: false)
        #expect(flujo.descarga == nil && flujo.aviso == nota("borrador", "Mejora quitada."))
        #expect(await servicio.pedidos.last?["activar"] as? Bool == false)
    }

    @Test("Un fallo se cuenta con el motivo del servicio, al preparar y al probar")
    func fallos() async throws {
        let motivo = #"{"codigo":"mejora","mensaje":"El modelo no ha funcionado con esta mejora"}"#
        let alPreparar = flujo(ServicioMejoras(error: motivo, pasos: [trabajoMejora("completado", "")]))
        await alPreparar.cambiar("vision", activar: true)
        #expect(motivoFallo(alPreparar)?.contains("no ha funcionado") == true)
        let alProbar = flujo(ServicioMejoras(pasos: [trabajoMejora("fallido", "", error: motivo)]))
        await alProbar.cambiar("vision", activar: true)
        #expect(motivoFallo(alProbar)?.contains("no ha funcionado") == true && !alProbar.ocupado)
    }

    @Test("Si deja de saberse cómo va el trabajo, no espera para siempre")
    func sinNoticias() async throws {
        let flujo = flujo(ServicioMejoras(pasos: ["{}"]))
        await flujo.cambiar("vision", activar: true)
        #expect(motivoFallo(flujo) != nil && !flujo.ocupado)
    }

    // MARK: El mapa

    private func mejora(_ datos: String, _ accion: String, clase: String = "borrador") throws -> RelacionGrafoConsulta {
        try JSONDecoder().decode(RelacionGrafoConsulta.self, from: Data(#"""
        {"tipo":"mejora","sentido":"saliente","estado":"verificado",
         "nodo":{"id":"mejora:\#(clase):m","tipo":"mejora","datos":\#(datos),"accion":\#(accion)}}
        """#.utf8))
    }

    private func cambiar(_ activar: Bool) -> String { #"{"tipo":"cambiar_mejora","clase":"borrador","activar":\#(activar)}"# }

    @Test("Cada estado lleva a su acción")
    func acciones() throws {
        func accion(_ datos: String, _ activar: Bool) throws -> PresentacionHechosModelo.Accion? {
            PresentacionHechosModelo.accion(try mejora(datos, cambiar(activar)))
        }
        #expect(try accion(#"{"clase":"borrador","en_disco":true}"#, true) == .activarMejora("borrador"))
        #expect(try accion(#"{"clase":"borrador","en_disco":false,"bytes":9}"#, true) == .descargarMejora("borrador"))
        #expect(try accion(#"{"clase":"borrador","aplicada":true}"#, false) == .quitarMejora("borrador"))
        #expect(try accion(#"{"clase":"borrador","en_espera":true}"#, false) == .cancelarMejora("borrador"))
    }

    @Test("Activada, dice la velocidad de antes y la de ahora, o que no se midió", arguments: [
        (#""antes_tok_s":40,"ahora_tok_s":72.5"#, "Activada · antes 40 tok/s, ahora 72,5 tok/s · en una prueba corta"),
        (#""ahora_tok_s":72.5,"fecha":"2026-12-24T09:30:00Z""#,
         "Activada · antes sin medir, ahora 72,5 tok/s · en una prueba corta del 24/12/26"),
        (#""antes_tok_s":40,"ahora_tok_s":30"#, "Activada · antes 40 tok/s, ahora 30 tok/s · va más lento que antes · en una prueba corta"),
        (#""clase":"borrador""#, "Activada · velocidad sin medir")
    ])
    func velocidad(_ datos: String, _ esperado: String) throws {
        let fila = try mejora(#"{"aplicada":true,\#(datos)}"#, cambiar(false))
        #expect(PresentacionHechosModelo.detalle(fila, locale: es) == esperado)
        #expect(PresentacionHechosModelo.marca(fila) == .activo)
    }

    @Test("Una mejora activada o en espera no cuenta como disponible")
    func resumen() throws {
        let puesta = try mejora(#"{"clase":"borrador","aplicada":true}"#, cambiar(false))
        let espera = try mejora(#"{"clase":"borrador","en_espera":true}"#, cambiar(false))
        let libre = try mejora(#"{"clase":"borrador","en_disco":true}"#, cambiar(true))
        let ninguna = try MuestraMapa.vacio.relaciones.filter { $0.tipo == "mejora" }
        #expect(PresentacionMapaModelo.resumen([puesta], locale: es) == nil, "sin comprobar no se da nada por bueno")
        #expect(PresentacionMapaModelo.resumen([puesta] + (try MuestraMapa.vacio.relaciones), locale: es)?.estado == .enOrden)
        #expect(PresentacionHechosModelo.grupos(ninguna + [puesta]).first?.filas.first == puesta)
        #expect(PresentacionMapaModelo.resumen([puesta, espera, libre], locale: es)?.texto == "1 mejora disponible")
        #expect(PresentacionHechosModelo.grupos([puesta, libre]).first?.filas.first == libre)
    }

    @Test("Cómo va una mejora se enseña en su fila")
    func sitioDelAviso() throws {
        let filas = try MuestraMapa.normal.relaciones + [mejora(#"{"clase":"borrador","en_disco":true}"#, cambiar(true))]
        #expect(nota("borrador", "x").fila(en: filas, pulsada: nil) == "saliente:mejora:mejora:borrador:m")
        #expect(nota("vision", "x").fila(en: filas, pulsada: nil) == "saliente:mejora:mejora:vision:m")
    }

    @Test("Los textos están en los tres idiomas", arguments: ["es", "en", "zh-Hans"])
    func idiomas(_ codigo: String) {
        let locale = Locale(identifier: codigo)
        for clave in ["activar", "descargar", "quitar", "no-activar", "activada", "antes-y-ahora", "sin-medir", "sin-medir-corto", "mas-lento",
                      "prueba-corta", "prueba-corta-sin-fecha", "tamano-desconocido",
                      "en-espera", "otro-motor", "preparando", "cancelada", "descargar-para", "descargar-y-activar", "ocupa", "archivo", "de", "hecho"] {
            #expect(!TextosZona02a.t("ficha.mejora.\(clave)", locale: locale).contains("ficha."), "\(clave)")
        }
    }

    // MARK: Capturas

    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_MEJORAS"]

    @Test("Capturas de las mejoras", .enabled(if: Self.ruta != nil), .timeLimit(.minutes(10)))
    func capturar() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("mejoras-\(UUID().uuidString)", isDirectory: true)
        for carpeta in [salida, temporal] { try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true) }
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for icono in IconoBrida.allCases {
            for lado in [24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) }
        }
        let disco = try mejora(#"{"clase":"borrador","archivo":"dflash.gguf","en_disco":true}"#, cambiar(true))
        let bajar = try mejora(#"{"clase":"vision","archivo":"mmproj.gguf","bytes":900000000,"en_disco":false}"#,
                               #"{"tipo":"cambiar_mejora","clase":"vision","activar":true}"#, clase: "vision")
        let puesta = try mejora(#"{"clase":"borrador","aplicada":true,"antes_tok_s":40,"ahora_tok_s":72.5,"fecha":"2026-12-24T09:30:00Z"}"#,
                                cambiar(false))
        let espera = try mejora(#"{"clase":"vision","en_espera":true}"#, cambiar(false), clase: "vision")
        let resto = try MuestraMapa.normal.relaciones.filter { $0.tipo != "mejora" }
        let servicio = ServicioMejoras(bytes: 900_000_000, pasos: [trabajoMejora("completado", "")])
        let flujo = flujo(servicio)
        await flujo.cambiar("vision", activar: true)
        let descarga = try #require(flujo.descarga)
        let origen = IdFichaUniversal(tipo: .modelo, referencia: "Qwen/Qwen3.5-9B", titulo: "Qwen3.5 9B")
        for (idioma, codigo) in [(SeleccionIdiomaApp.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh")] {
            for oscuro in [false, true] {
                let entorno = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: temporal, ejecutor: EjecutorDoble { _ in nil })
                let tema = oscuro ? "oscuro" : "claro"
                var activada = AccionesMapa(), midiendo = AccionesMapa()
                activada.principal = (ObjetivoModelo.chatear.titulo, "", {})
                midiendo.principal = activada.principal
                activada.avisos = [nota("borrador", "Mejora activada.")]
                midiendo.avisos = [AvisoMapa(asunto: .mejora("borrador"), contenido: .fase("Probando el modelo con la mejora…"))]
                midiendo.ocupado = true
                for (nombre, relaciones, acciones) in [("disponibles", [disco, bajar] + resto, midiendo), ("activadas", [puesta, espera] + resto, activada)] {
                    for (ancho, alto) in [(CGFloat(340), CGFloat(2_100)), (900, 1_150), (1_600, 900)] {
                        let vista = entorno.raiz {
                            MapaModeloVista(relaciones: relaciones, origen: origen, titulo: "Qwen3.5 9B", acciones: acciones)
                                .padding(Estilo.espacioMargen).frame(maxHeight: .infinity, alignment: .top)
                        }
                        try await CapturasInterfazTests.fotografiar(
                            vista.environment(\.locale, entorno.idioma.locale), ancho: ancho, alto: alto, oscuro: oscuro,
                            en: salida.appendingPathComponent("\(nombre)-\(Int(ancho))-\(codigo)-\(tema).png"))
                    }
                }
                try await CapturasInterfazTests.fotografiar(
                    entorno.raiz { HojaDescargaMejora(descarga: descarga) {} }.environment(\.locale, entorno.idioma.locale),
                    ancho: 460, alto: 240, oscuro: oscuro, en: salida.appendingPathComponent("hoja-\(codigo)-\(tema).png"))
            }
        }
    }
}

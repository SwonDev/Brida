//
//  FlujosComfyUITests.swift — flujos oficiales de ComfyUI: elegir, importar, descargar y generar
//
//  `comfyui_flujos_real.json` y `comfyui_flujos_analizar_real.json` son salida del
//  backend con ComfyUI v0.49.3; de la lista solo se guardan nueve flujos.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Flujos oficiales de ComfyUI", .estadoCompartidoEnSerie) @MainActor
struct FlujosComfyUITests {
    static let zImage = "image_z_image_turbo"

    nonisolated static func analisis(_ cambios: @Sendable (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        var objeto = try Fixture.objeto("comfyui_flujos_analizar_real")
        cambios(&objeto)
        return try Fixture.datos(objeto)
    }

    /// Un flujo con dos imágenes y letra, listo para generar.
    nonisolated static func completo(entradas: [String] = []) throws -> Data {
        try analisis {
            var uso = $0["uso"] as? [String: Any] ?? [:]
            uso["entradas"] = entradas
            $0["uso"] = uso
            $0["piezas"] = [["nombre": "a.safetensors", "carpeta": "vae", "repo": "org/a", "instalada": true]]
        }
    }

    struct Entorno {
        let almacen: AlmacenFlujosComfyUI
        let ejecutor: EjecutorLote
        let raiz: URL
    }

    static func entorno() throws -> Entorno {
        let ejecutor = EjecutorLote()
        let cliente = BackendCliente(ejecutor: ejecutor)
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent("flujos-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        let almacen = AlmacenFlujosComfyUI(estudio: AlmacenEstudio(cliente: cliente, raizGaleria: raiz), cliente: cliente,
                                           loteDe: { AlmacenLoteDescarga(lote: $0, cliente: cliente) }, pausa: .zero)
        return Entorno(almacen: almacen, ejecutor: ejecutor, raiz: raiz)
    }

    @Test("La lista separa lo que se puede usar, dice por qué no lo demás y se filtra por tipo y texto")
    func lista() async throws {
        let e = try Self.entorno()
        let datos = try Fixture.datos("comfyui_flujos_real")
        e.ejecutor.responder = { _, _ in datos }
        await e.almacen.cargar()
        #expect(e.almacen.carga == .listo)
        #expect(e.almacen.visibles.count == 8)
        #expect(e.almacen.visibles.allSatisfy { $0.motivo == nil && $0.tipo != nil && $0.tipo != .desconocido && $0.modo != .desconocido })
        e.almacen.soloUtilizables = false
        #expect(e.almacen.visibles.first { $0.motivo != nil }?.motivo?.texto.isEmpty == false)
        e.almacen.filtroTipo = .audio
        e.almacen.busqueda = "ace step"
        #expect(e.almacen.visibles.map(\.flujo) == ["audio_ace_step_1_5_split"])
    }

    @Test("Sin ComfyUI, el motivo del backend llega a la pantalla")
    func sinMotor() async throws {
        let e = try Self.entorno()
        e.ejecutor.responder = { _, _ in
            Data(#"{"version_contrato": 1, "error": {"codigo": "sin_motor", "mensaje": "ComfyUI no está instalado."}}"#.utf8)
        }
        await e.almacen.cargar()
        #expect(e.almacen.carga == .error("ComfyUI no está instalado."))
    }

    @Test("Elegir no importa nada; importar abre la descarga de lo que falta")
    func importar() async throws {
        let e = try Self.entorno()
        let sin = try Self.analisis { $0["importado"] = NSNull() }, con = try Self.analisis()
        e.ejecutor.responder = { [ejecutor = e.ejecutor] orden, _ in
            switch orden {
            case .comfyuiFlujosAnalizar: ejecutor.ordenes.contains(.comfyuiFlujosImportar) ? con : sin
            case .comfyuiFlujosImportar:
                Data(#"{"version_contrato": 1, "flujo": "image_z_image_turbo", "importado": {"id": "flujo-image-z-image-turbo-db1ab6", "version": 1, "al_dia": true}, "error": null}"#.utf8)
            case .generarComponentes: Data(#"{"version_contrato": 1, "estado": "completo"}"#.utf8)
            default: throw DobleAlmacenError.sinRespuesta(orden)
            }
        }
        await e.almacen.elegir(Self.zImage)
        #expect(e.ejecutor.ordenes == [.comfyuiFlujosAnalizar])
        #expect(e.almacen.lote == nil)
        #expect(e.almacen.motivoBloqueo == TextosZona02d.t("comfyui.flujo.motivo-importar"))
        #expect(e.almacen.formulario.prompt.hasPrefix("Latina female"))

        await e.almacen.importar()
        #expect(e.almacen.lote?.lote == "flujo:flujo-image-z-image-turbo-db1ab6")
        #expect(e.almacen.motivoBloqueo == TextosZona02d.t("comfyui.flujo.motivo-piezas"))
        #expect(e.ejecutor.entradas.last?["lote"] == "flujo:flujo-image-z-image-turbo-db1ab6")
    }

    @Test("Genera con lo que el flujo pide, sigue el trabajo y enseña su resultado")
    func generar() async throws {
        let e = try Self.entorno()
        defer { try? FileManager.default.removeItem(at: e.raiz) }
        let salida = e.raiz.appendingPathComponent("imagen/2026-12-20/a/salida.png")
        try FileManager.default.createDirectory(at: salida.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: salida)
        let datos = try Self.completo(), ruta = salida.path
        e.ejecutor.responder = { orden, _ in
            switch orden {
            case .comfyuiFlujosAnalizar: datos
            case .generar: Data(#"{"version_contrato": 1, "job_id": "abcdef01", "estado": "aceptado", "cancelable": true, "error": null}"#.utf8)
            case .trabajoEstado: Data(#"{"version_contrato": 1, "job_id": "abcdef01", "estado": "completado", "salidas": [{"ruta": "\#(ruta)"}, {"ruta": "/etc/hosts"}], "error": null}"#.utf8)
            default: throw DobleAlmacenError.sinRespuesta(orden)
            }
        }
        await e.almacen.elegir(Self.zImage)
        e.almacen.formulario.prompt = "Un faro"
        e.almacen.formulario.numeros["ancho"] = 768
        #expect(e.almacen.motivoBloqueo == nil)
        await e.almacen.generar()
        await e.almacen.seguimiento?.value
        #expect(e.almacen.trabajo?.estado == .completado)
        #expect(e.almacen.trabajo?.salidas == [ruta])

        let peticion = try #require(e.ejecutor.cuerpos.last { $0["plantilla"] != nil })
        #expect(peticion["tipo"] as? String == "imagen" && peticion["modo"] as? String == "txt2img")
        #expect((peticion["plantilla"] as? [String: Any])?["id"] as? String == "flujo-image-z-image-turbo-db1ab6")
        #expect(peticion["modelo"] is NSNull && peticion["negativo"] == nil && peticion["letra"] == nil)
        #expect(peticion["parametros"] as? [String: Int] == ["ancho": 768, "alto": 1024])
        #expect(peticion["efimero"] as? Bool == false)
    }

    @Test("Una imagen que falta o un flujo que ComfyUI ha cambiado impiden generar, con su motivo")
    func bloqueos() async throws {
        let e = try Self.entorno()
        let dos = try Self.completo(entradas: ["imagen", "referencia"])
        e.ejecutor.responder = { _, _ in dos }
        await e.almacen.elegir(Self.zImage)
        #expect(e.almacen.motivoBloqueo == TextosZona02d.t("comfyui.flujo.motivo-entrada", TextosZona02d.t("comfyui.flujo.papel-imagen-n", "1")))
        let viejo = try Self.analisis { $0["importado"] = ["id": "flujo-a-000000", "version": 1, "al_dia": false] }
        e.ejecutor.responder = { _, _ in viejo }
        await e.almacen.elegir(Self.zImage)
        #expect(e.almacen.motivoBloqueo == TextosZona02d.t("comfyui.flujo.motivo-actualizar"))
    }

    /// Lo que guarda la Galería de un resultado hecho con un flujo importado: sin modelo.
    static func recetaDeFlujo(_ plantilla: String = "flujo-image-z-image-turbo-db1ab6",
                              entradas: [[String: Any]] = []) throws -> [String: Any] {
        ["tipo": "imagen", "modo": "txt2img", "motor_id": "comfyui", "modelo": NSNull(),
         "plantilla": ["id": plantilla, "version": 1], "prompt": "Un faro", "terminada": "2026-12-20 10:00:00",
         "parametros": ["ancho": 777, "alto": 512, "seed": 71], "entradas": entradas, "salidas": [Any]()]
    }

    static func elemento(_ receta: [String: Any]) throws -> ElementoGaleria {
        try JSONDecoder().decode(ElementoGaleria.self, from: Fixture.datos(
            ["job_id": "aa11bb22", "tipo": "imagen", "modo": "txt2img", "receta": receta]))
    }

    @Test("La receta de un flujo no se carga en Imagen con otro modelo: se pide abrir su flujo")
    func recetaDeFlujoDesdeLaGaleria() throws {
        let raiz = FileManager.default.temporaryDirectory
        let elemento = try Self.elemento(try Self.recetaDeFlujo()), receta = try #require(elemento.receta)
        for aplicar in [{ (estudio: AlmacenEstudio) in estudio.aplicar(elemento: elemento, prompt: "Un faro al alba", negativo: nil) },
                        { $0.aplicar(entrada: EntradaGaleria(id: "aa11bb22", carpeta: raiz, receta: receta, imagen: raiz)) }] {
            let estudio = AlmacenEstudio(cliente: BackendCliente(ejecutor: EjecutorLote()), raizGaleria: raiz)
            estudio.prompt = "Lo que estaba escribiendo"
            aplicar(estudio)
            #expect(estudio.recetaDeFlujo?.receta == receta)
            #expect(estudio.prompt == "Lo que estaba escribiendo" && estudio.avisoReceta == nil)
        }
    }

    @Test("Abrir la receta vuelve a su flujo con sus valores y nombra la entrada que ya no está")
    func abrirReceta() async throws {
        let e = try Self.entorno()
        defer { try? FileManager.default.removeItem(at: e.raiz) }
        let imagen = e.raiz.appendingPathComponent("entradas/faro.png")
        try FileManager.default.createDirectory(at: imagen.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + [UInt8](repeating: 0, count: 24)).write(to: imagen)
        let lista = try Fixture.datos("comfyui_flujos_real"), dos = try Self.completo(entradas: ["imagen", "referencia"])
        e.ejecutor.responder = { orden, _ in orden == .comfyuiFlujos ? lista : dos }
        let receta = try #require(try Self.elemento(Self.recetaDeFlujo(entradas: [
            ["rol": "imagen", "ruta": imagen.path], ["rol": "referencia", "ruta": e.raiz.path + "/entradas/borrada.png"],
        ])).receta)

        async let lecturaDeLaVista: Void = e.almacen.cargar()
        await e.almacen.abrir(RecetaDeFlujo(receta: receta, fecha: "20/12/26 10:00", prompt: "Un faro al alba"))
        await lecturaDeLaVista
        #expect(e.ejecutor.ordenes == [.comfyuiFlujos, .comfyuiFlujosAnalizar])
        #expect(e.almacen.elegido == Self.zImage)
        let formulario = e.almacen.formulario
        #expect(formulario.prompt == "Un faro al alba")
        #expect(formulario.numeros == ["ancho": 784, "alto": 512])
        #expect(formulario.semillaFija && formulario.semilla == 71)
        #expect(formulario.entradas["imagen"]?.nombre == "faro.png" && formulario.entradas["referencia"] == nil)
        let aviso = try #require(e.almacen.avisoReceta)
        #expect(aviso.contains("20/12/26 10:00"))
        #expect(aviso.contains(TextosZona02d.t("comfyui.flujo.papel-imagen-n", "2")))

        await e.almacen.abrir(RecetaDeFlujo(receta: receta, fecha: "hoy", otraSemilla: true))
        #expect(!e.almacen.formulario.semillaFija && e.almacen.formulario.prompt == "Un faro")
        await e.almacen.elegir(Self.zImage)
        #expect(e.almacen.avisoReceta == nil, "elegir otro flujo a mano retira el aviso")
    }

    @Test("Si ComfyUI ya no trae el flujo de la receta, se dice y se enseña la lista")
    func recetaDeFlujoAusente() async throws {
        let e = try Self.entorno()
        let lista = try Fixture.datos("comfyui_flujos_real")
        e.ejecutor.responder = { _, _ in lista }
        let receta = try #require(try Self.elemento(Self.recetaDeFlujo("flujo-retirado-000000")).receta)
        await e.almacen.abrir(RecetaDeFlujo(receta: receta, fecha: "hoy"))
        #expect(e.almacen.elegido == nil && e.almacen.carga == .listo)
        #expect(e.almacen.avisoReceta == TextosZona02d.t("comfyui.flujo.receta-ausente"))
    }

    @Test("Un número cae siempre en un valor que el modelo admite", arguments: [
        (ReglaParametroGenerar(tipo: .entero, min: 64, max: 4096, multiplo: 16), 777, 784),
        (ReglaParametroGenerar(tipo: .entero, min: 64, max: 4096, multiplo: 16), 5000, 4096),
        (ReglaParametroGenerar(tipo: .entero, min: 5, max: 200, rejilla: [5, 17]), 1, 5),
        (ReglaParametroGenerar(tipo: .entero, min: 5, max: 200, rejilla: [5, 17]), 200, 192),
        (ReglaParametroGenerar(tipo: .entero, min: 1, max: 10), 7, 7),
    ])
    func rejilla(regla: ReglaParametroGenerar, valor: Int, esperado: Int) {
        #expect(regla.ajustado(valor) == esperado)
    }

    @Test("Las cuatro órdenes tienen una forma exacta")
    func ordenes() {
        for orden in [OrdenBackend.comfyuiFlujos, .comfyuiFlujosAnalizar, .comfyuiFlujosImportar, .comfyuiFlujosQuitar] {
            #expect(OrdenBackend(argv: orden.argumentos) == orden)
            #expect(orden.usaStdinJSON == (orden != .comfyuiFlujos))
        }
    }
}

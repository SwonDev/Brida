//
//  AlmacenEntrenamientoLoRATests.swift — ciclo del panel «Entrenar LoRA»
//
//  Dobles con la forma real del contrato (la misma que produce el backend): cargar, lanzar,
//  pausar, reanudar y cancelar sin cerrar la hoja; los eventos de fin, pausa y fallo llegan
//  por refresco en segundo plano, y el fallo del backend da una fase recuperable.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

nonisolated private func decodifica<T: Decodable>(_ tipo: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(tipo, from: Data(json.utf8))
}

/// El estado vacío real (sin runtime, sin trabajos ni adaptadores), con la base anidada y su gated.
nonisolated private let estadoVacio = """
{"version_contrato":1,"estado":"ok","error":null,
 "recetas":[{"id":"krea2-raw-lora","nombre":"Krea 2 Raw · LoRA q8",
   "base":{"repo":"krea/Krea-2-Raw","gated":true,"licencia":"LicenseRef-krea-2-community-license","bytes_aprox":35700000000}}],
 "runtime":{"instalado":false,"version":null,"entrenador":false,"motivo":"el runtime MFLUX no está instalado"},
 "espacio":{"suficiente":true,"necesario_bytes":63107068493,"disponible_bytes":496265768960,"motivo":null},
 "memoria":{"estado":"sin_dato","medicion":null,"nota":"sin dato en este Mac"},
 "trabajos":[],"adaptadores":[]}
"""

nonisolated private func estadoCon(trabajos: String = "[]", adaptadores: String = "[]",
                                  runtimeInstalado: Bool = true) -> String {
    let runtime = runtimeInstalado
        ? "{\"instalado\":true,\"version\":\"0.24.0\",\"entrenador\":true,\"motivo\":null}"
        : "{\"instalado\":false,\"version\":null,\"entrenador\":false,\"motivo\":\"el runtime MFLUX no está instalado\"}"
    return """
    {"version_contrato":1,"estado":"ok","error":null,
     "recetas":[{"id":"krea2-raw-lora","nombre":"Krea 2 Raw · LoRA q8",
       "base":{"repo":"krea/Krea-2-Raw","gated":true,"licencia":"LicenseRef-krea-2-community-license","bytes_aprox":35700000000}}],
     "runtime":\(runtime),
     "espacio":{"suficiente":true,"necesario_bytes":63107068493,"disponible_bytes":496265768960,"motivo":null},
     "memoria":{"estado":"sin_dato","medicion":null,"nota":"sin dato en este Mac"},
     "trabajos":\(trabajos),
     "adaptadores":\(adaptadores)}
    """
}

nonisolated private func trabajoJSON(_ id: String, _ estado: String, motivo: String? = nil,
                                     publicado: String? = nil, aviso: String? = nil,
                                     datasetId: String = "sillas-krea") -> String {
    let motivoJSON = motivo.map { "\"\($0)\"" } ?? "null"
    let publicadoJSON = publicado.map { "\"\($0)\"" } ?? "null"
    let avisoJSON = aviso.map { "\"\($0)\"" } ?? "null"
    return "{\"id\":\"\(id)\",\"estado\":\"\(estado)\",\"receta\":\"krea2-raw-lora\",\"dataset_id\":\"\(datasetId)\","
        + "\"pasos\":200,\"iteraciones\":12,\"motivo\":\(motivoJSON),\"aviso\":\(avisoJSON),"
        + "\"checkpoint_publicado\":\(publicadoJSON)}"
}

nonisolated private func adaptadorJSON(_ nombre: String) -> String {
    "{\"id\":\"loras/\(nombre)\",\"nombre\":\"\(nombre)\",\"sha256\":\"aabbcc\",\"receta\":\"krea2-raw-lora\","
        + "\"base\":\"krea/Krea-2-Raw\",\"licencia\":\"LicenseRef-krea-2-community-license\",\"familia\":\"krea2\","
        + "\"publicado\":\"2026-12-13T00:00:00\"}"
}

/// Estado con una medición guardada (memoria «medido», nota vacía): el panel debe mostrar el dato.
nonisolated private let estadoMedido = """
{"version_contrato":1,"estado":"ok","error":null,
 "recetas":[{"id":"krea2-raw-lora","nombre":"Krea 2 Raw · LoRA q8",
   "base":{"repo":"krea/Krea-2-Raw","gated":true,"licencia":"LicenseRef-krea-2-community-license","bytes_aprox":35700000000}}],
 "runtime":{"instalado":true,"version":"0.24.0","entrenador":true,"motivo":null},
 "espacio":{"suficiente":true,"necesario_bytes":63107068493,"disponible_bytes":496265768960,"motivo":null},
 "memoria":{"estado":"medido","medicion":{"receta":"krea2-raw-lora","medido_en":"2026-12-13T10:00:00Z",
   "mflux_version":"0.24.0","duracion_s":95.5,"pasos":200,"iteraciones":12,"segundos_por_paso":7.96,
   "pico_memoria_gib":4.2},"nota":null},
 "trabajos":[],"adaptadores":[]}
"""

nonisolated private let trabajoAceptado =
    "{\"version_contrato\":1,\"estado\":\"ok\",\"error\":null,\"trabajo_id\":\"trabajo-1\"}"

nonisolated private let planListo =
    "{\"version_contrato\":1,\"estado\":\"ok\",\"error\":null,\"listo\":true,\"motivos\":[],"
    + "\"pasos\":200,\"iteraciones\":12}"

struct ErrorPruebaLoRA: Error {}

nonisolated final class ClienteEntrenamientoFalso: ClienteEntrenamientoLoRA, @unchecked Sendable {
    var estadoJSON: String
    var falloEstado: (any Error)?
    private(set) var lanzados: [EntradaEntrenamientoLoRA] = []
    private(set) var pausados: [String] = []
    private(set) var reanudados: [String] = []
    private(set) var cancelados: [String] = []

    init(estadoJSON: String = estadoVacio) {
        self.estadoJSON = estadoJSON
    }

    func estadoEntrenamientoLoRA() async throws -> RespuestaEstadoEntrenamientoLoRA {
        if let falloEstado { throw falloEstado }
        return try decodifica(RespuestaEstadoEntrenamientoLoRA.self, estadoJSON)
    }

    func planificarEntrenamientoLoRA(_ entrada: EntradaEntrenamientoLoRA) async throws -> RespuestaPlanEntrenamientoLoRA {
        try decodifica(RespuestaPlanEntrenamientoLoRA.self, planListo)
    }

    func lanzarEntrenamientoLoRA(_ entrada: EntradaEntrenamientoLoRA) async throws -> RespuestaTrabajoEntrenamientoLoRA {
        lanzados.append(entrada)
        return try decodifica(RespuestaTrabajoEntrenamientoLoRA.self, trabajoAceptado)
    }

    func pausarEntrenamientoLoRA(_ id: String) async throws -> RespuestaTrabajoEntrenamientoLoRA {
        pausados.append(id)
        return try decodifica(RespuestaTrabajoEntrenamientoLoRA.self, trabajoAceptado)
    }

    func reanudarEntrenamientoLoRA(_ id: String) async throws -> RespuestaTrabajoEntrenamientoLoRA {
        reanudados.append(id)
        return try decodifica(RespuestaTrabajoEntrenamientoLoRA.self, trabajoAceptado)
    }

    func cancelarEntrenamientoLoRA(_ id: String) async throws -> RespuestaTrabajoEntrenamientoLoRA {
        cancelados.append(id)
        return try decodifica(RespuestaTrabajoEntrenamientoLoRA.self, trabajoAceptado)
    }
}

@Suite("Ciclo del panel «Entrenar LoRA»", .estadoDePruebaPropio)
struct AlmacenEntrenamientoLoRATests {
    @Test("cargar decodifica el estado real con la base anidada y su gated")
    func cargar() async throws {
        let almacen = AlmacenEntrenamientoLoRA(cliente: ClienteEntrenamientoFalso())
        await almacen.cargar()
        #expect(almacen.fase == .listo)
        let receta = try #require(almacen.estado?.recetas.first)
        #expect(receta.base.repo == "krea/Krea-2-Raw")
        #expect(receta.base.gated)
        #expect(receta.base.bytesAprox == 35_700_000_000)
        #expect(almacen.trabajoActivo == nil)
        #expect(almacen.puedeEntrenar)
        #expect(!almacen.puedeLanzar(EntradaEntrenamientoLoRA(receta: "krea2-raw-lora", carpeta: "/datos")))
        #expect(almacen.avisoEspacio == nil)
    }

    @Test("la fila del entrenamiento muestra el nombre humano y el estado legible")
    func textoTrabajoActivo() async throws {
        let cliente = ClienteEntrenamientoFalso(
            estadoJSON: estadoCon(trabajos: "[" + trabajoJSON(
                "id-interno-1", "en_curso", datasetId: "retrato-acuarela") + "]"))
        let almacen = AlmacenEntrenamientoLoRA(cliente: cliente)
        await almacen.cargar()
        let trabajo = try #require(almacen.trabajoActivo)
        #expect(almacen.textoTrabajo(trabajo) == "Retrato acuarela · en curso")
    }

    @Test("el panel muestra la medición guardada, no «sin dato», cuando hay dato medido")
    @MainActor
    func textoMemoriaMedido() async throws {
        let almacen = AlmacenEntrenamientoLoRA(cliente: ClienteEntrenamientoFalso(estadoJSON: estadoMedido))
        await almacen.cargar()
        #expect(almacen.textoMemoria.hasPrefix("medido:"))
        #expect(almacen.textoMemoria.contains("95.5 s"))
        #expect(almacen.textoMemoria.contains("pico 4,2 GB"))
        #expect(almacen.textoMemoria.contains("mflux 0.24.0"))
        #expect(almacen.textoMemoria.contains("13/12/26"))
    }

    @Test("lanzar registra el trabajo y no permite lanzar otro mientras hay uno activo")
    func lanzar() async throws {
        let cliente = ClienteEntrenamientoFalso()
        let almacen = AlmacenEntrenamientoLoRA(cliente: cliente)
        await almacen.cargar()
        let entrada = EntradaEntrenamientoLoRA(receta: "krea2-raw-lora", carpeta: "/datos",
                                               steps: 200, epochs: 4)
        await almacen.planificar(entrada)
        #expect(almacen.puedeLanzar(entrada))
        await almacen.lanzar(entrada)
        #expect(cliente.lanzados.count == 1)
        #expect(almacen.aviso == nil)
        // El worker corre aparte: el trabajo en curso llega por refresco.
        cliente.estadoJSON = estadoCon(trabajos: "[\(trabajoJSON("trabajo-1", "en_curso"))]")
        await almacen.refrescar()
        let trabajo = try #require(almacen.trabajoActivo)
        #expect(trabajo.id == "trabajo-1")
        #expect(trabajo.pasos == 200)
        #expect(trabajo.iteraciones == 12)
        #expect(!almacen.puedeEntrenar)
    }

    @Test("pausar y reanudar siguen los eventos del worker sin cerrar la hoja")
    func pausarReanudar() async throws {
        let cliente = ClienteEntrenamientoFalso(
            estadoJSON: estadoCon(trabajos: "[\(trabajoJSON("trabajo-1", "en_curso"))]"))
        let almacen = AlmacenEntrenamientoLoRA(cliente: cliente)
        await almacen.cargar()
        await almacen.pausar("trabajo-1")
        #expect(cliente.pausados == ["trabajo-1"])
        cliente.estadoJSON = estadoCon(trabajos: "[\(trabajoJSON("trabajo-1", "pausado"))]")
        await almacen.refrescar()
        #expect(almacen.estaPausado)
        await almacen.reanudar("trabajo-1")
        #expect(cliente.reanudados == ["trabajo-1"])
        cliente.estadoJSON = estadoCon(trabajos: "[\(trabajoJSON("trabajo-1", "en_curso"))]")
        await almacen.refrescar()
        #expect(!almacen.estaPausado)
        #expect(almacen.trabajoActivo?.id == "trabajo-1")
    }

    @Test("el refresco trae el fin con adaptador publicado y el fallo con su motivo")
    func eventosFinYFallo() async throws {
        let cliente = ClienteEntrenamientoFalso(
            estadoJSON: estadoCon(trabajos: "[\(trabajoJSON("trabajo-1", "en_curso"))]"))
        let almacen = AlmacenEntrenamientoLoRA(cliente: cliente)
        await almacen.cargar()
        // Fin: el trabajo deja de estar activo y el adaptador aparece publicado.
        cliente.estadoJSON = estadoCon(
            trabajos: "[" + trabajoJSON("trabajo-1", "completado",
                                        publicado: "loras/krea2-lora-sillas-krea-trabajo-1.safetensors",
                                        aviso: "No se pudo guardar la medición.") + "]",
            adaptadores: "[" + adaptadorJSON("krea2-lora-sillas-krea-trabajo-1.safetensors") + "]")
        await almacen.refrescar()
        #expect(almacen.trabajoActivo == nil)
        #expect(almacen.estado?.adaptadores.first?.nombre == "krea2-lora-sillas-krea-trabajo-1.safetensors")
        #expect(almacen.avisoMedicion == "No se pudo guardar la medición.")
        // Fallo con motivo: el panel tiene el dato para mostrarlo.
        cliente.estadoJSON = estadoCon(trabajos: "[" + trabajoJSON("trabajo-2", "fallido",
                                                                   motivo: "la descarga de la base falló") + "]")
        await almacen.refrescar()
        #expect(almacen.estado?.trabajos.first?.motivo == "la descarga de la base falló")
    }

    @Test("el fallo del backend da una fase de error recuperable")
    func errorRecuperable() async throws {
        let cliente = ClienteEntrenamientoFalso()
        cliente.falloEstado = ErrorPruebaLoRA()
        let almacen = AlmacenEntrenamientoLoRA(cliente: cliente)
        await almacen.cargar()
        guard case .error(let causa) = almacen.fase else {
            Issue.record("se esperaba una fase de error")
            return
        }
        #expect(!causa.isEmpty)
        #expect(almacen.avisoEsError)
        #expect(AlmacenEntrenamientoLoRA.texto(ErrorPruebaLoRA())
            == "Se produjo un error al consultar el entrenamiento. Vuelve a intentarlo.")
        // Reintentar con el backend sano vuelve a la fase normal.
        cliente.falloEstado = nil
        await almacen.cargar()
        #expect(almacen.fase == .listo)
    }

    @Test("planificar muestra pasos de difusión e iteraciones por separado")
    func planificar() async throws {
        let cliente = ClienteEntrenamientoFalso()
        let almacen = AlmacenEntrenamientoLoRA(cliente: cliente)
        await almacen.cargar()
        let entrada = EntradaEntrenamientoLoRA(receta: "krea2-raw-lora", carpeta: "/datos",
                                               steps: 200, epochs: 4)
        await almacen.planificar(entrada)
        let plan = try #require(almacen.plan)
        #expect(plan.listo == true)
        #expect(plan.pasos == 200)
        #expect(plan.iteraciones == 12)
        #expect(almacen.aviso == nil)
        #expect(almacen.puedeLanzar(entrada))
        #expect(!almacen.puedeLanzar(EntradaEntrenamientoLoRA(receta: "krea2-raw-lora", carpeta: "/otro")))
    }

    @Test("el formulario solo pide entrenamientos dentro de los topes del backend")
    func topesDelFormulario() throws {
        let pasos = FormularioEntrenamientoLoRA.limitePasos
        let epocas = FormularioEntrenamientoLoRA.limiteEpocas
        var formulario = FormularioEntrenamientoLoRA(carpeta: " /datos ")
        #expect(formulario.entrada(receta: "r")
            == EntradaEntrenamientoLoRA(receta: "r", carpeta: "/datos", steps: 200, epochs: 4))
        for (texto, valido) in [("\(pasos.lowerBound)", true), (" \(pasos.upperBound) ", true),
                                ("\(pasos.lowerBound - 1)", false), ("\(pasos.upperBound + 1)", false),
                                ("", false), ("muchos", false), ("1.5", false)] {
            formulario.pasos = texto
            #expect((formulario.errorPasos == nil) == valido, "pasos «\(texto)»")
            #expect((formulario.entrada(receta: "r") != nil) == valido, "pasos «\(texto)»")
        }
        formulario.pasos = "\(pasos.lowerBound)"
        formulario.epocas = "\(epocas.upperBound + 1)"
        #expect(formulario.errorEpocas == "Escribe un número entero entre 1 y 1000.")
        #expect(formulario.entrada(receta: "r") == nil)
        formulario.epocas = "\(epocas.upperBound)"
        #expect(formulario.entrada(receta: "r")?.epochs == epocas.upperBound)
        formulario.carpeta = "  "
        #expect(formulario.entrada(receta: "r") == nil)
    }

    @Test("el adaptador aún no visible deja un aviso para reintentar sin cerrar la hoja")
    func adaptadorFaltanteAvisable() {
        let resultado = ResolucionAdaptadorPublicado.evaluar(nil)
        #expect(!resultado.debeCerrarHoja)
        switch resultado {
        case .aviso(let texto):
            #expect(texto.contains("no aparece en la biblioteca"))
            #expect(texto.contains("reintenta"))
        case .disponible:
            Issue.record("un adaptador ausente no debe cerrar la hoja ni quedar en silencio")
        }
    }
}

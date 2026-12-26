//
//  GestionModelosTests.swift — contrato `gestion`, Papelera y confirmación
//
//  Los JSON son salidas REALES del backend sobre un sandbox de pruebas (rutas
//  acortadas a /sandbox/AI). El ejecutor es un doble: estas pruebas nunca lanzan el
//  CLI ni tocan disco.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

private let raiz = "/sandbox/AI"

private let inventarioJSON = """
{"version_contrato": 1, "estado": "ok", "operacion": "inventario", "error": null, "datos": {"bytes_total": 426795008,
 "volumen": {"ruta": "/sandbox/AI", "total": 2048198492160, "libre": 668601384960},
 "modelos": [{"id": "hy-mt3-30b-a3b", "bytes_total": 100663296, "bytes_liberables": 100663296, "protegido": false},
  {"id": "inkling-2-mini-afinado", "bytes_total": 41947136, "bytes_liberables": 41947136, "protegido": true}],
 "nota": "sin contar dos veces los archivos compartidos"}}
"""

private let impactoCompartidoJSON = """
{"version_contrato": 1, "estado": "ok", "operacion": "impacto", "error": null, "datos": {"id": "ternary-bonsai-2.5-27b",
 "operacion": "eliminar", "modo": "definitivo", "raiz": "/sandbox/AI", "protegido": false, "bytes_total": 83886080,
 "bytes_liberables": 0, "desglose": {"pesos": 83886080}, "archivos_n": 1,
 "compartidos": [{"ruta": "/sandbox/AI/models/Ternary-Bonsai-2.5-27B-GGUF/Ternary-Bonsai-2.5-27B-PTQ1_0.gguf",
   "bytes": 83886080, "con": ["modelo «ternary-bonsai-2.5-27b»"]}],
 "unidades": [{"tipo": "archivo", "ruta": "/sandbox/AI/models/Ternary-Bonsai-2.5-27B-GGUF", "revision": null,
   "campos": ["pesos"], "exclusiva": false, "archivos_n": 1}], "excluidas": [],
 "consumidores": {"motores": ["llamacpp"], "harnesses": [], "configuraciones": [],
   "modelos": ["ternary-bonsai-2.5-27b"], "cargado": false, "trabajando": false},
 "bloqueos": [], "reciclar": [], "borrar_n": 0, "conservar_n": 1, "requiere_nombre": true,
 "token": "tok_compartido_0123456789abcdef", "expira_en": "2026-11-28T20:10:00+00:00"}}
"""

private let impactoProtegidoJSON = """
{"version_contrato": 1, "estado": "ok", "operacion": "impacto", "error": null, "datos": {"id": "inkling-2-mini-afinado",
 "operacion": "eliminar", "modo": "papelera", "raiz": "/sandbox/AI", "protegido": true, "bytes_total": 41947136,
 "bytes_liberables": 41947136, "archivos_n": 2, "compartidos": [], "unidades": [], "excluidas": [],
 "consumidores": {"motores": ["omlx"], "harnesses": [], "configuraciones": [], "modelos": [], "cargado": false,
   "trabajando": false},
 "bloqueos": [{"codigo": "protegido", "mensaje": "Inkling está protegido: no se borra ni se mueve"}],
 "reciclar": ["/sandbox/AI/huggingface/hub/models--taller-ejemplo--Inkling-2-Mini-Afinado-MLX-oQ8"],
 "token": null, "expira_en": null}}
"""

private func impactoPapelera(reciclar: [String]) -> String {
    let lista = reciclar.map { "\"\($0)\"" }.joined(separator: ", ")
    return """
    {"version_contrato": 1, "estado": "ok", "operacion": "impacto", "error": null, "datos": {"id": "qwen3.5-0.8b",
     "operacion": "eliminar", "modo": "papelera", "raiz": "/sandbox/AI", "bytes_total": 70266880,
     "bytes_liberables": 70266880, "archivos_n": 4, "bloqueos": [], "reciclar": [\(lista)],
     "token": "tok_papelera_0123456789abcdef"}}
    """
}

private func preparadoPapelera(reciclar: [String]) -> String {
    let lista = reciclar.map { "\"\($0)\"" }.joined(separator: ", ")
    return """
    {"version_contrato": 1, "estado": "ok", "operacion": "eliminar", "error": null, "datos": {"id": "qwen3.5-0.8b",
     "modo": "papelera", "fase": "preparar", "reciclar": [\(lista)], "raiz": "/sandbox/AI", "bytes_liberables": 70266880}}
    """
}

private let cierrePapeleraJSON = """
{"version_contrato": 1, "estado": "ok", "operacion": "eliminar", "error": null, "datos": {"id": "qwen3.5-0.8b",
 "modo": "papelera", "fase": "confirmar", "reciclados": [], "catalogo": {"override_quitado": true}}}
"""

/// Responde por orden de llegada y anota cada orden con su stdin.
private actor RegistroOrdenes {
    var ordenes: [(OrdenBackend, [String: Any])] = []
    func anotar(_ orden: OrdenBackend, _ datos: Data?) {
        let json = datos.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        ordenes.append((orden, json))
    }
    func fases() -> [String] { ordenes.compactMap { $0.1["fase"] as? String } }
    func total() -> Int { ordenes.count }
}

private struct EjecutorGestion: EjecutorBackend, Sendable {
    let respuestas: [String]
    let registro: RegistroOrdenes
    private let indice = Contador()

    init(_ respuestas: [String], registro: RegistroOrdenes = RegistroOrdenes()) {
        self.respuestas = respuestas
        self.registro = registro
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        await registro.anotar(orden, jsonStdin)
        let i = await indice.siguiente()
        let texto = i < respuestas.count ? respuestas[i] : respuestas.last ?? "{}"
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(texto.utf8))
    }
}

private actor Contador {
    var valor = 0
    func siguiente() -> Int { defer { valor += 1 }; return valor }
}

private actor Reciclados {
    var urls: [URL] = []
    func anotar(_ nuevas: [URL]) { urls += nuevas }
}

@Suite("Gestión de modelos", .estadoDePruebaPropio)
struct GestionModelosTests {
    private func decodificar<T: Decodable>(_ tipo: T.Type, _ json: String) throws -> T {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(T.self, from: Data(json.utf8))
    }

    @Test("La orden va por stdin con version_contrato y es `trabajo` solo si lanza trabajo")
    func ordenYEntrada() throws {
        #expect(OrdenBackend.gestion(.impacto).argumentos == ["gestion", "impacto", "--json-stdin"])
        #expect(OrdenBackend.gestion(.eliminar).usaStdinJSON)
        #expect(OrdenBackend.gestion(.respaldar).familiaTrabajo == "B10")
        #expect(OrdenBackend.gestion(.eliminar).familiaTrabajo == nil)
        let datos = try EntradaGestion(id: "split", modo: .definitivo, token: "t", nombreConfirmado: "split").datosJSON()
        let json = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(json["version_contrato"] as? Int == 1)
        #expect(json["nombre_confirmado"] as? String == "split")
        #expect(json["modo"] as? String == "definitivo")
    }

    @Test("Inventario: total sin duplicados, libre del volumen y tamaño por fila")
    func inventario() throws {
        let sobre = try decodificar(SobreGestion<InventarioGestion>.self, inventarioJSON)
        let datos = try #require(sobre.datos)
        #expect(sobre.correcto)
        #expect(datos.volumen.libre == 668_601_384_960)
        #expect(datos.modelo("hy-mt3-30b-a3b")?.bytesTotal == 100_663_296)
        #expect(datos.modelo("inkling-2-mini-afinado")?.protegido == true)
    }

    @Test("Impacto compartido: libera 0, nombra al otro modelo y pide el nombre")
    func impactoCompartido() throws {
        let impacto = try #require(try decodificar(SobreGestion<ImpactoGestion>.self, impactoCompartidoJSON).datos)
        #expect(impacto.bytesLiberables == 0)
        #expect(impacto.compartidos?.first?.con == ["modelo «ternary-bonsai-2.5-27b»"])
        #expect(impacto.consumidores?.motores == ["llamacpp"])
        #expect(impacto.requiereNombre == true)
        #expect(impacto.sePuedeConfirmar)
    }

    @Test("Impacto bloqueado: Inkling no ofrece confirmar")
    func impactoProtegido() throws {
        let impacto = try #require(try decodificar(SobreGestion<ImpactoGestion>.self, impactoProtegidoJSON).datos)
        #expect(impacto.bloqueos.map(\.codigo) == ["protegido"])
        #expect(!impacto.sePuedeConfirmar)
    }

    @Test("Un error del backend llega en el sobre, con su código, sin excepción")
    func errorEnSobre() async throws {
        let ejecutor = EjecutorGestion([
            #"{"version_contrato": 1, "estado": "error", "operacion": "impacto", "error": {"codigo": "enlace_externo", "mensaje": "«m.gguf» enlaza fuera"}, "datos": null}"#,
        ])
        let sobre = try await BackendCliente(ejecutor: ejecutor).gestionImpacto(.eliminar, id: "malo", modo: .definitivo)
        #expect(sobre.fallo?.codigo == "enlace_externo")
        #expect(sobre.datos == nil)
    }

    @Test("Reciclaje: solo rutas absolutas, normalizadas y dentro de la raíz")
    func rutasReciclaje() {
        #expect(ReciclajeGestion.rutasValidas(["/sandbox/AI/models/X"], raiz: raiz)?.count == 1)
        #expect(ReciclajeGestion.rutasValidas(["/sandbox/AI/../secreto"], raiz: raiz) == nil)
        #expect(ReciclajeGestion.rutasValidas(["/sandbox/AIfuera/x"], raiz: raiz) == nil)
        #expect(ReciclajeGestion.rutasValidas(["/sandbox/AI"], raiz: raiz) == nil)
        #expect(ReciclajeGestion.rutasValidas(["models/X"], raiz: raiz) == nil)
        #expect(ReciclajeGestion.rutasValidas(["/x"], raiz: "/") == nil)
    }

    @Test("Papelera: prepara, recicla exactamente lo entregado y cierra con el mismo token")
    @MainActor func papeleraCompleta() async throws {
        let item = "/sandbox/AI/huggingface/hub/models--Qwen--Qwen3.5-0.8B"
        let registro = RegistroOrdenes()
        let ejecutor = EjecutorGestion([impactoPapelera(reciclar: [item]), preparadoPapelera(reciclar: [item]),
                                        cierrePapeleraJSON, inventarioJSON], registro: registro)
        let reciclados = Reciclados()
        let gestion = AlmacenGestion(cliente: BackendCliente(ejecutor: ejecutor),
                                     reciclar: { urls in await reciclados.anotar(urls) })
        await gestion.preparar(.eliminar, id: "qwen3.5-0.8b", nombre: "Qwen3.5 0.8B", modo: .papelera)
        let solicitud = try #require(gestion.solicitud)
        await gestion.confirmar(solicitud)
        #expect(await reciclados.urls.map(\.path) == [item])
        #expect(await registro.fases() == ["preparar", "confirmar"])
        #expect(gestion.resultado?.correcto == true)
        #expect(gestion.solicitud == nil)
    }

    @Test("Papelera: si el backend entrega una ruta fuera de la raíz no se recicla ni se cierra")
    @MainActor func papeleraRutaFuera() async throws {
        let fuera = "/Users/alguien/secreto"
        let registro = RegistroOrdenes()
        let ejecutor = EjecutorGestion([impactoPapelera(reciclar: [fuera]), preparadoPapelera(reciclar: [fuera]),
                                        inventarioJSON], registro: registro)
        let reciclados = Reciclados()
        let gestion = AlmacenGestion(cliente: BackendCliente(ejecutor: ejecutor),
                                     reciclar: { urls in await reciclados.anotar(urls) })
        await gestion.preparar(.eliminar, id: "qwen3.5-0.8b", nombre: "Qwen3.5 0.8B", modo: .papelera)
        await gestion.confirmar(try #require(gestion.solicitud))
        #expect(await reciclados.urls.isEmpty)
        #expect(await registro.fases() == ["preparar"])
        #expect(gestion.resultado?.correcto == false)
    }

    @Test("Con bloqueos la confirmación no envía nada")
    @MainActor func bloqueadoNoEnvia() async throws {
        let registro = RegistroOrdenes()
        let gestion = AlmacenGestion(cliente: BackendCliente(ejecutor: EjecutorGestion([impactoProtegidoJSON],
                                                                                         registro: registro)))
        await gestion.preparar(.eliminar, id: "inkling-2-mini-afinado", nombre: "Inkling", modo: .papelera)
        await gestion.confirmar(try #require(gestion.solicitud))
        #expect(await registro.total() == 1)   // solo el impacto
    }

    @Test("Trabajo: sigue el progreso hasta el final y lo publica en bytes")
    @MainActor func trabajoConProgreso() async throws {
        let impacto = #"{"version_contrato": 1, "estado": "ok", "operacion": "impacto", "error": null, "datos": {"id": "qwen3.5-0.8b", "operacion": "respaldar", "bloqueos": [], "destino": {"ruta": "/Volumes/Respaldo"}, "token": "tok_respaldo_0123456789abcdef"}}"#
        let iniciado = #"{"version_contrato": 1, "estado": "ok", "operacion": "respaldar", "error": null, "datos": {"id": "qwen3.5-0.8b", "job_id": "ab12cd34", "tipo": "gestion_respaldar"}}"#
        let enCurso = #"{"version_contrato": 1, "job_id": "ab12cd34", "tipo": "gestion_respaldar", "estado": "ejecutando", "paso": "copiando model.safetensors", "progreso": {"hechos": 35000000, "total": 70266880, "unidad": "bytes"}, "cancelable": true, "id_modelo": "qwen3.5-0.8b", "resultado": null, "salidas": [], "error": null}"#
        let hecho = #"{"version_contrato": 1, "job_id": "ab12cd34", "tipo": "gestion_respaldar", "estado": "completado", "paso": "completado", "progreso": {"hechos": 70266880, "total": 70266880, "unidad": "bytes"}, "cancelable": false, "id_modelo": "qwen3.5-0.8b", "resultado": {}, "salidas": [], "error": null}"#
        let estado = try decodificar(EstadoTrabajoGestion.self, enCurso)
        #expect(estado.fraccion.map { ($0 * 100).rounded() } == 50)
        let ejecutor = EjecutorGestion([impacto, iniciado, enCurso, hecho, inventarioJSON])
        let gestion = AlmacenGestion(cliente: BackendCliente(ejecutor: ejecutor))
        await gestion.preparar(.respaldar, id: "qwen3.5-0.8b", nombre: "Qwen3.5 0.8B", destino: "/Volumes/Respaldo")
        await gestion.confirmar(try #require(gestion.solicitud))
        #expect(gestion.resultado?.correcto == true)
        #expect(gestion.resultado?.detalle.contains("Copia comprobada") == true)
        #expect(!gestion.ocupado)
    }
}

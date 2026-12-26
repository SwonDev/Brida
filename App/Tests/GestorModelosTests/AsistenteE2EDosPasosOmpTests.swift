//
//  AsistenteE2EDosPasosOmpTests.swift — flujo de dos pasos con omp, el servidor MCP y la CLI reales
//
//  Solo corre con `BRIDA_E2E_JSON`, que deja el arnés de E2E (`scripts/pruebas-e2e-firma-mcp.sh`): un modelo simulado
//  local, el paquete MCP, una semilla de firma de prueba y dobles de `open` y `modelos-control`. No lanza nada por su
//  cuenta.
//
//  Lo que demuestra: la app firma con CryptoKit la herramienta, la huella y la caducidad que emitió
//  el servidor Python, la CLI `confirmar` las verifica y la acción se ejecuta una sola vez. Antes
//  comprueba que filtrar se aplica sin pedir nada. Es la integración Swift ↔ Python que ninguna otra
//  prueba cubre junta.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

nonisolated private final class RepositorioMemoriaE2E: RepositorioConversacionesVLM, @unchecked Sendable {
    func cargar() throws -> [ConversacionVLM] { [] }
    func guardar(_ conversacion: ConversacionVLM) throws {}
    func borrar(id: UUID) throws {}
}

nonisolated private func datosHexE2E(_ hex: String) -> Data {
    var datos = Data()
    var indice = hex.startIndex
    while indice < hex.endIndex {
        let siguiente = hex.index(indice, offsetBy: 2)
        datos.append(UInt8(hex[indice..<siguiente], radix: 16) ?? 0)
        indice = siguiente
    }
    return datos
}

@MainActor
@Test(.estadoDePruebaPropio, .enabled(if: ProcessInfo.processInfo.environment["BRIDA_E2E_JSON"] != nil))
func dosPasosContraOmpYLaCLIDelPaquete() async throws {
    let ruta = try #require(ProcessInfo.processInfo.environment["BRIDA_E2E_JSON"])
    let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: ruta))) as? [String: Any])
    let endpoint = try #require(json["endpoint"] as? String)
    let recursos = try #require(json["recursos"] as? String)
    let entornoServidor = try #require(json["entorno_servidor"] as? [String: String])
    let registroAbrir = try #require(json["registro_abrir"] as? String)
    let registroOrdenes = try #require(json["registro_mc"] as? String)
    let auditoriaE2E = try #require(json["auditoria"] as? String)

    let claves = AlmacenClaveFirmaBridaTemporal()
    try claves.guardar(datosHexE2E(try #require(json["semilla_hex"] as? String)), slot: DecisionEd25519.slot)
    let firmante = FirmanteDecisionEd25519(almacen: claves)
    let servidor = ServidorMCPBrida(python: try #require(CatalogoHarnessChat.pythonServidor()), carpetaPaquete: recursos, entorno: entornoServidor)
        .conClavePublica(hex: try #require(json["publica_hex"] as? String))

    let firmadorAcciones = FirmaBrida(almacenamiento: AlmacenClaveFirmaBridaTemporal(),
                                      motor: MotorCriptograficoFirmaBridaTemporal(), dominio: { "real" })
    _ = try await firmadorAcciones.asegurarClave()
    let almacen = AlmacenChatVLM(
        repositorio: RepositorioMemoriaE2E(), harnessesAptos: [.omp], endpointOpenAIOmp: endpoint,
        confirmador: ConfirmadorAccionAsistente(
            firmante: firmante, servidor: servidor,
            firmadorAcciones: firmadorAcciones),
        servidorMCP: servidor)

    await almacen.elegirHarness(.omp)
    almacen.modelo = "brida-sim"
    almacen.texto = "filtra inventario por GGUF"
    await almacen.enviar()

    // Filtrar es reversible: se aplica sin esperar a la persona.
    #expect(almacen.confirmaciones.isEmpty)
    #expect(try String(contentsOfFile: registroAbrir, encoding: .utf8)
        .contains("brida://seccion/inventario?q=GGUF"))
    #expect(almacen.conversacionActiva?.mensajes.last?.texto.contains("Filtro aplicado en Inventario.") == true)

    almacen.texto = "cancela el entrenamiento"
    await almacen.enviar()

    // El servidor real pide confirmación con la herramienta, la huella y la caducidad que se firman.
    let confirmacion = try #require(almacen.confirmaciones.first,
                                    "estado: \(almacen.estado); herramientas: \(almacen.herramientasEnCurso.map { "\($0.nombre)=\($0.textoResultado ?? "sin resultado")" }); modelos: \(almacen.herramientas.modelos)")
    #expect(confirmacion.herramienta == "entrenamiento_lora_cancelar")
    #expect(confirmacion.huella?.count == 64)
    #expect(confirmacion.expiraMs != nil)
    let ordenDeCancelar = "[\"entrenamiento-lora\", \"cancelar\", \"job-prueba\""
    #expect(!(try String(contentsOfFile: registroOrdenes, encoding: .utf8)).contains(ordenDeCancelar))
    await almacen.decidirConfirmacion(confirmacion, aprobada: true)

    #expect(almacen.errorConfirmacion == nil)
    #expect(almacen.confirmaciones.isEmpty)
    // La segunda llamada de omp lleva el cid firmado: el servidor lo consume y cancela una sola vez.
    #expect(try String(contentsOfFile: registroOrdenes, encoding: .utf8)
        .components(separatedBy: ordenDeCancelar).count == 2)
    // La auditoría registra la decisión firmada y la ejecución real.
    let auditoria = try String(contentsOf: URL(fileURLWithPath: auditoriaE2E), encoding: .utf8)
    #expect(auditoria.contains("\"herramienta\": \"entrenamiento_lora_cancelar\"")
        || auditoria.contains("\"herramienta\":\"entrenamiento_lora_cancelar\""))
    #expect(auditoria.contains("\"confirmado_por\": \"app\"") || auditoria.contains("\"confirmado_por\":\"app\""))
    // Lo que se busca no queda en la auditoría.
    #expect(!auditoria.contains("\"consulta\""))
    #expect(almacen.conversacionActiva?.mensajes.last?.texto.contains("Entrenamiento cancelado.") == true)

    // Encender un modelo se firma solo. Con un archivo en la conversación, lo decide la persona.
    func cargas() throws -> Int {
        try String(contentsOfFile: registroOrdenes, encoding: .utf8).components(separatedBy: "[\"dos-fases\", \"qwen\"]").count - 1
    }
    almacen.texto = "enciende qwen"
    await almacen.enviar()
    #expect(almacen.confirmaciones.isEmpty && almacen.conversacionActiva?.mensajes.last?.texto == "Modelo encendido.",
            "\(almacen.errorConfirmacion ?? "") \(almacen.herramientasEnCurso.map { "\($0.nombre)=\($0.textoResultado ?? "")" })")
    #expect(try cargas() == 2, "la preparó y la hizo")

    almacen.agregarDocumentos([AdjuntoDocumentoConversacionVLM(nombre: "a.txt", tipo: .texto, contenido: "x")])
    almacen.texto = "enciende qwen sin esperar"
    await almacen.enviar()
    let tardia = try #require(almacen.confirmaciones.first)
    #expect(tardia.impacto.hasSuffix("\nmodelo: qwen"), "\(tardia.impacto)")
    #expect(try cargas() == 3, "solo la ha preparado")
    await almacen.decidirConfirmacion(tardia, aprobada: true)
    #expect(almacen.errorConfirmacion == nil && almacen.conversacionActiva?.mensajes.last?.texto == "Modelo encendido.")
    #expect(try cargas() == 4)

    // Si la persona decide mientras el servidor espera, se hace en ese mismo turno, una vez.
    almacen.texto = "enciende qwen"
    let envio = Task { await almacen.enviar() }
    _ = await esperarConPlazo { !almacen.confirmaciones.isEmpty }
    await almacen.decidirConfirmacion(try #require(almacen.confirmaciones.first), aprobada: true)
    await envio.value
    #expect(try cargas() == 6)
    #expect(almacen.conversacionActiva?.mensajes.last?.texto == "Modelo encendido.")
    #expect(almacen.conversacionActiva?.mensajes.last { $0.rol == .usuario }?.texto == "enciende qwen", "no se vuelve a pedir")
    await almacen.cerrarSesion()
}

//
//  AsistenteEstadoTurnoTests.swift — estado del turno, endpoint local y rutas del harness
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

nonisolated private final class RepositorioSinDiscoTests: RepositorioConversacionesVLM, @unchecked Sendable {
    func cargar() throws -> [ConversacionVLM] { [] }
    func guardar(_ conversacion: ConversacionVLM) throws {}
    func borrar(id: UUID) throws {}
}

@MainActor
@Test(.estadoDePruebaPropio) func unaTarjetaQueNoEstaVigenteNoSeDecide() async {
    let confirmador = ConfirmadorAccionAsistente(
        firmante: FirmanteDecisionEd25519(almacen: AlmacenClaveFirmaBridaTemporal()),
        servidor: ServidorMCPBrida(python: "/usr/bin/python3", carpetaPaquete: "/tmp", entorno: [:]))
    let almacen = AlmacenChatVLM(repositorio: RepositorioSinDiscoTests(), harnessesAptos: [.omp],
                                 confirmador: confirmador, servidorMCP: nil)
    let pendiente = ConfirmacionPendienteAsistente(id: "abcdefghijklmnop", impacto: "Abre Motores",
                                                   nivel: "accion", objetivo: nil)
    await almacen.decidirConfirmacion(pendiente, aprobada: true)
    #expect(almacen.errorConfirmacion == "Esa acción ya no está pendiente.")
    #expect(almacen.confirmaciones.isEmpty)
}

@Test(.estadoDePruebaPropio) func elEndpointDeOmpSoloPuedeSerLocal() {
    #expect(CatalogoHarnessChat.esLoopback("http://127.0.0.1:8080/v1"))
    #expect(CatalogoHarnessChat.esLoopback("http://localhost:8080/v1"))
    #expect(!CatalogoHarnessChat.esLoopback("http://example.com/v1"))
    #expect(!CatalogoHarnessChat.esLoopback("no es una url"))
}

@Test(.estadoDePruebaPropio) func bunYOmpSeResuelvenConPathMinimoEnElHomeTemporal() throws {
    guard let base = ProcessInfo.processInfo.environment["GESTOR_PRUEBA"] else { Issue.record("falta GESTOR_PRUEBA"); return }
    let raiz = URL(fileURLWithPath: base, isDirectory: true).appendingPathComponent("harness-\(ProcessInfo.processInfo.processIdentifier)")
    let home = raiz.appendingPathComponent("home", isDirectory: true)
    let bin = home.appendingPathComponent(".bun/bin", isDirectory: true)
    let bun = bin.appendingPathComponent("bun")
    let omp = bin.appendingPathComponent("omp")
    let rutas = [raiz, bin, bun, omp]
    print("Rutas de prueba:\n" + rutas.map(\.path).joined(separator: "\n"))
    let autorizada = URL(fileURLWithPath: base).resolvingSymlinksInPath().standardizedFileURL.path + "/"
    #expect(raiz.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(autorizada))
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    defer {
        do { try FileManager.default.removeItem(at: raiz) }
        catch { Issue.record("no se pudo retirar el fixture: \(error)") }
    }
    for fichero in [bun, omp] {
        try Data("#!/usr/bin/env bun\n".utf8).write(to: fichero)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fichero.path)
    }
    #expect(CatalogoHarnessChat.dirBun(path: "/usr/bin:/bin", casa: home.path) == bin.path)
    #expect(CatalogoHarnessChat.programaOmp(path: "/usr/bin:/bin", casa: home.path)
            == CatalogoHarnessChat.ProgramaOmp(ruta: omp.path, dirBun: bin.path))
    #expect(CatalogoHarnessChat.dirBun(path: "/usr/bin:/bin", casa: base + "/vacio", esEjecutable: { _ in false }) == nil)
}

@Test(.estadoDePruebaPropio) func elServidorUsaElInterpreteDeLaAppYNuncaUnoDelPath() {
    let recursos = URL(fileURLWithPath: "/Volumes/Mi disco/Brida.app/Contents/Resources", isDirectory: true)
    let propio = "/Volumes/Mi disco/Brida.app/Contents/Resources/python/bin/python3"
    let desarrollo = "/tmp/desarrollo/python3"
    let entorno = ["BRIDA_PYTHON_DESARROLLO": desarrollo, "PATH": "/opt/homebrew/bin"]
    func resolver(_ existen: [String]) -> String? {
        CatalogoHarnessChat.pythonServidor(recursosBundle: recursos, entorno: entorno) { existen.contains($0) }
    }
    #expect(resolver([propio, desarrollo]) == propio)
    #expect(resolver([desarrollo]) == desarrollo)
    #expect(resolver(["/opt/homebrew/bin/python3", "/usr/bin/python3"]) == nil)
}

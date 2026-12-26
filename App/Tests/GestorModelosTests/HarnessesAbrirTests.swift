//
//  HarnessesAbrirTests.swift — «Abrir» según el estado de la instancia
//
//  Una instancia activa confirmada siempre tiene «Abrir» abrible. Lo que no
//  está instalado ofrece instalarlo y lo que no tiene servicio ofrece
//  arrancarlo: ningún botón muerto sin motivo visible.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Abrir en instancias", .estadoDePruebaPropio)
struct HarnessesAbrirTests {

    /// Instancia con la forma que informa el backend: todas las claves
    /// presentes (nulas cuando el dato falta), como en el JSON real.
    private func instancia(id: String, estado: String, carpetaLocal: String? = nil) throws -> InstanciaHarness {
        let pid: String, socket: String, log: String
        if let carpetaLocal {
            let base = (carpetaLocal as NSString).appendingPathComponent("modelos-servidor")
            pid = "\"\(base).pid\""
            socket = "\"\(base).sock\""
            log = "\"\(base).log\""
        } else {
            pid = "null"
            socket = "null"
            log = "null"
        }
        let json = #"{"id":"\#(id)","backend":"8791","puerto":8790,"pid":null,"pid_archivo":\#(pid),"socket":\#(socket),"log":\#(log),"estado":"\#(estado)","modelo":null,"trabajando":null,"slots_activos":null,"conexiones":null,"registro_mtime":null,"ultima_actividad":null,"ultimo_modelo":null}"#
        return try JSONDecoder().decode(InstanciaHarness.self, from: Data(json.utf8))
    }

    // MARK: - Destino abrible en instancias activas (API existente)

    @Test("Cada instancia activa del equipo tiene un destino de apertura abrible")
    func destinoAbribleEnInstanciasActivas() throws {
        // El el usuario reportó «Abrir» deshabilitado en DSH, MCode, Programar y
        // Studio pese a estar activas y confirmadas: el destino solo se conocía
        // para omp y gentle-shell (DestinoAperturaSeleccion.init?).
        let temporal = FileManager.default.temporaryDirectory
            .appending(path: "harnesses-abrir-01-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temporal, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporal) }

        for id in ["dsh", "mcode", "programar", "studio"] {
            let carpeta = temporal.appending(path: id, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
            let instancia = try instancia(id: id, estado: "activo", carpetaLocal: carpeta.path)
            let seleccion = DestinoAperturaSeleccion(instancia: instancia)
            #expect(seleccion != nil, "«Abrir» debe tener destino en la instancia activa \(id)")
            #expect(seleccion?.instancia == id)
        }
    }

    @Test("OMP se abre donde trabaja, y Gentle Shell conserva su carpeta conocida")
    func destinosConocidosConservados() throws {
        let hogar = NSHomeDirectory()
        let omp = try instancia(id: "omp", estado: "activo")
        let destino = try #require(DestinoAperturaSeleccion(instancia: omp))
        #expect(destino.destino.esPrograma && destino.destino.directorio == hogar + "/Brida/Programas")
        #expect(destino.modelo == nil, "sin modelo no se inventa uno")
        let shell = try instancia(id: "gentle-shell", estado: "activo")
        #expect(DestinoAperturaSeleccion(instancia: shell)?.destino == .gentleShell)
        #expect(DestinoApertura.gentleShell.directorio == hogar + "/.gentle-shell" && !DestinoApertura.gentleShell.esPrograma)
    }

    // MARK: - Los tres estados de la fila (regla pura)

    @Test("Una instancia activa confirmada abre su destino local")
    func activaAbrible() throws {
        let temporal = FileManager.default.temporaryDirectory
            .appending(path: "harnesses-abrir-01-regla-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temporal, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporal) }
        let carpeta = temporal.appending(path: "dsh", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)

        let instanciaDsh = try instancia(id: "dsh", estado: "activo", carpetaLocal: carpeta.path)
        let accion = ReglaAbrirInstancia.accion(instanciaDsh)
        #expect(accion.habilitaAbrir)
        #expect(accion.motivo == nil)
        #expect(accion.accionOfrecida == .ninguna)
        guard case let .abrir(seleccion) = accion else {
            Issue.record("La instancia activa con restos locales debe dar .abrir")
            return
        }
        #expect(seleccion.instancia == "dsh")
        #expect(seleccion.destino.directorio == carpeta.path)
        #expect(seleccion.destino.titulo == FilaInstanciaHarness.nombre("dsh"))

        // omp conserva su destino conocido, sin depender de restos locales.
        let omp = try instancia(id: "omp", estado: "activo")
        #expect(ReglaAbrirInstancia.accion(omp).habilitaAbrir)
    }

    @Test("Un harness no instalado deshabilita «Abrir» y ofrece instalarlo")
    func noInstaladoOfreceInstalar() throws {
        // Sin restos locales y sin carpeta que comprobar: el harness no está en el equipo.
        let instancia = try instancia(id: "dsh", estado: "inactivo")
        let accion = ReglaAbrirInstancia.accion(instancia, existeCarpetaLocal: { _ in false })
        guard case .noInstalado(let motivo) = accion else {
            Issue.record("Sin restos locales debe dar .noInstalado")
            return
        }
        #expect(!motivo.isEmpty)
        #expect(!accion.habilitaAbrir)
        #expect(accion.accionOfrecida == .instalar)
    }

    @Test("Instalado sin servicio deshabilita «Abrir» y ofrece arrancarlo")
    func sinServicioOfreceArrancar() throws {
        let temporal = FileManager.default.temporaryDirectory
            .appending(path: "harnesses-abrir-01-parado-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temporal, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporal) }
        let carpeta = temporal.appending(path: "programar", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)

        // Instalado (la carpeta local existe) pero el servicio está parado.
        let instancia = try instancia(id: "programar", estado: "inactivo", carpetaLocal: carpeta.path)
        let accion = ReglaAbrirInstancia.accion(instancia)
        guard case .sinServicio(let motivo) = accion else {
            Issue.record("Instalado sin servicio debe dar .sinServicio")
            return
        }
        #expect(!motivo.isEmpty)
        #expect(!accion.habilitaAbrir)
        #expect(accion.accionOfrecida == .arrancar)
    }

    @Test("Sin evidencia suficiente la fila lo dice y no ofrece acción falsa")
    func sinConfirmarSinAccionFalsa() throws {
        let instancia = try instancia(id: "dsh", estado: "desconocido")
        let accion = ReglaAbrirInstancia.accion(instancia)
        guard case .sinConfirmar(let motivo) = accion else {
            Issue.record("Desconocido debe dar .sinConfirmar")
            return
        }
        #expect(!motivo.isEmpty)
        #expect(!accion.habilitaAbrir)
        #expect(accion.accionOfrecida == .ninguna)
    }

    @Test("Una instancia activa sin destino local lo anuncia en vez de callar")
    func activaSinDestinoConMotivo() throws {
        // Activa pero sin restos locales ni id conocido: no hay carpeta que abrir.
        let instancia = try instancia(id: "desconocida-xyz", estado: "activo")
        let accion = ReglaAbrirInstancia.accion(instancia, destino: { _ in nil })
        guard case .sinDestino(let motivo) = accion else {
            Issue.record("Activa sin destino debe dar .sinDestino")
            return
        }
        #expect(!motivo.isEmpty)
        #expect(!accion.habilitaAbrir)
        #expect(accion.accionOfrecida == .ninguna)
    }
}

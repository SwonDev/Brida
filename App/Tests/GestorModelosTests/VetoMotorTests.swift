//
//  VetoMotorTests.swift — frenos de un motor en la app: explicar, usar igualmente y deshacer
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Motores: versiones frenadas y decisión de la persona", .serialized, .estadoDePruebaPropio)
@MainActor
struct VetoMotorTests {
    private let version = "c-8db7003+t2.15"

    private func propuesta(_ cambios: [String: Any]) throws -> Data {
        try Fixture.datos(try Fixture.objeto("motor_propuesta").merging(cambios) { _, nuevo in nuevo })
    }

    private func almacen(_ registro: RegistroMotores, _ datos: Data) -> AlmacenInstalacionMotor {
        AlmacenInstalacionMotor(ejecutor: MotoresDoble.respuesta(registro: registro) { _ in datos },
                                firmador: FirmadorFalsoBrida())
    }

    private func clic(_ instalacion: AlmacenInstalacionMotor) throws -> ConfirmacionHumana {
        .trasClicExplicito(accion: AccionFirmableBrida.motorInstalar.rawValue,
                           huella: try #require(instalacion.propuesta?.confirmacion?.huella))
    }

    private func confirmado(_ registro: RegistroMotores) throws -> [String: Any] {
        let stdin = try #require(registro.snapshot().stdin.first)
        return try #require(try JSONSerialization.jsonObject(with: stdin) as? [String: Any])
    }

    @Test("Una versión frenada solo se envía si la persona eligió usarla igualmente")
    func usarIgualmente() async throws {
        let registro = RegistroMotores()
        let veto: [String: Any] = ["causa": "cve", "motivo": "aviso", "cves": ["CVE-2026-0001"]]
        let instalacion = almacen(registro, try propuesta(["veto": veto]))
        await instalacion.preparar("sd-cpp", version: version)
        #expect(instalacion.propuesta?.veto?.causa == .cve)

        await instalacion.confirmar(confirmacion: try clic(instalacion))
        #expect(registro.snapshot().stdin.isEmpty)
        #expect(instalacion.fase == .preparado)

        await instalacion.confirmar(confirmacion: try clic(instalacion), usarIgualmente: true)
        instalacion.detenerObservador()
        #expect(registro.snapshot().ordenes
            == [.motorInstalarPropuestaVersion(motor: "sd-cpp", version: version), .motorInstalarConfirmar])
        let enviado = try confirmado(registro)
        #expect(enviado["usar_igualmente"] as? Bool == true)
        #expect(enviado["veto"] as? NSDictionary == veto as NSDictionary)
    }

    @Test("Elegir un motor bloqueado en un modelo lleva a su propuesta, no a un error suelto")
    func motorBloqueadoEnUnModelo() async throws {
        let error = try Fixture.objeto("ajuste_preparado").merging([
            "estado": "error", "error": ["codigo": "motor_bloqueado", "mensaje": "Splash está bloqueado"],
        ]) { _, nuevo in nuevo }
        let datos = try Fixture.datos(error)
        let almacen = AlmacenApp(cliente: BackendCliente(
            ejecutor: MotoresDoble.respuesta(registro: RegistroMotores()) { _ in datos }))
        let flujo = FlujoAccionesModelo(almacen: almacen, modelo: try modeloPrueba())
        await flujo.preparar(.motor("splash"))
        #expect(flujo.motorPorPreparar == "splash")
        #expect(flujo.resultado == nil)
        #expect(flujo.fase == .inactivo)
    }

    @Test("El enlace de la barra abre la ficha del motor en la lista")
    func enlaceAFicha() throws {
        let url = try #require(EnlaceGeneracionBrida.url(motor: "splash"))
        guard case let .controlUI(seccion, consulta, pestana) = try EnlaceBrida.parsear(url.absoluteString).get() else {
            Issue.record("Se esperaba la sección Motores")
            return
        }
        #expect(seccion.id == "motores")
        #expect(consulta == "splash")
        #expect(pestana == ModoVistaMotores.lista.rawValue)
        #expect(EnlaceBrida.parsear("brida://seccion/galeria?motor=splash") == .failure(.parametroDesconocido("motor")))
    }

    @Test("La hoja solo promete una prueba si el backend la va a hacer", arguments: [true, false])
    func detalleDeLaHoja(seProbara: Bool) throws {
        let datos = try propuesta(["veto": ["causa": "bloqueo", "motivo": NSNull(), "cves": [String]()],
                                   "prueba": ["turno_separado": seProbara, "estado": NSNull(), "detalle": NSNull()]])
        let detalle = TextosVetoMotor.detalle(de: try JSONDecoder().decode(RespuestaInstalacionDetalle.self, from: datos))
        #expect(detalle == (seProbara ? TextosVetoMotor.detalleHoja : TextosVetoMotor.detalleHojaSinPrueba))
        #expect(TextosVetoMotor.detalleHoja != TextosVetoMotor.detalleHojaSinPrueba)
    }

    @Test("Sin veto no se declara ninguna aceptación")
    func sinVeto() async throws {
        let registro = RegistroMotores()
        let instalacion = almacen(registro, try propuesta([:]))
        await instalacion.preparar("sd-cpp")
        await instalacion.confirmar(confirmacion: try clic(instalacion), usarIgualmente: true)
        instalacion.detenerObservador()
        let enviado = try confirmado(registro)
        #expect(enviado["usar_igualmente"] == nil)
    }

    @Test("Un motor que se instala desde un commit fijado también puede confirmarse")
    func integridadPorCommit() throws {
        let sinHash: [String: Any] = ["sha256_esperado": NSNull()]
        let sinNada = try JSONDecoder().decode(RespuestaInstalacionDetalle.self, from: try propuesta(sinHash))
        #expect(!PuertaInstalacionMotor.listo(sinNada, avisos: [], autorizoRegresion: false))
        let conCommit = try JSONDecoder().decode(
            RespuestaInstalacionDetalle.self,
            from: try propuesta(sinHash.merging(["commit_esperado": String(repeating: "a", count: 40)]) { $1 }))
        #expect(PuertaInstalacionMotor.listo(conCommit, avisos: [], autorizoRegresion: false))
    }

    @Test("Deshacer envía el motor y la versión, y un fallo se enseña en esa decisión")
    func deshacer() async throws {
        let registro = RegistroMotores()
        let decision = DecisionMotor(motor: "sd-cpp", version: version)
        let bien = almacen(registro, Data(#"{"version_contrato":1,"estado":"ok","error":null}"#.utf8))
        #expect(await bien.deshacer(decision))
        #expect(registro.snapshot().ordenes == [.motorInstalarDeshacer(motor: "sd-cpp", version: version)])
        #expect(bien.errorDecision == nil)

        let mal = almacen(registro, Data(
            #"{"version_contrato":1,"estado":"error","error":{"codigo":"decision","mensaje":"sin decisión"}}"#.utf8))
        #expect(await mal.deshacer(decision) == false)
        #expect(mal.errorDecision?.decision == decision)
        #expect(mal.errorDecision?.causa.isEmpty == false)
        #expect(mal.deshaciendo == nil)
    }

    @Test("La ficha recibe los frenos, y una causa nueva se trata como desconocida")
    func frenosDelCatalogo() throws {
        var objeto = try Fixture.objeto("motores_catalogo")
        var motores = try #require(objeto["motores"] as? [[String: Any]])
        let id = try #require(motores[0]["id"] as? String)
        motores[0]["avisos_seguridad"] = ["pillow 13.0.0 · CVE-2026-137940\nRiesgo: moderado. Pillow: ImageMath\nQué hace Brida: mantiene el motor funcionando.\nQué tienes que hacer: nada."]
        motores[0]["version_segura"] = "2.0"
        motores[0]["version_propia"] = true
        motores[0]["motivo_fijacion"] = "El proyecto no publica versiones."
        motores[0]["modelos_en_version_anterior"] = ["Inkling 2 Loop"]
        motores[0]["frenos"] = [
            ["version": NSNull(), "causa": "bloqueo", "motivo": "reinicia el Mac", "cves": [],
             "decidida": false, "ofrecible": true],
            ["version": "1.0", "causa": "causa-futura", "motivo": NSNull(), "cves": [],
             "decidida": true, "ofrecible": false],
        ]
        objeto["motores"] = motores
        let respuesta = try JSONDecoder().decode(RespuestaMotores.self, from: try Fixture.datos(objeto))
        let filas = MotorDatos.filas(respuesta)
        let fila = try #require(filas.first { $0.id == id })
        let causas = fila.frenos.map(\.causa)
        #expect(causas == [.bloqueo, .desconocida])
        #expect(fila.frenos[0].version == nil && fila.frenos[0].ofrecible)
        #expect(fila.frenos[1].decidida)
        #expect(fila.avisosSeguridad.first?.contains("CVE-2026-137940") == true && fila.versionSegura == "2.0")
        #expect(filas.filter(\.versionPropia).map(\.id) == [id])
        #expect(filas.compactMap(\.motivoFijacion) == ["El proyecto no publica versiones."])
        #expect(fila.motivoFijacion != nil)
        #expect(filas.flatMap(\.modelosEnVersionAnterior) == ["Inkling 2 Loop"])
        #expect(fila.modelosEnVersionAnterior == ["Inkling 2 Loop"])
        let otras = filas.filter { $0.id != id && !$0.frenos.isEmpty }
        #expect(otras.isEmpty)
    }

    @Test("Cada causa tiene su título y su riesgo", arguments: CausaVetoMotor.allCases)
    func textos(_ causa: CausaVetoMotor) {
        let riesgos = CausaVetoMotor.allCases.filter { $0 != causa }.map { TextosVetoMotor.riesgo($0) }
        #expect(!riesgos.contains(TextosVetoMotor.riesgo(causa)))
        let titulo = TextosVetoMotor.titulo(causa, version: "9.9")
        #expect(titulo.contains("9.9") == ![.bloqueo, .ilegible].contains(causa))
    }
}

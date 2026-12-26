//
//  QuitarContestandoBarraTests.swift — quitar de la memoria un modelo que alguien usa avisa antes de cortarlo
//

import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import BarraBrida

@Suite("Quitar un modelo que alguien usa", .estadoDePruebaPropio)
@MainActor
struct QuitarContestandoBarraTests {
    private static let id = "inkling-2-mini"
    nonisolated private static let codex = CorteModelo(programa: "codex", contesta: true, mensaje: "Codex está recibiendo una respuesta.")
    nonisolated private static let omp = CorteModelo(programa: "omp", contesta: false, mensaje: "OMP lo tiene abierto, sin pedir nada ahora.")

    /// El servicio: dice a quién se cortaría y, al quitarlo, se niega si lo usa alguien que no estaba en el permiso.
    private actor Servicio: EjecutorBarraProtocolo {
        private var usos: [[CorteModelo]]
        private(set) var preguntas = 0
        private(set) var permisos: [PermisoQuitarBarra] = []
        private(set) var quitado = false

        /// Un uso por cada vez que se mira; el último se queda.
        init(_ usos: [CorteModelo]...) { self.usos = usos }

        private func mirar() -> [CorteModelo] { usos.count > 1 ? usos.removeFirst() : usos[0] }

        func prepararQuitar(_ id: String) async throws -> PreparacionQuitarBarra {
            preguntas += 1
            let uso = mirar()
            return PreparacionQuitarBarra(permiso: PermisoQuitarBarra(huella: "h\(preguntas)", interrumpir: uso),
                                          consecuencia: uso.isEmpty ? nil : "Lo que esté a medias se corta.")
        }
        func ejecutar(_ accion: AccionBarra) async throws -> ResultadoBarra {
            guard case let .quitarModelo(_, permiso) = accion else { throw CancellationError() }
            permisos.append(permiso)
            guard mirar().allSatisfy({ permiso.interrumpir.contains($0) }) else {
                return ResultadoBarra(codigo: 1, salida: #"{"error": {"codigo": "en-uso", "mensaje": "no se ha parado"}}"#, error: "")
            }
            quitado = true
            return ResultadoBarra(codigo: 0, salida: #"{"estado": "completado", "error": null}"#, error: "")
        }
        func prepararReinicioServidor(instancia: String) async throws -> ResultadoPreparacionReinicioBarra { throw CancellationError() }
        func confirmarReinicioServidor(instancia: String, huella: String, forzar: Bool) async throws -> ResultadoBarra { throw CancellationError() }
        func loQueSeApaga(alCargar id: String) async -> [LoQueSeApagaBarra] { [] }
    }

    private struct RedMuda: RedBarra {
        func escucha(_ puerto: Int) -> Bool { false }
        func salud(_ puerto: Int) async -> SaludBarra? { nil }
        func slots(_ puerto: Int) async -> SlotsBarra? { nil }
        func modelosImagen(_ puerto: Int) async -> Bool { false }
    }

    private func esperar(_ condicion: () async -> Bool) async {
        for _ in 0..<200 { if await condicion() { return }; try? await Task.sleep(for: .milliseconds(10)) }
    }

    private func barra(_ servicio: Servicio, _ prueba: RutasDePrueba) -> BarraVM {
        BarraVM(lector: LectorBarra(rutas: prueba.rutas, procesos: ProcesosFake(), red: RedMuda()), ejecutor: servicio,
                sistema: SistemaBarraFalso(), preferencias: PreferenciasEnMemoriaBarra(), wiredDirecto: { nil })
    }

    @Test("Dice a quién se corta o quién lo tiene abierto, y solo lo quita al aceptar", arguments: [codex, omp])
    func pregunta(uso: CorteModelo) async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let servicio = Servicio([uso])
        let vm = barra(servicio, prueba)
        vm.solicitar(.descargarModelo(Self.id))
        vm.solicitar(.descargarModelo(Self.id))
        await esperar { vm.confirmacion != nil }
        let confirmacion = try #require(vm.confirmacion)
        #expect(confirmacion.texto == "\(uso.mensaje)\nLo que esté a medias se corta.")
        #expect(await servicio.permisos.isEmpty, "todavía no se ha cortado nada")
        #expect(vm.accionEnCurso == nil, "se puede cancelar y hacer otra cosa")
        vm.confirmar(confirmacion)
        await esperar { await servicio.quitado }
        #expect(await servicio.permisos == [PermisoQuitarBarra(huella: "h1", interrumpir: [uso])])
        await esperar { vm.mensaje != nil }
        #expect(vm.mensaje?.texto == TextosZona02e.t("barra.modelo.quitado", NombreModelo.presentable(Self.id)))
    }

    @Test("Si nadie lo usa, se quita sin preguntar y una sola vez")
    func sinPregunta() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let servicio = Servicio([])
        let vm = barra(servicio, prueba)
        vm.solicitar(.descargarModelo(Self.id))
        vm.solicitar(.descargarModelo(Self.id))
        await esperar { await servicio.quitado }
        #expect(vm.confirmacion == nil)
        #expect(await servicio.permisos.count == 1)
    }

    @Test("Si empieza a contestar entre la pregunta y el clic, no lo corta y vuelve a preguntar con lo de ahora")
    func carrera() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        for antes in [[], [Self.omp]] {
            let servicio = Servicio(antes, [Self.codex])
            let vm = barra(servicio, prueba)
            vm.solicitar(.descargarModelo(Self.id))
            if !antes.isEmpty {
                await esperar { vm.confirmacion != nil }
                vm.confirmar(try #require(vm.confirmacion))
            }
            await esperar { vm.confirmacion?.texto.contains(Self.codex.mensaje) == true }
            let nueva = try #require(vm.confirmacion)
            #expect(nueva.texto.contains(Self.codex.mensaje))
            #expect(await !servicio.quitado)
            vm.confirmar(nueva)
            await esperar { await servicio.quitado }
            #expect(await servicio.permisos.last?.interrumpir == [Self.codex])
        }
    }

    @Test("Si el servicio se niega y no hay nada nuevo que preguntar, dice por qué en vez de insistir", arguments: [[], [omp]])
    func sinInsistir(uso: [CorteModelo]) async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        // Al ir a quitarlo contesta a Codex; cada vez que se pregunta, ya ha acabado.
        let servicio = Servicio(uso, [Self.codex], uso, [Self.codex], uso, [Self.codex], uso)
        let vm = barra(servicio, prueba)
        vm.solicitar(.descargarModelo(Self.id))
        if !uso.isEmpty {
            await esperar { vm.confirmacion != nil }
            vm.confirmar(try #require(vm.confirmacion))
        }
        await esperar { vm.mensaje != nil }
        #expect(vm.mensaje?.texto == "no se ha parado")
        #expect(vm.accionEnCurso == nil && vm.confirmacion == nil)
        #expect(await servicio.permisos.count == 1)
        #expect(await !servicio.quitado)
    }

    @Test("La orden lleva el permiso y lee lo que dice el servicio de verdad")
    func orden() async throws {
        let accion = AccionBarra.quitarModelo(Self.id, PermisoQuitarBarra(huella: "h1", interrumpir: [Self.codex]))
        let entrada = try #require(accion.entrada)
        let datos = try #require(JSONSerialization.jsonObject(with: entrada) as? [String: [String: Any]])
        let confirmacion = try #require(datos["confirmacion"])
        #expect(confirmacion["confirmado"] as? Bool == true && confirmacion["huella"] as? String == "h1")
        let corte = try #require((confirmacion["interrumpir"] as? [[String: Any]])?.first)
        #expect(corte["programa"] as? String == "codex" && corte["contesta"] as? Bool == true)
        #expect(AccionBarra.descargarModelo(Self.id).entrada == nil)

        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("quitar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let binario = carpeta.appendingPathComponent("modelos-control")
        func responder(_ error: String) throws {
            try #"""
            #!/bin/sh
            [ "$1 $2 $4" = "modelo liberar --json" ] || exit 9
            cat <<'FIN'
            {"version_contrato": 1, "accion": "liberar", "estado": "preparado", "cambios": [], "efectos": [], "propagacion_remota": false,
             "requiere_confirmacion": true, "contexto": null, "liberables": [], "consecuencia": "Se corta.",
             "confirmacion": {"requerida": true, "huella": "abc", "confirmado": false,
                              "interrumpir": [{"programa": null, "contesta": true, "mensaje": "Un programa está recibiendo una respuesta."}]},
             "error": \#(error)}
            FIN
            """#.write(to: binario, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binario.path)
        }
        let ejecutor = EjecutorBarra(binario: binario)
        try responder("null")
        let preparada = try await ejecutor.prepararQuitar(Self.id)
        #expect(preparada.permiso.huella == "abc" && preparada.permiso.interrumpir.first?.contesta == true)
        #expect(preparada.pregunta == "Un programa está recibiendo una respuesta.\nSe corta.")
        try responder(#"{"codigo": "no-cargado", "mensaje": "no está cargado"}"#)
        await #expect(throws: ErrorServidorMotorBarra.fallo("no está cargado")) { try await ejecutor.prepararQuitar(Self.id) }
    }

    @Test("Dos peticiones a la vez también son estar contestando, y las que esperan a otro modelo no")
    func cuentaDePeticiones() throws {
        func salud(_ json: String) throws -> SaludBarra {
            RedLocalBarra.salud(try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]))
        }
        #expect(try salud(#"{"modelo": "a", "en_vuelo": 2}"#).contesta("a"))
        #expect(try !salud(#"{"modelo": "a", "en_vuelo": 0}"#).contesta("a"))
        let conReparto = try salud(#"{"modelo": "a", "en_vuelo": 2, "respuestas": {"b": 1}}"#)
        #expect(conReparto.contesta("b") && !conReparto.contesta("a"))
    }
}

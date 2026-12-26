//
//  ReinicioBarraTests.swift — la acción «Reiniciar» de los servidores (reinicio seguro)
//
//  Preparación de solo lectura, confirmación con huella y el caso con peticiones
//  en vuelo, que exige un segundo clic (estado de la operación). No se lanza ningún
//  proceso real: el ejecutor se dobla con scripts y con un doble de protocolo.
//

import Foundation
import GestorModelosCore
import Testing
@testable import BarraBrida

@Suite("Reinicio de servidores: preparar, confirmar y peticiones en vuelo", .estadoDePruebaPropio)
struct ReinicioBarraTests {
    // MARK: Ejecutor, con binarios falsos

    @Test("La preparación devuelve la huella, las peticiones en vuelo y el nombre")
    func prepararDevuelveHuellaYPeticiones() async throws {
        let binario = try script(#"printf '{"estado":"ok","preparacion":{"huella":"huella-1","en_vuelo":2,"activa":true,"nombre":"OMP"}}'"#)
        defer { try? FileManager.default.removeItem(at: binario) }
        let ejecutor = EjecutorBarra(binario: binario, entorno: EntornoReinicio.limpio)
        let preparacion = try await ejecutor.prepararReinicioServidor(instancia: "omp")
        #expect(preparacion.huella == "huella-1")
        #expect(preparacion.peticionesEnVuelo == 2)
        #expect(preparacion.activo == true)
        #expect(preparacion.nombre == "OMP")
    }

    @Test("Una instancia inválida no se prepara ni se confirma")
    func instanciaInvalidaFalla() async throws {
        let binario = try script("exit 0")
        defer { try? FileManager.default.removeItem(at: binario) }
        let ejecutor = EjecutorBarra(binario: binario, entorno: EntornoReinicio.limpio)
        await #expect(throws: ErrorServidorMotorBarra.instanciaInvalida) {
            _ = try await ejecutor.prepararReinicioServidor(instancia: "con espacio")
        }
        await #expect(throws: ErrorServidorMotorBarra.instanciaInvalida) {
            _ = try await ejecutor.confirmarReinicioServidor(instancia: "", huella: "huella-1", forzar: false)
        }
    }

    @Test("La confirmación envía al contrato la huella y el forzar")
    func confirmarEnviaHuellaYForzar() async throws {
        // `cat` devuelve la entrada estándar: así se lee el JSON que el ejecutor envía.
        let binario = try script("cat")
        defer { try? FileManager.default.removeItem(at: binario) }
        let ejecutor = EjecutorBarra(binario: binario, entorno: EntornoReinicio.limpio)
        let resultado = try await ejecutor.confirmarReinicioServidor(instancia: "omp", huella: "huella-1",
                                                                    forzar: true)
        let datos = try #require(resultado.salida.data(using: .utf8))
        let json = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(json["accion"] as? String == "reiniciar")
        #expect(json["instancia"] as? String == "omp")
        #expect(json["huella"] as? String == "huella-1")
        #expect(json["forzar"] as? Bool == true)
    }

    @Test("Un fallo de preparación se anuncia con su motivo")
    func falloDePreparacionAnunciaMotivo() async throws {
        let binario = try script(#"printf '{"estado":"error","error":{"mensaje":"El servidor no responde"}}'; exit 1"#)
        defer { try? FileManager.default.removeItem(at: binario) }
        let ejecutor = EjecutorBarra(binario: binario, entorno: EntornoReinicio.limpio)
        await #expect(throws: ErrorServidorMotorBarra.fallo("El servidor no responde")) {
            _ = try await ejecutor.prepararReinicioServidor(instancia: "omp")
        }
    }

    // MARK: VM, con el ejecutor doblado

    @MainActor
    @Test("Con peticiones en vuelo el reinicio pide confirmación antes de cortar nada")
    func conPeticionesEnVueloPideConfirmacion() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let ejecutor = EjecutorReinicioFalso()
        await ejecutor.configurar(peticiones: 2, fallarPreparacion: false)
        let vm = nuevaVM(ejecutor: ejecutor, prueba: prueba)
        vm.solicitarReinicio(servidorDeHarness())
        await esperarCondicion { vm.confirmacionReinicio != nil }
        let confirmacion = try #require(vm.confirmacionReinicio)
        #expect(confirmacion.peticiones == 2)
        #expect(confirmacion.huella == "huella-1")
        #expect(confirmacion.instancia == "omp")
        // Nada confirmado todavía: la confirmación solo actúa con el segundo clic.
        #expect(await ejecutor.ultimaConfirmacion() == nil)
        vm.confirmarReinicio()
        await esperarCondicion { await ejecutor.ultimaConfirmacion() != nil }
        let hecha = try #require(await ejecutor.ultimaConfirmacion())
        #expect(hecha.forzar == true)
        #expect(hecha.huella == "huella-1")
        #expect(vm.confirmacionReinicio == nil)
    }

    @MainActor
    @Test("Sin peticiones en vuelo el reinicio se ejecuta sin confirmación")
    func sinPeticionesSeEjecutaDirecto() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let ejecutor = EjecutorReinicioFalso()
        await ejecutor.configurar(peticiones: 0, fallarPreparacion: false)
        let vm = nuevaVM(ejecutor: ejecutor, prueba: prueba)
        vm.solicitarReinicio(servidorDeHarness())
        await esperarCondicion { await ejecutor.ultimaConfirmacion() != nil }
        let hecha = try #require(await ejecutor.ultimaConfirmacion())
        #expect(hecha.forzar == false)
        #expect(vm.confirmacionReinicio == nil)
    }

    @MainActor
    @Test("Dos clics seguidos en Reiniciar reinician una sola vez, y al acabar la barra queda libre",
          arguments: [0, 2])
    func dosClicsUnReinicio(peticiones: Int) async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let ejecutor = EjecutorReinicioFalso()
        await ejecutor.configurar(peticiones: peticiones, fallarPreparacion: false)
        let vm = nuevaVM(ejecutor: ejecutor, prueba: prueba)
        vm.solicitarReinicio(servidorDeHarness())
        #expect(vm.accionEnCurso != nil)
        vm.solicitarReinicio(servidorDeHarness())
        await esperarCondicion { vm.accionEnCurso == nil }
        if peticiones > 0 {
            #expect(vm.confirmacionReinicio != nil)
            vm.confirmarReinicio()
            #expect(vm.accionEnCurso != nil)
            vm.confirmarReinicio()
            await esperarCondicion { vm.accionEnCurso == nil }
        }
        #expect(await ejecutor.preparaciones == 1)
        #expect(await ejecutor.numeroDeConfirmaciones == 1)
    }

    @MainActor
    @Test("Si la preparación falla se anuncia el motivo y no se confirma nada")
    func preparacionFallidaNoReinicia() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let ejecutor = EjecutorReinicioFalso()
        await ejecutor.configurar(peticiones: 0, fallarPreparacion: true)
        let vm = nuevaVM(ejecutor: ejecutor, prueba: prueba)
        vm.solicitarReinicio(servidorDeHarness())
        await esperarCondicion { vm.mensaje != nil }
        #expect(vm.mensaje?.tono == .error)
        #expect(vm.mensaje?.texto == "El servidor no responde")
        #expect(vm.confirmacionReinicio == nil)
        #expect(vm.accionEnCurso == nil)
        #expect(await ejecutor.ultimaConfirmacion() == nil)
    }

    // MARK: Cargar apagando otro

    @Test("El servicio dice qué se apagaría al cargar un modelo")
    func loQueSeApagaSeLeeDelServicio() async throws {
        let binario = try script(#"printf '{"estado":"preparado","apagar":[{"id":"qwen4-35b-a3b","nombre":"Qwen4 35B"}]}'"#)
        defer { try? FileManager.default.removeItem(at: binario) }
        let apaga = await EjecutorBarra(binario: binario, entorno: EntornoReinicio.limpio).loQueSeApaga(alCargar: "modelo-grande")
        #expect(apaga == [LoQueSeApagaBarra(id: "qwen4-35b-a3b")])
    }

    @MainActor
    @Test("Cargar uno que no cabe dice qué se apaga y no carga nada hasta que se acepta")
    func cargarPideConfirmacionSiApagaOtro() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let ejecutor = EjecutorReinicioFalso()
        let vm = nuevaVM(ejecutor: ejecutor, prueba: prueba)
        vm.solicitar(.cargarModelo("modelo-grande"))
        await esperarCondicion { vm.confirmacion != nil }
        let confirmacion = try #require(vm.confirmacion)
        let nombre = LoQueSeApagaBarra(id: "qwen4-35b-a3b").nombre
        #expect(confirmacion.boton == HacerSitio.cargar(apagando: [nombre]))
        #expect(confirmacion.boton.contains(nombre) && confirmacion.texto.contains(nombre))
        #expect(await ejecutor.cargas().isEmpty)
        vm.confirmar(confirmacion)
        await esperarCondicion { await !ejecutor.cargas().isEmpty }
        #expect(await ejecutor.cargas() == [["cargar", "modelo-grande", "--apagando", "qwen4-35b-a3b"]])
    }

    @MainActor
    @Test("Si cabe, se carga sin preguntar")
    func cargarSinApagarNadaNoPregunta() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let ejecutor = EjecutorReinicioFalso()
        let vm = nuevaVM(ejecutor: ejecutor, prueba: prueba)
        vm.solicitar(.cargarModelo("modelo-pequeno"))
        await esperarCondicion { await !ejecutor.cargas().isEmpty }
        #expect(vm.confirmacion == nil)
        #expect(await ejecutor.cargas() == [["cargar", "modelo-pequeno"]])
    }

    // MARK: Ayudantes

    private func script(_ contenido: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-barra-reinicio-\(UUID().uuidString).sh")
        try "#!/bin/sh\n\(contenido)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    @MainActor
    private func nuevaVM(ejecutor: any EjecutorBarraProtocolo, prueba: RutasDePrueba) -> BarraVM {
        BarraVM(lector: LectorBarra(rutas: prueba.rutas, procesos: ProcesosFake(), red: RedFake()),
                ejecutor: ejecutor, sistema: SistemaBarraFalso(),
                preferencias: PreferenciasEnMemoriaBarra(), wiredDirecto: { nil })
    }

    /// Espera a que la condición se cumpla (las tareas del VM son asíncronas); registra
    /// un fallo si no llega en 5 s. La condición se evalúa en el actor principal, igual
    /// que el VM que la produce.
    @MainActor
    private func esperarCondicion(_ condicion: @MainActor () async -> Bool) async {
        let limite = ContinuousClock.now + .seconds(120)
        while !(await condicion()) {
            guard ContinuousClock.now < limite else {
                Issue.record("La condición no se cumplió en 120 s")
                return
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}

private enum EntornoReinicio {
    static let limpio: [String: String] = [
        "PATH": "/usr/bin:/bin",
        "HOME": FileManager.default.temporaryDirectory.path,
        "LANG": "en_US.UTF-8",
        "LC_ALL": "en_US.UTF-8",
        "TMPDIR": FileManager.default.temporaryDirectory.path,
    ]
}

/// Doble del ejecutor que registra las llamadas de reinicio sin lanzar procesos.
private actor EjecutorReinicioFalso: EjecutorBarraProtocolo {
    private var peticionesEnVuelo = 0
    private var fallarPreparacion = false
    private var hechas: [AccionBarra] = []
    private var confirmaciones: [(instancia: String, huella: String, forzar: Bool)] = []
    private(set) var preparaciones = 0
    var numeroDeConfirmaciones: Int { confirmaciones.count }

    func configurar(peticiones: Int, fallarPreparacion: Bool) {
        self.peticionesEnVuelo = peticiones
        self.fallarPreparacion = fallarPreparacion
    }

    func ejecutar(_ accion: AccionBarra) async throws -> ResultadoBarra {
        hechas.append(accion)
        return ResultadoBarra(codigo: 0, salida: "{}", error: "")
    }

    func prepararReinicioServidor(instancia: String) async throws -> ResultadoPreparacionReinicioBarra {
        preparaciones += 1
        try? await Task.sleep(for: .milliseconds(60))
        if fallarPreparacion { throw ErrorServidorMotorBarra.fallo("El servidor no responde") }
        return ResultadoPreparacionReinicioBarra(huella: "huella-1", peticionesEnVuelo: peticionesEnVuelo,
                                                activo: true, nombre: "OMP")
    }

    func confirmarReinicioServidor(instancia: String, huella: String, forzar: Bool) async throws -> ResultadoBarra {
        confirmaciones.append((instancia, huella, forzar))
        return ResultadoBarra(codigo: 0, salida: #"{"estado":"ok"}"#, error: "")
    }

    func prepararQuitar(_ id: String) async throws -> PreparacionQuitarBarra { PreparacionQuitarBarra(permiso: PermisoQuitarBarra(huella: "h")) }
    func loQueSeApaga(alCargar id: String) async -> [LoQueSeApagaBarra] {
        id == "modelo-grande" ? [LoQueSeApagaBarra(id: "qwen4-35b-a3b")] : []
    }

    /// Lo que se ha mandado cargar; al refrescar, la barra ordena además otras cosas.
    func cargas() -> [[String]] { hechas.compactMap(\.argumentos).filter { $0.first == "cargar" } }

    func ultimaConfirmacion() -> (instancia: String, huella: String, forzar: Bool)? {
        confirmaciones.last
    }
}

/// Un servidor de harness (instancia «omp»), no propio: el que se reinicia.
private func servidorDeHarness() -> ServidorBarra {
    ServidorBarra(id: "instancia:omp", clave: "omp", nombre: "OMP", motor: nil, puerto: 8812,
                  backendPuerto: 8813, activo: true, modelo: nil, enVuelo: false, huellaGib: nil,
                  propio: false)
}
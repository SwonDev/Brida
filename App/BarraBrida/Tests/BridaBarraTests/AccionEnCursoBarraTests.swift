import Foundation
import GestorModelosCore
import Testing
@testable import BarraBrida

@Suite("Acción en curso en la barra", .estadoDePruebaPropio)
struct AccionEnCursoBarraTests {
    @MainActor
    @Test("Mientras una acción está en marcha, el motivo lo dice y otra acción no se lanza")
    func motivoYGuardiaDeAccionEnCurso() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let ejecutor = EjecutorLentoFalso()
        let vm = BarraVM(lector: LectorBarra(rutas: prueba.rutas, procesos: ProcesosFake(), red: RedFake()),
                         ejecutor: ejecutor, sistema: SistemaBarraFalso(),
                         preferencias: PreferenciasEnMemoriaBarra(), wiredDirecto: { nil })
        vm.solicitar(.reparar)
        let motivo = try #require(vm.motivoAccionEnCurso)
        #expect(motivo.contains(vm.accionEnCurso ?? "?"))
        vm.solicitar(.sincronizar)
        #expect(vm.mensaje?.tono == .informacion)
        for _ in 0..<500 where vm.accionEnCurso != nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let hechas = await ejecutor.acciones()
        #expect(hechas.filter { $0 == .reparar }.count == 1, "hechas: \(hechas)")
        #expect(!hechas.contains(.sincronizar), "hechas: \(hechas)")
        #expect(vm.motivoAccionEnCurso == nil)
    }

    @MainActor
    @Test("Con una acción en marcha no se pregunta por otra que luego se rechazaría",
          arguments: [AccionBarra.liberarTodo, .cancelarDescarga("abc"), .desvincularCuenta("hf")])
    func noPreguntaDeMas(accion: AccionBarra) async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let vm = BarraVM(lector: LectorBarra(rutas: prueba.rutas, procesos: ProcesosFake(), red: RedFake()),
                         ejecutor: EjecutorLentoFalso(), sistema: SistemaBarraFalso(),
                         preferencias: PreferenciasEnMemoriaBarra(), wiredDirecto: { nil })
        vm.solicitar(.reparar)
        vm.solicitar(accion)
        #expect(vm.confirmacion == nil)
        #expect(vm.mensaje?.texto == vm.motivoAccionEnCurso)
    }

    @MainActor
    @Test("Un servidor sin modelo dice por qué no se puede cargar ni descargar")
    func motivoDeServidorSinModelo() throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let vm = BarraVM(lector: LectorBarra(rutas: prueba.rutas, procesos: ProcesosFake(), red: RedFake()),
                         ejecutor: EjecutorLentoFalso(), sistema: SistemaBarraFalso(),
                         preferencias: PreferenciasEnMemoriaBarra(), wiredDirecto: { nil })
        func servidor(modelo: String?) -> ServidorBarra {
            ServidorBarra(id: "a", clave: "a", nombre: "Principal", motor: nil, puerto: 1, backendPuerto: nil,
                          activo: true, modelo: modelo, enVuelo: false, huellaGib: nil, propio: true)
        }
        #expect(vm.motivoParaNoTocarModelo(de: servidor(modelo: nil)) == "Principal no tiene ningún modelo asignado")
        #expect(vm.motivoParaNoTocarModelo(de: servidor(modelo: "m")) == nil)
        vm.solicitar(.reparar)
        #expect(vm.motivoParaNoTocarModelo(de: servidor(modelo: "m")) == vm.motivoAccionEnCurso)
    }
}

private actor EjecutorLentoFalso: EjecutorBarraProtocolo {
    private var registradas: [AccionBarra] = []

    func ejecutar(_ accion: AccionBarra) async throws -> ResultadoBarra {
        registradas.append(accion)
        try? await Task.sleep(for: .milliseconds(120))
        return ResultadoBarra(codigo: 0, salida: "{}", error: "")
    }

    func prepararReinicioServidor(instancia: String) async throws -> ResultadoPreparacionReinicioBarra {
        ResultadoPreparacionReinicioBarra(huella: "h", peticionesEnVuelo: 0, activo: true, nombre: instancia)
    }

    func confirmarReinicioServidor(instancia: String, huella: String, forzar: Bool) async throws -> ResultadoBarra {
        ResultadoBarra(codigo: 0, salida: "{}", error: "")
    }

    func prepararQuitar(_ id: String) async throws -> PreparacionQuitarBarra { PreparacionQuitarBarra(permiso: PermisoQuitarBarra(huella: "h")) }
    func loQueSeApaga(alCargar id: String) async -> [LoQueSeApagaBarra] { [] }

    func acciones() -> [AccionBarra] { registradas }
}

import Foundation
import GestorModelosCore
import Testing
@testable import BarraBrida

@Suite("Desvincular cuenta en la barra", .estadoDePruebaPropio)
struct DesvincularCuentaBarraTests {
    @MainActor
    @Test("Pide confirmación antes de borrar la cuenta y solo la ejecuta al confirmar")
    func desvincularPideConfirmacion() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let ejecutor = EjecutorCuentasFalso()
        let vm = BarraVM(lector: LectorBarra(rutas: prueba.rutas, procesos: ProcesosFake(), red: RedFake()),
                         ejecutor: ejecutor, sistema: SistemaBarraFalso(),
                         preferencias: PreferenciasEnMemoriaBarra(), wiredDirecto: { nil })
        vm.solicitar(.desvincularCuenta("civitai"))
        let confirmacion = try #require(vm.confirmacion)
        #expect(confirmacion.accion == .desvincularCuenta("civitai"))
        #expect(!confirmacion.texto.isEmpty)
        #expect(confirmacion.boton == TextosZona02e.t("barra.cuenta.desvincular"))
        #expect(await ejecutor.acciones().isEmpty)

        vm.confirmar(confirmacion)
        vm.confirmar(confirmacion)
        for _ in 0..<500 {
            if await !ejecutor.acciones().isEmpty, vm.accionEnCurso == nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let hechas = await ejecutor.acciones()
        #expect(hechas.filter { $0 == .desvincularCuenta("civitai") }.count == 1, "hechas: \(hechas)")
        #expect(vm.confirmacion == nil)
    }

    @Test("El servicio no vuelve a preguntar: la orden es la que no abre diálogo")
    func ordenSinDialogo() {
        #expect(AccionBarra.desvincularCuenta("hf").argumentos == ["cuenta", "desvincular", "hf", "--json"])
    }

    @Test("La pregunta nombra la cuenta y dice qué deja de funcionar")
    func preguntaConNombre() throws {
        let accion = AccionBarra.desvincularCuenta("hf")
        #expect(accion.titulo == "Desvincular Hugging Face")
        let texto = try #require(accion.confirmacion)
        #expect(texto.contains("Hugging Face"))
        #expect(texto.contains("descargas"))
    }

    @Test("El resultado se cuenta con palabras, también si falla o la clave sigue en el archivo", arguments: [
        (Int32(0), #"{"vinculada":false,"error":null}"#, "barra.cuenta.desvinculada", true),
        (0, #"{"vinculada":false,"error":null,"origen":"archivo","respaldo_activo":true}"#,
         "barra.cuenta.desvinculada-queda-archivo", true),
        (1, #"{"vinculada":false,"error":{"codigo":"rechazada","mensaje":"x"}}"#, "barra.cuenta.desvincular-fallo", false),
        (0, "", "barra.cuenta.desvincular-fallo", false),
    ])
    func resultadoLegible(codigo: Int32, salida: String, clave: String, correcto: Bool) throws {
        let resultado = ResultadoBarra(codigo: codigo, salida: salida, error: "")
        let mensaje = try #require(AccionBarra.desvincularCuenta("civitai").mensaje(de: resultado))
        #expect(mensaje.texto == TextosZona02e.t(clave, "Civitai"))
        #expect(mensaje.correcto == correcto)
    }
}

private actor EjecutorCuentasFalso: EjecutorBarraProtocolo {
    private var registradas: [AccionBarra] = []

    func ejecutar(_ accion: AccionBarra) async throws -> ResultadoBarra {
        registradas.append(accion)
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

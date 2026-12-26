import Foundation
import Testing
@testable import BarraBrida

@Suite("Acciones cerradas", .estadoDePruebaPropio)
struct AccionBarraTests {
    @Test func formasExactasDelMenu() {
        #expect(AccionBarra.descargarModelo("inkling-2-mini").argumentos == ["modelo", "liberar", "inkling-2-mini", "--json"], "solo pregunta")
        #expect(AccionBarra.quitarModelo("inkling-2-mini", PermisoQuitarBarra(huella: "h")).argumentos
                == ["descargar", "inkling-2-mini", "--json-stdin"])
        #expect(AccionBarra.cargarModelo("inkling-2-mini").argumentos == ["cargar", "inkling-2-mini"])
        #expect(AccionBarra.cerrarProceso(123).argumentos == ["cerrar", "123"])
        #expect(AccionBarra.liberarTodo.argumentos == ["liberar", "--todos"])
        #expect(AccionBarra.cancelarDescarga("abc123").argumentos == ["cancelar-descarga", "abc123"])
        #expect(AccionBarra.probarPendientes.argumentos == ["probar-pendientes"])
        #expect(AccionBarra.pausarDescarga("abc123").argumentos == ["trabajo", "pausar", "abc123", "--json"])
        #expect(AccionBarra.reanudarDescarga("abc123").argumentos == ["trabajo", "reanudar", "abc123", "--json"])
        #expect(AccionBarra.imagenCargar("flujo").argumentos == ["imagen", "cargar", "flujo"])
        #expect(AccionBarra.activar("org/modelo").argumentos == ["activar", "org/modelo"])
        #expect(AccionBarra.ignorar("org/modelo").argumentos == ["ignorar", "org/modelo"])
        #expect(AccionBarra.descargarYAlta("org/modelo").argumentos == ["descargar-modelo", "org/modelo"])
        #expect(AccionBarra.descargarDesdeEnlace.argumentos == ["descargar-modelo"])
        #expect(AccionBarra.refrescarRecomendaciones.argumentos == ["recomendaciones", "--refrescar"])
        #expect(AccionBarra.vincularCuenta("hf").argumentos == ["cuenta", "vincular", "hf"])
        #expect(AccionBarra.desvincularCuenta("civitai").argumentos == ["cuenta", "desvincular", "civitai", "--json"])
        #expect(AccionBarra.actualizarMotores.argumentos == ["actualizar-motores"])
        #expect(AccionBarra.sincronizar.argumentos == ["sincronizar"])
        #expect(AccionBarra.reparar.argumentos == ["reparar"])
        #expect(AccionBarra.contexto(ident: "m", tokens: 262144).argumentos == ["contexto", "m", "262144"])
        #expect(AccionBarra.motor(ident: "m", motor: "mtplx").argumentos == ["motor", "m", "mtplx"])
        #expect(AccionBarra.razonamiento(ident: "m", nivel: "high").argumentos == ["razonamiento", "m", "high"])
        #expect(AccionBarra.imponer(ident: "m", forzar: true).argumentos == ["imponer", "m", "on"])
        #expect(AccionBarra.imponer(ident: "m", forzar: false).argumentos == ["imponer", "m", "off"])
        #expect(AccionBarra.avisosReintentar("h3video").argumentos == ["avisos", "reintentar", "h3video"])
        #expect(AccionBarra.avisosDescartar("comparativa:inkling-2-mini").argumentos
            == ["avisos", "descartar", "comparativa:inkling-2-mini"])
        #expect(AccionBarra.avisosRecargar("inkling-2-mini").argumentos
            == ["avisos", "recargar", "inkling-2-mini"])
        #expect(AccionBarra.retencionMantener(id: "inkling-2-mini", mantener: true).argumentos
            == ["retencion", "inkling-2-mini", "mantener", "on"])
        #expect(AccionBarra.retencionMantener(id: "inkling-2-mini", mantener: false).argumentos
            == ["retencion", "inkling-2-mini", "mantener", "off"])
        // Fijar o soltar un modelo no es destructivo: no pide confirmación.
        #expect(!AccionBarra.retencionMantener(id: "inkling-2-mini", mantener: true).requiereConfirmacion)
    }

    @Test func identificadoresInvalidosNoConstruyenOrden() {
        let invalidos = ["", " ", "con espacio", "a;b", "$(x)", "a|b", "a\nb", "á"]
        for valor in invalidos {
            #expect(AccionBarra.descargarModelo(valor).argumentos == nil)
            #expect(AccionBarra.contexto(ident: valor, tokens: 1024).argumentos == nil)
            #expect(AccionBarra.activar(valor).argumentos == nil)
            #expect(AccionBarra.retencionMantener(id: valor, mantener: true).argumentos == nil)
        }
        #expect(AccionBarra.cerrarProceso(0).argumentos == nil)
        #expect(AccionBarra.contexto(ident: "m", tokens: 0).argumentos == nil)
        #expect(AccionBarra.vincularCuenta("otra").argumentos == nil)
        #expect(AccionBarra.avisosReintentar("con espacio").argumentos == nil)
        #expect(AccionBarra.avisosDescartar("a;b").argumentos == nil)
        #expect(AccionBarra.avisosRecargar("Mayúsculas").argumentos == nil)
        #expect(AccionBarra.avisosRecargar("_privado").argumentos == nil)
    }

    @Test func soloLasDestructivasPidenConfirmacion() {
        let confirmables = [
            AccionBarra.liberarTodo,
            AccionBarra.cancelarDescarga("abc123"),
            AccionBarra.desvincularCuenta("civitai"),
        ]
        for accion in confirmables {
            #expect(accion.requiereConfirmacion)
            #expect(accion.confirmacion != nil)
        }
        let directas: [AccionBarra] = [
            .descargarModelo("m"), .cargarModelo("m"), .cerrarProceso(1),
            .probarPendientes, .pausarDescarga("id"), .reanudarDescarga("id"),
            .imagenCargar("i"), .imagenDescargar("i"), .activar("org/m"), .ignorar("org/m"),
            .descargarYAlta("org/m"), .descargarDesdeEnlace, .refrescarRecomendaciones,
            .vincularCuenta("hf"), .actualizarMotores,
            .sincronizar, .reparar, .contexto(ident: "m", tokens: 1024),
            .motor(ident: "m", motor: "omlx"), .razonamiento(ident: "m", nivel: "high"),
            .imponer(ident: "m", forzar: true), .avisosReintentar("caso"),
            .avisosDescartar("caso"), .avisosRecargar("chat"),
        ]
        for accion in directas {
            #expect(!accion.requiereConfirmacion)
            #expect(accion.confirmacion == nil)
            #expect(accion.argumentos != nil)
        }
    }

    @Test func ningunArgumentoEsUnaCadenaDeShell() {
        let acciones: [AccionBarra] = [
            .descargarModelo("m"), .cargarModelo("m"), .cerrarProceso(1), .liberarTodo,
            .cancelarDescarga("id"), .probarPendientes, .pausarDescarga("id"), .reanudarDescarga("id"),
            .imagenCargar("i"), .imagenDescargar("i"), .activar("org/m"), .ignorar("org/m"),
            .descargarYAlta("org/m"), .descargarDesdeEnlace, .refrescarRecomendaciones,
            .vincularCuenta("hf"), .desvincularCuenta("civitai"), .actualizarMotores,
            .sincronizar, .reparar, .contexto(ident: "m", tokens: 1024),
            .motor(ident: "m", motor: "omlx"), .razonamiento(ident: "m", nivel: "high"),
            .imponer(ident: "m", forzar: true), .avisosReintentar("caso"),
            .avisosDescartar("caso"), .avisosRecargar("chat"),
        ]
        for accion in acciones {
            let argumentos = accion.argumentos ?? []
            #expect(!argumentos.isEmpty)
            for argumento in argumentos {
                #expect(!argumento.contains(";"))
                #expect(!argumento.contains("|"))
                #expect(!argumento.contains("`"))
                #expect(!argumento.contains("$("))
                #expect(!argumento.contains("\n"))
            }
        }
    }

    @Test("Los avisos resueltos se retiran con una orden sin argumentos del usuario")
    func depurarAvisos() {
        #expect(AccionBarra.avisosDepurar.argumentos == ["avisos", "depurar", "--json"])
        #expect(AccionBarra.avisosDepurar.requiereConfirmacion == false)
    }
}

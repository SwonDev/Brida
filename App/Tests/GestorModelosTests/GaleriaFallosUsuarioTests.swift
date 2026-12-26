import AppKit
import MetalKit
import SwiftUI
@testable import GestorModelos
import GestorModelosCore
import Testing

@Suite("Regresiones de la Galería", .estadoDePruebaPropio)
struct GaleriaFallosUsuarioTests {
    @Test("El conteo de la Galería usa plural real: «1 generación», no «1 generaciones»")
    func conteoConPlural() {
        #expect(PestanaGaleria.textoTotal(1, papelera: false) == "1 generación")
        #expect(PestanaGaleria.textoTotal(2, papelera: false) == "2 generaciones")
        #expect(PestanaGaleria.textoTotal(0, papelera: false) == "0 generaciones")
        #expect(PestanaGaleria.textoTotal(3, papelera: true) == "3 en la papelera")
    }

    @Test("El ancho de las barras incluye todos los espacios y no rebasa la tarjeta")
    func formaDeOndaAcotada() {
        let normal = DistribucionFormaOndaAudio.calcular(ancho: 320, cantidad: 80)
        let estrecha = DistribucionFormaOndaAudio.calcular(ancho: 30, cantidad: 80)
        let vacia = DistribucionFormaOndaAudio.calcular(ancho: 0, cantidad: 0)

        #expect(abs(normal.anchoTotal - 320) < 0.001)
        #expect(abs(estrecha.anchoTotal - 30) < 0.001)
        #expect(normal.anchoTotal <= 320)
        #expect(vacia.anchoTotal == 0)
    }

    @Test("El color dinámico de fondo se convierte a RGB para Metal")
    func fondoMetalResuelveColoresDinamicos() {
        let color = Color(nsColor: .windowBackgroundColor)
        let apariencias = [NSAppearance(named: .aqua)!, NSAppearance(named: .darkAqua)!]

        let coloresResueltos = apariencias.map { apariencia in
            ResolutorFondoMetal.clearColor(color, apariencia: apariencia)
        }
        for rgb in coloresResueltos {
            for componente in [rgb.red, rgb.green, rgb.blue] {
                #expect(componente.isFinite)
                #expect((0...1).contains(componente))
            }
        }
        #expect(coloresResueltos[0].red > coloresResueltos[1].red)
        #expect(coloresResueltos[0].green > coloresResueltos[1].green)
        #expect(coloresResueltos[0].blue > coloresResueltos[1].blue)
    }

    @Test("Zoom, doble toque y tecla 0 conservan el ajuste de imagen")
    func controlesDelVisor() {
        let encaje = ZoomGaleria.escalaDeEncaje(contenido: CGSize(width: 2_048, height: 1_024),
                                                visor: CGSize(width: 600, height: 400))

        #expect(abs(encaje - 600.0 / 2_048.0) < 0.0001)
        #expect(ZoomGaleria.cambio(actual: 1, acercar: true) == 1.25)
        #expect(ZoomGaleria.cambio(actual: 1, acercar: false) == 0.8)
        #expect(ZoomGaleria.escalaTrasDobleToque(actual: encaje, encaje: encaje) == 1)
        #expect(ZoomGaleria.escalaTrasDobleToque(actual: 1, encaje: encaje) == encaje)
        #expect(ZoomGaleria.esAtajoEncajar(caracteres: "0", tecla: 0))
        #expect(ZoomGaleria.esAtajoEncajar(caracteres: nil, tecla: ZoomGaleria.teclaCeroNumerica))
        #expect(!ZoomGaleria.esAtajoEncajar(caracteres: "9", tecla: 25))
    }
}

@Suite("Regresiones: filtros sin resultados y cabecera", .estadoDePruebaPropio)
struct GaleriaFiltrosSinResultadosTests {
    /// Cliente sin respuesta: las pruebas de estado no deben tocar el backend real.
    @MainActor private static func almacenAislado() -> AlmacenGaleria {
        AlmacenGaleria(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }))
    }

    @Test("La cabecera pluraliza con FormatoNumeros: «1 generación» y «34 generaciones»")
    func cabeceraPlural() {
        #expect(PestanaGaleria.textoTotal(1, papelera: false) == "1 generación")
        #expect(PestanaGaleria.textoTotal(34, papelera: false) == "34 generaciones")
        #expect(PestanaGaleria.textoTotal(12_345, papelera: true) == "12.345 en la papelera")
    }

    @Test("Cada filtro de servidor o de cliente cuenta como filtro activo")
    @MainActor func hayFiltrosActivosPorFiltro() {
        let almacen = Self.almacenAislado()
        #expect(almacen.hayFiltrosActivos == false)
        almacen.filtroModelo = "flux2"
        #expect(almacen.hayFiltrosActivos)
        almacen.limpiarFiltros()
        #expect(almacen.hayFiltrosActivos == false)
        almacen.filtroLoRa = "estilo-x"
        #expect(almacen.hayFiltrosActivos)
        almacen.limpiarFiltros()
        almacen.filtroFechaDesde = "2026-11-01"
        #expect(almacen.hayFiltrosActivos)
        almacen.limpiarFiltros()
        almacen.filtroTexto = "   "
        #expect(almacen.hayFiltrosActivos == false)
        almacen.filtroTexto = "zorro"
        #expect(almacen.hayFiltrosActivos)
        almacen.limpiarFiltros()
        almacen.orden = "antiguo"
        #expect(almacen.hayFiltrosActivos)
    }

    @Test("«Limpiar filtros» devuelve todos los filtros a su valor inicial")
    @MainActor func limpiarDevuelveValoresIniciales() {
        let almacen = Self.almacenAislado()
        almacen.filtroModelo = "flux2"
        almacen.filtroLoRa = "estilo-x"
        almacen.filtroDuracionMinima = 10
        almacen.filtroTexto = "zorro"
        almacen.orden = "antiguo"
        almacen.limpiarFiltros()
        #expect(almacen.filtroModelo == nil)
        #expect(almacen.filtroLoRa == nil)
        #expect(almacen.filtroDuracionMinima == nil)
        #expect(almacen.filtroTexto.isEmpty)
        #expect(almacen.orden == "reciente")
        #expect(almacen.hayFiltrosActivos == false)
    }

    @Test("Un listado filtrado a cero no borra las facetas conocidas del menú")
    func facetasConservadasConRespuestaVacia() {
        let conocidas = FacetasGeneraciones(
            modelos: [FacetasTipo(id: "flux2", familia: nil, n: 12)],
            loras: [FacetasLoRa(id: "estilo-x", nombre: "Estilo X", n: 3)])
        let vacias = FacetasGeneraciones()

        #expect(AlmacenGaleria.facetasConservadas(nuevas: vacias, anteriores: conocidas) == conocidas)
        #expect(AlmacenGaleria.facetasConservadas(nuevas: nil, anteriores: conocidas) == conocidas)
        #expect(AlmacenGaleria.facetasConservadas(nuevas: vacias, anteriores: nil) == vacias)
        #expect(AlmacenGaleria.facetasConservadas(nuevas: conocidas, anteriores: vacias) == conocidas)
    }
}

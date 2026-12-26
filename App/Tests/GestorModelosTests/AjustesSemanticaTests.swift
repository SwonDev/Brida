//
//  AjustesSemanticaTests.swift — preferencias, retención, Prometheus y marca
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Ajustes", .serialized, .estadoDePruebaPropio)
@MainActor
struct AjustesSemanticaTests {
    private func cliente(_ registro: RegistroEjecucion) -> BackendCliente {
        BackendCliente(ejecutor: EjecutorDoble { orden in
            registro.registrar(orden)
            switch orden {
            case .retencion: return respuestaFixture(orden, "retencion")
            case .retencionCambio: return respuestaFixture(orden, "cambio_retencion_forma")
            case .prometheusEstado, .prometheusArchivo: return respuestaFixture(orden, "prometheus_estado")
            default: return nil
            }
        })
    }

    @Test("La retención se lee sin mutar y el cambio exige confirmación ligada")
    func retencion() async throws {
        let registro = RegistroEjecucion()
        let almacen = AlmacenApp(cliente: cliente(registro))
        await almacen.cargarRetencion()
        #expect(almacen.retencion.fase == .listo)
        #expect(almacen.retencion.valor?.porDefecto.graciaS == 30)
        #expect(registro.snapshot() == [.retencion])

        await almacen.aplicarRetencion(modelo: "modelo-1", campo: .ttl, valor: "3600")
        #expect(registro.snapshot().dropFirst().first == .retencionCambio(
            CambioRetencion(modelo: "modelo-1", campo: "ttl", valor: "3600")!
        ))
        #expect(registro.snapshot().last == .retencion)
        #expect(almacen.retencion.detalle == nil)
    }

    @Test("La retención publica todos los modelos instalados y distingue el origen")
    func retencionTodosLosModelos() async throws {
        let almacen = AlmacenApp(cliente: cliente(RegistroEjecucion()))
        await almacen.cargarRetencion()
        let valor = try #require(almacen.retencion.valor)
        #expect(valor.modelos.count >= 2)
        #expect(valor.modelos["hy4-flash"]?.origen == "defecto")
        #expect(valor.modelos["qwen2.5-0.5b-instruct"]?.origen == "usuario")
        #expect(valor.modelos["qwen2.5-0.5b-instruct"]?.ttlS == 900)
        #expect(valor.modelos["qwen2.5-0.5b-instruct"]?.mantener == true)
        #expect(valor.modelos["qwen2.5-0.5b-instruct"]?.precarga == "08:30")
    }

    @Test("El cambio propone el valor vigente al cambiar de campo")
    func valoresDelCambio() {
        let conCambios = RetencionModelo(ttlS: 900, mantener: true, precarga: "08:30", origen: "usuario")
        let cambio = CambioSeleccion(modelo: "qwen2.5-0.5b-instruct", retencion: conCambios)
        #expect(cambio.campo == .ttl)
        #expect(cambio.valor == "900")
        cambio.seleccionar(.mantener)
        #expect(cambio.valor == "on")
        cambio.seleccionar(.precarga)
        #expect(cambio.valor == "08:30")
        cambio.seleccionar(.ttl)
        #expect(cambio.valor == "900")
        cambio.restablecer()
        #expect(cambio.valor == "off")
        let sinCambios = CambioSeleccion(
            modelo: "hy4-flash",
            retencion: RetencionModelo(ttlS: nil, mantener: false, precarga: nil, origen: "defecto"))
        sinCambios.seleccionar(.mantener)
        #expect(sinCambios.valor == "off")
    }

    @Test("El resumen dice el plazo efectivo de cada fila")
    func resumenRetencion() {
        // Sin cambio guardado manda el plazo por defecto (30 s / 5 min); la
        // fila solo repite la frase completa cuando es personalizada.
        let porDefecto = RetencionAjustesVista.resumen(nil)
        #expect(porDefecto.contains("30 s"))
        #expect(porDefecto.contains("5 min"))
        #expect(RetencionAjustesVista.resumen(
            RetencionModelo(ttlS: 900, mantener: false, precarga: nil, origen: "usuario")).contains("900 s"))
        #expect(RetencionAjustesVista.resumen(
            RetencionModelo(ttlS: 900, mantener: true, precarga: "08:30", origen: "usuario"))
            .contains("se queda cargado"))
    }

    @Test("Un valor fuera de rango no llega al ejecutor")
    func retencionInvalida() async throws {
        let registro = RegistroEjecucion()
        let almacen = AlmacenApp(cliente: cliente(registro))
        await almacen.aplicarRetencion(modelo: "modelo-1", campo: .ttl, valor: "10")
        #expect(registro.snapshot().isEmpty)
        #expect(almacen.retencion.detalle?.contains("rango permitido") == true)
    }

    @Test("Prometheus solo escribe archivo: nunca se emite la forma http")
    func prometheusSoloArchivo() async throws {
        let registro = RegistroEjecucion()
        let almacen = AlmacenApp(cliente: cliente(registro))
        await almacen.cargarPrometheus()
        #expect(almacen.prometheus.valor?.http == false)
        await almacen.activarPrometheusArchivo(true)
        #expect(registro.snapshot() == [.prometheusEstado, .prometheusArchivo(true)])
        #expect(registro.snapshot().allSatisfy { $0.argumentos != ["prometheus", "http", "on"] })
    }

    @Test("El tamaño de texto tiene tres pasos fijos y se recuerda")
    func tamanoTexto() {
        #expect(Estilo.TamanoTexto.estandar.puntos(base: 13) == 13)
        #expect(Estilo.TamanoTexto.amplio.puntos(base: 13) == 14)
        #expect(Estilo.TamanoTexto.grande.puntos(base: 13) == 15)
        #expect(Estilo.TamanoTexto.grande.puntos(base: 17) == 21)
        // El mínimo de 11 pt crece con la preferencia; nunca baja de 11.
        #expect(Estilo.TamanoTexto.grande.puntos(base: 11) == 13)
        #expect(Estilo.TamanoTexto.estandar.puntos(base: 8) == 11)
        let defaults = DefaultsDePrueba.nuevo()
        let preferencias = PreferenciasApp(defaults: defaults)
        preferencias.tamanoTexto = .grande
        #expect(PreferenciasApp(defaults: defaults).tamanoTexto == .grande)
    }

    @Test("Los recursos de marca existen en el repositorio")
    func recursosMarca() throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        for relativo in ["marca/logo/Brida-wordmark.svg", "marca/logo/Brida-wordmark-inverso.svg",
                         "marca/icono-final/Brida-icono-tintado-claro.png",
                         "marca/icono-final/Brida-icono-tintado-oscuro.png"] {
            let url = raiz.appendingPathComponent(relativo)
            #expect(FileManager.default.fileExists(atPath: url.path), "Falta \(relativo)")
        }
    }
}

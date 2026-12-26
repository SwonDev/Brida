//
//  RestauracionSesionTests.swift — estado codificable de la sesión
//
//  La instantánea sobrevive a codificar/decodificar; los valores sucios se
//  sanea; el guardado compartido conserva sección y filtros.
//

import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Restauración de la sesión", .estadoDePruebaPropio)
struct RestauracionSesionTests {
    private func estadoCompleto() -> EstadoRestauracion {
        var hf = FiltrosGuardados()
        hf.tarea = "text-generation"
        hf.libreria = "gguf"
        hf.ordenHF = "downloads"
        hf.apps = ["llama.cpp", "mlx-lm"]
        hf.contenidoAdultosHF = false
        hf.tamano = TamanoFiltro.hasta16.rawValue
        var civitai = FiltrosGuardados()
        civitai.tipoCivitai = "Checkpoint"
        civitai.baseModel = "SDXL 1.0"
        civitai.contenidoAdultos = true
        civitai.permisosComerciales = ["allow", "sell"]
        return EstadoRestauracion(
            seccion: "civitai", consultaInventario: "qwen", ordenInventario: "RAM",
            ascendenteInventario: false, filtrosHF: hf, filtrosCivitai: civitai
        )
    }

    @Test("El filtro de tamaño guardado por una versión anterior se conserva y se lee en el idioma de la app")
    func filtroDeTamanoGuardado() throws {
        let guardados = ["Hasta 8 GiB", "Hasta 16 GiB", "Hasta 32 GiB", "Más de 32 GiB"]   // unidad-literal
        #expect(TamanoFiltro.allCases.map(\.rawValue) == guardados)
        let escritos = [("es", ["Hasta 8,6 GB", "Hasta 17,2 GB", "Hasta 34,4 GB", "Más de 34,4 GB"]),
                        ("en", ["Up to 8.6 GB", "Up to 17.2 GB", "Up to 34.4 GB", "More than 34.4 GB"]),
                        ("zh-Hans", ["不超过 8.6 GB", "不超过 17.2 GB", "不超过 34.4 GB", "超过 34.4 GB"])]
        for (idioma, titulos) in escritos {
            #expect(TamanoFiltro.allCases.map { $0.titulo(locale: Locale(identifier: idioma)) } == titulos)
        }
        for (valor, filtro) in zip(guardados, TamanoFiltro.allCases) {
            var guardado = FiltrosGuardados()
            guardado.tamano = valor
            let filtros = try JSONDecoder().decode(FiltrosGuardados.self, from: JSONEncoder().encode(guardado))
            #expect(filtros.saneados().aplicados.tamano == filtro)
            #expect(FiltrosGuardados(filtros: filtros.aplicados).tamano == valor)
        }
    }

    @MainActor
    @Test("La etiqueta del filtro activo dice lo mismo que el menú, no el valor guardado")
    func etiquetaDelFiltroDeTamano() throws {
        for filtro in TamanoFiltro.allCases {
            let vista = FiltrosExploradorVista(proveedor: .hf, filtros: .constant(FiltrosExplorador(tamano: filtro)),
                                               enums: nil, tareas: [], cuantizaciones: [])
            let etiqueta = try #require(vista.chipsHF.first).0
            #expect(etiqueta.contains(filtro.titulo()))
            #expect(!etiqueta.contains(filtro.rawValue))
        }
    }

    @Test("Codificar y decodificar conserva toda la sesión")
    func idaYVuelta() throws {
        let original = estadoCompleto()
        let datos = try #require(original.codificada())
        let restaurado = EstadoRestauracion.decodificar(datos)
        #expect(restaurado == original)
        #expect(restaurado.seccion == "civitai")
        #expect(restaurado.filtrosHF.ordenHF == "downloads")
        #expect(restaurado.filtrosCivitai.baseModel == "SDXL 1.0")
    }

    @Test("Una lectura rota o ausente cae al estado inicial")
    func lecturaRota() {
        #expect(EstadoRestauracion.decodificar(nil) == .porOmision)
        #expect(EstadoRestauracion.decodificar(Data("{".utf8)) == .porOmision)
        #expect(EstadoRestauracion.decodificar(Data("[]".utf8)) == .porOmision)
    }

    @Test("Se sanea el texto excesivo")
    func saneamiento() throws {
        let sucio = EstadoRestauracion(
            seccion: "seccion-que-no-existe",
            consultaInventario: "  \(String(repeating: "a", count: 400))\n ",
            filtrosHF: FiltrosGuardados(tarea: String(repeating: "z", count: 300))
        )
        let datos = try #require(sucio.codificada())
        let limpio = EstadoRestauracion.decodificar(datos)
        #expect(limpio.seccion == Seccion.inicio.id)
        #expect(limpio.consultaInventario.count <= 160)
        #expect(!limpio.consultaInventario.contains("\n"))
        #expect(limpio.filtrosHF.tarea?.count == 160)
    }

    @Test("Los filtros guardados viajan al contrato y vuelven")
    func filtrosAlContrato() {
        let original = estadoCompleto()
        let hf = original.filtrosHF.aplicados
        #expect(hf.tarea == "text-generation")
        #expect(hf.libreria == "gguf")
        #expect(hf.ordenHF == .downloads)
        #expect(hf.tamano == .hasta16)
        #expect(hf.apps == ["llama.cpp", "mlx-lm"])
        #expect(FiltrosGuardados(filtros: hf) == original.filtrosHF)
        let civitai = original.filtrosCivitai.aplicados
        #expect(civitai.tipoCivitai == "Checkpoint")
        #expect(civitai.baseModel == "SDXL 1.0")
        #expect(civitai.contenidoAdultos)
    }

    @Test("Guardado compartido conserva sección, filtros e inventario")
    func guardadoCompartido() throws {
        let suite = DefaultsDePrueba.nuevo()

        let primero = RestauracionBrida(defaults: suite)
        primero.seleccionar(Seccion.todasPorId["hf"]!)
        primero.guardar(filtros: estadoCompleto().filtrosHF.aplicados, para: .hf)
        primero.guardarInventario(consulta: "qwen", orden: "RAM", ascendente: false)

        let segundo = RestauracionBrida(defaults: suite)
        #expect(segundo.estado.seccion == "hf")
        #expect(segundo.filtros(para: .hf).libreria == "gguf")
        #expect(segundo.ordenHFGuardado() == .downloads)
        #expect(segundo.estado.consultaInventario == "qwen")
        #expect(segundo.estado.ordenInventario == "RAM")
        #expect(!segundo.estado.ascendenteInventario)
    }

    @Test("Una sesión anterior no deja a Civitai abriendo con lo de siempre; «Todo el tiempo» elegido sí se recuerda")
    func periodoDeCivitai() throws {
        let anterior = Data(#"{"permisosComerciales":[],"contenidoAdultos":true,"apps":[],"contenidoAdultosHF":true,"ordenCivitai":"Most Downloaded","periodoCivitai":"AllTime","idiomasHF":[]}"#.utf8)
        let guardados = try JSONDecoder().decode(FiltrosGuardados.self, from: anterior)
        #expect(guardados.aplicados.periodoCivitai == nil)
        // Al volver a escribirla no cambia nada: las copias de seguridad ya hechas siguen siendo íntegras.
        let vuelta = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(guardados)) as? NSDictionary)
        #expect(vuelta == (try JSONSerialization.jsonObject(with: anterior) as? NSDictionary))
        for periodo in [PeriodoCivitai.allTime, .week] {
            #expect(FiltrosGuardados(filtros: FiltrosExplorador(periodoCivitai: periodo)).aplicados.periodoCivitai == periodo)
        }
    }
}

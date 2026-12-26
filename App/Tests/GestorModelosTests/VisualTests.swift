//
//  VisualTests.swift — filtro, recuento y proyección visible
//
//  Comprueban el comportamiento que el usuario puede ver: las claves futuras
//  siguen siendo legibles, el recuento cuadra con la lista filtrada, la
//  modalidad sale solo de campos declarados y los planes muestran el motor
//  que el backend eligió sin afirmar compatibilidad inventada.
//

import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Filtro y proyección de modalidad", .estadoDePruebaPropio)
@MainActor
struct VisualTests {
    private func fuente(_ nombre: String, subcarpeta: String = "") throws -> String {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        return try String(contentsOf: raiz.appendingPathComponent(subcarpeta)
            .appendingPathComponent(nombre), encoding: .utf8)
    }

    private func servicio(id: String, modalidad: String?, motor: String? = nil) throws -> ModeloServicio {
        let json = """
        {"id":"\(id)","nombre":"\(id)","modalidad":\(modalidad.map { "\"\($0)\"" } ?? "null"),
         "motor":\(motor.map { "\"\($0)\"" } ?? "null"),"repo":null,"instalado":true}
        """
        return try JSONDecoder().decode(ModeloServicio.self, from: Data(json.utf8))
    }

    @Test("Las claves futuras se conservan y no se clasifican por inferencia")
    func clavesFuturas() {
        #expect(ModalidadBrida.desdeClave("plugin_nuevo") == nil)
        #expect(ModalidadBrida.desdeClave("decision") == nil)
        #expect(PresentacionModalidad.titulo("plugin_nuevo") == "Plugin nuevo")

        let registros: [[String?]] = [["musica"], ["plugin_nuevo"], [nil], ["3d"]]
        let recuentos = ModalidadBrida.recuentos(registros)
        #expect(recuentos[.musica] == 1)
        #expect(recuentos[.tresD] == 1)
        #expect(recuentos[.otro] == 0)
        #expect(recuentos.values.reduce(0, +) == 2)
        #expect(!ModalidadBrida.coincide(clave: "plugin_nuevo", con: .otro))
        #expect(!ModalidadBrida.coincide(clave: "plugin_nuevo", con: .musica))
        #expect(ModalidadBrida.coincide(clave: "plugin_nuevo", con: nil))
    }

    @Test("Los alias cuentan una sola vez y el recuento cuadra con el filtro")
    func recuentoCuadraConFiltro() {
        let filas: [[String?]] = [["music", "musica"], ["musica"], ["audio"], ["3d", "imagen"]]
        let recuentos = ModalidadBrida.recuentos(filas)
        let filtradas = filas.filter { ModalidadBrida.coincide(claves: $0, con: .musica) }
        #expect(recuentos[.musica] == filtradas.count)
        #expect(recuentos[.imagen] == 1)
        #expect(recuentos[.tresD] == 1)
    }

    @Test("Cada sección toma la modalidad de un campo declarado, nunca del nombre")
    func modalidadesDeclaradas() throws {
        let servicios = [try servicio(id: "modelo-a", modalidad: "musica", motor: "mlx"),
                         try servicio(id: "modelo-b", modalidad: "plugin_nuevo")]
        #expect(ModalidadesDeclaradas.claves(servicios: servicios, ids: ["modelo-a"]) == ["musica"])
        #expect(ModalidadesDeclaradas.primera(ModalidadesDeclaradas.claves(servicios: servicios,
                                                                           ids: ["desconocido"])) == nil)
        #expect(ModalidadesDeclaradas.motor(servicios: servicios, ids: ["modelo-a"]) == "mlx")
        #expect(ModalidadesDeclaradas.motor(servicios: servicios, ids: ["desconocido"]) == nil)

        let entrada = EntradaMapa(id: "e1", titulo: "carpeta cualquiera", bytes: 1, origen: "modelos",
                                  proveedor: "Modelos locales", motor: nil,
                                  modalidad: "Sin clasificar", modelos: ["modelo-a"],
                                  consultaInventario: "modelo-a")
        #expect(ModalidadesDeclaradas.claves(entrada: entrada, servicios: servicios) == ["musica"])

        let descarga = try JSONDecoder().decode(Descarga.self, from: Data(#"""
        {"id":"d1","entrada":"modelo-a","estado":"ok","ident":"modelo-a","archivos":[]}
        """#.utf8))
        #expect(ModalidadesDeclaradas.claves(descarga: descarga, servicios: servicios).contains("musica"))
    }

    @Test("Las señales declaradas alimentan el filtro de Recomendados")
    func modalidadDeSenales() throws {
        let json = #"""
        {"repo":"org/modelo","formato":"GGUF","vision":false,"motor":"mlx","bytes":1024,
         "cuantizacion":null,"parametros":null,"licencia":null,
         "contexto":4096,"memoria_gib":1,"tok_s":80,"descargas":10,"motivo":"cabe",
         "puntuacion":0.8,"senales":[{"fuente":"leaderboard","modalidad":"3d"},
                                     {"fuente":"fresco","modalidad":"imagen"},
                                     {"fuente":"sin-modalidad"}]}
        """#
        let candidato = try JSONDecoder().decode(CandidatoRecomendacion.self, from: Data(json.utf8))
        let claves = ModalidadesDeclaradas.claves(candidato: candidato)
        #expect(claves == ["3d", "imagen"])
        #expect(ModalidadBrida.coincide(claves: claves, con: .tresD))
        #expect(ModalidadBrida.coincide(claves: claves, con: .imagen))
        #expect(!ModalidadBrida.coincide(claves: claves, con: .texto))
    }

    @Test("Los planes muestran el motor elegido sin inventar compatibilidad")
    func motorDelPlan() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_exito")
        let texto = VistaPlanCatalogo.motor(plan.motor)
        #expect(!texto.isEmpty)
        #expect(texto == PlanResumen.motor(plan.motor))
        let sinDato = try JSONDecoder().decode(MotorPlan.self, from: Data(#"{"id":null,"version":null,"instalado":null}"#.utf8))
        #expect(VistaPlanCatalogo.motor(sinDato) == "Sin dato")
    }

    @Test("Civitai manda la modalidad en la consulta y no filtra solo en local")
    func controlCivitai() throws {
        let codigo = try fuente("FiltroModalidadCivitaiVista.swift", subcarpeta: "Visual")
        #expect(codigo.contains("FiltroModalidadBrida"))
        #expect(codigo.contains("RecuentoFilasBrida"))
        #expect(!codigo.contains("filtradaPorModalidad"))
        // La vista pasa la modalidad a la búsqueda; la lista ya llega filtrada.
        let explorador = try fuente("VistaExplorador.swift")
        #expect(explorador.contains("modalidad.map { [$0.rawValue] }"))
        #expect(explorador.contains("modalidades: modalidades"))
        #expect(explorador.contains("almacen.estado(proveedor).modalidades.first"))
        #expect(!explorador.contains("filtradaPorModalidad"))
    }

    @Test("La consulta de Civitai lleva solo modalidades de la taxonomía")
    func modalidadesEnLaConsulta() throws {
        let filtros = FiltrosExplorador()
        let pide = SolicitudesCatalogo.buscar(proveedor: .civitai, consulta: "x", cursor: nil,
                                              filtros: filtros, modalidades: ["video"])
        #expect(pide.filtrosCivitai.modalidades == ["video"])
        let json = String(decoding: try JSONEncoder().encode(pide), as: UTF8.self)
        #expect(json.contains("\"modalidades\":[\"video\"]"))
        // Una clave que no es de la taxonomía se descarta antes de enviarse.
        let inventada = SolicitudesCatalogo.buscar(proveedor: .civitai, consulta: "x", cursor: nil,
                                                   filtros: filtros, modalidades: ["holograma"])
        #expect(inventada.filtrosCivitai.modalidades == nil)
        // HF no recibe el campo, aunque se pase.
        let hf = SolicitudesCatalogo.buscar(proveedor: .hf, consulta: "x", cursor: nil,
                                            filtros: filtros, modalidades: ["video"])
        #expect(hf.filtrosCivitai.modalidades == nil)
    }

    @Test("Tarjetas, ficha y planes projection modalidad y motor")
    func proyeccionVisible() throws {
        let tarjeta = try fuente("TarjetaCivitai.swift")
        #expect(tarjeta.contains("InsigniaModalidad(clave: item.modalidad)"))
        let ficha = try fuente("FichaCivitai.swift")
        #expect(ficha.contains("InsigniaModalidad(clave: item.modalidad)"))
        // El detalle del plan vive en `HojaPlan`, compartido por Recomendados
        // y la ficha HF; `PlanResumen` solo lo adapta.
        for plan in ["VistaPlanCatalogo.swift", "HojaPlan.swift"] {
            let codigo = try fuente(plan)
            // La hoja compartida lee la modalidad viva de `PlanDescargaFila`
            // (`modalidadActual`); la vista de Recomendados usa `modalidadClave`.
            let clave = plan == "HojaPlan.swift" ? "modalidadActual" : "modalidadClave"
            #expect(codigo.contains("InsigniaModalidad(clave: \(clave))"), "falta modalidad en \(plan)")
            let rotulo = plan == "HojaPlan.swift"
                ? "zona02b.hojaplanb2swift.023"
                : "TextosZona02d.t(\"plan-catalogo.motor-elegido\")"
            if plan == "VistaPlanCatalogo.swift" {
                #expect(TextosZona02d.t("plan-catalogo.motor-elegido", locale: Locale(identifier: "es")) == "Se usará con")
            }
            #expect(codigo.contains(rotulo), "falta motor en \(plan)")
        }
        let motores = try fuente("VistaMotores+Inventario.swift")
        #expect(motores.contains("InsigniaModalidad(clave: clave)"))
    }

    @Test("La ficha Civitai 3D muestra formato, pesos y motor sin deducirlo")
    func fichaTresD() throws {
        let codigo = try fuente("FichaCivitai+Versiones.swift")
        #expect(codigo.contains("ModalidadBrida.desdeClave(item.modalidad) == .tresD"))
        #expect(codigo.contains("DatosTresDCivitai"))
        #expect(codigo.contains("FilaClaveValor(TextosZona02a.t(\"zona02a.fichacivitaiversionesswift.042\"), formatos.isEmpty"))
        #expect(codigo.contains("FilaClaveValor(TextosZona02a.t(\"zona02a.fichacivitaiversionesswift.043\"), TextosZona02a.t(\"zona02a.fichacivitaiversionesswift.050\")"))
        #expect(codigo.contains("EtiquetaBrida(TextosZona02a.t(\"zona02a.fichacivitaiversionesswift.045\"))"))
    }

    @Test("No se tocaron Inicio ni el explorador de Hugging Face")
    func sinTocarProhibido() throws {
        let inicio = try fuente("VistaInicio.swift")
        #expect(!inicio.contains("FiltroModalidadBrida"))
        let hf = try fuente("ColumnaFiltrosHF.swift")
        #expect(!hf.contains("FiltroModalidadBrida"))
    }
}

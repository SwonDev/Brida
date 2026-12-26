import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Los hechos del grafo que enseña la ficha: quién usa el modelo, medidas, fallos y mejoras con su acción.
@Suite("Hechos del modelo en la ficha", .estadoDePruebaPropio)
struct HechosModeloTests {
    static let relaciones = #"""
        [{"tipo":"harness","sentido":"saliente","estado":"verificado","evidencia":"peticiones","habilita_descarga":false,
          "nodo":{"id":"harness:omp","tipo":"harness","etiqueta":"OMP"},
          "datos":{"en_uso":true,"ultima":"2026-12-22 17:00:00","peticiones":1234}},
         {"tipo":"harness","sentido":"saliente","estado":"verificado","nodo":{"id":"harness:claude-code","tipo":"harness","etiqueta":"claude-code"},
          "datos":{"en_uso":false,"conectado":true,"peticiones":0}},
         {"tipo":"hallazgo","sentido":"saliente","estado":"verificado","nodo":{"id":"hallazgo:https://x.com/ana/status/1","tipo":"hallazgo",
          "etiqueta":"@ana","datos":{"fecha":"2026-12-20 10:00:00","texto":"Vuela en Mac","guardado":true},
          "accion":{"tipo":"abrir_enlace","url":"https://x.com/ana/status/1"}}},
         {"tipo":"ajuste","sentido":"saliente","estado":"verificado","nodo":{"id":"ajuste:uso-parallel_slots:m","tipo":"ajuste",
          "etiqueta":"Atiende 3 a la vez","datos":{"motivo":"Atiende 3 a la vez","medida":"+12 %"}}},
         {"tipo":"extra","sentido":"saliente","estado":"desconocido","nodo":{"id":"desconocido:extra","tipo":"desconocido","etiqueta":"Sin dato"}},
         {"tipo":"medida","sentido":"saliente","estado":"verificado","nodo":{"id":"medida:benchmark:llamacpp:m","tipo":"medida",
          "etiqueta":"llama.cpp","datos":{"prueba":"benchmark","fecha":"2026-12-01 10:00:00","contexto":8192,"tok_s":42.5,"ttft_s":0.4}}},
         {"tipo":"ajuste","sentido":"saliente","estado":"verificado","nodo":{"id":"ajuste:llamacpp:m","tipo":"ajuste","etiqueta":"llama.cpp",
          "datos":{"fecha":"2026-12-02 10:00:00","base_gib":9,"kv_kib_por_token":128,"pico_gib":0.5,"puntos":2}}},
         {"tipo":"incidencia","sentido":"saliente","estado":"verificado","nodo":{"id":"incidencia:trabajo:2","tipo":"incidencia",
          "etiqueta":"Actualización de modelo","datos":{"operacion":"actualizacion_modelo","fecha":"2026-12-02 10:00:00"}}},
         {"tipo":"reparacion","sentido":"saliente","estado":"verificado","nodo":{"id":"reparacion:trabajo:4","tipo":"reparacion",
          "etiqueta":"Restauración del modelo","datos":{"operacion":"gestion_modelo","fecha":"2026-12-04 10:00:00"}}},
         {"tipo":"mejora","sentido":"saliente","estado":"verificado","nodo":{"id":"mejora:vision:m","tipo":"mejora","etiqueta":"mmproj-F16.gguf",
          "datos":{"clase":"vision","archivo":"mmproj-F16.gguf","bytes":900000000,"en_disco":false},"accion":{"tipo":"ficha_hf","repo":"org/M"}}},
         {"tipo":"mejora","sentido":"saliente","estado":"verificado","nodo":{"id":"mejora:borrador:m","tipo":"mejora","etiqueta":"draft.gguf",
          "datos":{"clase":"borrador","archivo":"draft.gguf","en_disco":true},"accion":{"tipo":"mostrar_archivo","ruta":"/pesos/draft.gguf"}}},
         {"tipo":"mejora","sentido":"saliente","estado":"verificado","nodo":{"id":"mejora:acelerador-magnitude:m","tipo":"mejora","etiqueta":"MTP",
          "datos":{"clase":"acelerador-magnitude","archivo":"MTP"},"accion":{"tipo":"ficha_motor","motor":"magnitude"}}},
         {"tipo":"motor_compatible","sentido":"saliente","estado":"verificado","nodo":{"id":"motor:llamacpp","tipo":"motor","etiqueta":"llama.cpp"},
          "datos":{"elegido":true,"instalado":true}}]
        """#

    private func grupos() throws -> [(grupo: PresentacionHechosModelo.Grupo, filas: [RelacionGrafoConsulta])] {
        PresentacionHechosModelo.grupos(
            try JSONDecoder().decode([RelacionGrafoConsulta].self, from: Data(Self.relaciones.utf8)))
    }

    private func filas(_ grupo: PresentacionHechosModelo.Grupo) throws -> [RelacionGrafoConsulta] {
        try #require(try grupos().first { $0.grupo == grupo }).filas
    }

    @Test("Cada hecho comprobado va en su grupo; lo desconocido y lo declarado, con las demás relaciones")
    func agrupa() throws {
        let grupos = try grupos()
        #expect(grupos.map(\.grupo) == [.motores, .loUsan, .mejoras, .hallazgos, .medidas, .ajustes, .historial])
        #expect(try filas(.loUsan).map(\.nodo.id) == ["harness:omp", "harness:claude-code"])
        #expect(grupos.last?.filas.map(\.nodo.id) == ["reparacion:trabajo:4", "incidencia:trabajo:2"])
    }

    @Test("Cada nodo lleva a donde se hace algo con él")
    func acciones() throws {
        let acciones = try grupos().map { $0.filas.map(PresentacionHechosModelo.accion) }
        #expect(acciones == [
            [.fichaMotor("llamacpp")], [.programa, .programa],
            [.fichaHF(repo: "org/M"), .mostrarArchivo("/pesos/draft.gguf"), .fichaMotor("magnitude")],
            [.publicacion(try #require(URL(string: "https://x.com/ana/status/1")))],
            [.medir], [.enSuFicha, .memoria], [.actividad, .actividad]
        ])
    }

    @Test("Lo que falta dice por qué falta y qué se puede hacer, y no se confunde con haber mirado y no haber nada")
    func ausentes() throws {
        func relacion(_ tipo: String, _ estado: String, fecha: String? = nil) throws -> RelacionGrafoConsulta {
            let datos = fecha.map { #","datos":{"fecha":"\#($0)"}"# } ?? ""
            let json = #"{"tipo":"\#(tipo)","sentido":"saliente","estado":"\#(estado)","nodo":{"id":"x:\#(tipo)","tipo":"x"\#(datos)}}"#
            return try JSONDecoder().decode(RelacionGrafoConsulta.self, from: Data(json.utf8))
        }
        let es = Locale(identifier: "es")
        let sinSaber = try ["harness", "mejora", "hallazgo", "medida", "ajuste"].map { try relacion($0, "desconocido") }
        #expect(PresentacionHechosModelo.grupos(sinSaber).map(\.grupo) == [.loUsan, .mejoras, .hallazgos, .medidas, .ajustes])
        #expect(sinSaber.map(PresentacionHechosModelo.accion) == [.conectar, nil, .seccionX, .medir, nil])
        for ausente in sinSaber { #expect(PresentacionHechosModelo.detalle(ausente, locale: es).isEmpty) }
        let ninguna = try relacion("mejora", "ninguno", fecha: "2026-12-20 10:00:00")
        #expect(PresentacionHechosModelo.titulo(ninguna, locale: es) != PresentacionHechosModelo.titulo(sinSaber[1], locale: es))
        #expect(PresentacionHechosModelo.detalle(ninguna, locale: es).hasPrefix("Comprobado: "))
        // Lo que no es un hecho del modelo sigue con las demás relaciones.
        #expect(PresentacionHechosModelo.grupo(try relacion("extra", "desconocido")) == nil)
    }

    @Test("Un programa que conectó la app sale con su nombre, y un enlace que no es de X no se abre")
    func programaYEnlace() throws {
        let filas = try filas(.loUsan)
        #expect(PresentacionHechosModelo.titulo(filas[1]) == "Claude Code")
        #expect(PresentacionHechosModelo.detalle(filas[1], locale: Locale(identifier: "es")) == "Conectado con este modelo")
        let json = Self.relaciones.replacingOccurrences(of: #""url":"https://x.com/"#, with: #""url":"file:///"#)
        let ajenas = try JSONDecoder().decode([RelacionGrafoConsulta].self, from: Data(json.utf8))
        #expect(ajenas.filter { $0.tipo == "hallazgo" }.map(PresentacionHechosModelo.accion) == [nil])
    }

    @Test("Los textos salen completos y en el idioma de la app", arguments: ["es", "en", "zh-Hans"])
    func textos(idioma: String) throws {
        let locale = Locale(identifier: idioma)
        for (grupo, filas) in try grupos() {
            var textos = [TextosZona02a.t(grupo.clave, locale: locale)]
            for fila in filas {
                textos += [PresentacionHechosModelo.titulo(fila, locale: locale),
                           PresentacionHechosModelo.detalle(fila, locale: locale)]
                if let accion = PresentacionHechosModelo.accion(fila) { textos.append(TextosZona02a.t(accion.clave, locale: locale)) }
            }
            for texto in textos {
                #expect(!texto.isEmpty && !texto.contains("ficha.hechos") && !texto.contains("%@"), "\(texto)")
            }
            if idioma == "en" {
                #expect(!textos.joined().contains("Actualización") && !textos.joined().contains("Restauración"))
            }
        }
    }

    @Test("Una medida enseña su velocidad y un uso, sus peticiones")
    func detalles() throws {
        let es = Locale(identifier: "es")
        let uso = try PresentacionHechosModelo.detalle(filas(.loUsan)[0], locale: es)
        #expect(uso.hasPrefix("En uso ahora") && (uso.contains("1.234") || uso.contains("1234")))
        #expect(try PresentacionHechosModelo.detalle(filas(.medidas)[0], locale: es).contains("42,5"))
        #expect(try PresentacionHechosModelo.detalle(filas(.ajustes)[1], locale: es).contains("Cada 8K de contexto: 1"))
    }
}

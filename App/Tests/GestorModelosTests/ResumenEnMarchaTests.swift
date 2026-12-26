//
//  ResumenEnMarchaTests.swift — cuántos encendidos y cuánta memoria, la misma cuenta en toda la app
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Resumen de lo encendido", .estadoDePruebaPropio)
@MainActor
struct ResumenEnMarchaTests {
    private let es = Locale(identifier: "es")

    private func modelo(_ id: String, _ gib: Double?, tipo: String? = nil) -> ModeloEnMarcha {
        ModeloEnMarcha(id: id, nombre: id, motor: nil, memoriaGib: gib, contexto: nil, desde: nil,
                       trabajando: false, instancias: [], puerto: nil, tipo: tipo)
    }

    @Test("Suma lo medido, también los servicios y lo de fuera de Brida, y nombra los servicios aparte")
    func suma() {
        let resumen = ResumenEnMarcha(ModelosEnMarcha(
            capturado: nil, modelos: [modelo("a", 31.4), modelo("b", 18.7), modelo("buscador", 1.4, tipo: "embeddings"),
                                        modelo("clasificador", 0, tipo: "decisiones")],
            ajenos: [ProgramaAjeno(nombre: "LM Studio", modelo: "Tal 7B", memoriaGib: 6.5)]))
        #expect(resumen.encendidos.map(\.id) == ["a", "b"] && resumen.servicios.map(\.id) == ["buscador", "clasificador"])
        #expect(!resumen.incompleta, "un servicio en reposo mide cero, y es un dato")
        #expect(resumen.memoria(paraModelosGib: 104, locale: es) == "58 de 104 GB")
        #expect(resumen.memoria(paraModelosGib: nil, locale: es) == "58 GB")
        #expect(ResumenEnMarchaVista.titulo(resumen) == "2 cargados")
        let nota = ResumenEnMarchaVista.nota(resumen, nombre: \.nombre)
        #expect(nota?.contains("buscador · 1,4 GB") == true && nota?.contains("Fuera de Brida: LM Studio con Tal 7B · 6,5 GB.") == true)
    }

    @Test("De un programa ajeno se dice cuál es y qué modelo lleva, nunca su línea de órdenes; quien solo lo lanzó no cuenta")
    func programasAjenos() throws {
        let tal = ModeloSnapshot(
            idBackend: "tal-7b", nombre: "Tal 7B (local, visión)", motor: nil, servidorPropio: false, activo: false, trabajando: false,
            ramGib: nil, usuarios: [], contexto: nil, vision: false, opcionesContexto: [], razonamiento: nil, razonamientoForzar: false,
            nivelesRazonamiento: [], motores: [], motorElegido: nil, tokS: nil)
        func programa(_ nombre: String, _ modelo: Any = NSNull(), deBrida: Bool = false) throws -> ProgramaAjeno {
            let datos = try JSONSerialization.data(withJSONObject: [
                "pid": 7, "ram_gib": 6.5, "programa": nombre, "modelo": modelo, "puertos": [Int](), "de_brida": deBrida])
            return ProgramaAjeno(try JSONDecoder().decode(OtroProgramaSnapshot.self, from: datos), modelos: [tal])
        }
        #expect(try programa("mlx-serve", "tal-7b") == ProgramaAjeno(nombre: "MLX-Serve", modelo: "Tal 7B", memoriaGib: 6.5))
        #expect(try programa("LM Studio", "Cual-3B-Q4_K_M.gguf") == ProgramaAjeno(nombre: "LM Studio", modelo: "Cual 3B", memoriaGib: 6.5))
        #expect(try programa("entrena.py", deBrida: true) == ProgramaAjeno(nombre: "entrena.py", memoriaGib: 6.5, deBrida: true))
    }

    @Test("El perfil de rendimiento cuenta lo que abrió otro programa y suma lo mismo que sus filas")
    func perfilDeRendimiento() {
        func ocupado(_ modelos: [ModeloEnMarcha], _ ajenos: [ProgramaAjeno] = []) -> String {
            RendimientoAjustesVista.ocupado(ResumenEnMarcha(ModelosEnMarcha(capturado: nil, modelos: modelos, ajenos: ajenos)),
                                            paraModelosGib: 92.8)
        }
        // Lo que vio la persona: un llama-server de otra prueba y EmbeddingGemma en reposo, con «0 GB» encima.
        let otro = ProgramaAjeno(nombre: "llama.cpp", modelo: "NemoChonk", memoriaGib: 53)
        let buscador = modelo("embeddinggemma-2", 0.1, tipo: "embeddings")
        #expect(ocupado([buscador], [otro]) == "53,1 de 93 GB")
        #expect(ocupado([buscador]) == "0,1 de 93 GB")
        #expect(ocupado([]) == "93 GB para modelos" || ocupado([]).contains("para modelos"))
        #expect(ocupado([modelo("a", nil)]) == "memoria sin medir", "sin medida no se dice cero")
        #expect(RendimientoAjustesVista.ocupado(nil, paraModelosGib: 92.8) == "memoria sin medir")
    }

    @Test("Mientras Brida crea algo no pide cerrarlo")
    func loQueCreaBrida() {
        let creando = ProgramaAjeno(nombre: "ComfyUI", memoriaGib: 30, deBrida: true)
        #expect(HuecoMemoria(ajenos: [creando], libreGib: 20).consejo(necesitaGib: 40)
            == "ComfyUI ocupa 30 GB para lo que Brida está creando.")
    }

    @Test("Un modelo que no cabe dice quién ocupa la memoria, y solo pide apagar otro si lo hay")
    func quienOcupa() {
        let ajeno = ProgramaAjeno(nombre: "MLX-Serve", modelo: "Tal 7B", memoriaGib: 66.4)
        let hueco = HuecoMemoria(ajenos: [ajeno], libreGib: 23.4)
        #expect(hueco.consejo(necesitaGib: 40)
            == "MLX-Serve con Tal 7B ocupa 66,4 GB y no lo abrió Brida. Ciérralo donde lo abriste para hacerle sitio.")
        #expect(hueco.consejo(necesitaGib: 100) == "MLX-Serve con Tal 7B ocupa 66,4 GB y no lo abrió Brida.", "cerrarlo no bastaría")
        #expect(HuecoMemoria(ajenos: [ajeno, ajeno], libreGib: 1).consejo(necesitaGib: 100).hasSuffix("Ciérralos donde los abriste para hacerle sitio."))
        #expect(HuecoMemoria(hayEncendidos: true).consejo(necesitaGib: 40) == "Apaga otro modelo.")
        #expect(HuecoMemoria(libreGib: 23.4).consejo(necesitaGib: 40) == "Quedan 23,4 GB para modelos: cierra programas que no uses.")
    }

    @Test("Las frases seguidas llevan espacio en español e inglés, y en chino no")
    func frasesSeguidas() {
        #expect(["es", "en", "zh-Hans"].map { FormatoNumeros.unirFrases(["A。", "B。"], locale: Locale(identifier: $0)) }
            == ["A。 B。", "A。 B。", "A。B。"])
    }

    @Test("Una medida que falta deja un mínimo, nunca un cero callado")
    func incompleta() {
        let parcial = ResumenEnMarcha(ModelosEnMarcha(capturado: nil, modelos: [modelo("a", 31.4), modelo("b", nil)]))
        #expect(parcial.memoria(paraModelosGib: 104, locale: es) == "al menos 31,4 de 104 GB")
        let ninguna = ResumenEnMarcha(ModelosEnMarcha(capturado: nil, modelos: [modelo("b", nil)]))
        #expect(ninguna.memoria(paraModelosGib: 104, locale: es) == nil)
        let servicio = ResumenEnMarcha(ModelosEnMarcha(
            capturado: nil, modelos: [modelo("a", 31.4), modelo("buscador", nil, tipo: "embeddings")]))
        #expect(servicio.memoria(paraModelosGib: 104, locale: es) == "al menos 31,4 de 104 GB")
        #expect(ResumenEnMarchaVista.nota(servicio, nombre: \.nombre)?.contains("buscador · sin medir") == true)
        let vacio = ResumenEnMarcha(ModelosEnMarcha(capturado: nil, modelos: []))
        #expect(ResumenEnMarchaVista.titulo(vacio) == "Ningún modelo cargado")
        #expect(vacio.memoria(paraModelosGib: 104) == nil && ResumenEnMarchaVista.nota(vacio, nombre: \.nombre) == nil)
    }

    @Test("Con la misma lectura, el Inventario e Inicio dicen los mismos encendidos y la misma memoria")
    func igualQueInicio() throws {
        var objeto = try Fixture.objeto("estado_app_exito")
        objeto["otros_programas"] = [["pid": 7, "ram_gib": 6.5, "programa": "llama-server", "modelo": NSNull(),
                                      "puertos": [18931], "de_brida": false] as [String: Any]]
        let estado = try JSONDecoder().decode(RespuestaEstadoApp.self, from: Fixture.datos(objeto))
        let enMarcha = ModelosEnMarcha(estado)
        let resumen = ResumenEnMarcha(enMarcha)
        let salud = EnsambladorSalud.construir(
            estado: estado, motores: try Fixture.decodificar(RespuestaMotores.self, "motores_exito"),
            harnesses: try Fixture.decodificar(RespuestaHarnesses.self, "harnesses_exito"),
            actividad: try Fixture.decodificar(RespuestaActividad.self, "actividad_exito"), disco: nil, vigilante: nil)
        let inicio = DatosPanel.construir(salud: salud, modelos: .leidos(estado.modelos.map { FilaModelo(modelo: $0, medicion: nil) }),
                                          pruebas: [], enMarcha: enMarcha)
        #expect(inicio.enMarcha == resumen && inicio.activos == resumen.encendidos.count)
        #expect(inicio.ramModelos == resumen.memoriaGib && resumen.memoriaGib > 6.5, "los de fuera de Brida también ocupan")
        let linea = ResumenEnMarchaVista.linea(resumen, paraModelosGib: 104)
        #expect(linea.replacing("\u{00A0}", with: " ")
            == "\(ResumenEnMarchaVista.titulo(resumen)) · \(resumen.memoria(paraModelosGib: 104) ?? "")")
        #expect(linea.split(separator: " ").count == 2, "solo se puede partir entre los modelos y su memoria: \(linea)")
    }
}

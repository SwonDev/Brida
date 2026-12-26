import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Taxonomía de modalidades", .estadoDePruebaPropio)
struct PresentacionModalidadTests {
    @Test("La taxonomía conserva las doce modalidades, su orden y sus iconos")
    func ordenIconosYEtiquetas() {
        #expect(ModalidadBrida.allCases.count == 13)
        #expect(ModalidadBrida.allCases.map(\.orden) == Array(0..<13))
        #expect(Set(ModalidadBrida.allCases.map(\.icono)).count == 13)
        #expect(ModalidadBrida.audio.icono == .modalidadAudio)
        #expect(ModalidadBrida.vector.icono == .modalidadVector)
        #expect(ModalidadBrida.allCases.map(\.titulo) == [
            "Texto", "Código", "Imagen", "Vídeo", "Audio/voz", "Audio", "Música",
            "Efectos de sonido", "Vectorial", "Búsqueda por significado", "Multimodal", "3D", "Otro"
        ])
    }

    @Test("Los alias convergen y las claves nuevas no se clasifican por su nombre")
    func aliasYDesconocidos() {
        #expect(ModalidadBrida.desdeClave(" audio ") == .audio)
        #expect(ModalidadBrida.desdeClave("audio_voz") == .audioVoz)
        #expect(ModalidadBrida.desdeClave("vector") == .vector)
        #expect(ModalidadBrida.desdeClave("IMAGE-TEXT-TO-TEXT") == .multimodal)
        #expect(ModalidadBrida.desdeClave("sfx") == .sfx)
        #expect(ModalidadBrida.desdeClave("sound-effects") == .sfx)
        #expect(PresentacionModalidad.titulo("sfx") == "Efectos de sonido")
        #expect(ModalidadBrida.desdeClave("plugin_especial") == nil)
        #expect(PresentacionModalidad.titulo("plugin_especial") == "Plugin especial")
        #expect(PresentacionModalidad.titulo(" ") == "Sin clasificar")
    }

    @Test("La codificación conserva la modalidad y el resto de datos guardados")
    func codificaYDecodificaDatosGuardadosSinPerderCampos() throws {
        let url = try #require(Bundle.module.url(forResource: "hf_ficha_exito", withExtension: "json")
            ?? Bundle.module.url(forResource: "hf_ficha_exito", withExtension: "json", subdirectory: "Fixtures"))
        let respuesta = try JSONDecoder().decode(RespuestaExplorar.self, from: Data(contentsOf: url))
        let original = try #require(respuesta.items.first)
        for (clave, modalidad) in [("audio", ModalidadBrida.audio), ("vector", .vector)] {
            var guardado = original
            guardado.modalidad = clave
            guardado.tarea = "task-no-documentada"
            let copia = try JSONDecoder().decode(ItemCatalogo.self, from: JSONEncoder().encode(guardado))
            #expect(copia.id == original.id)
            #expect(copia.formatos == original.formatos)
            #expect(copia.modalidad == clave)
            #expect(copia.tarea == "task-no-documentada")
            #expect(PresentacionArtefacto.tarea(copia.tarea) == "task-no-documentada")
            #expect(ModalidadBrida.desdeClave(copia.modalidad) == modalidad)
        }
    }

    @Test("El aviso de datos desactualizados no los llama datos de hoy")
    func avisoDesactualizadoNoAnunciaHoy() {
        var calendario = Calendar(identifier: .gregorian)
        calendario.timeZone = TimeZone(secondsFromGMT: 0)!
        let capturado = calendario.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 17, minute: 7))!
        let ahora = calendario.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 22, minute: 7))!
        let marca = MarcaFrescura(capturado: capturado, fuente: "fixture local", tipo: .archivoGuardado)
        let frase = marca.frasePendiente(ahora: ahora, calendario: calendario)
        let aviso = "Datos desactualizados. \(frase)"

        #expect(frase == "Datos de las 17:07 (hace 5 h).")
        #expect(!aviso.localizedLowercase.contains("hoy"))
    }

    @Test("La respuesta HF conserva y presenta la descripción vectorial")
    func descripcionVectorialVisible() throws {
        let url = try #require(Bundle.module.url(forResource: "hf_ficha_exito", withExtension: "json")
            ?? Bundle.module.url(forResource: "hf_ficha_exito", withExtension: "json", subdirectory: "Fixtures"))
        let respuesta = try JSONDecoder().decode(RespuestaExplorar.self, from: Data(contentsOf: url))
        let original = try #require(respuesta.items.first)
        var objeto = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        objeto["modalidad"] = "vector"
        objeto["tarea"] = "image-text-to-text"
        objeto["subtipo"] = "image-to-svg"
        objeto["descripcion"] = "Convierte imágenes en dibujos vectoriales (SVG) editables"

        let item = try JSONDecoder().decode(ItemCatalogo.self, from: JSONSerialization.data(withJSONObject: objeto))
        let ficha = PresentacionArtefacto.desde(item, proveedor: .hf)

        #expect(item.descripcion == "Convierte imágenes en dibujos vectoriales (SVG) editables")
        #expect(ficha.modalidad == "Vectorial")
        #expect(ficha.tarea == "Imagen a SVG")
        #expect(ficha.descripcion == "Convierte imágenes en dibujos vectoriales (SVG) editables")
    }

    @Test("La ficha muestra subtipo de audio y los formatos pasivos como no ejecutables")
    func presentaAudioYFormatosPasivos() {
        #expect(PresentacionArtefacto.tarea("text-to-speech", subtipo: "voz") == "Voz")
        #expect(PresentacionArtefacto.tarea("automatic-speech-recognition", subtipo: "transcripcion") == "Transcripción")
        #expect(PresentacionArtefacto.tarea("text-to-audio", subtipo: "musica") == "Música")
        #expect(PresentacionArtefacto.tarea("audio-to-audio", subtipo: "effects") == "Efectos de audio")
        #expect(PresentacionArtefacto.tarea("audio-to-audio", subtipo: "separation") == "Separación de audio")
        #expect(PresentacionArtefacto.tarea("audio-to-audio", subtipo: "enhancement") == "Mejora de audio")
        #expect(PresentacionArtefacto.tarea("image-text-to-text", subtipo: "image-to-svg") == "Imagen a SVG")
        #expect(PresentacionArtefacto.tarea("image-text-to-text", subtipo: "ocr") == "OCR")
        #expect(PresentacionArtefacto.formato("onnx") == "ONNX · Brida no lo ejecuta")
        #expect(PresentacionArtefacto.formato("tflite") == "TensorFlow Lite · Brida no lo ejecuta")
        #expect(PresentacionArtefacto.formato("mlxfn") == "MLX Function · Brida no lo ejecuta")
    }

    @Test("Audio genérico y vector no reciben destinos que la app no ofrece")
    func nuevasModalidadesSinDestino() {
        for modalidad in ["audio", "vector"] {
            #expect(ReglasObjetivoModelo.objetivos(modalidad: modalidad).isEmpty)
            #expect(ReglasObjetivoModelo.motivoSinDestino(modalidad: modalidad).contains("Brida no ofrece"))
        }
    }

    @Test("Filtro y recuentos mantienen aparte modalidades no reconocidas")
    func filtroYRecuentos() {
        let registros: [[String?]] = [["music", "musica", "3d"], ["music"], ["plugin", nil], ["audio"], ["sfx", "sound-effects"]]
        let recuentos = ModalidadBrida.recuentos(registros)
        #expect(recuentos[.musica] == 2)
        #expect(recuentos[.tresD] == 1)
        #expect(recuentos[.audio] == 1)
        #expect(recuentos[.sfx] == 1)
        #expect(recuentos[.otro] == 0)
        #expect(ModalidadBrida.coincide(clave: "music", con: .musica))
        #expect(ModalidadBrida.coincide(claves: ["audio", "sfx"], con: .sfx))
        #expect(ModalidadBrida.coincide(claves: ["video", "music"], con: .musica))
        #expect(!ModalidadBrida.coincide(clave: "plugin", con: .otro))
        #expect(ModalidadBrida.coincide(clave: nil, con: nil))
    }

    @Test("La fila de motor proyecta lo declarado sin duplicar alias ni ocultar claves nuevas")
    func modalidadesDeMotor() throws {
        let json = #"{"id":"motor-prueba","version_instalada":null,"version_disponible":null,"origen_oficial":null,"sha256":null,"estado":"no instalado","salud":null,"modelos_compatibles":[],"modalidades":["musica","music","3d","decision","plugin_nuevo"]}"#
        let motor = try JSONDecoder().decode(MotorCatalogo.self, from: Data(json.utf8))
        let fila = FilaMotor(motor)

        #expect(fila.modalidades == [.musica, .tresD])
        #expect(fila.modalidadesFueraTaxonomia == ["decision", "plugin_nuevo"])
        #expect(fila.etiquetasModalidad == ["Música", "3D", "Decisión", "Plugin nuevo"])
    }
}

@Suite("Estado y modalidad siguen el idioma activo", .estadoDePruebaPropio)
struct IdiomaDeFilasTests {
    @Test("Al cambiar de idioma no queda ningún texto en el anterior")
    func cambian() {
        var vistos: [Set<String>] = []
        for idioma in [SeleccionIdiomaApp.espanol, .ingles, .chinoSimplificado] {
            _ = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: idioma.rawValue), activar: true)
            vistos.append([PresentacionModalidad.titulo(nil), TextosZona02c.etiquetaCarga(.cargado),
                           TextosZona02c.etiquetaCarga(.parado)])
        }
        #expect(vistos.allSatisfy { $0.count == 3 })
        #expect(vistos[0].isDisjoint(with: vistos[1]) && vistos[1].isDisjoint(with: vistos[2]))
    }
}

import AppKit
import Foundation
@testable import GestorModelos
@testable import GestorModelosCore
import Testing

/// Buscar, filtrar, anotar, quitar y recuperar en lo guardado de X; y lo que se trae y se organiza sin pedirlo.
@Suite("X · la biblioteca de guardados", .estadoDePruebaPropio)
@MainActor
struct XGuardadosAvanzadosTests {
    private let carpeta = FileManager.default.temporaryDirectory.appending(path: "x-biblioteca-\(UUID().uuidString)")
    private var archivo: URL { carpeta.appending(path: "guardados.json") }

    private static func captura(_ n: Int, _ texto: String, autor: String = "uno", enlaces: [String] = [], medios: [String] = [], fecha: Date? = nil,
                                cita: CitaX? = nil) -> CapturaX {
        var raiz = PublicacionX(usuario: autor, identificador: "\(n)", urlCanonica: "https://x.com/\(autor)/status/\(n)", texto: texto, fecha: fecha,
                                medios: medios.compactMap(URL.init(string:)), enlaces: enlaces.compactMap(URL.init(string:)).map { EnlaceX(url: $0, acortado: false) })
        raiz.cita = cita
        return CapturaX(raiz: raiz, respuestas: [], paginaOrigen: "https://x.com", versionSelectores: "prueba")
    }

    private func modelo(_ capturas: [CapturaX], deshacer: PilaDeshacer = PilaDeshacer(), porSignificado: ModeloX.PorSignificado? = nil) async throws -> ModeloX {
        let almacen = AlmacenColeccionesX(archivo: archivo)
        _ = try await almacen.guardarLote(capturas, origen: .marcadorX)
        let modelo = ModeloX(almacen: almacen, categorias: AlmacenCategoriasX(archivo: carpeta.appending(path: "categorias.json")),
                             duracionAviso: .seconds(3600), deshacer: deshacer, porSignificado: porSignificado)
        await modelo.cargar()
        return modelo
    }

    private func numeros(_ modelo: ModeloX) -> Set<String> { Set(modelo.filtrados.map(\.raiz.identificador)) }

    @Test("Se busca por todas las palabras, en cualquier orden, sin tildes y también en lo citado y en los enlaces")
    func porPalabras() async throws {
        let cita = try #require(CitaX(url: "https://x.com/otro/status/9", texto: "Compilador nuevo"))
        let modelo = try await modelo([Self.captura(1, "Rápida inferencia en un Mac"), Self.captura(2, "Inferencia lenta"),
                                       Self.captura(3, "Mira esto", cita: cita), Self.captura(4, "Otro", enlaces: ["https://github.com/anomalyco/blood"]),
                                       Self.captura(5, "用大模型写代码")])
        defer { borrar() }
        for (consulta, esperadas) in [("mac rapida", ["1"]), ("INFERENCIA", ["1", "2"]), ("compilador", ["3"]), ("anomalyco blood", ["4"]),
                                      ("模型", ["5"]), ("ferencia", []), ("infer mac lenta", [])] as [(String, Set<String>)] {
            modelo.consulta = consulta
            #expect(numeros(modelo) == esperadas, "\(consulta)")
        }
    }

    @Test("Lo que se parece va detrás de lo que casa, sin repetirse, y se sigue hasta compararlo todo")
    func porSignificado() async throws {
        let pasos = PasosSignificado()
        let modelo = try await modelo([Self.captura(1, "Voz clonada"), Self.captura(2, "Imitar a un locutor")], porSignificado: { _ in await pasos.dar() })
        defer { borrar() }
        let ids = Dictionary(uniqueKeysWithValues: modelo.elementos.map { ($0.raiz.identificador, $0.id) })
        await pasos.poner([ParecidasX(ids: [], faltan: 5), ParecidasX(ids: [ids["1"]!, ids["2"]!], faltan: 0)])
        modelo.consulta = "voz"
        await modelo.buscarPorSignificado()
        #expect(modelo.filtrados.map(\.raiz.identificador) == ["1", "2"])
        #expect(modelo.grupos.last?.id == ModeloX.grupoParecidas)
        #expect(await pasos.quedan == 0)
        modelo.consulta = "vo"
        #expect(numeros(modelo) == ["1"], "lo de otra consulta no se queda")
    }

    @Test("Solo se da por parecido lo que está cerca de lo mejor")
    func corte() {
        let ids = (0..<4).map { _ in UUID() }
        #expect(ParecidasX.de([(ids[0], 0.84), (ids[1], 0.78), (ids[2], 0.70), (ids[3], 0.5)]) == [ids[0], ids[1]])
        #expect(ParecidasX.de([(ids[0], 0.67)]).isEmpty)
    }

    @Test("Los filtros suman dentro de cada clase y se cruzan entre clases")
    func filtros() async throws {
        let modelo = try await modelo([
            Self.captura(1, "a", autor: "ana", enlaces: ["https://github.com/a/b"], fecha: .now),
            Self.captura(2, "b", autor: "luis", medios: ["https://pbs.twimg.com/media/x?format=jpg&name=small"], fecha: .now.addingTimeInterval(-90 * 86_400)),
            Self.captura(3, "c", autor: "eva", medios: ["https://pbs.twimg.com/ext_tw_video_thumb/1/pu/img/v.jpg"]),
        ])
        defer { borrar() }
        modelo.filtros.autores = ["ana", "luis"]
        #expect(numeros(modelo) == ["1", "2"])
        modelo.filtros.contenido = [.imagen]
        #expect(numeros(modelo) == ["2"])
        modelo.filtros = FiltrosX(contenido: [.video])
        #expect(numeros(modelo) == ["3"])
        modelo.filtros = FiltrosX(plazo: .mes)
        #expect(numeros(modelo) == ["1"], "sin fecha de publicación no se sabe si entra")
        modelo.filtros = FiltrosX(sinCategoria: true)
        #expect(numeros(modelo) == ["2", "3"])
        #expect(modelo.recuentos.sinCategoria == 2 && modelo.recuentos.contenido[.repositorio] == 1)
    }

    @Test("Lo quitado se recupera con ⌘Z y no vuelve con los marcadores hasta que se pide")
    func quitar() async throws {
        let pila = PilaDeshacer()
        let modelo = try await modelo((1...3).map { Self.captura($0, "n\($0)") }, deshacer: pila)
        defer { borrar() }
        let ids = Set(modelo.elementos.filter { $0.raiz.identificador != "3" }.map(\.id))
        modelo.seleccion = ids
        await modelo.quitar(ids)
        #expect(numeros(modelo) == ["3"] && modelo.aviso == .quitadas(2) && modelo.seleccion.isEmpty)
        let almacen = AlmacenColeccionesX(archivo: archivo)
        #expect(try await almacen.guardarLote([Self.captura(1, "n1")], origen: .marcadorX).quitadas == 1)
        await modelo.recuperarQuitadas()
        #expect(numeros(modelo) == ["1", "2", "3"] && Set(modelo.elementos.map(\.id)).isSuperset(of: ids))
        await modelo.quitar(ids)
        #expect(await modelo.quitadas() == 2)
        #expect(await modelo.dejarVolverQuitadas() == nil)
        #expect(try await almacen.guardarLote([Self.captura(1, "n1")], origen: .marcadorX).nuevas == 1)
    }

    @Test("Guardar a mano algo quitado lo trae de vuelta")
    func quitadaAMano() async throws {
        let modelo = try await modelo([Self.captura(1, "n1")])
        defer { borrar() }
        await modelo.quitar(Set(modelo.elementos.map(\.id)))
        await modelo.guardarEnlaces(de: "https://x.com/uno/status/1")
        #expect(modelo.elementos.count == 1)
        #expect(await modelo.quitadas() == 0)
    }

    @Test("La nota se guarda en la versión 7, se encuentra y sobrevive a otra lectura del modelo; sin nada nuevo, el archivo no sube")
    func nota() async throws {
        let modelo = try await modelo([Self.captura(1, "n1")])
        defer { borrar() }
        #expect(try version() == 6)
        let suya = try #require(modelo.elementos.first)
        #expect(await modelo.anotar(suya, "  Probar en el portátil ") == nil)
        #expect(try version() == 7)
        modelo.consulta = "portatil"
        #expect(modelo.filtrados.first?.marcador?.nota == "Probar en el portátil")
        let almacen = AlmacenColeccionesX(archivo: archivo)
        var analizado = suya
        analizado.marcador = MarcadorBridaX.nuevo(ahora: .now)
        analizado.marcador?.tema = .motores
        _ = try await almacen.guardarAnalisis([analizado])
        #expect(try await almacen.todos().first?.marcador?.nota == "Probar en el portátil")
        #expect(await modelo.anotar(suya, " ") == nil)
        #expect(modelo.elementos.first?.marcador?.nota == nil)
    }

    private func version() throws -> Int? {
        (try JSONSerialization.jsonObject(with: Data(contentsOf: archivo)) as? [String: Any])?["version"] as? Int
    }

    @Test("Favorita y etiquetas se guardan, filtran, se deshacen y otra lectura del modelo no las pisa")
    func favoritaYEtiquetas() async throws {
        let pila = PilaDeshacer()
        let modelo = try await modelo([Self.captura(1, "a"), Self.captura(2, "b"), Self.captura(3, "c")], deshacer: pila)
        defer { borrar() }
        let ids = Dictionary(uniqueKeysWithValues: modelo.elementos.map { ($0.raiz.identificador, $0.id) })
        let (uno, dos) = (try #require(ids["1"]), try #require(ids["2"]))
        #expect(await modelo.destacar([uno, dos], true) == nil)
        #expect(await modelo.etiquetar([uno], poner: ["blood", "rune"]) == nil)
        modelo.filtros.soloFavoritas = true
        #expect(numeros(modelo) == ["1", "2"])
        modelo.filtros.etiquetas = ["rune"]
        #expect(numeros(modelo) == ["1"])

        // Lo que propone el modelo al volver a leer.
        let almacen = AlmacenColeccionesX(archivo: archivo)
        var analizado = try #require(try await almacen.todos().first { $0.id == uno })
        analizado.marcador = MarcadorBridaX.nuevo(ahora: .now)
        analizado.marcador?.etiquetas = ["otra"]
        _ = try await almacen.guardarAnalisis([analizado])
        let guardado = try #require(try await almacen.todos().first { $0.id == uno }?.marcador)
        #expect(guardado.etiquetas == ["blood", "rune"] && guardado.favorita)

        _ = await pila.deshacer()
        #expect(modelo.elementos.first { $0.id == uno }?.marcador?.etiquetas.isEmpty != false)
        _ = await pila.deshacer()
        modelo.filtros = FiltrosX()
        #expect(modelo.elementos.allSatisfy { $0.marcador?.favorita != true })
    }

    @Test("Recuperar devuelve justo lo último que se quitó, aunque después se haya hecho otra cosa, y no se deshace dos veces")
    func recuperaLoQuitado() async throws {
        let pila = PilaDeshacer()
        let modelo = try await modelo([Self.captura(1, "a"), Self.captura(2, "b")], deshacer: pila)
        defer { borrar() }
        let uno = try #require(modelo.elementos.first { $0.raiz.identificador == "1" }).id
        await modelo.quitar([uno])
        #expect(await modelo.destacar(Set(modelo.elementos.map(\.id)), true) == nil)
        await modelo.recuperarQuitadas()
        #expect(numeros(modelo) == ["1", "2"])
        #expect(modelo.elementos.first { $0.raiz.identificador == "2" }?.marcador?.favorita == true, "lo otro sigue hecho")
        _ = await pila.deshacer()
        #expect(numeros(modelo) == ["1", "2"])
    }

    @Test("Solo se guarda lo copiado en Brida, y solo si es entero el enlace de una publicación")
    func alVuelo() throws {
        let portapapeles = NSPasteboard(name: NSPasteboard.Name("brida-prueba-\(UUID().uuidString)"))
        defer { portapapeles.releaseGlobally() }
        func copiar(_ texto: String) { portapapeles.clearContents(); portapapeles.setString(texto, forType: .string) }
        var delante = true
        let captura = CapturaAlVueloX(defaults: DefaultsDePrueba.nuevo(), portapapeles: portapapeles, delante: { delante })
        copiar("https://x.com/a/status/1")
        captura.empezar()
        #expect(captura.mirar() == nil, "lo de antes no cuenta")
        copiar("https://x.com/a/status/2?s=20")
        #expect(captura.mirar() == "https://x.com/a/status/2")
        #expect(captura.mirar() == nil)
        copiar("mira https://x.com/a/status/3")
        #expect(captura.mirar() == nil)
        delante = false
        copiar("https://x.com/a/status/4")
        #expect(captura.mirar() == nil)
        delante = true
        #expect(captura.mirar() == nil, "se copió en otra app")
        captura.activa = false
        copiar("https://x.com/a/status/5")
        #expect(captura.mirar() == nil)
    }

    @MainActor
    private final class PaginaSuelta: PaginaPublicacionX {
    var turno = 0
        var libre = true, apartada = false, datos: Data?, abiertas: [String] = []
        func abrirPublicacion(_ clave: String) { abiertas.append(clave) }
        func apartar() { apartada = true }
        func capturar(_ identificador: String) async -> Data? { datos }
        func importacionTerminada() { apartada = false }
        func irAInicio() {}
    }

    @Test("De un enlace suelto se traen después el texto y el hilo; lo que X no enseña no se intenta dos veces")
    func completa() async throws {
        defer { borrar() }
        let almacen = AlmacenColeccionesX(archivo: archivo)
        _ = try await almacen.guardarLote([try #require(CapturaX(enlace: "https://x.com/uno/status/5"))], origen: .enlaceCopiado)
        let pagina = PaginaSuelta()
        func publicacion(_ id: Int, _ texto: String) -> [String: Any] {
            ["url": "https://x.com/uno/status/\(id)", "usuario": "uno", "texto": texto, "medios": [], "enlaces": []]
        }
        let completador = CompletadorX(pagina: pagina, almacen: almacen, pausa: .zero, plazo: .milliseconds(30))
        let suelto = try #require(try await almacen.todos().first)
        #expect(await completador.leer(suelto) == .noAparece)
        #expect(completador.completar([suelto]) == nil)
        pagina.datos = try JSONSerialization.data(withJSONObject: [
            "version": "x", "paginaOrigen": "https://x.com/uno/status/5", "diagnostico": ["articulos": 2, "conPermalink": 2],
            "publicaciones": [publicacion(5, "Principio"), publicacion(6, "y sigue")]] as [String: Any])
        #expect(await completador.leer(suelto) == .leida(nuevos: 1))
        let leido = try #require(try await almacen.todos().first)
        #expect(leido.raiz.texto == "Principio" && leido.respuestas.map(\.texto) == ["y sigue"] && !pagina.apartada)
    }

    @Test("Con cientos sin categoría, el modelo lee una muestra de toda la lista")
    func muestra() {
        let elementos = (0..<500).map { n in
            ElementoX(id: UUID(), clave: "\(n)", coleccion: "", raiz: Self.captura(n, String(repeating: "texto ", count: 40)).raiz, respuestas: [],
                      procedencia: ProcedenciaX(origen: .marcadorX, capturadaEn: .now, paginaOrigen: "https://x.com", versionSelectores: "x"))
        }
        let (texto, leidas) = OrganizadorX.mensaje(elementos, hechas: [])
        #expect(leidas < 500 && leidas > 20 && texto.utf8.count < 20_000)
        let muestra = OrganizadorX.muestra(elementos).compactMap { Int($0.clave) }
        #expect(muestra.first == 0 && (muestra.last ?? 0) > 480 && Set(muestra).count == muestra.count)
    }

    @Test("Lo leído en X se guarda con lo que su autor siguió escribiendo, y no con las respuestas de otros")
    func guardaLoLeido() async throws {
        let modelo = try await modelo([])
        defer { borrar() }
        let sigue = Self.captura(2, "b").raiz, ajena = Self.captura(3, "c", autor: "otro").raiz, tarde = Self.captura(4, "d").raiz
        await modelo.guardar(CapturaX(leida: Self.captura(1, "a").raiz, despues: [sigue, ajena, tarde]))
        #expect(modelo.elementos.first?.publicaciones.map(\.identificador) == ["1", "2"])
        #expect(modelo.ultimaGuardada == modelo.elementos.first?.id && modelo.aviso == .guardado)
    }

    @Test("Con cinco mil guardadas, filtrar y buscar sigue siendo inmediato")
    func miles() async throws {
        let modelo = try await modelo((1...5_000).map { Self.captura($0, "Publicación número \($0) sobre \($0.isMultiple(of: 7) ? "blood" : "otra cosa")", autor: "autor\($0 % 90)") })
        defer { borrar() }
        #expect(modelo.elementos.count == 5_000)
        let reloj = ContinuousClock()
        let tardado = reloj.measure {
            modelo.consulta = "blood"
            #expect(modelo.filtrados.count == 714)
            modelo.filtros.autores = ["autor0"]
            _ = modelo.filtrados.count
        }
        // Holgado a propósito: la suite entera corre a la vez y en modo de depuración.
        #expect(tardado < .seconds(2), "\(tardado)")
    }

    @Test("Completar una que se acaba de quitar no la devuelve")
    func completarQuitada() async throws {
        let almacen = AlmacenColeccionesX(archivo: archivo)
        _ = try await almacen.guardar(Self.captura(1, "corto"))
        let id = try #require(try await almacen.todos().first?.id)
        #expect(try await almacen.completar(Self.captura(1, "corto y con lo que faltaba")) != nil)
        try await almacen.eliminar(id)
        #expect(try await almacen.completar(Self.captura(1, "otra vez")) == nil)
        #expect(try await almacen.todos().isEmpty)
        #expect(try await almacen.quitadas() == 1)
    }

    @Test("Las que se quitaron en X se señalan sin tocarlas; las más antiguas que X no enseña, no")
    func contrastar() async throws {
        let almacen = AlmacenColeccionesX(archivo: archivo)
        _ = try await almacen.guardarLote((1...4).map { Self.captura($0, "n\($0)") }, origen: .marcadorX)
        _ = try await almacen.guardar(Self.captura(9, "a mano"))
        #expect(try await almacen.contrastar(con: ["1", "3"]) == 1)
        func fuera() async throws -> [String] { try await almacen.todos().filter { $0.fueraDeX == true }.map(\.raiz.identificador) }
        #expect(try await fuera() == ["2"])
        #expect(try await almacen.contrastar(con: ["1", "2", "3", "4"]) == 0)
        #expect(try await fuera().isEmpty)
        #expect(try await almacen.contrastar(con: []) == 0)

        _ = try await almacen.contrastar(con: ["1", "3"])
        _ = try await almacen.guardarLote([Self.captura(2, "n2")], origen: .marcadorX)
        #expect(try await fuera().isEmpty, "la han vuelto a marcar en X")
        #expect(try await almacen.todos().count == 5)
    }

    @Test("Lo guardado en Descubrir está en Repositorios y enlaces, sin repetir lo que ya nombra una publicación")
    func hallazgosEnEnlaces() async throws {
        let modelo = try await modelo([Self.captura(1, "mira", enlaces: ["https://github.com/ana/uno"])])
        func h(_ ruta: String, _ clase: DescubiertoX.Clase = .repositorio, _ decision: String? = "guardado") throws -> DescubiertoX.Hallazgo {
            .init(id: ruta, clase: clase, titulo: ruta, descripcion: "algo", enlace: try #require(URL(string: "https://\(ruta)")), fuente: "GitHub",
                  datos: .init(estrellas: 7), interes: "Blood", decision: decision)
        }
        let recursos = RecursoX.de(modelo.elementos, y: [try h("github.com/ana/uno"), try h("github.com/ana/dos"), try h("github.com/ana/tres", .repositorio, nil),
                                                         try h("x.com/ana/status/3", .publicacion)])
        #expect(recursos.map(\.nombre) == ["ana/uno", "ana/dos"])
        #expect(recursos.map(\.publicaciones.count) == [1, 0] && recursos.allSatisfy { $0.hallazgo != nil && $0.estrellas == 7 })
    }

    @Test("Cada vez que se organiza se enseña otra parte de la lista")
    func muestraRota() async throws {
        let modelo = try await modelo((1...400).map { Self.captura($0, "publicación \($0)") })
        let (una, otra) = (OrganizadorX.muestra(modelo.elementos), OrganizadorX.muestra(modelo.elementos, vuelta: 1))
        #expect(una.count == otra.count && Set(una.map(\.id)).isDisjoint(with: otra.map(\.id)))
    }

    @Test("La cita que no es de X o no dice nada no se guarda")
    func cita() {
        #expect(CitaX(url: "https://example.com/a/status/1", texto: "hola") == nil)
        #expect(CitaX(url: "https://x.com/a/status/1", texto: "  ") == nil)
        #expect(CitaX(url: "https://twitter.com/a/status/1?s=20", texto: " hola ")?.urlCanonica == "https://x.com/a/status/1")
    }

    @Test("Mover y poner en una categoría varias a la vez se deshace de una vez")
    func enLote() async throws {
        let pila = PilaDeshacer()
        let modelo = try await modelo((1...3).map { Self.captura($0, "n\($0)") }, deshacer: pila)
        defer { borrar() }
        let ids = Set(modelo.elementos.map(\.id))
        #expect(await modelo.mover(ids, a: "Leer") == nil)
        #expect(modelo.colecciones.map(\.nombre) == ["Leer"])
        await pila.deshacer()
        #expect(modelo.colecciones.map(\.nombre) == [ColeccionX.porOmision])
        let rust = try #require(modelo.categorias.first { $0.nombre == "Rust" })
        #expect(await modelo.poner(ids, en: rust.id, true) == nil)
        #expect(modelo.cuenta(rust.id) == 3)
        await pila.deshacer()
        #expect(modelo.cuenta(rust.id) == 0)
    }

    @Test("Copiar «git clone» solo vale para un repositorio, sin nada que el terminal pueda entender como otra orden")
    func clonar() {
        func orden(_ texto: String) -> String? { URL(string: texto).flatMap(VistaFichaMarcadorX.ordenDeClonar) }
        #expect(orden("https://github.com/anomalyco/blood") == "git clone https://github.com/anomalyco/blood.git")
        #expect(orden("https://github.com/a/b.git/") == "git clone https://github.com/a/b.git")
        for mala in ["https://github.com/a/b;rm%20-rf", "https://github.com/a/b%0Arm", "https://github.com/a/--upload-pack=x", "https://github.com/a",
                     "https://github.com/a/b/issues", "http://github.com/a/b", "https://github.com.malo.example/a/b", "https://github.com/a/$(id)"] {
            #expect(orden(mala) == nil, "\(mala)")
        }
    }

    @Test("Lo exportado se puede volver a leer, y una hoja de cálculo no ejecuta lo que escribió un desconocido")
    func exportar() async throws {
        let modelo = try await modelo([Self.captura(1, "=HYPERLINK(\"malo\")\n# título, con \"comillas\"", enlaces: ["https://github.com/a/b"])])
        defer { borrar() }
        let categorias = [modelo.elementos[0].id: ["Blood"]]
        let csv = String(decoding: try ExportacionX.csv.datos(modelo.elementos, categorias: categorias), as: UTF8.self)
        #expect(csv.contains("\"'=HYPERLINK(\"\"malo\"\")") && csv.contains("\"Blood\""))
        let json = try #require(try JSONSerialization.jsonObject(with: ExportacionX.json.datos(modelo.elementos, categorias: categorias)) as? [[String: String]])
        #expect(json[0]["texto"]?.hasPrefix("=HYPERLINK") == true && json[0]["enlaces"] == "https://github.com/a/b")
        let markdown = String(decoding: try ExportacionX.markdown.datos(modelo.elementos, categorias: categorias), as: UTF8.self)
        #expect(markdown.contains("> \\# título") && markdown.contains("(https://x.com/uno/status/1)"))
    }

    @Test("Las categorías que propone el modelo se limpian, no repiten las hechas y no se crean sin marcarlas")
    func organizar() async throws {
        let modelo = try await modelo((1...3).map { Self.captura($0, "Receta de pan número \($0)") } + [Self.captura(4, "Escrito en Blood")])
        defer { borrar() }
        let respuesta = #"{"categorias":[{"nombre":"Cocina","pistas":["receta","pan"]},{"nombre":"BLOOD","pistas":["pan"]},{"nombre":"Vacía","pistas":["zzz"]},{"nombre":"","pistas":["pan"]}]}"#
        let analizador = AnalizadorGuardadosX(almacen: AlmacenColeccionesX(archivo: archivo), generar: { _, sistema, mensaje in
            #expect(sistema.contains("no lo hagas") && mensaje.contains("Receta de pan") && !mensaje.contains("Escrito en"))
            return try JSONDecoder().decode(RespuestaTextoEstudio.self, from: JSONSerialization.data(withJSONObject: ["version_contrato": 1, "estado": "ok", "texto": respuesta]))
        })
        let organizador = OrganizadorCategoriasX()
        await organizador.proponer(para: modelo, con: analizador).value
        #expect(organizador.estado == .fallo(TextosZona02e.t("x.organizar.sin-modelo")))
        analizador.modelos(ModelosEnMarcha(capturado: .now, modelos: [ModeloEnMarcha(
            id: "m", nombre: "M", motor: "splash", memoriaGib: 20, contexto: nil, desde: nil, trabajando: false, instancias: [], puerto: 8790)]))
        await organizador.proponer(para: modelo, con: analizador).value
        guard case let .propuestas(propuestas) = organizador.estado else { Issue.record("\(organizador.estado)"); return }
        #expect(propuestas.map(\.categoria.nombre) == ["Cocina"] && propuestas[0].elementos.count == 3)
        #expect(!modelo.categorias.contains { $0.nombre == "Cocina" })
        #expect(await organizador.crear(en: modelo) == nil)
        #expect(modelo.categorias.last?.nombre == "Cocina" && modelo.recuentos.sinCategoria == 0)
    }

    @Test("El filtro de autores enseña a los que más salen, a los elegidos y a los que se buscan")
    func autores() {
        let todos = (1...20).map { ModeloX.Autor(usuario: "a\($0)", recuento: $0) }
        #expect(FiltrosPanelX.autores(todos, buscado: "", elegidos: ["a1"]).map(\.usuario) == ["a1"] + (13...20).reversed().map { "a\($0)" })
        #expect(FiltrosPanelX.autores(todos, buscado: "@A12", elegidos: []).map(\.usuario) == ["a12"])
    }

    @Test("Con ⇧ se marca todo el tramo, hacia arriba o hacia abajo")
    func tramo() {
        let ids = (0..<5).map { _ in UUID() }
        #expect(VistaXGuardados.tramo(ids, desde: ids[3], hasta: ids[1]) == Set(ids[1...3]))
        #expect(VistaXGuardados.tramo(ids, desde: UUID(), hasta: ids[1]) == [ids[1]])
    }

    private func borrar() { try? FileManager.default.removeItem(at: carpeta) }
}

private actor PasosSignificado {
    private var pasos: [ParecidasX] = []
    var quedan: Int { pasos.count }
    func poner(_ nuevos: [ParecidasX]) { pasos = nuevos }
    func dar() -> ParecidasX? { pasos.isEmpty ? nil : pasos.removeFirst() }
}

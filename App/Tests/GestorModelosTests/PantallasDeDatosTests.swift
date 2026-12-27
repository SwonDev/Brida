//
//  PantallasDeDatosTests.swift — las pantallas con datos dicen la verdad y se leen
//
//  Almacenamiento, Uso, Inicio, la ficha en su ventana, Programas y lo que caduca: qué se cuenta, con qué palabras y
//  con qué contraste, en todos los estilos.
//

import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Pantallas con datos", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct PantallasDeDatosTests {
    private typealias Tokens = ContrasteTokensTests

    private func enCadaEstilo(_ cuerpo: (TemaBrida, Bool, EnvironmentValues) -> Void) {
        let previo = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = previo }
        for tema in TemaBrida.allCases {
            TemaActivo.compartido.aspecto = AspectoBrida(tema: tema)
            for oscuro in [false, true] {
                var entorno = EnvironmentValues()
                entorno.colorScheme = oscuro ? .dark : .light
                cuerpo(tema, oscuro, entorno)
            }
        }
    }

    private func rgb(_ color: Color, _ entorno: EnvironmentValues) -> Tokens.RGB {
        let c = color.resolve(in: entorno)
        return .init(Double(c.red), Double(c.green), Double(c.blue))
    }

    private func distancia(_ a: Tokens.RGB, _ b: Tokens.RGB) -> Double {
        let d = a - b
        return (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot()
    }

    // MARK: Uso

    @Test("Una hora con sesenta mil peticiones no esconde otra con seiscientas", arguments: [1, 3, 12, 600, 67_099, 4_000_000])
    func escalaDelCalor(maximo: Int) {
        let escala = EscalaCalor(maximo: maximo)
        #expect(escala.nivel(0) == 0 && escala.intensidad(0) == 0)
        #expect(escala.nivel(1) == 1, "una sola petición ya se ve")
        #expect(escala.intensidad(1) >= 0.3)
        #expect(escala.nivel(maximo) == escala.niveles)
        #expect(escala.intensidad(escala.niveles) == 1)
        #expect(escala.cortes == escala.cortes.sorted() && Set(escala.cortes).count == escala.cortes.count)
        #expect((1...max(1, escala.niveles)).map(escala.rotulo).allSatisfy { !$0.isEmpty })
        if maximo == 67_099 { #expect(escala.nivel(600) >= 2 && escala.nivel(600) < escala.niveles) }
    }

    @Test("Sin peticiones no hay escala que explicar")
    func escalaVacia() {
        #expect(EscalaCalor(maximo: 0).niveles == 0)
    }

    @Test("Cada paso del mapa de calor se separa de la caja y del siguiente en todos los estilos")
    func pasosDistinguibles() {
        let escala = EscalaCalor(maximo: 67_099)
        enCadaEstilo { tema, oscuro, entorno in
            let tonos = ([0.0] + (1...escala.niveles).map(escala.intensidad)).map { rgb(EscalaAcento.color($0), entorno) }
            for (uno, otro) in zip(tonos, tonos.dropFirst()) {
                #expect(distancia(uno, otro) >= 0.05, "\(tema.rawValue) \(oscuro ? "oscuro" : "claro"): \(distancia(uno, otro))")
            }
        }
    }

    @Test("En Uso cada modelo sale una vez, de más a menos, y suma lo de todos sus motores")
    func rankingDeModelos() throws {
        let uso = try Fixture.decodificar(RespuestaUso.self, "uso_exito")
        let ranking = UsoDeModelo.ranking(uso)
        #expect(!ranking.isEmpty)
        #expect(Set(ranking.map(\.id)).count == ranking.count)
        #expect(ranking.map(\.peticiones) == ranking.map(\.peticiones).sorted(by: >))
        let sumadas = ranking.reduce(0) { $0 + $1.peticiones }, leidas = uso.filas.reduce(0) { $0 + $1.peticiones }
        #expect(sumadas == leidas)
        #expect(UsoDeModelo.ranking(nil).isEmpty)
    }

    @Test("«Hoy» no cuenta lo de anoche, y «7 días» son esos siete")
    func soloLosDiasAnunciados() throws {
        var calendario = Calendar(identifier: .gregorian)
        calendario.timeZone = try #require(TimeZone(identifier: "Europe/Madrid"))
        let ahora = try #require(MarcaFrescura.parsear("2026-11-24T01:00:00+01:00"))
        let modelo = try #require(try Fixture.decodificar(RespuestaUso.self, "uso_exito").filas.first)
        let filas = try ["2026-11-17T01", "2026-11-18T00", "2026-11-23T23", "2026-11-24T00"].map { periodo in
            var objeto = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(modelo)) as? [String: Any])
            objeto["periodo"] = periodo
            return try JSONDecoder().decode(FilaUso.self, from: JSONSerialization.data(withJSONObject: objeto))
        }
        func quedan(_ dias: Int) -> [String] {
            UsoDatos.delRango(filas, dias: dias, ahora: ahora, calendario: calendario).map(\.periodo)
        }
        #expect(quedan(1) == ["2026-11-24T00"])
        #expect(quedan(7) == ["2026-11-18T00", "2026-11-23T23", "2026-11-24T00"])
        let deAnoche = UsoDatos.delRango(Array(filas.dropLast()), dias: 1, ahora: ahora, calendario: calendario)
        #expect(UsoDatos.fase(.listo, filas: deAnoche) == .vacio, "sin nada hoy no se enseñan cifras a cero")
        #expect(UsoDatos.fase(.listo, filas: filas) == .listo && UsoDatos.fase(.cargando, filas: []) == .cargando)
        #expect(!UsoDatos.motivoVacio(dias: 1).contains("1"))
    }

    @Test("Lo creado en el Estudio dice el modelo por su nombre y el tiempo como se habla")
    func creacionesConNombre() {
        let fila = FilaDesgloseEstudio(modalidad: .imagen, recuento: 48,
                                       modelos: ["diffusion_models/huggingface/qwen_image_2.1_int8_convrot.safetensors"],
                                       bytes: 39_000_000, duracionS: 4_924.8)
        #expect(fila.textoModelos == "Qwen Image 2.1")
        #expect(fila.textoDuración.contains("22") && !fila.textoDuración.contains(","), "\(fila.textoDuración)")
    }

    // MARK: Programas

    @Test("Un programa sin instalar lleva un solo botón; los detalles los abre su fila")
    func unBotonPorPrograma() async throws {
        let programa = try #require(CatalogoHarnesses.buscar(id: "opencode"))
        let escena = EscenaArbol(FilaProgramaCatalogo(harness: programa, version: nil, abierta: false, instalar: {}, ocupada: false,
                                                      instalando: false, alternarDetalle: {}), ancho: 600, alto: 80)
        defer { escena.cerrar() }
        #expect(await escena.esperar(5) { escena.textos.contains { $0.contains(programa.nombre) } })
        let botones = escena.descendientes().filter { EscenaArbol.texto($0, "accessibilityRole") == "AXButton" }
            .compactMap { EscenaArbol.texto($0, "accessibilityLabel") }
        #expect(Set(botones) == [programa.nombre, TextosZona02c.t("harness.instalar-cual", programa.nombre)], "\(botones)")
    }

    // MARK: Almacenamiento

    @Test("El rótulo de cada bloque del mapa se lee sobre su tono y los tonos no se confunden, en todos los estilos")
    func tonosDelMapa() {
        enCadaEstilo { tema, oscuro, entorno in
            let tonos = (0..<5).map { MapaAlmacenamiento.relleno($0) }
            for tono in tonos {
                let razon = Tokens.razon(rgb(MapaAlmacenamiento.rotulo(sobre: tono, en: entorno), entorno), rgb(tono, entorno))
                #expect(razon >= 4.5, "\(tema.rawValue) \(oscuro ? "oscuro" : "claro"): \(razon)")
            }
            for (uno, otro) in zip(tonos, tonos.dropFirst()) {
                #expect(distancia(rgb(uno, entorno), rgb(otro, entorno)) >= 0.05, "\(tema.rawValue) \(oscuro ? "oscuro" : "claro")")
            }
        }
    }

    private func elemento(_ id: String, tipo: String = "descarga_a_medias", ruta: String, bytes: Int? = 10,
                          motivoNo: String? = nil) throws -> ElementoLimpiezaContrato {
        var objeto: [String: Any] = ["id": id, "tipo": tipo, "ruta": ruta, "ejecutable": motivoNo == nil]
        objeto["bytes"] = bytes
        objeto["motivo_no_ejecutable"] = motivoNo
        return try JSONDecoder().decode(ElementoLimpiezaContrato.self, from: JSONSerialization.data(withJSONObject: objeto))
    }

    @Test("Nueve descargas a medias del mismo modelo son una línea, y no se pierde ni un archivo")
    func agrupaPorModelo() throws {
        let hy4 = try (0..<9).map { try elemento("h\($0)", ruta: "hub/models--Org--Hy4-Flash/blobs/\($0).incomplete", bytes: $0 + 1) }
        let otro = try elemento("q", ruta: "hub/models--Org--Qwen4-8B/blobs/z.incomplete", bytes: 500)
        let vivo = try elemento("v", ruta: "hub/models--Org--Hy4-Flash/blobs/v.incomplete", motivoNo: "se está descargando")
        let grupos = GrupoLimpieza.agrupar(hy4 + [vivo, otro])
        #expect(grupos.map { $0.elementos.count } == [1, 9, 1])
        #expect(grupos[0].primero.id == "q", "lo que más ocupa, primero")
        #expect(grupos[1].bytes == 45)
        #expect(!grupos[2].ejecutable, "lo que se está descargando no se mezcla con lo que se puede quitar")
        #expect(Set(grupos.flatMap(\.elementos).map(\.id)).count == 11)
        #expect(try GrupoLimpieza.agrupar([elemento("s", ruta: "hub/models--Org--X/y", bytes: nil)]).first?.bytes == nil,
                "sin tamaño conocido no se dice cero")
    }

    @Test("Dentro de un bloque del mapa cada modelo sale una vez y la suma es la del bloque")
    func dentroDelBloque() throws {
        let entradas = PresentacionMapa.entradas(try Fixture.decodificar(RespuestaAlmacenamiento.self, "almacenamiento_real"))
        for bloque in PresentacionMapa.bloques(entradas, eje: .modalidad) {
            let suyas = MapaAlmacenamiento.porModelo(bloque, de: entradas)
            #expect(Set(suyas.map(\.nombre)).count == suyas.count)
            #expect(suyas.map(\.bytes) == suyas.map(\.bytes).sorted(by: >))
            #expect(suyas.reduce(0) { $0 + $1.bytes } == bloque.bytes)
        }
    }

    @Test("Lo que sobra se cuenta sin palabras de dentro", arguments: [
        "huerfano_repo_hf", "huerfano_carpeta", "huerfano_ollama", "blob_sin_repo", "descarga_a_medias", "carpeta_vacia",
        "cache_runtime", "revision_antigua", "capas_sin_manifiesto",
    ])
    func sobrasConPalabras(tipo: String) throws {
        let suyo = try elemento("x", tipo: tipo, ruta: "hub/models--Org--Hy4-Flash/x")
        let frase = PresentacionLimpieza.queEs(suyo) + " " + EscalaTipoLimpieza.etiqueta(tipo)
        #expect(frase.range(of: #"(?i)\bblobs?\b|\brepos?\b|repositorio|manifiesto|huérfan|_|APFS"#, options: .regularExpression) == nil, "\(frase)")
    }

    @Test("Al llegar el mapa, lo de debajo no se mueve")
    func mapaSinSalto() throws {
        let respuesta = try Fixture.decodificar(RespuestaAlmacenamiento.self, "almacenamiento_real")
        func alto(_ entradas: [EntradaMapa], midiendo: Bool) throws -> CGFloat {
            try MedidorBrida.medir(
                MapaAlmacenamiento(respuesta: respuesta, entradas: entradas, midiendo: midiendo, seleccion: .constant(nil))
                    .environment(EstadoSecciones()), ancho: 900).height
        }
        let antes = try alto([], midiendo: true), despues = try alto(PresentacionMapa.entradas(respuesta), midiendo: false)
        #expect(abs(antes - despues) <= 24, "pasa de \(antes) a \(despues)")
    }

    @Test("Un panel que aún lee ocupa lo que ocupó la última vez")
    func altoRecordado() throws {
        let defaults = DefaultsDePrueba.nuevo()
        func alto(_ contenido: CGFloat, asentado: Bool) throws -> CGFloat {
            try MedidorBrida.medir(Color.clear.frame(height: contenido).altoRecordado("prueba", inicial: 120, asentado: asentado)
                .defaultAppStorage(defaults), ancho: 300).height
        }
        #expect(try alto(40, asentado: false) == 120, "la primera vez, lo previsto")
        #expect(try alto(260, asentado: true) == 260)
        #expect(try alto(40, asentado: false) == 260, "la siguiente, lo que ocupó")
        #expect(try alto(200, asentado: true) == 260, "si ahora ocupa menos, no encoge a media lectura")
        #expect(try alto(40, asentado: false) == 200)
    }

    // MARK: Ficha en su ventana

    private func fila(_ campos: [String: Any], prevista: Double?) throws -> FilaModelo {
        let real = try Fixture.decodificar(RespuestaEstadoApp.self, "real_estado_app").modelos[0]
        var objeto = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(real)) as? [String: Any])
        objeto.merge(campos) { $1 }
        let modelo = try JSONDecoder().decode(type(of: real), from: JSONSerialization.data(withJSONObject: objeto))
        return FilaModelo(resumen: ResumenModelo.construir(modelo: modelo, medidas: nil, pruebas: []), memoriaPrevistaGib: prevista)
    }

    @Test("Con dos memorias, la ficha dice cuál es la que usa y cuál la que puede llegar a usar")
    func dosMemorias() throws {
        let ambas = MemoriaDeFicha.filas(try fila(["ram_gib": 12.0], prevista: 27), capacidad: nil, medida: nil)
        #expect(ambas.count == 2 && Set(ambas.map(\.titulo)).count == 2, "\(ambas)")
        #expect(ambas[0].valor != ambas[1].valor)
        #expect(MemoriaDeFicha.filas(try fila(["ram_gib": 27.0], prevista: 27), capacidad: nil, medida: nil).map(\.titulo) == [ambas[0].titulo],
                "la misma cifra no se dice dos veces")
        #expect(MemoriaDeFicha.filas(try fila(["ram_gib": NSNull()], prevista: 27), capacidad: nil, medida: nil).count == 1)
        #expect(MemoriaDeFicha.filas(try fila(["ram_gib": NSNull()], prevista: nil), capacidad: nil, medida: nil).isEmpty)
    }

    @Test("La ventana de una ficha no repite los botones de macOS: solo lleva lo suyo")
    func ventanaSinCierrePropio() async throws {
        let escena = EscenaArbol(Text("Contenido").ventanaDeFicha(titulo: "Qwen4", cerrar: {}) { Button("Actualizar") {} })
        defer { escena.cerrar() }
        #expect(await escena.esperar(5) { escena.textos.contains("Actualizar") })
        #expect(!escena.textos.contains { $0 == "Cerrar" || $0.hasPrefix("FICHA") }, "\(escena.textos)")
    }

    // MARK: Lo que caduca

    @Test("Lo que se borra solo dice cuánto queda de verdad")
    func caducidadReal() throws {
        let ahora = Date(timeIntervalSince1970: 1_795_000_000)
        let recien = CaducidadEfimera.texto(ahora.addingTimeInterval(CaducidadEfimera.vida - 600), ahora: ahora)
        let casi = CaducidadEfimera.texto(ahora.addingTimeInterval(7_200), ahora: ahora)
        #expect(recien.contains("23") && recien.contains("50"), "\(recien)")
        #expect(casi.contains("2") && !casi.contains("23") && casi != recien, "\(casi)")
        #expect(CaducidadEfimera.texto(ahora.addingTimeInterval(-5), ahora: ahora) != casi)
        #expect(!CaducidadEfimera.texto(nil, ahora: ahora).contains("24"), "sin saber la hora no se inventa cuánto queda")
        #expect(CaducidadEfimera.fecha(archivo: nil) == nil)
        #expect(CaducidadEfimera.fecha(archivo: "/no/existe") == nil)
    }

    // MARK: Primera vez

    @Test("La puesta en marcha solo da por hecho lo que está hecho")
    func pasosHechos() {
        typealias Reglas = ReglasAsistentePrimeraEjecucion
        #expect(Reglas.hechos(usos: [], instalado: false, permisos: []).isEmpty)
        #expect(Reglas.hechos(usos: [UsoBrida.conversar], instalado: false, permisos: [.concedido, nil]) == [.uso])
        #expect(Reglas.hechos(usos: [UsoBrida.conversar], instalado: true, permisos: [.concedido, .concedido])
                == [.uso, .descarga, .permisos])
    }

    // MARK: Etiquetas y nombres

    @Test("Una etiqueta que solo informa no lleva icono de duda")
    func etiquetaNeutra() {
        #expect(InsigniaBrida("Archivado", tono: .neutro).icono == nil)
        for tono in InsigniaBrida.Tono.allCases where tono != .neutro {
            #expect(InsigniaBrida("x", tono: tono).icono != nil, "\(tono)")
        }
    }

    @Test("Un modelo partido en archivos se llama por su nombre, no por el del trozo", arguments: [
        ("Qwen4-35B-A3B-00001-of-00002", "Qwen4 35B-A3B"), ("sherryomni", "SherryOmni"),
    ])
    func nombreSinTrozo(id: String, esperado: String) {
        #expect(NombreModelo.visible(id).nombre == esperado)
    }

    @Test("En Estudio 3D cada receta tiene un nombre distinto y los preajustes, el suyo")
    func recetas3D() throws {
        func receta(_ id: String, motor: String) throws -> Plantilla3D {
            try JSONDecoder().decode(Plantilla3D.self, from: JSONSerialization.data(withJSONObject: [
                "id": id, "motor": motor, "tipo": "3d", "modo": "img2mesh", "modelo_oficial": ["id": "o/trellis", "nombre": "TRELLIS.2"]]))
        }
        let dos = try [receta("a", motor: "comfyui"), receta("b", motor: "mlx")]
        let nombres = dos.map { Formulario3D.titulo($0, entre: dos) }
        #expect(Set(nombres).count == 2, "\(nombres)")
        #expect(Formulario3D.titulo(dos[0], entre: [dos[0]]) != nombres[0], "sin otra igual, no hace falta decir el motor")
        for preajuste in Plan3D.preajustes { #expect(preajuste.titulo != preajuste.id && !preajuste.titulo.isEmpty) }
    }

    @Test("Un tiempo se dice como se habla, sin decimales que no se notan", arguments: [
        (0.084, "0,08 s"), (3.46, "3,5 s"), (9.97, "10 s"), (18.88, "19 s"), (125.4, "2 min y 5 s"),
    ])
    func tiempos(valor: Double, esperado: String) {
        let dicho = FormatoNumeros.segundos(valor, locale: Locale(identifier: "es")).replacingOccurrences(of: "\u{00A0}", with: " ")
        #expect(dicho == esperado)
    }

    @Test("«Leyendo …» se completa con lo que se lee, no con otra frase")
    func rotulosDeCarga() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fuentes = app.appendingPathComponent("Sources")
        // Cada catálogo por separado: hay claves con el mismo nombre en más de uno.
        var textos: [String: [String: String]] = [:], catalogoDe: [String: String] = [:], codigo = ""
        let archivos = FileManager.default.enumerator(at: fuentes, includingPropertiesForKeys: nil)
        while let archivo = archivos?.nextObject() as? URL {
            if archivo.pathExtension == "swift" {
                let texto = try String(contentsOf: archivo, encoding: .utf8)
                codigo += texto
                for tabla in texto.matches(of: /enum (Textos\w*)[^{]*\{[^}]*?tabla\w*[:=\s]+"([^"]+)"/.ignoresCase()) {
                    catalogoDe[String(tabla.output.1)] = String(tabla.output.2)
                }
            }
            guard archivo.pathExtension == "xcstrings",
                  let raiz = try JSONSerialization.jsonObject(with: Data(contentsOf: archivo)) as? [String: Any],
                  let entradas = raiz["strings"] as? [String: [String: Any]] else { continue }
            for (clave, entrada) in entradas {
                let espanol = (entrada["localizations"] as? [String: [String: Any]])?["es"]?["stringUnit"] as? [String: Any]
                textos[archivo.deletingPathExtension().lastPathComponent, default: [:]][clave] = espanol?["value"] as? String
            }
        }
        let claves = codigo.matches(of: /EstadoCargando\(\s*seccion:\s*(\w+)\.\w+\("([^"]+)"/).map { [String($0.output.1), String($0.output.2)] }
        #expect(claves.count > 60)
        for clave in Set(claves) {
            guard let texto = catalogoDe[clave[0]].flatMap({ textos[$0]?[clave[1]] }) else {
                Issue.record("\(clave) no tiene texto en español")
                continue
            }
            #expect(texto.first?.isUppercase == false && !texto.hasSuffix("…"), "\(clave): Leyendo \(texto)")
        }
    }

    // MARK: Columnas

    /// Los altos de las dos columnas con ese reparto.
    private static func altos(_ alturas: [CGFloat], _ destino: [Int]) -> [CGFloat] {
        zip(alturas, destino).reduce(into: [0, 0]) { $0[$1.1] += $1.0 + 16 }
    }

    @Test("Las tarjetas de Ajustes acaban a la par: ninguna columna deja un hueco del alto de una tarjeta")
    func columnasSinHueco() {
        // Los altos de Ajustes a 1.280 pt, con la lista de modelos y el almacenamiento ya leídos.
        let alturas: [CGFloat] = [106, 136, 134, 177, 190, 106, 136, 612, 232, 930, 454, 150, 150, 188, 296, 174, 150, 228,
                                  127, 325, 150, 140, 108, 95, 125, 165, 87, 110, 118, 206, 190, 180, 96, 420]
        for corte in [10, 20, alturas.count] {
            let suyas = Array(alturas.prefix(corte))
            let altos = Self.altos(suyas, ColumnasIndependientes.reparto(alturas: suyas, columnas: 2, espacio: 16))
            #expect(abs(altos[0] - altos[1]) < 60, "\(corte) tarjetas: \(altos)")
        }
    }

    @Test("Una tarjeta sin contenido no cuenta ni deja su separación")
    func tarjetaVacia() {
        #expect(ColumnasIndependientes.reparto(alturas: [0, 100, 0, 100], columnas: 2, espacio: 16).count == 4)
        // La primera tarjeta con algo dentro abre la columna de la izquierda, por donde se empieza a leer.
        for alturas in [[220, 110, 150, 90, 380, 200, 240], [0, 500, 120, 130, 90], [90, 600]] as [[CGFloat]] {
            let destino = ColumnasIndependientes.reparto(alturas: alturas, columnas: 2, espacio: 16)
            #expect(destino[alturas.firstIndex { $0 > 0 } ?? 0] == 0, "\(alturas): \(destino)")
        }
        let altos = ColumnasIndependientes.reparto(alturas: [0, 100, 0, 100], columnas: 2, espacio: 16)
        #expect(altos[1] != altos[3], "las dos que dicen algo van una en cada columna")
    }

    @Test("Un panel que crece no cambia de lado a los demás")
    func columnasEstables() {
        let primero = ColumnasIndependientes.reparto(alturas: [100, 300, 80, 60], columnas: 2, espacio: 16)
        #expect(Set([Set([primero[0], primero[2], primero[3]]), Set([primero[1]])]).count == 2, "\(primero)")
        #expect(ColumnasIndependientes.reparto(alturas: [900, 300, 80, 60], columnas: 2, espacio: 16, conservando: primero) == primero)
        #expect(ColumnasIndependientes.reparto(alturas: [5, 5], columnas: 1, espacio: 16) == [0, 0])
    }

    @Test("Ninguna tarjeta se queda sola en la última fila si se puede evitar")
    func sinTarjetaSuelta() {
        #expect(RejillaFilasIguales.columnasSinSuelta(4, caben: 3) == 2)
        #expect(RejillaFilasIguales.columnasSinSuelta(15, caben: 7) == 6)
        #expect(RejillaFilasIguales.columnasSinSuelta(6, caben: 3) == 3)
        #expect(RejillaFilasIguales.columnasSinSuelta(3, caben: 2) == 2)
    }
}

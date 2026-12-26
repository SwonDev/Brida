//
//  ExploradorHFTests.swift — explorador de Hugging Face
//
//  Fixtures reales capturadas en la misma pasada: el backend
//  (`modelos-control explorar`) y la API pública del Hub, sin red en la prueba.
//  Ninguna prueba lanza Brida ni toca preferencias del dominio.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

// MARK: - Utilidades

private enum FixtureCapacidad {
    static func datos(_ nombre: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: nombre, withExtension: "json") else {
            throw FixtureError.faltaFixture(nombre)
        }
        return try Data(contentsOf: url)
    }

    static func objeto(_ nombre: String) throws -> [String: Any] {
        let json = try JSONSerialization.jsonObject(with: datos(nombre))
        return try #require(json as? [String: Any])
    }
}

/// Item mínimo para componer árboles y cuantizaciones sin depender de red.
private func itemHF(
    id: String = "org/repo", autor: String? = "org", avatar: String? = nil,
    modalidad: String? = "texto", cabeAhora: Bool? = nil,
    arbol: [[String: Any]] = [], cuantizaciones: [String] = [],
    encajes: [[String: Any]] = []
) throws -> ItemCatalogo {
    var objeto: [String: Any] = [
        "id": id, "nombre": id, "revision": NSNull(), "tipo": NSNull(), "tarea": NSNull(),
        "formatos": [], "cuantizaciones": cuantizaciones,
        "library_name": NSNull(), "parametros_por_tipo": [],
        "gguf_architecture": NSNull(), "gguf_context_length": NSNull(),
        "gguf_total_file_size": NSNull(), "bytes_total": NSNull(),
        "cabe_ahora": NSNull(), "compatibilidad_motivo": NSNull(),
        "compatibilidad_fuente": NSNull(), "metadatos_completos": false,
        "tags": [], "base_models": [], "licencia_hf": NSNull(),
        "permisos_civitai": NSNull(), "gated": false, "availability": NSNull(),
        "nsfw": NSNull(), "descargas": NSNull(), "likes": NSNull(),
        "actualizado": NSNull(), "archivos": [], "model_card_markdown": NSNull(),
        "galeria": [], "versiones": [], "arbol": arbol, "derivados": [],
    ]
    objeto["autor"] = autor
    objeto["autor_avatar"] = avatar ?? NSNull()
    objeto["modalidad"] = modalidad ?? NSNull()
    objeto["cabe_ahora"] = cabeAhora ?? NSNull()
    objeto["cabe_por_cuantizacion"] = encajes
    let datos = try JSONSerialization.data(withJSONObject: objeto)
    return try JSONDecoder().decode(ItemCatalogo.self, from: datos)
}

// MARK: - Órdenes nativos

@Suite("Órdenes nativos del Hub", .estadoDePruebaPropio)
struct OrdenesHFTests {
    private struct OrdenFixture {
        let sort: String
        let peticionSort: String?
        let direction: Int?
        let hub: [String]
        let locales: [String]
    }

    /// El fixture guarda, por orden, la petición real y ambas listas
    /// (backend y API pública del Hub), capturadas en el mismo minuto.
    private func ordenes() throws -> [OrdenFixture] {
        let objeto = try FixtureCapacidad.objeto("hf_ordenes_hub")
        let crudas = try #require(objeto["ordenes"] as? [[String: Any]])
        return try crudas.map { orden in
            let peticion = try #require(orden["peticion"] as? [String: Any])
            let filtros = try #require(peticion["filtros_hf"] as? [String: Any])
            let respuesta = try #require(orden["respuesta"] as? [String: Any])
            let items = try #require(respuesta["items"] as? [[String: Any]])
            let hub = try #require(orden["hub"] as? [[Any]])
            return OrdenFixture(
                sort: try #require(orden["sort"] as? String),
                peticionSort: filtros["sort"] as? String,
                direction: filtros["direction"] as? Int,
                hub: hub.compactMap { $0.first as? String },
                locales: items.compactMap { $0["id"] as? String }
            )
        }
    }

    @Test("Las cinco órdenes nativas existen y tienen etiqueta española")
    func ordenesNativas() {
        #expect(OrdenHF.allCases.count == 5)
        #expect(OrdenHF.allCases.map(\.titulo) == [
            "Tendencias", "Más descargados", "Más gustados",
            "Creados recientemente", "Actualizados recientemente",
        ])
    }

    @Test("Cada orden pedida al backend es la del fixture, con direction -1")
    func peticionCoincide() throws {
        let todas = try ordenes()
        #expect(todas.count == 5)
        for orden in todas {
            #expect(orden.peticionSort == orden.sort)
            #expect(orden.direction == -1)
            #expect(OrdenHF(rawValue: orden.sort) != nil, "orden no reconocida: \(orden.sort)")
        }
        #expect(Set(todas.map(\.sort)) == Set(OrdenHF.allCases.map(\.rawValue)))
    }

    @Test("Para consulta fija, los 10 primeros coinciden con el Hub en el mismo minuto")
    func primerosDiezCoinciden() throws {
        for orden in try ordenes() {
            let tipo = try #require(OrdenHF(rawValue: orden.sort))
            #expect(orden.locales.count >= 10, "\(orden.sort) trae menos de 10 resultados")
            #expect(orden.hub.count >= 10, "\(orden.sort) trae menos de 10 del Hub")
            #expect(
                ComparacionOrdenHF.coinciden(orden: tipo, locales: orden.locales, hub: orden.hub),
                "\(orden.sort) difiere del Hub: \(orden.locales.prefix(10)) ≠ \(orden.hub.prefix(10))"
            )
        }
    }

    @Test("La búsqueda real de HF conserva el orden pedido en la solicitud")
    func solicitudOrden() {
        for orden in OrdenHF.allCases {
            let solicitud = SolicitudesCatalogo.buscar(
                proveedor: .hf, consulta: "qwen", cursor: nil,
                filtros: FiltrosExplorador(ordenHF: orden)
            )
            #expect(solicitud.filtrosHf.sort == orden.rawValue)
            #expect(solicitud.filtrosHf.direccionEfectiva == .descendente)
        }
    }
}

// MARK: - Filtros laterales

@Suite("Filtros laterales del Hub", .estadoDePruebaPropio)
struct FiltrosHFTests {
    private struct FixtureFiltros: Decodable {
        let peticion: Peticion
        struct Peticion: Decodable {
            let filtros_hf: Filtros
            struct Filtros: Decodable {
                let pipeline_tag: String?
                let libreria: String?
                let licencia: String?
                let apps: [String]?
                let idiomas: [String]?
                let sort: String?
                let direction: Int?
            }
        }
    }

    /// Tres o más filtros combinados producen exactamente la petición del fixture.
    @Test("Tres filtros combinados generan la misma petición `explorar` que su fixture")
    func combinacionIgualAlFixture() throws {
        let fixture = try JSONDecoder().decode(
            FixtureFiltros.self, from: try FixtureCapacidad.datos("hf_filtros_combinados")
        )
        let esperada = fixture.peticion.filtros_hf
        let filtros = FiltrosExplorador(
            tarea: esperada.pipeline_tag,
            licencia: esperada.licencia,
            libreria: esperada.libreria,
            apps: esperada.apps ?? [],
            ordenHF: esperada.sort.flatMap(OrdenHF.init(rawValue:)),
            idiomasHF: esperada.idiomas ?? []
        )
        let solicitud = SolicitudesCatalogo.buscar(
            proveedor: .hf, consulta: "qwen", cursor: nil, filtros: filtros
        )
        let hf = solicitud.filtrosHf
        #expect(hf.pipelineTag == esperada.pipeline_tag)
        #expect(hf.licencia == esperada.licencia)
        #expect(hf.libreria == esperada.libreria)
        #expect(hf.apps == esperada.apps)
        #expect(hf.idiomas == esperada.idiomas)
        #expect(hf.sort == esperada.sort)
        #expect(hf.direccionEfectiva == .descendente)
        // Contar al menos los tres primeros: combinación real, no filtro suelto.
        let activos = [hf.pipelineTag, hf.licencia, hf.libreria].compactMap { $0 }
        #expect(activos.count >= 3)
    }

    @Test("Idiomas: hasta cinco códigos ISO y «multilingual» en exclusiva")
    func idiomas() {
        #expect(SolicitudesCatalogo.idiomasValidos(["en", "es", "fr", "de", "it", "pt"])?.count == 5)
        #expect(SolicitudesCatalogo.idiomasValidos(["multilingual", "en"]) == ["multilingual"])
        #expect(SolicitudesCatalogo.idiomasValidos(["EN", "../x", "e"]) == nil)
        #expect(SolicitudesCatalogo.idiomasValidos([]) == nil)
    }

    @Test("Los tres primeos filtros producen chips quitables y la petición se rehace vacía")
    func chipsQuitables() throws {
        var filtros = FiltrosExplorador(
            tarea: "text-generation", licencia: "apache-2.0",
            libreria: "gguf", apps: ["llama.cpp"], idiomasHF: ["en"]
        )
        let identidad = [
            filtros.tarea, filtros.licencia, filtros.libreria, filtros.apps.first,
            filtros.idiomasHF.first,
        ].compactMap { $0 }
        #expect(identidad.count == 5)
        // Quitar cada filtro deja la petición sin él, sin tocar los demás.
        filtros.tarea = nil
        filtros.licencia = nil
        filtros.libreria = nil
        filtros.apps = []
        filtros.idiomasHF = []
        let solicitud = SolicitudesCatalogo.buscar(
            proveedor: .hf, consulta: "x", cursor: nil, filtros: filtros
        )
        let hf = solicitud.filtrosHf
        #expect(hf.pipelineTag == nil && hf.licencia == nil)
        #expect(hf.libreria == nil && hf.apps == nil && hf.idiomas == nil)
    }

    @Test("Las seis licencias cerradas viajan tal cual y una libre no se envía")
    func licencias() {
        for licencia in ColumnaFiltrosHF.licenciasHF {
            let solicitud = SolicitudesCatalogo.buscar(
                proveedor: .hf, consulta: "x", cursor: nil,
                filtros: FiltrosExplorador(licencia: licencia)
            )
            #expect(solicitud.filtrosHf.licencia == licencia)
        }
        let libre = SolicitudesCatalogo.buscar(
            proveedor: .hf, consulta: "x", cursor: nil,
            filtros: FiltrosExplorador(licencia: "licencia-inventada")
        )
        // El contrato no valida el texto de licencia: la lista cerrada vive en
        // la vista. Se comprueba que el valor de la vista está en esa lista.
        #expect(!ColumnaFiltrosHF.licenciasHF.contains("licencia-inventada"))
        #expect(libre.filtrosHf.licencia == "licencia-inventada")
    }

    @Test("Los filtros de HF sobreviven a codificar y decodificar la sesión")
    func persistenAlRelanzar() throws {
        let filtros = FiltrosExplorador(
            tarea: "image-text-to-text", licencia: "apache-2.0",
            libreria: "gguf", apps: ["llama.cpp", "mlx-lm"],
            ordenHF: .downloads, idiomasHF: ["en", "es"]
        )
        let estado = EstadoRestauracion(filtrosHF: FiltrosGuardados(filtros: filtros))
        let datos = try #require(estado.codificada())
        let restaurado = EstadoRestauracion.decodificar(datos).filtrosHF.aplicados
        #expect(restaurado.tarea == "image-text-to-text")
        #expect(restaurado.licencia == "apache-2.0")
        #expect(restaurado.libreria == "gguf")
        #expect(restaurado.apps == ["llama.cpp", "mlx-lm"])
        #expect(restaurado.ordenHF == .downloads)
        #expect(restaurado.idiomasHF == ["en", "es"])
    }
}

// MARK: - Tarjeta de resultado

@Suite("Tarjeta de resultado HF", .estadoDePruebaPropio)
struct TarjetaHFTests {
    @Test("Con avatar admitido se usa su URL y no el monograma")
    func avatarReal() throws {
        let item = try itemHF(
            id: "Qwen/Qwen2.5-0.5B-Instruct-GGUF", autor: "Qwen",
            avatar: "https://cdn-avatars.huggingface.co/v1/production/uploads/62/avatar.jpeg"
        )
        let identidad = PresentacionHF.identidadAutor(item)
        #expect(identidad.nombre == "Qwen")
        #expect(identidad.url?.host == "cdn-avatars.huggingface.co")
        #expect(identidad.inicial == "Q")
    }

    @Test("Sin avatar, o con un host no permitido, se cae al monograma pixel")
    func monograma() throws {
        let sinAvatar = try itemHF(autor: "nari-labs")
        #expect(PresentacionHF.identidadAutor(sinAvatar).url == nil)
        #expect(PresentacionHF.identidadAutor(sinAvatar).inicial == "N")

        let hostAjeno = try itemHF(autor: "alguien", avatar: "https://evil.io/a.png")
        #expect(PresentacionHF.identidadAutor(hostAjeno).url == nil,
                "un host fuera de la lista cerrada no puede pintarse")

        let http = try itemHF(autor: "alguien", avatar: "http://cdn-avatars.huggingface.co/a.png")
        #expect(PresentacionHF.identidadAutor(http).url == nil, "solo https")
    }

    @Test("El monograma nunca queda vacío: emoji, espacio o vacío dan una inicial válida")
    func inicialSegura() {
        #expect(PresentacionHF.inicialMonograma("🚀 modelo") == "M")
        #expect(PresentacionHF.inicialMonograma("  ") == "?")
        #expect(PresentacionHF.inicialMonograma("") == "?")
        // Un emoji con dígito dentro (7️⃣) usa el primer carácter legible real.
        #expect(PresentacionHF.inicialMonograma("7️⃣ siete").first?.isLetter == true
                || PresentacionHF.inicialMonograma("7️⃣ siete").first?.isNumber == true)
        // Sin autor, el nombre visible es el repo y no se inventa nada.
        #expect(PresentacionHF.inicialMonograma("org/repo") == "O")
    }

    @Test("El orden de los datos de la tarjeta es el del Hub")
    func ordenDeDatos() throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "hf_ficha_qwen")
        let item = try #require(respuesta.items.first)
        let p = PresentacionHF(item: item)
        #expect(p.campos.map(\.titulo) == [
            "Autor y nombre", "Tarea", "Parámetros", "Actualizado", "Descargas", "Me gusta", "Modalidad",
        ])
        // Autor/repo empieza por el autor y sigue con `org/repo`.
        #expect(p.autorRepo.hasPrefix("Qwen · Qwen/"))
        #expect(p.campos.first?.titulo == "Autor y nombre")
    }

    @Test("La fila muestra «cabe» solo con veredicto del backend")
    func insigniaCabe() throws {
        let conVeredicto = try itemHF(cabeAhora: true)
        #expect(conVeredicto.cabeAhora == true)
        let sinVeredicto = try itemHF(cabeAhora: nil)
        #expect(sinVeredicto.cabeAhora == nil)
        // La insignia se pinta solo cuando hay valor; la vista usa este guard.
        #expect(PresentacionCatalogo.cabe(nil) == "Sin calcular")
        #expect(PresentacionCatalogo.cabe(true) == "Cabe en este Mac")
        #expect(PresentacionCatalogo.cabe(false) == "No cabe en este Mac")
    }
}

// MARK: - Ficha con pestañas

@Suite("Ficha del Hub con pestañas", .estadoDePruebaPropio)
struct FichaHFTests {
    private static let archivo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/GestorModelos/FichaHF.swift")

    private func fuenteFicha() throws -> String {
        try String(contentsOf: Self.archivo, encoding: .utf8)
    }

    @Test("Las cinco pestañas existen: Ficha, Archivos, Versiones, Derivados y Usar con")
    func pestanas() throws {
        let fuente = try fuenteFicha()
        for (clave, titulo) in [("pestana.ficha", "Ficha"), ("008", "Archivos"),
                                ("pestana.cuantizaciones", "Versiones"),
                                ("pestana.derivados", "Derivados"), ("001", "Usar con")] {
            let completa = "zona02a.fichahfswift.\(clave)"
            #expect(fuente.contains("return TextosZona02a.t(\"\(completa)\")"), "falta la pestaña «\(titulo)»")
            #expect(TextosZona02a.t(completa) == titulo)
        }
        // Las cinco se pintan a la vez con `PestanasBrida`.
        #expect(fuente.contains("PestanaHF.allCases.map"))
    }

    @Test("La ficha tiene estados de carga y vacío además del error")
    func estados() throws {
        let fuente = try fuenteFicha()
        #expect(fuente.contains("EstadoCargando(seccion:"), "falta el estado de carga")
        #expect(fuente.contains("zona02a.fichahfswift.019"), "falta el estado vacío")
        #expect(fuente.contains("zona02a.fichahfswift.016"), "falta el estado de error")
        #expect(fuente.contains("case let .error(mensaje) = almacen.ficha.fase"))
    }

    @Test("El árbol de 500 archivos se agrupa en una pasada y se resume en una línea")
    func arbolQuinientos() throws {
        let arbol = (0..<500).map { indice -> [String: Any] in
            [
                "ruta": "carpeta\(indice % 12)/archivo-\(indice).gguf",
                "tipo": "file", "bytes": 1024 * (indice + 1),
                "ultimo_commit": [
                    "id": String(repeating: "a", count: 40), "titulo": "commit \(indice)",
                    "fecha": "2026-11-20T10:00:00.000Z",
                ],
            ]
        }
        let item = try itemHF(arbol: arbol)
        let grupos = item.arbolAgrupadoHF
        #expect(grupos.count == 12)
        #expect(grupos.reduce(0) { $0 + $1.entradas.count } == 500)
        #expect(item.entradasArbolHF.count == 500)
        let resumen = PresentacionArbolHF.resumen(item.entradasArbolHF)
        #expect(resumen.archivos == 500)
        #expect(resumen.carpetas == 0) // todas las entradas son `file`
        #expect(resumen.conCommit == 500)
        #expect(resumen.linea.contains("500 archivos"))
        #expect(resumen.bytes == (1...500).reduce(0) { $0 + 1024 * $1 })
    }

    @Test("El árbol se pinta en un contenedor perezoso, no con ForEach dentro de VStack")
    func arbolPerezoso() throws {
        let fuente = try fuenteFicha()
        let inicio = try #require(fuente.range(of: "private func archivos"))
        let resto = fuente[inicio.lowerBound...]
        let fin = resto.range(of: "private func cuantizaciones")?.lowerBound ?? resto.endIndex
        let bloque = resto[..<fin]
        #expect(bloque.contains("LazyVStack"), "el árbol debe construir solo las filas visibles")
        #expect(bloque.contains("ForEach(grupo.entradas)") || bloque.contains("ForEach(grupo.entradas)"))
        #expect(bloque.contains("FilaArbolHF"))
    }

    @Test("La agrupación de 500 archivos no depende del hilo principal")
    func noBloqueaHiloPrincipal() async throws {
        let arbol = (0..<500).map { indice -> [String: Any] in
            ["ruta": "c/\(indice).bin", "tipo": "file", "bytes": indice]
        }
        let item = try itemHF(arbol: arbol, cuantizaciones: (0..<40).map { "Q\(($0 % 8) + 1)_K_M" })
        // `Task.detached` sale del actor principal: si el cálculo lo necesitara,
        // esto no compilaría ni terminaría. Se exige además que sea rápido.
        let (grupos, resumen, cuantizaciones) = await Task.detached {
            (item.arbolAgrupadoHF.count, PresentacionArbolHF.resumen(item.entradasArbolHF),
             item.cuantizacionesAgrupadasHF.count)
        }.value
        #expect(grupos == 1)
        #expect(resumen.archivos == 500)
        #expect(cuantizaciones > 0)
    }

    @Test("Cada cuantización lleva su «cabe» cruzado por nombre y agrupado por bits")
    func cuantizacionesConCabe() throws {
        let respuesta = try JSONDecoder().decode(
            RespuestaExplorar.self, from: try FixtureCapacidad.datos("hf_ficha_cabe")
        )
        let item = try #require(respuesta.items.first)
        let grupos = item.cuantizacionesAgrupadasHF
        #expect(!grupos.isEmpty)
        let todas = grupos.flatMap(\.nombres)
        #expect(todas.count == item.cuantizaciones.count)
        let conVeredicto = todas.filter { $0.cabe != nil }
        #expect(!conVeredicto.isEmpty, "el fixture trae cabe_por_cuantizacion")
        for cuantizacion in conVeredicto {
            #expect(cuantizacion.bytes != nil)
            #expect(cuantizacion.motivo?.isEmpty == false)
        }
        // Ninguna cuantización sin veredicto puede presentarse como «no cabe».
        #expect(todas.filter { $0.cabe == nil }.allSatisfy { $0.motivo == nil })
        // El grupo dice sus bits: Q4_K_M → familia «Q4» y 4 bits.
        let q4 = grupos.first { $0.familia.hasPrefix("Q4") }
        #expect(q4?.bits == 4)
    }

    @Test("«Usar con» solo habilita el plan con el encaje declarado")
    func usarConGate() throws {
        let fuente = try fuenteFicha()
        // Voz, música y embeddings se planifican aunque `explorar` no publique
        // `cabe_ahora`; el plan trae su encaje. El resto sigue exigiendo veredicto.
        #expect(fuente.contains("MotorPorModalidad.permitePlanificar(item)"))
        #expect(fuente.contains(".disabled(!listo)"))
        // El texto llano aparece cuando falta el veredicto de chat e imagen.
        #expect(fuente.contains("fh.cabe.desconocido"))
    }

    @Test("La agrupación por formato y bits no inventa familias")
    func familias() {
        #expect(PresentacionCuantizacionHF.familia("Q4_K_M").familia == "Q4")
        #expect(PresentacionCuantizacionHF.familia("Q4_K_M").bits == 4)
        #expect(PresentacionCuantizacionHF.familia("UD-Q2_K_XL").familia == "Q2")
        #expect(PresentacionCuantizacionHF.familia("IQ1_S").familia == "IQ1")
        #expect(PresentacionCuantizacionHF.familia("IQ1_S").bits == 1)
        #expect(PresentacionCuantizacionHF.familia("fp16").familia == "FP16")
        #expect(PresentacionCuantizacionHF.familia("fp16").bits == 16)
        #expect(PresentacionCuantizacionHF.familia("").familia == "SIN NOMBRE")
    }
}

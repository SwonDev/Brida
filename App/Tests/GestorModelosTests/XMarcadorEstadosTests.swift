//
//  XMarcadorEstadosTests.swift — UI de marcadores y estados: filtros, ficha, insignias,
//  enlaces y semilla de capturas
//
//  Prueba el comportamiento que pinta la pantalla: el filtro de investigación separa los
//  estados, la selección abre y cierra la ficha, los enlaces solo se abren si son HTTPS,
//  la insignia de la lista lee la integración cuando hay propuesta y la semilla de capturas
//  solo existe en capturas y no toca el almacén.
//

import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

/// Abridor de enlaces de prueba: registra lo que «abre» y puede hacerse fallar.
@MainActor
private final class FalsoAbridorEnlaceX {
    var resultado = true
    private(set) var abiertos: [URL] = []

    func abrir(_ url: URL) -> Bool {
        abiertos.append(url)
        return resultado
    }
}

@Suite("X · UI de marcadores y estados", .serialized, .estadoDePruebaPropio)
@MainActor
struct XMarcadorEstadosTests {
    /// Ejecuta la prueba con un almacén propio en un temporal y borra la carpeta al acabar.
    private func conAlmacen(prueba: (AlmacenColeccionesX) async throws -> Void) async throws {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("x-marcador-estados-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        try await prueba(AlmacenColeccionesX(archivo: carpeta.appendingPathComponent("x.json")))
    }

    private func mensaje(url: String, usuario: String = "usuario",
                         texto: String = "Probando un modelo local") throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "version": "x-dom-1",
            "paginaOrigen": url,
            "diagnostico": ["articulos": 1, "conPermalink": 1],
            "publicaciones": [[
                "url": url, "usuario": usuario, "texto": texto,
                "fecha": "2026-11-27T10:15:00.000Z", "medios": [], "enlaces": [],
            ]],
        ] as [String: Any])
    }

    /// Guarda una publicación cuyo usuario sale de su propia URL: el validador exige
    /// que el usuario del mensaje y el de la URL casen, o la captura se rechaza.
    private func guardar(_ modelo: ModeloX, url: String) async throws -> UUID {
        let usuario = URL(string: url)?.pathComponents.dropFirst().first ?? "usuario"
        await modelo.recibirCaptura(try mensaje(url: url, usuario: usuario))
        await modelo.cargar()
        let clave = try #require(URLCanonicaX.canonica(url))
        return try #require(modelo.elementos.first { $0.clave == clave }?.id)
    }

    private func marcar(_ almacen: AlmacenColeccionesX, _ modelo: ModeloX, _ id: UUID,
                        _ marcador: MarcadorBridaX) async throws {
        try await almacen.marcar(id, marcador)
        await modelo.cargar()
    }

    private func marcador(investigacion: EstadoInvestigacion, integracion: EstadoIntegracion = .noPropuesta,
                          entidades: [EntidadX] = []) -> MarcadorBridaX {
        let momento = Date(timeIntervalSince1970: 1_797_238_800)
        return MarcadorBridaX(etiquetas: ["modelo"], creado: momento, actualizado: momento,
                              investigacion: investigacion, integracion: integracion, entidades: entidades)
    }

    @Test("El filtro de investigación separa los estados y cuenta cada grupo")
    func filtroInvestigacionSeparaEstados() async throws {
        try await conAlmacen { almacen in
            let modelo = ModeloX(almacen: almacen)
            let sinMarcador = try await guardar(modelo, url: "https://x.com/ana/status/1")
            let luis = try await guardar(modelo, url: "https://x.com/luis/status/2")
            let parcial = try await guardar(modelo, url: "https://x.com/ana/status/3")
            let completa = try await guardar(modelo, url: "https://x.com/ana/status/4")
            try await marcar(almacen, modelo, parcial, marcador(investigacion: .parcial))
            try await marcar(almacen, modelo, completa, marcador(investigacion: .completa))

            #expect(modelo.elementos.count == 4)
            #expect(modelo.cuentaInvestigacion(.sinMarcador) == 2)
            #expect(modelo.cuentaInvestigacion(.parcial) == 1)
            #expect(modelo.cuentaInvestigacion(.completa) == 1)

            modelo.investigacionElegida = .parcial
            #expect(modelo.filtrados.map(\.id) == [parcial])
            modelo.investigacionElegida = .completa
            #expect(modelo.filtrados.map(\.id) == [completa])
            modelo.investigacionElegida = .sinMarcador
            let sinFiltro = modelo.filtrados
            #expect(sinFiltro.count == 2)
            #expect(sinFiltro.allSatisfy { $0.marcador == nil })
            #expect(sinFiltro.map(\.id).contains(luis))
            modelo.investigacionElegida = nil
            #expect(modelo.filtrados.count == 4)
        }
    }

    @Test("Un elemento marcado no aparece en el filtro «sin marcador»")
    func filtroSinMarcadorExcluyeMarcados() async throws {
        try await conAlmacen { almacen in
            let modelo = ModeloX(almacen: almacen)
            let id = try await guardar(modelo, url: "https://x.com/ana/status/1")
            try await marcar(almacen, modelo, id, marcador(investigacion: .pendiente))

            modelo.investigacionElegida = .sinMarcador
            #expect(modelo.filtrados.isEmpty)
            modelo.investigacionElegida = .pendiente
            #expect(modelo.filtrados.map(\.id) == [id])
        }
    }

    @Test("Seleccionar abre la ficha y cerrarla la cierra; quitar el elemento no deja ficha colgada")
    func seleccionAbreYCierraFicha() async throws {
        try await conAlmacen { almacen in
            let modelo = ModeloX(almacen: almacen)
            let id = try await guardar(modelo, url: "https://x.com/ana/status/1")
            try await marcar(almacen, modelo, id, marcador(investigacion: .completa))

            #expect(modelo.seleccionado == nil)
            #expect(modelo.elementoSeleccionado == nil)

            modelo.seleccionar(id)
            #expect(modelo.seleccionado == id)
            #expect(modelo.elementoSeleccionado?.id == id)

            // cerrarFicha devuelve el id cerrado: la vista lo usa como respaldo para
            // devolver el foco a la fila.
            #expect(modelo.cerrarFicha() == id)
            #expect(modelo.seleccionado == nil)
            #expect(modelo.elementoSeleccionado == nil)

            modelo.seleccionar(id)
            await modelo.quitar(try #require(modelo.elementos.first { $0.id == id }))
            #expect(modelo.elementoSeleccionado == nil)
            #expect(modelo.elementos.isEmpty)
        }
    }

    @Test("Cambiar el filtro de investigación o el de autor cierra la ficha abierta")
    func cambiarFiltroCierraFicha() async throws {
        try await conAlmacen { almacen in
            let modelo = ModeloX(almacen: almacen)
            let id = try await guardar(modelo, url: "https://x.com/ana/status/1")
            try await marcar(almacen, modelo, id, marcador(investigacion: .completa))

            // La ficha abierta se cierra al cambiar la investigación elegida: el filtro
            // deja fuera al elemento y la ficha no debe reaparecer al quitarlo.
            modelo.seleccionar(id)
            modelo.investigacionElegida = .parcial
            #expect(modelo.seleccionado == nil)
            #expect(modelo.elementoSeleccionado == nil)

            // Lo mismo al cambiar el autor elegido.
            modelo.seleccionar(id)
            modelo.autorElegido = "otro-autor"
            #expect(modelo.seleccionado == nil)
            #expect(modelo.elementoSeleccionado == nil)
        }
    }

    @Test("Los enlaces solo se abren si son HTTPS seguros; el resto rechaza con aviso y no abre nada")
    func abrirEnlaceSoloHTTPS() async throws {
        try await conAlmacen { almacen in
            let falso = FalsoAbridorEnlaceX()
            let modelo = ModeloX(almacen: almacen, abridorEnlace: { url in falso.abrir(url) })

            modelo.abrirEnlace(try #require(URL(string: "https://huggingface.co/coleccion/modelo")))
            #expect(falso.abiertos.map(\.absoluteString) == ["https://huggingface.co/coleccion/modelo"])
            #expect(modelo.aviso == nil)

            for malo in ["javascript:alert(1)", "data:text/html,x", "file:///tmp/x", "http://x.com/a"] {
                modelo.abrirEnlace(try #require(URL(string: malo)))
            }
            #expect(falso.abiertos.count == 1)
            guard case let .fallo(causa) = modelo.aviso else {
                Issue.record("Se esperaba un aviso de fallo y llegó \(String(describing: modelo.aviso))")
                return
            }
            #expect(causa.contains("https"))

            falso.resultado = false
            modelo.abrirEnlace(try #require(URL(string: "https://x.com/ana/status/1")))
            guard case let .fallo(causaNavegador) = modelo.aviso else {
                Issue.record("Se esperaba el aviso de que el navegador falló")
                return
            }
            #expect(causaNavegador.contains("navegador"))
        }
    }

    @Test("La insignia de la lista lee la integración cuando hay propuesta y la investigación si no la hay")
    func insigniaDominaIntegracion() async throws {
        // Los datos se construyen en la propia prueba (sin la semilla de capturas): cinco
        // guardados con los mismos estados que la lista muestra, para no perder cobertura
        // en la suite normal.
        try await conAlmacen { almacen in
            let modelo = ModeloX(almacen: almacen)
            let sinMarcador = try await guardar(modelo, url: "https://x.com/ana/status/1")
            let parcial = try await guardar(modelo, url: "https://x.com/ana/status/2")
            let integrada = try await guardar(modelo, url: "https://x.com/ana/status/3")
            let progreso = try await guardar(modelo, url: "https://x.com/ana/status/4")
            let deshecha = try await guardar(modelo, url: "https://x.com/ana/status/5")
            try await marcar(almacen, modelo, parcial, marcador(investigacion: .parcial))
            try await marcar(almacen, modelo, integrada, marcador(investigacion: .completa, integracion: .lista))
            try await marcar(almacen, modelo, progreso, marcador(investigacion: .completa, integracion: .descargando))
            try await marcar(almacen, modelo, deshecha, marcador(investigacion: .completa, integracion: .rollback))

            let elementoSinMarcador = try #require(modelo.elementos.first { $0.id == sinMarcador })
            let insigniaSinMarcador = PresentacionMarcadorX.insignia(elementoSinMarcador)
            #expect(insigniaSinMarcador.texto == PresentacionMarcadorX.sinMarcador)
            #expect(insigniaSinMarcador.tono == .desconocido)

            let elementoParcial = try #require(modelo.elementos.first { $0.id == parcial })
            let insigniaParcial = PresentacionMarcadorX.insignia(elementoParcial)
            #expect(insigniaParcial.texto == "Con enlaces sin confirmar")
            #expect(insigniaParcial.tono == .aviso)

            let elementoIntegrada = try #require(modelo.elementos.first { $0.id == integrada })
            let insigniaIntegrada = PresentacionMarcadorX.insignia(elementoIntegrada)
            #expect(insigniaIntegrada.texto == "Integrada")
            #expect(insigniaIntegrada.tono == .activo)

            let elementoProgreso = try #require(modelo.elementos.first { $0.id == progreso })
            let insigniaProgreso = PresentacionMarcadorX.insignia(elementoProgreso)
            #expect(insigniaProgreso.texto == "Descargando")
            #expect(insigniaProgreso.tono == .trabajando)

            let elementoDeshecha = try #require(modelo.elementos.first { $0.id == deshecha })
            let insigniaDeshecha = PresentacionMarcadorX.insignia(elementoDeshecha)
            #expect(insigniaDeshecha.texto == "Integración deshecha")
            #expect(insigniaDeshecha.tono == .error)
        }
    }

    @Test("Los 18 estados tienen etiqueta legible y la jerga se lee en español")
    func etiquetasDeLosEstados() throws {
        for estado in EstadoInvestigacion.allCases {
            let etiqueta = PresentacionMarcadorX.etiquetaInvestigacion(estado)
            #expect(!etiqueta.isEmpty)
            #expect(etiqueta == etiqueta.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        for estado in EstadoIntegracion.allCases {
            let etiqueta = PresentacionMarcadorX.etiquetaIntegracion(estado)
            #expect(!etiqueta.isEmpty)
            #expect(etiqueta == etiqueta.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        #expect(PresentacionMarcadorX.etiquetaIntegracion(.humo) == "Comprobando")
        #expect(PresentacionMarcadorX.etiquetaIntegracion(.rollback) == "Integración deshecha")
        #expect(PresentacionMarcadorX.etiquetaIntegracion(.requiereFirma) == "Espera tu firma")
        #expect(PresentacionMarcadorX.etiquetaInvestigacion(.enCurso) == "Leyéndola")
        #expect(PresentacionMarcadorX.etiquetaTipo(.tecnica) == "Técnica")
        #expect(PresentacionMarcadorX.valorODesconocido(nil) == "Desconocido")
        #expect(PresentacionMarcadorX.valorODesconocido("") == "Desconocido")
        #expect(PresentacionMarcadorX.valorODesconocido("MIT") == "MIT")
    }

    @Test("La licencia NOASSERTION se acompaña de su aviso y las demás licencias no")
    func notaLicencia() throws {
        #expect(PresentacionMarcadorX.notaLicencia("NOASSERTION") == PresentacionMarcadorX.avisoLicenciaSinDeclarar)
        #expect(PresentacionMarcadorX.notaLicencia("noassertion") == PresentacionMarcadorX.avisoLicenciaSinDeclarar)
        #expect(PresentacionMarcadorX.notaLicencia("MIT") == nil)
        #expect(PresentacionMarcadorX.notaLicencia(nil) == nil)
    }

    #if BRIDA_CAPTURAS
    @Test("La semilla de marcadores solo existe en capturas y rechaza escenarios desconocidos")
    func semillaSoloEnCapturas() throws {
        #expect(SemillaMarcadoresX.escenario(en: ["--seccion=x", "--semilla-x=demo"]) == .demo)
        #expect(SemillaMarcadoresX.escenario(en: ["--seccion=x", "--semilla-x=error"]) == .error)
        // Sin `--seccion` no es una captura: la app normal nunca siembra.
        #expect(SemillaMarcadoresX.escenario(en: ["--semilla-x=demo"]) == nil)
        #expect(SemillaMarcadoresX.escenario(en: ["--seccion=x", "--semilla-x=loco"]) == nil)
        #expect(SemillaMarcadoresX.escenario(en: ["--seccion=x"]) == nil)
        #expect(SemillaMarcadoresX.escenario(en: []) == nil)
    }
    #endif

    @Test("Los argumentos de ficha y confirmación solo existen en capturas")
    func argumentosFichaYConfirmacionSoloEnCapturas() throws {
        let id = "22222222-2222-4222-8222-222222222222"
        #expect(ArgumentosCaptura.fichaMarcadorX(en: ["--seccion=x", "--ficha-x=\(id)"]) == id)
        // Sin `--seccion` no es una captura: la app normal nunca abre la ficha por argumento.
        #expect(ArgumentosCaptura.fichaMarcadorX(en: ["--ficha-x=\(id)"]) == nil)
        #expect(ArgumentosCaptura.fichaMarcadorX(en: ["--seccion=x", "--ficha-x="]) == nil)
        #expect(ArgumentosCaptura.fichaMarcadorX(en: ["--seccion=x"]) == nil)
        #expect(ArgumentosCaptura.confirmarQuitarX(en: ["--seccion=x", "--quitar-x=\(id)"]) == id)
        #expect(ArgumentosCaptura.confirmarQuitarX(en: ["--quitar-x=\(id)"]) == nil)
        #expect(ArgumentosCaptura.confirmarQuitarX(en: ["--seccion=x"]) == nil)
    }

    @Test("La semilla demo trae cinco elementos con marcadores válidos y campos desconocidos honestos")
    func semillaDemoDecodifica() throws {
        // El JSON se lee como fixture del target de pruebas (ya no es recurso de producción)
        // y se decodifica con los tipos Codable del producto: prueba la semilla sin el flag.
        let url = try #require(Bundle.module.url(forResource: "marcadores-demo-x", withExtension: "json"))
        let decodificador = JSONDecoder()
        decodificador.dateDecodingStrategy = .secondsSince1970
        let elementos = try decodificador.decode([ElementoX].self, from: Data(contentsOf: url))
        #expect(elementos.count == 5)
        #expect(elementos[0].marcador == nil)

        let parcial = try #require(elementos[1].marcador)
        #expect(parcial.investigacion == .parcial)
        #expect(parcial.integracion == .noPropuesta)
        #expect(parcial.entidades.count == 1)
        let entidadParcial = try #require(parcial.entidades.first)
        #expect(entidadParcial.esValido)
        #expect(entidadParcial.investigacion.bytes.valor == nil)
        #expect(entidadParcial.investigacion.licenciaSpdx.valor == "NOASSERTION")
        #expect(entidadParcial.investigacion.vigencia.estado == .incierto)
        #expect(entidadParcial.investigacion.repositorio.fuente == nil)

        let completa = try #require(elementos[2].marcador)
        #expect(completa.investigacion == .completa)
        #expect(completa.integracion == .lista)
        let entidad = try #require(completa.entidades.first)
        #expect(entidad.esValido)
        #expect(entidad.investigacion.licenciaSpdx.valor == "MIT")
        #expect(entidad.investigacion.bytes.valor == 4_294_967_296)
        #expect(entidad.investigacion.appleSilicon.mlx == .si)
        #expect(entidad.investigacion.vigencia.estado == .actual)
        #expect(elementos[2].raiz.enlaces.count == 2)
        #expect(elementos[2].raiz.enlaces[1].acortado)

        #expect(elementos[3].marcador?.integracion == .descargando)
        #expect(elementos[4].marcador?.integracion == .rollback)
        for elemento in elementos {
            #expect(elemento.marcador?.esValido ?? true)
        }
    }

    #if BRIDA_CAPTURAS
    @Test("Semillar fija la fase de cada escenario y no escribe ni toca el almacén")
    func semillarCapturaFijaFases() async throws {
        try await conAlmacen { almacen in
            let modelo = ModeloX(almacen: almacen)

            // Fixture propio bajo el temporal de la prueba: la ruta se pasa por parámetro,
            // así la prueba no depende de BRIDA_SEMILLA_RUTA ni de variables de entorno.
            let fixture = almacen.archivo.deletingLastPathComponent()
                .appendingPathComponent("marcadores-demo-x.json")
            let urlFixture = try #require(
                Bundle.module.url(forResource: "marcadores-demo-x", withExtension: "json"))
            try FileManager.default.copyItem(at: urlFixture, to: fixture)

            modelo.semillarCaptura(.demo, rutaSemilla: fixture.path)
            #expect(modelo.fase == .listo)
            #expect(modelo.elementos.count == 5)

            modelo.semillarCaptura(.vacio)
            #expect(modelo.fase == .vacio)
            #expect(modelo.elementos.isEmpty)

            modelo.semillarCaptura(.carga)
            #expect(modelo.fase == .cargando)

            modelo.semillarCaptura(.error)
            guard case let .error(causa) = modelo.fase else {
                Issue.record("Se esperaba error y llegó \(modelo.fase)")
                return
            }
            #expect(causa == "El archivo de X no se puede leer. Brida no lo sobrescribe para no perder datos.")

            // La semilla vive en memoria: el almacén no se ha creado ni escrito.
            #expect(!FileManager.default.fileExists(atPath: almacen.archivo.path))
        }
    }
    #endif

    @Test("Quitar sigue funcionando como antes: el elemento desaparece y la lista queda vacía")
    func quitarPreservaComportamiento() async throws {
        try await conAlmacen { almacen in
            let modelo = ModeloX(almacen: almacen)
            await modelo.recibirCaptura(try mensaje(url: "https://x.com/ana/status/1", usuario: "ana"))
            await modelo.cargar()
            #expect(modelo.fase == .listo)

            await modelo.quitar(try #require(modelo.elementos.first))
            #expect(modelo.elementos.isEmpty)
            #expect(modelo.fase == .vacio)
        }
    }
}

//
//  EjecucionInventarioTests.swift — el inventario dice si un modelo se puede ejecutar, con qué y por qué no
//

import Foundation
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Ejecución en la ficha del inventario", .estadoCompartidoEnSerie)
struct EjecucionInventarioTests {
    private func fuentes(motores: [MotorCatalogo], ejecutables: [ModeloEjecutable]) throws -> FuentesInventario {
        let estado = try JSONDecoder().decode(RespuestaEstadoApp.self, from: Fixture.datos("estado_app_exito"))
        return FuentesInventario(estado: estado, motores: motores, ejecutables: ejecutables)
    }

    @Test("un modelo sin motor propio aparece con su veredicto; un componente de otro motor, no")
    func filasNuevas() throws {
        let sinMotor = ModeloEjecutable(repo: "org/vit", nombre: "vit", modalidad: "vision", ejecutable: false,
                                        estado: .faltaMotor, motor: .init(id: "transformers", nombre: "Transformers", instalado: false),
                                        motivo: "Falta instalar Transformers")
        let componente = ModeloEjecutable(repo: "org/vae", nombre: "vae", ejecutable: true, estado: .motorHabitual,
                                          motor: .init(id: "mflux", nombre: "mflux", instalado: true))
        let filas = InventarioModelos.construir(try fuentes(motores: [], ejecutables: [sinMotor, componente]))
        let fila = try #require(filas.first { $0.id == "org/vit" })
        #expect(fila.ejecucion == sinMotor && fila.modalidades == ["vision"] && fila.repo == "org/vit")
        #expect(!filas.contains { $0.id == "org/vae" })
    }

    @Test("un modelo del catálogo dice si su motor está instalado")
    func conMotor() throws {
        let motores = try JSONDecoder().decode(RespuestaMotores.self, from: Fixture.datos("motores_exito")).motores
        let filas = InventarioModelos.construir(try fuentes(motores: motores, ejecutables: []))
        let conocidos = Dictionary(uniqueKeysWithValues: motores.map { ($0.id, $0) })
        var comprobadas = 0
        for fila in filas {
            guard let motor = fila.modelo.motorElegido ?? fila.modelo.motor, let catalogado = conocidos[motor] else { continue }
            comprobadas += 1
            #expect(fila.ejecucion?.motor?.id == motor)
            #expect(fila.ejecucion?.ejecutable == (catalogado.versionInstalada != nil || catalogado.externo == true))
        }
        #expect(comprobadas > 0)
    }

    @Test("con su motor instalado, un modelo dice si están sus archivos, si faltan o si no se ha podido mirar",
          arguments: [("true", EstadoEjecutable.motorHabitual), ("false", .faltanPesos), ("null", .sinComprobar)])
    func susArchivos(instalado: String, esperado: EstadoEjecutable) throws {
        var raiz = try Fixture.objeto("estado_app_exito")
        let modelos = try #require(raiz["modelos"] as? [[String: Any]])
        let id = try #require(modelos.first?["id"] as? String), motor = try #require(modelos.first?["motor"] as? String)
        raiz["modelos"] = modelos.map { $0.merging(["activo": false, "motor_elegido": NSNull()]) { $1 } }
        let dicho = try JSONSerialization.jsonObject(with: Data(instalado.utf8), options: .fragmentsAllowed)
        raiz["modelos_servicio"] = [["id": id, "nombre": id, "motor": motor, "instalado": dicho]]
        var motores = try Fixture.objeto("motores_exito")
        var catalogado = try #require((motores["motores"] as? [[String: Any]])?.first)
        catalogado.merge(["id": motor, "version_instalada": "1.0"]) { $1 }
        motores["motores"] = [catalogado]
        let filas = InventarioModelos.construir(FuentesInventario(
            estado: try JSONDecoder().decode(RespuestaEstadoApp.self, from: Fixture.datos(raiz)),
            motores: try JSONDecoder().decode(RespuestaMotores.self, from: Fixture.datos(motores)).motores))
        let ejecucion = try #require(filas.first { $0.id == id }?.ejecucion)
        #expect(ejecucion.estado == esperado && ejecucion.ejecutable == (esperado == .motorHabitual))
        #expect((ejecucion.motivo == nil) == (esperado == .motorHabitual), "lo que no está o no se sabe dice por qué")
        let insignia = PresentacionEjecucion.insignia(ejecucion)
        #expect(insignia.tono == [.motorHabitual: .activo, .faltanPesos: .bloqueado][esperado] ?? .desconocido)
        #expect(!insignia.texto.contains("ejecucion."), "«\(insignia.texto)» no está en el catálogo")
    }

    @Test("de un modelo con solo sus piezas en el disco faltan los pesos, y otra conversión suya no es otro modelo")
    func faltanLosPesos() throws {
        let json = Data("""
            {"repo":"org/Modelo-Grande-GGUF","nombre":"Modelo-Grande-GGUF","modalidad":"texto","ejecutable":false,
             "estado":"faltan_pesos","motor":null,"motivo":"Faltan los pesos del modelo."}
            """.utf8)
        let resto = try JSONDecoder().decode(ModeloEjecutable.self, from: json)
        #expect(resto.estado == .faltanPesos)
        let solo = try #require(InventarioModelos.construir(try fuentes(motores: [], ejecutables: [resto]))
            .first { $0.id == resto.repo })
        #expect(solo.ejecucion?.motivo == "Faltan los pesos del modelo." && solo.copias.isEmpty)

        let entero = ModeloEjecutable(repo: "otra/Modelo-Grande-8bit", nombre: "Modelo-Grande-8bit", modalidad: "texto",
                                      ejecutable: true, estado: .lista,
                                      motor: .init(id: "transformers", nombre: "Transformers", instalado: true))
        let filas = InventarioModelos.construir(try fuentes(motores: [], ejecutables: [entero, resto]))
            .filter { [entero.repo, resto.repo].contains($0.id) }
        #expect(filas.map(\.id) == [entero.repo], "una sola tarjeta, la del que se puede usar")
        #expect(filas.first?.copias.map(\.repo) == [resto.repo], "el resto se cuenta en su ficha")
    }

    @Test("una versión que se llama de otra forma se reconoce por su modelo de origen, y un ajuste con otro origen sigue aparte")
    func versionPorOrigen() throws {
        let estado = try JSONDecoder().decode(RespuestaEstadoApp.self, from: Fixture.datos("estado_app_exito"))
        let mio = try #require(estado.modelos.first)
        func en(_ repo: String, _ estado: EstadoEjecutable, origen: String?) -> ModeloEjecutable {
            ModeloEjecutable(repo: repo, nombre: String(repo.split(separator: "/")[1]), ejecutable: false, estado: estado, origen: origen)
        }
        let suyo = en("conversor/Tal-5-MLX", .motorHabitual, origen: "autor/NemoTal-95B")
        let otro = en("cuantos/NemoTal-95B-GSQ-GGUF", .noCompatible, origen: "Autor/nemotal-95b")
        let ajuste = en("z/NemoTal-95B-Coder", .noCompatible, origen: "z/NemoTal-95B-Coder")
        let filas = InventarioModelos.construir(FuentesInventario(
            estado: estado, motores: [], ejecutables: [suyo, otro, ajuste], fichasVinculadas: [mio.idBackend: suyo.repo]))
        #expect(filas.first { $0.id == mio.idBackend }?.copias.map(\.repo) == [otro.repo])
        #expect(filas.contains { $0.id == ajuste.repo } && !filas.contains { $0.id == otro.repo })
    }

    @Test("al unir copias manda la que está más cerca de usarse, y cada una conserva lo que se puede hacer con ella")
    func copiasConSuAccion() throws {
        let motor = MotorEjecucion(id: "transformers", nombre: "Transformers", instalado: false)
        func copia(_ repo: String, _ estado: EstadoEjecutable) -> ModeloEjecutable {
            ModeloEjecutable(repo: repo, nombre: repo, ejecutable: false, estado: estado, motor: estado == .faltaMotor ? motor : nil)
        }
        let resto = copia("aaa/Zeta-9B-GGUF", .faltanPesos), completo = copia("bbb/Zeta-9B", .faltaMotor)
        let conCodigo = copia("ccc/Zeta-9B-8bit", .faltaAutorizacion), apartado = copia("ddd/Zeta-9B-4bit", .cuarentena)
        let filas = InventarioModelos.construir(try fuentes(motores: [], ejecutables: [resto, apartado, conCodigo, completo]))
            .filter { $0.id.contains("Zeta") }
        #expect(filas.map(\.id) == [completo.repo, apartado.repo], "lo que está en cuarentena se ve en la lista")
        #expect(filas.first?.copias.map(\.repo) == [conCodigo.repo, resto.repo])
        #expect(PresentacionEjecucion.accion(completo) == .instalar(motor))
        #expect(PresentacionEjecucion.accion(resto) == .descargar)
        #expect(PresentacionEjecucion.accion(conCodigo) == .abrir(TextosZona02a.t("ejecucion.revisar-codigo")))
    }

    @Test("el borrador y la visión de un modelo se cuentan en su ficha, no como otro modelo")
    func piezas() throws {
        func pieza(_ repo: String, papel: String, de: [String]) throws -> ModeloEjecutable {
            let nombre = try #require(repo.split(separator: "/").last)
            let json = #"{"repo":"\#(repo)","nombre":"\#(nombre)","ejecutable":false,"estado":"pieza","pieza":{"papel":"\#(papel)","de":\#(de)},"motivo":"Pieza"}"#
            return try JSONDecoder().decode(ModeloEjecutable.self, from: Data(json.utf8))
        }
        let base = InventarioModelos.construir(try fuentes(motores: [], ejecutables: []))
        let declarado = try #require(base.first)
        let zeta = ModeloEjecutable(repo: "org/Zeta-9B", nombre: "Zeta-9B", ejecutable: true, estado: .lista)
        let vision = try pieza("otra/Vision", papel: "vision", de: [declarado.id])
        let borrador = try pieza("org/Zeta-9B-DFlash2", papel: "borrador", de: [])
        let huerfana = try pieza("org/Omega-3B-DFlash2", papel: "borrador", de: [])
        let filas = InventarioModelos.construir(try fuentes(motores: [], ejecutables: [zeta, vision, borrador, huerfana]))
        #expect(filas.map(\.id) == base.map(\.id) + [zeta.repo, huerfana.repo])
        #expect(filas.first { $0.id == declarado.id }?.copias == [vision])
        #expect(filas.first { $0.id == zeta.repo }?.copias == [borrador] && filas.last?.copias == [])
        #expect(PresentacionEjecucion.accion(borrador) == nil && PresentacionEjecucion.motivo(borrador) == "Pieza")
    }

    @Test("una pieza va con su modelo o conserva su fila: nunca deja de verse ni se cuelga de otro")
    func piezasSinDueno() throws {
        func pieza(_ nombre: String, de: [String] = []) -> ModeloEjecutable {
            ModeloEjecutable(repo: "org/\(nombre)", nombre: nombre, ejecutable: false, estado: .pieza, pieza: .init(papel: "borrador", de: de))
        }
        func modelo(_ nombre: String, _ estado: EstadoEjecutable = .lista) -> ModeloEjecutable {
            ModeloEjecutable(repo: "org/\(nombre)", nombre: nombre, ejecutable: estado == .lista, estado: estado)
        }
        let casos: [(pieza: ModeloEjecutable, modelo: ModeloEjecutable, suya: Bool)] = [
            (pieza("Zeta-9B-MTP-GGUF"), modelo("Zeta-9B-GGUF", .noCompatible), true),
            (pieza("mmproj-Zeta-9B"), modelo("Zeta-9B-4bit"), true),
            (pieza("Zeta-9B-DFlash2"), modelo("Zeta-9B-Instruct-4bit"), false),
            (pieza("Zeta-35B-DFlash2"), modelo("Zeta"), false),
            (pieza("Ajena-DFlash2", de: ["no-esta-en-la-lista"]), modelo("Zeta-9B"), false),
        ]
        for caso in casos {
            let filas = InventarioModelos.construir(try fuentes(motores: [], ejecutables: [caso.modelo, caso.pieza]))
            let suya = try #require(filas.first { $0.id == caso.modelo.repo })
            #expect(suya.copias == (caso.suya ? [caso.pieza] : []), "\(caso.pieza.nombre) con \(caso.modelo.nombre)")
            #expect(filas.contains { $0.id == caso.pieza.repo } == !caso.suya, "\(caso.pieza.nombre) con \(caso.modelo.nombre)")
            #expect(filas.filter { [caso.modelo.repo, caso.pieza.repo].contains($0.id) }.allSatisfy { $0.repoBorrable == $0.id }, "se pueden borrar")
        }
        let delCatalogo = try #require(InventarioModelos.construir(try fuentes(motores: [], ejecutables: [])).first)
        #expect(delCatalogo.repoBorrable == nil)
    }

    @Test("un modelo de MFLUX o MLX-Audio no es copia de sí mismo, y solo se borra desde aquí si falta su motor", arguments: [true, false])
    func modeloDeMotorEntero(instalado: Bool) throws {
        let repo = "Runpod/FLUX.2-klein-4B-mflux-4bit"
        var raiz = try #require(JSONSerialization.jsonObject(with: Fixture.datos("modelos_servicios_motores")) as? [String: Any])
        var mflux = try #require((raiz["motores"] as? [[String: Any]])?.first { $0["id"] as? String == "mflux" })
        mflux["version_instalada"] = instalado ? "0.18.0" as Any : NSNull()
        mflux["modelos"] = [["id": "hf:\(repo)@\(String(repeating: "a", count: 40))", "nombre": repo, "repo": repo,
                              "modalidad": "imagen", "modalidades": ["imagen"]]]
        raiz["motores"] = [mflux]
        let motores = try JSONDecoder().decode(RespuestaMotores.self, from: JSONSerialization.data(withJSONObject: raiz)).motores
        let enDisco = ModeloEjecutable(repo: repo, nombre: "FLUX.2-klein-4B-mflux-4bit", ejecutable: instalado,
                                       estado: instalado ? .motorHabitual : .faltaMotor)
        let filas = InventarioModelos.construir(try fuentes(motores: motores, ejecutables: [enDisco])).filter { $0.repo == repo }
        #expect(filas.count == 1 && filas.first?.copias == [])
        #expect(filas.first?.id.hasPrefix("hf:") == true, "es la fila del motor, no la del repositorio suelto")
        #expect(filas.first?.ejecucion?.estado == (instalado ? .motorHabitual : .faltaMotor))
        #expect(filas.first?.repoBorrable == (instalado ? nil : repo))
    }

    @Test("Las piezas van aparte, en una línea que dice de qué son; las tarjetas sin medidas no comparten fila con las demás")
    @MainActor
    func piezasYTarjetasEscuetas() async throws {
        func fila(_ id: String, gib: Double?, tokS: Double?, estado: EstadoEjecutable = .motorHabitual, motivo: String? = nil) -> FilaModelo {
            FilaModelo(resumen: ResumenModelo.construir(modelo: ModeloSnapshot(
                idBackend: id, nombre: id, motor: "mlx", servidorPropio: true, activo: false, trabajando: false, ramGib: gib,
                usuarios: [], contexto: nil, vision: false, opcionesContexto: [], razonamiento: nil, razonamientoForzar: false,
                nivelesRazonamiento: [], motores: ["mlx"], motorElegido: "mlx", tokS: nil), medidas: nil, pruebas: []),
                modalidades: ["audio_voz"], rendimientoPublicado: tokS.map { RendimientoInventario(texto: "\($0) tok/s", detalle: "Prueba") },
                ejecucion: ModeloEjecutable(repo: id, nombre: id, ejecutable: estado == .motorHabitual, estado: estado, motivo: motivo))
        }
        let filas = [fila("Alfa 7B", gib: 5, tokS: 80), fila("Beta 4B", gib: nil, tokS: nil), fila("Gamma 9B", gib: 7, tokS: 60)]
        let rejilla = RepartoTarjetasInventario.repartir(filas, enRejilla: true)
        #expect(rejilla.filas.map(\.id) == ["Alfa 7B", "Gamma 9B", "Beta 4B"] && rejilla.conMedidas == 2)
        #expect(RepartoTarjetasInventario.repartir(filas, enRejilla: false).filas.map(\.id) == filas.map(\.id))

        // Una tarjeta sin datos dice para qué sirve y mide lo que ocupa: bastante menos que una completa.
        func alto(_ fila: FilaModelo, escueta: Bool) throws -> CGFloat {
            try MedidorBrida.medir(TarjetaModelo(fila: fila, claveModalidad: "audio_voz", escueta: escueta, abrir: {})
                .fixedSize(horizontal: false, vertical: true), ancho: 320).height
        }
        let (corta, completa) = (try alto(filas[1], escueta: true), try alto(filas[0], escueta: false))
        #expect(corta < 0.75 * completa, "\(corta) frente a \(completa)")
        // La completa tampoco reserva renglones vacíos: un nombre de una línea no guarda el sitio de dos.
        let larga = try alto(fila("Un nombre tan largo que no cabe en una línea de esta tarjeta", gib: 5, tokS: 80), escueta: false)
        #expect(completa < 280 && larga > completa, "\(completa) y, con dos líneas, \(larga)")

        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("piezas-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta); RegistroIdiomaActivo.compartido.restablecer() }
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: carpeta)
        entorno.almacen.inventario.valor = filas + [fila("Lector 0.8B", gib: nil, tokS: nil, estado: .pieza,
                                                         motivo: "Es una pieza de Laya: la usa por dentro")]
        PreferenciaVista.guardar(modo: .rejilla, densidad: .comoda, en: "inventario", defaults: entorno.defaults)
        let escena = EscenaArbol(entorno.raiz { VistaInventario(defaults: entorno.defaults) }, ancho: 1_200, alto: 1_800)
        defer { escena.cerrar() }
        #expect(await escena.esperar { escena.textos.contains { $0.contains("Es una pieza de Laya") } })
        #expect(escena.textos.contains("3 modelos"), "la pieza no cuenta como un modelo más")
        #expect(escena.textos.contains { $0.localizedCaseInsensitiveCompare("Piezas que usan otros modelos") == .orderedSame })
        let tarjetas = escena.descendientes().filter { EscenaArbol.texto($0, "accessibilityIdentifier") == "fila-inventario" }
        #expect(!tarjetas.contains { EscenaArbol.texto($0, "accessibilityLabel")?.contains("Lector 0.8B") == true })
    }
}

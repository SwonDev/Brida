//
//  MotoresTests.swift — inventario, curvas, caché y `motor instalar` con dobles
//
//  Sin `modelos-control` real: fixtures capturadas de órdenes de lectura y un
//  ejecutor que registra cada orden y el JSON enviado por stdin.
//

import AppKit
import Foundation
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Motores: inventario, curvas y caché", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct MotoresTests {
    private func almacen(_ registro: RegistroMotores) -> AlmacenApp {
        let ejecutor = MotoresDoble.respuesta(registro: registro) { orden in
            switch orden {
            case .motores: return try Fixture.datos("motores_catalogo")
            case .medidas: return try Fixture.datos("medidas_curvas_reales")
            case .benchmarkMultimedia:
                return Data(#"{"version_contrato":1,"capturado":"2026-11-25 05:16:00","series":[],"error":null}"#.utf8)
            case .uso: return try Fixture.datos("uso_exito")
            default: return Data()
            }
        }
        let capturado = MarcaFrescura.parsear(
            (try? JSONDecoder().decode(RespuestaMotores.self,
                from: Fixture.datos("motores_catalogo")).capturado) ?? ""
        ) ?? Date()
        return AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor),
                          ahora: { capturado.addingTimeInterval(60) })
    }

    @Test("El catálogo se pliega solo en columna estrecha y se puede abrir")
    func catalogoCompacto() {
        #expect(!ListaMotores.catalogoVisible(ancho: 899, abierto: false))
        #expect(ListaMotores.catalogoVisible(ancho: 899, abierto: true))
        #expect(ListaMotores.catalogoVisible(ancho: 900, abierto: false))
        #expect(!ListaMotores.columnas(ancho: 959).version)
        #expect(ListaMotores.columnas(ancho: 960).version)
        #expect(!ListaMotores.columnas(ancho: 1079).tipo)
        #expect(ListaMotores.columnas(ancho: 1080).tipo)
    }

    @Test("El inventario real clasifica bloqueo, experimental y versiones")
    func inventarioReal() async throws {
        let registro = RegistroMotores()
        let almacen = almacen(registro)
        await almacen.cargarMotores()

        #expect(almacen.motoresCatalogo.fase == .listo)
        let filas = MotorDatos.filas(almacen.motoresCatalogo.valor)
        #expect(filas.count == 14)
        let splash = try #require(filas.first { $0.id == "splash" })
        #expect([.instalado, .actualizacion, .noInstalado].contains(splash.situacion), "un freno a la versión siguiente no es un problema del motor")
        let atomic = try #require(filas.first { $0.id == "atomic" })
        #expect(atomic.situacion != .problema)
        #expect(almacen.curvasMotores != nil)
        #expect(almacen.benchmarkMultimediaMotores?.series.isEmpty == true)
        let ordenes = registro.snapshot().ordenes
        #expect(ordenes.count == 4)
        for orden in [OrdenBackend.motores, .medidas, .benchmarkMultimedia, .uso] {
            #expect(ordenes.filter { $0 == orden }.count == 1)
        }
        #expect(almacen.numeroLecturas == 2)
    }

    @Test("Los metadatos ausentes se conservan como ausencia")
    func datosAusentes() throws {
        let motor = try Fixture.decodificar(RespuestaMotores.self, "motores_catalogo")
        let llamacpp = try #require(motor.motores.first { $0.id == "llamacpp" })
        let fila = FilaMotor(llamacpp)
        #expect(fila.origen == nil)
        #expect(fila.hash == nil)
        #expect(fila.versionDisponible == nil)
        #expect(!fila.permitePropuestaInstalacion)
    }

    @Test("Solo se ofrece propuesta si el backend declara el motor instalable")
    func propuestaSoloSiInstalable() throws {
        var objeto = try Fixture.objeto("motores_catalogo")
        var motores = try #require(objeto["motores"] as? [[String: Any]])
        func mutar(_ id: String, _ cambios: [String: Any]) throws {
            let indice = try #require(motores.firstIndex { ($0["id"] as? String) == id })
            motores[indice].merge(cambios) { _, nuevo in nuevo }
        }
        try mutar("rapid-mlx", ["instalable": false,
                                "motivo_no_instalable": "el registro no tiene todavía una receta de instalación verificada"])
        try mutar("mlx-vlm", ["instalable": true])
        objeto["motores"] = motores
        let respuesta = try JSONDecoder().decode(RespuestaMotores.self, from: Fixture.datos(objeto))
        let filas = MotorDatos.filas(respuesta)
        let conocido = try #require(filas.first { $0.id == "rapid-mlx" })
        #expect(conocido.situacion == .noInstalado)
        #expect(!conocido.permitePropuestaInstalacion)
        #expect(conocido.motivoNoInstalable?.contains("receta de instalación") == true)
        let instalable = try #require(filas.first { $0.id == "mlx-vlm" })
        #expect(instalable.situacion == .noInstalado)
        #expect(instalable.permitePropuestaInstalacion)

        // Un catálogo anterior, sin el campo, tampoco ofrece la propuesta.
        let legado = try Fixture.decodificar(RespuestaMotores.self, "motores_catalogo")
        let vlmLegado = try #require(MotorDatos.filas(legado).first { $0.id == "mlx-vlm" })
        #expect(vlmLegado.situacion == .noInstalado)
        #expect(!vlmLegado.permitePropuestaInstalacion)
    }

    @Test("Un motor que aún no conversa se puede instalar y lo dice")
    func sinServidor() throws {
        var objeto = try Fixture.objeto("motores_catalogo")
        var motores = try #require(objeto["motores"] as? [[String: Any]])
        let indice = try #require(motores.firstIndex { ($0["id"] as? String) == "mlx-vlm" })
        motores[indice].merge(["instalable": true, "sin_servidor": "Todavía no sirve para conversar."]) { _, nuevo in nuevo }
        objeto["motores"] = motores
        let filas = MotorDatos.filas(try JSONDecoder().decode(RespuestaMotores.self, from: Fixture.datos(objeto)))
        let motor = try #require(filas.first { $0.id == "mlx-vlm" })
        #expect(motor.permitePropuestaInstalacion)
        #expect(motor.sinServidor == "Todavía no sirve para conversar.")
        #expect(filas.filter { $0.sinServidor != nil }.map(\.id) == ["mlx-vlm"])
    }

    nonisolated private static let capturas = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_MOTORES"]

    @Test("Captura del detalle de un motor que aún no conversa", .enabled(if: Self.capturas != nil))
    func capturarSinServidor() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.capturas), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("motores-\(UUID().uuidString)", isDirectory: true)
        for carpeta in [salida, temporal] { try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true) }
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for icono in IconoBrida.allCases {
            for lado in [24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) }
        }
        var objeto = try Fixture.objeto("motores_catalogo")
        let motores = try #require(objeto["motores"] as? [[String: Any]])
        var motor = try #require(motores.first { ($0["id"] as? String) == "mlx-vlm" })
        motor.merge([
            "id": "llama-blood", "instalable": true, "canal": "experimental", "origen_oficial": "Heman10x-NGU/llama.blood",
            "sin_servidor": "Se puede instalar, pero todavía no sirve para conversar: no tiene servidor y solo abre Llama 3.2 "
                + "de 1B y 3B. Brida mira cada versión nueva y avisará cuando sirva para tus modelos.",
        ]) { _, nuevo in nuevo }
        objeto["motores"] = [motor]
        let filas = MotorDatos.filas(try JSONDecoder().decode(RespuestaMotores.self, from: Fixture.datos(objeto)))
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: temporal)
        for oscuro in [false, true] {
            try await CapturasInterfazTests.fotografiar(entorno.raiz {
                ListaMotores(filas: filas, preparar: { _ in }, abiertos: ["llama-blood"])
                    .padding(Estilo.margenContenido).frame(maxHeight: .infinity, alignment: .top)
            }, ancho: 1_100, alto: 520, oscuro: oscuro, en: salida.appendingPathComponent("blood-\(oscuro ? "oscuro" : "claro").png"))
        }
    }

    @Test("El benchmark real de MTPLX solo se vincula a su versión instalada")
    func benchmarkPublicadoCoincidente() throws {
        let motores = try Fixture.decodificar(RespuestaMotores.self, "motores_catalogo")
        let curvas = try Fixture.decodificar(RespuestaCurvas.self, "medidas_curvas_reales")
        let mtplx = try #require(MotorDatos.filas(motores, curvas: curvas).first { $0.id == "mtplx" })

        #expect(mtplx.versionInstalada == "2.13.3")
        #expect(mtplx.benchmark?.tokSMediana == 94.52)
        #expect(mtplx.benchmark?.version == "2.13.3")
        #expect(mtplx.benchmark?.pasadas == 3)
        #expect(mtplx.instalado)
        #expect(!mtplx.permitePropuestaInstalacion)

        let mlxServe = try #require(MotorDatos.filas(motores).first { $0.id == "mlx-serve" })
        #expect(mlxServe.versionInstalada == "26.11.4-pre-release.1")

        var objeto = try Fixture.objeto("medidas_curvas_reales")
        var modelos = try #require(objeto["inkling-2-mini"] as? [String: Any])
        var mtplxPorTipo = try #require(modelos["mtplx"] as? [String: Any])
        var benchmark = try #require(mtplxPorTipo["benchmark"] as? [String: Any])
        benchmark["version_motor"] = "2.13.2"
        mtplxPorTipo["benchmark"] = benchmark
        modelos["mtplx"] = mtplxPorTipo
        objeto["inkling-2-mini"] = modelos
        let otraVersion = try JSONDecoder().decode(RespuestaCurvas.self, from: Fixture.datos(objeto))
        let noCoincidente = try #require(MotorDatos.filas(motores, curvas: otraVersion).first { $0.id == "mtplx" })
        #expect(noCoincidente.benchmark == nil)
    }

    @Test("Sin dos versiones informadas no hay regresión de caché")
    func sinRegresion() async throws {
        let uso = try Fixture.decodificar(RespuestaUso.self, "uso_exito")
        #expect(MotorDatos.regresiones(uso, instalados: ["inkling-2-mini"]).isEmpty)
    }

    @Test("La caída de tasa identifica modelo, motor y versión")
    func regresionDetectada() throws {
        let uso = try Fixture.decodificar(RespuestaUso.self, "uso_regresion")
        let avisos = MotorDatos.regresiones(uso, instalados: ["inkling-2-mini"])
        let aviso = try #require(avisos.first)
        #expect(aviso.modelo == "inkling-2-mini")
        #expect(aviso.motor == "mtplx")
        #expect(aviso.version == "2.13.4")
        #expect(aviso.espera > aviso.esperaAnterior)
        #expect(aviso.titular.contains("8,4 s") && aviso.titular.contains("5,1 s"))
        #expect(aviso.resumen.contains("61 %") && aviso.resumen.contains("2.13.3"))
        let conNombre = MotorDatos.regresiones(uso, instalados: ["inkling-2-mini"], nombres: ["inkling-2-mini": "Inkling 2 Mini afinado"])
        #expect(conNombre.first?.titular.contains("Inkling 2 Mini afinado") == true)
    }

    @Test("De un modelo que ya no está en este Mac no se avisa, y tampoco antes de saber cuáles hay")
    func regresionDeUnModeloRetirado() throws {
        let uso = try Fixture.decodificar(RespuestaUso.self, "uso_regresion")
        #expect(MotorDatos.regresiones(uso, instalados: ["mistral-5-nano-95b"]).isEmpty)
        #expect(MotorDatos.regresiones(uso, instalados: nil).isEmpty)
    }

    @Test("Solo se avisa de lo que el servicio da por más lento: que baje la caché no basta")
    func soloSiVaMasLento() throws {
        var objeto = try Fixture.objeto("uso_regresion")
        var cache = try #require(objeto["cache"] as? [[String: Any]])
        for indice in cache.indices { cache[indice]["mas_lento"] = false }
        objeto["cache"] = cache
        let uso = try JSONDecoder().decode(RespuestaUso.self, from: Fixture.datos(objeto))
        #expect(MotorDatos.regresiones(uso, instalados: ["inkling-2-mini"]).isEmpty)
    }

    @Test("La situación la dice el servicio; que un motor esté sirviendo, la app")
    func situacionDelServicio() throws {
        func fila(_ situacion: String, version: String? = "1") throws -> FilaMotor {
            let v = version.map { "\"\($0)\"" } ?? "null"
            return FilaMotor(try JSONDecoder().decode(MotorCatalogo.self, from: Data("""
            {"id":"splash","version_instalada":\(v),"version_disponible":"2","origen_oficial":null,"sha256":null,"salud":null,
             "estado":"bloqueado: el fallo #735 sigue abierto","modelos_compatibles":[],"situacion":"\(situacion)",
             "situacion_detalle":"Funciona. La versión siguiente tiene un fallo conocido."}
            """.utf8)))
        }
        let instalado = try fila("instalado")
        #expect(instalado.presentacionEstado().texto == "Instalado")
        #expect(instalado.presentacionEstado(enMarcha: true).texto == "En uso")
        #expect(!instalado.actualizacionDisponible)
        #expect(ListaMotores.ayudaEstado(instalado, instalado.presentacionEstado()).contains("fallo conocido"))
        #expect(try fila("actualizacion").presentacionEstado(enMarcha: true).texto == "Hay actualización")
        #expect(try fila("problema").presentacionEstado().tono == .error)
        #expect(try !fila("no_instalado", version: nil).instalado)
    }

    @Test("Las curvas reales descartan puntos cancelados y conservan procedencia")
    func curvasReales() throws {
        let curvas = try Fixture.decodificar(RespuestaCurvas.self, "medidas_curvas_reales")
        let prefill = curvas.puntos(modelo: "inkling-2-mini", motor: "mtplx", tipo: "prefill")
        #expect(prefill.count == 4)
        #expect(prefill.first?.longitud == 1024)
        let decode = curvas.puntos(modelo: "inkling-2-mini", motor: "llamacpp", tipo: "decode-profundidad")
        #expect(decode.count == 4)
        #expect(decode.allSatisfy { $0.detalle.decodeTokS != nil })
        let dosUsuarios = try #require(curvas.hoja(modelo: "inkling-2-mini", motor: "mtplx", tipo: "paralelo-2"))
        #expect(dosUsuarios.tokSAgregado == 93.29)
        #expect(dosUsuarios.pasadas == 2)
    }

    @Test("El aviso de memoria del backend llega a la fila y su ausencia no se inventa")
    func avisoMemoria() throws {
        let aviso = "Rinde mejor con más memoria libre: libera otros modelos"
        let conAviso = #"{"id":"sushi","version_instalada":"1.8.1","version_disponible":null,"origen_oficial":null,"sha256":null,"salud":null,"estado":"instalado","modelos_compatibles":[],"aviso_memoria":"\#(aviso)"}"#
        let motor = try JSONDecoder().decode(MotorCatalogo.self, from: Data(conAviso.utf8))
        #expect(FilaMotor(motor).avisoMemoria == aviso)
        let sinAviso = #"{"id":"omlx","version_instalada":"0.8.4","version_disponible":null,"origen_oficial":null,"sha256":null,"salud":null,"estado":"instalado","modelos_compatibles":[]}"#
        let limpio = try JSONDecoder().decode(MotorCatalogo.self, from: Data(sinAviso.utf8))
        #expect(FilaMotor(limpio).avisoMemoria == nil)
    }
}

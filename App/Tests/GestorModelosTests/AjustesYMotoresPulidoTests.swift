//
//  AjustesYMotoresPulidoTests.swift — versiones que no retroceden, estados legibles, panel de actualización y preferencias
//

import AppKit
import Foundation
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Motores y Ajustes legibles", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct AjustesYMotoresPulidoTests {
    // MARK: - Versiones

    private func motor(instalada: String?, disponible: String, pendiente: Bool = true, estado: String = "al día",
                       enDisco: String? = nil) throws -> FilaMotor {
        let json: [String: Any] = [
            "id": "llamacpp", "version_instalada": instalada ?? NSNull(), "version_en_disco": enDisco ?? NSNull(), "version_disponible": disponible, "estado": estado,
            "actualizacion_pendiente": pendiente, "modelos_compatibles": [], "modalidades": ["texto"],
            "origen_oficial": NSNull(), "sha256": NSNull(), "salud": NSNull(),
        ]
        let datos = try JSONSerialization.data(withJSONObject: json)
        return FilaMotor(try JSONDecoder().decode(MotorCatalogo.self, from: datos))
    }

    @Test("Una versión anterior a la instalada nunca se ofrece como actualización, aunque el aviso diga que sí", arguments: [
        ("b13638", "b13056"), ("26.12.6", "v26.12.2"), ("0.49.3", "0.49.3"),
    ])
    func sinRetroceder(instalada: String, disponible: String) throws {
        let fila = try motor(instalada: instalada, disponible: disponible)
        #expect(!fila.actualizacionDisponible)
        #expect(fila.textoVersion?.contains("→") == false)
    }

    @Test("Una versión posterior sí, y si no se pueden comparar decide el aviso")
    func conNovedad() throws {
        #expect(try motor(instalada: "b13056", disponible: "b13638", pendiente: false).actualizacionDisponible)
        #expect(try motor(instalada: "rama 95e315c", disponible: "rama a1b2c3d").actualizacionDisponible)
        #expect(try !motor(instalada: "rama 95e315c", disponible: "rama a1b2c3d", pendiente: false).actualizacionDisponible)
    }

    /// Los textos son los que guarda el actualizador de un Mac que perdió esos motores y conserva sus cachés.
    @Test("Sin versión activa no se dice «Instalado», diga lo que diga el actualizador", arguments: [
        "v0.1.8: ACE-Step (pipeline PyTorch) v0.1.8: no hay versión corregida compatible; se conserva la instalación actual y se reintenta en la siguiente pasada",
        "c-8db7003+t2.15: IDOL SDK (PyTorch MPS) c-8db7003+t2.15: no hay versión corregida compatible; se conserva la instalación actual y se reintenta en la siguiente pasada",
        "c-95e315c lista, pendiente de prueba (ningún modelo del catálogo usa megakernel)",
    ])
    func sinVersionActiva(estado: String) throws {
        let fila = try motor(instalada: nil, disponible: "v0.1.8", pendiente: false, estado: estado)
        #expect(fila.situacion == .noInstalado && fila.presentacionEstado().texto == "No instalado")
        #expect(fila.textoVersion == nil && ListaMotores.instalados([fila]) == 0)
    }

    @Test("Un cambio de versión ya hecho se lee «Instalado», con la versión de ahora")
    func cambioPasado() throws {
        let fila = try motor(instalada: "v0.50.0", disponible: "v0.50.0", pendiente: false, estado: "actualizado de v0.49.0 a v0.49.3")
        #expect(fila.presentacionEstado().texto == "Instalado" && fila.presentacionEstado().icono == .aplicado)
        #expect(fila.textoVersion == "v0.50.0")
    }

    // MARK: - Pruebas pesadas

    @Test("Las notas de las pruebas no enseñan rutas ni restos de programa")
    func notasLegibles() {
        let faltan = CasoPruebaPesada.legible(
            "faltan: [{'rol': 'codificador', 'nombre': 'umt5.safetensors', 'carpeta': 'text_encoders'}, {'rol': 'vae', 'nombre': 'v'}]")
        #expect(faltan == "Falta el codificador de texto y el decodificador de imagen")
        let roto = CasoPruebaPesada.legible(
            "omlx gana (0.818); mtplx: el motor salió con 1:   File \"/Volumes/Disco/runtimes/x.py\", line 3")
        #expect(roto == "omlx gana (0.818); mtplx: el motor salió con 1")
        #expect(!CasoPruebaPesada.legible("no se pudo leer /Volumes/Disco/modelos/a.gguf").contains("/Volumes"))
    }

    // MARK: - Medidas

    @Test("Se enseña la última medida con cifras: la de ahora o la más reciente del historial")
    func ultimaMedida() throws {
        func ejecucion(_ id: String, _ fecha: String, medida: Bool) throws -> EjecucionBenchmark {
            var json: [String: Any] = ["job_id": id, "modelo": "m", "motor": "mlx", "estado": "completado", "fecha": fecha]
            if medida { json["resultado"] = ["decode_tok_s": 60.0] }
            return try JSONDecoder().decode(EjecucionBenchmark.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let vieja = try ejecucion("a", "2026-12-01 10:00:00", medida: true)
        let nueva = try ejecucion("b", "2026-12-20 10:00:00", medida: true)
        let sinCifras = try ejecucion("c", "2026-12-22 10:00:00", medida: false)
        #expect(VistaBenchmarks.ultima(resultado: nil, historial: [vieja, sinCifras, nueva])?.jobId == "b")
        #expect(VistaBenchmarks.ultima(resultado: vieja, historial: [nueva])?.jobId == "a")
        #expect(VistaBenchmarks.ultima(resultado: nil, historial: [sinCifras]) == nil)
    }

    // MARK: - Elección de modelo

    @Test("Sin elección previa se empieza por el modelo cargado, después el último usado y el predeterminado")
    func modeloPreferido() {
        let ids = ["a", "b", "c"]
        #expect(EleccionModelo.preferido(ids, cargados: ["b"], ultimo: "c", predeterminado: "a") == "b")
        #expect(EleccionModelo.preferido(ids, cargados: ["b", "c"], ultimo: "c", predeterminado: "a") == "c")
        #expect(EleccionModelo.preferido(ids, cargados: [], ultimo: "borrado", predeterminado: "c") == "c")
        #expect(EleccionModelo.preferido(ids, cargados: ["otro"]) == "a")
        #expect(EleccionModelo.preferido([], cargados: ["a"]) == nil)
    }

    @Test("El Asistente y las medidas no ofrecen un modelo que Inventario no puede ejecutar")
    func soloEjecutables() {
        func fila(_ id: String, activo: Bool = false, ejecutable: Bool?) -> FilaModelo {
            let modelo = ModeloSnapshot(
                idBackend: id, nombre: id, motor: "mlx-serve", servidorPropio: true, activo: activo, trabajando: false,
                ramGib: nil, usuarios: [], contexto: 32_768, vision: false, opcionesContexto: [], razonamiento: nil,
                razonamientoForzar: false, nivelesRazonamiento: [], motores: ["mlx-serve"], motorElegido: "mlx-serve", tokS: nil)
            return FilaModelo(
                resumen: ResumenModelo.construir(modelo: modelo, medidas: nil, pruebas: [], lectura: .correcta),
                modalidades: ["texto"],
                ejecucion: ejecutable.map { ModeloEjecutable(repo: id, nombre: id, ejecutable: $0, estado: $0 ? .motorHabitual : .faltaMotor) })
        }
        let filas = [fila("a-borrador", ejecutable: false), fila("b-parado", ejecutable: true), fila("c-cargado", activo: true, ejecutable: nil)]
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
                                 lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
                                 ahora: Date.init, firmador: FirmadorFalsoBrida())
        almacen.inventario.valor = filas
        almacen.inventario.fase = .listo
        #expect(almacen.modelosConversacion == ["b-parado", "c-cargado"])
        #expect(almacen.modeloConversacionPreferido == "c-cargado")
        let medidas = AlmacenBenchmarks(ejecutor: EjecutorDoble { _ in nil }, firmador: FirmadorFalsoBrida())
        medidas.cargarCatalogo(modelos: filas, motores: [])
        #expect(medidas.modelos == ["b-parado", "c-cargado"])
        #expect(medidas.modelo == "c-cargado")
    }

    // MARK: - Panel de actualización

    @Test("Un repositorio largo no ensancha el panel de actualización")
    func panelDeActualizacionCabe() {
        _ = FuentesBrida.registrar()
        let largo = "una-organizacion-con-nombre-muy-largo/una-aplicacion-con-nombre-todavia-mas-largo-que-no-cabe"
        let vista = PanelActualizacionBrida.filaRepositorio(largo)
        let ancho = NSHostingController(rootView: vista).sizeThatFits(in: CGSize(width: 440, height: 2_000)).width
        #expect(ancho <= 440, "la fila pide \(ancho) pt en un panel de 440")
    }

    @Test("Las claves de las medidas son las del servicio en cualquier idioma")
    func clavesSinTraducir() throws {
        let fuente = try String(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/GestorModelos/VistaMotores+Benchmarks.swift"), encoding: .utf8)
        let inicio = try #require(fuente.range(of: "var claveBackend: String {"))
        let fin = try #require(fuente.range(of: "func valor(", range: inicio.upperBound..<fuente.endIndex))
        #expect(!fuente[inicio.upperBound..<fin.lowerBound].contains("TextosZona02d"))
        #expect(MetricaHistorialBenchmark.memoria.claveBackend == "memoria")
    }

    @Test("El registro dice cómo acabó cada operación y, si no consta, no dice nada", arguments: [
        ("completado", DesenlaceRegistro.bien), ("aplicado", .bien), ("fallido", .fallo), ("cancelado", .cancelado),
        ("aplazado", .aplazado), ("en_curso", .enCurso), ("revertido", .deshecho), ("otro", nil), (nil, nil),
    ] as [(String?, DesenlaceRegistro?)])
    func desenlaceDelRegistro(resultado: String?, esperado: DesenlaceRegistro?) {
        let evento = EventoActividad(id: "x", fecha: "2026-12-23T10:00:00", fuente: "trabajo", severidad: .info,
                                     resultado: resultado, tipo: "generacion", resumen: "Generación",
                                     operacionId: "0123456789abcdef")
        let operaciones = RegistroEdicion.agruparOperaciones(RegistroEdicion.preparar([evento]))
        #expect(operaciones.map(\.desenlace) == [esperado])
    }

    @Test("Las piezas que faltan se nombran igual en las notas de antes y en las de ahora")
    func piezasQueFaltan() {
        let ahora = CasoPruebaPesada.legible("faltan: codificador, vae")
        #expect(ahora == "Falta el codificador de texto y el decodificador de imagen")
        #expect(CasoPruebaPesada.legible("faltan: [{'rol': 'codificador'}, {'rol': 'vae'}]") == ahora)
        #expect(CasoPruebaPesada.legible("faltan: clip_l.safetensors").contains("clip_l.safetensors"))
    }
}

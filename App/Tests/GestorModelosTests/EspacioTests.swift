//
//  EspacioTests.swift — desinstalar motores, «Optimizar espacio», conversaciones y espacio retenido
//
//  `espacio_muestras.json` lleva las respuestas del gestor en los tres idiomas, con sus propios textos. Las capturas
//  solo corren con BRIDA_CAPTURAS_ESPACIO=<carpeta> y `--filter EspacioTests`: cambian el idioma de toda la app, y otras
//  pruebas a la vez leerían textos en otro idioma. Nada llama al backend.
//

import AppKit
@testable import GestorModelos
@testable import GestorModelosCore
import SwiftUI
import Testing

@Suite("Espacio: motores, conversaciones y limpieza", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct EspacioTests {
    /// El plazo general es de medio minuto, y antes de quitar un modelo se mira quién más usa sus archivos.
    @Test("Lo que borra pesos tiene tiempo para mirar quién los usa")
    func plazosDeBorrado() {
        for orden in [OrdenBackend.gestion(.eliminar), .actualizarModeloBorrarAnterior, .limpiezaPreparar, .limpiezaEjecutar] {
            #expect((orden.tiempoMaximo ?? .zero) >= .seconds(180), "\(orden)")
        }
    }

    // MARK: Muestras

    nonisolated static func muestra(_ nombre: String, idioma: String = "es") throws -> Data {
        let todo = try #require(try JSONSerialization.jsonObject(with: Fixture.datos("espacio_muestras")) as? [String: [String: Any]])
        return try JSONSerialization.data(withJSONObject: try #require(todo[idioma]?[nombre]))
    }

    nonisolated static func leer<T: Decodable>(_ tipo: T.Type, _ nombre: String) throws -> T {
        try JSONDecoder().decode(tipo, from: muestra(nombre))
    }

    /// Contesta con las muestras y apunta cada orden con su entrada.
    actor Ejecutor: EjecutorBackend {
        private(set) var recibido: [(orden: OrdenBackend, entrada: Data?)] = []
        let idioma: String

        init(idioma: String = "es") { self.idioma = idioma }

        func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
            recibido.append((orden, jsonStdin))
            let nombre: String
            switch orden {
            case .motorDesinstalarPreparar: nombre = "desinstalar_previa"
            case .motorDesinstalarConfirmar, .motorDesinstalarCancelar: nombre = "desinstalar_hecho"
            case .conversaciones, .conversacionesLimite: nombre = "conversaciones"
            case .espacioRetenido: nombre = "retenido"
            case .limpiezaPreparar:
                let entrada = jsonStdin.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                nombre = entrada?["seleccion"] == nil ? "limpieza" : "limpieza_preparada"
            case .limpiezaEjecutar: nombre = "limpieza_hecha"
            case .motores: nombre = "motores"
            case .almacenamiento: return try respuestaFixture(orden, "almacenamiento_mapa_real").get()
            default: throw DobleAlmacenError.sinRespuesta(orden)
            }
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: try EspacioTests.muestra(nombre, idioma: idioma))
        }

        func entrada(de orden: OrdenBackend) -> Data? { recibido.last { $0.orden == orden }?.entrada }
    }

    // MARK: Órdenes

    @Test("Las órdenes de espacio se analizan solo en su forma exacta", arguments: [
        ["motor-desinstalar", "comfyui", "--json"], ["motor-desinstalar", "--json-stdin"],
        ["motor-desinstalar", "cancelar", "comfyui", "--json"], ["conversaciones", "--json"],
        ["conversaciones", "limite", "auto", "--json"], ["conversaciones", "limite", "50", "--json"],
        ["espacio-retenido", "--json"],
    ])
    func ordenes(argv: [String]) throws {
        #expect(try #require(OrdenBackend(argv: argv)).argumentos == argv)
    }

    @Test("Lo que no es una orden de espacio no pasa", arguments: [
        ["motor-desinstalar", "--json"], ["motor-desinstalar", "cancelar", "--json"], ["motor-desinstalar", "../x", "--json"],
        ["conversaciones", "limite", "-1", "--json"], ["conversaciones", "limite", "050", "--json"],
        ["conversaciones", "limite", "mucho", "--json"], ["espacio-retenido"],
    ])
    func ordenesRechazadas(argv: [String]) { #expect(OrdenBackend(argv: argv) == nil) }

    // MARK: Desinstalar

    @Test("Desinstalar envía la huella de la previa y la firma, y enseña lo medido")
    func desinstalar() async throws {
        let ejecutor = Ejecutor()
        let almacen = AlmacenDesinstalarMotor(cliente: BackendCliente(ejecutor: ejecutor), firmador: FirmadorFalsoBrida())
        await almacen.preparar("comfyui")
        #expect(almacen.fase == .preparado)
        let huella = try #require(almacen.previa?.confirmacion?.huella)
        #expect(almacen.previa?.modelos?.first { $0.motorDespues == nil }?.nombre == "Wan 3")
        #expect(almacen.previa.flatMap(TextosEspacio.seQueda)?.contains("models") == true)

        await almacen.desinstalar(confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.motorDesinstalar.rawValue, huella: huella))
        #expect(almacen.fase == .terminado)
        #expect(almacen.resultado?.liberados == 4_200_000_000)
        let enviado = try #require(await ejecutor.entrada(de: .motorDesinstalarConfirmar))
        let entrada = try #require(try JSONSerialization.jsonObject(with: enviado) as? [String: Any])
        #expect(entrada["motor"] as? String == "comfyui")
        let confirmacion = try #require(entrada["confirmacion"] as? [String: Any])
        #expect(confirmacion["huella"] as? String == huella)
        #expect(confirmacion["confirmado"] as? Bool == true)
        #expect(confirmacion["firma"] != nil)
    }

    @Test("Sin previa no se desinstala nada")
    func sinPrevia() async {
        let ejecutor = Ejecutor()
        let almacen = AlmacenDesinstalarMotor(cliente: BackendCliente(ejecutor: ejecutor), firmador: FirmadorFalsoBrida())
        await almacen.desinstalar(confirmacion: .trasClicExplicito(accion: "motor.desinstalar", huella: "x"))
        #expect(await ejecutor.recibido.isEmpty)
    }

    @Test("Un motor desinstalado sigue en la lista, sin plan automático y con su tamaño")
    func filaDesinstalada() throws {
        let filas = try Self.leer(RespuestaMotores.self, "motores").motores.map { FilaMotor($0) }
        let quitado = try #require(filas.first { $0.id == "comfyui" })
        #expect(quitado.situacion == .noInstalado)
        #expect(quitado.desinstalado?.terminado == true)
        let boton = TextosEspacio.instalar(bytes: quitado.desinstalado?.bytes)
        #expect(boton.contains(FormatoNumeros.bytes(Int64(4_300_000_000))))
        #expect(filas.first { $0.id == "splash" }?.desinstalado?.esperando == true)
        #expect(filas.first { $0.id == "mflux" }?.desinstalable == true)
        #expect(filas.first { $0.id == "llamacpp" }?.motivoNoDesinstalable?.isEmpty == false)
    }

    /// La misma plantilla de vídeo en ComfyUI, sin instalar, y en otro motor.
    private static func recursosDeVideo(otroInstalado: Bool) throws -> RespuestaRecursosGenerar {
        var datos = try #require(try JSONSerialization.jsonObject(
            with: Fixture.datos("generar_recursos_video_real")) as? [String: Any])
        let plantillas = try #require(datos["plantillas"] as? [[String: Any]])
        var suya = try #require(plantillas.first { $0["tipo"] as? String == "video" })
        suya["motor"] = "comfyui"
        var otra = suya
        otra["id"] = "otra"
        otra["motor"] = "mlx-video"
        datos["plantillas"] = [suya, otra]
        datos["motores"] = ["comfyui": ["instalado": false], "mlx-video": ["instalado": otroInstalado]]
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: JSONSerialization.data(withJSONObject: datos))
    }

    @Test("El Estudio ofrece el motor solo si nadie más cubre ese modo")
    func oferta() throws {
        let catalogo = try Self.leer(RespuestaMotores.self, "motores").motores
        let recursos = Self.recursosDeVideo(otroInstalado:)
        let ofertas = OfertaMotor.ofertas(.video, recursos: try recursos(false), catalogo: catalogo)
        #expect(ofertas.map(\.motor) == ["comfyui"])
        #expect(ofertas.first?.bytes == 4_300_000_000)
        #expect(OfertaMotor.ofertas(.video, recursos: try recursos(true), catalogo: catalogo).isEmpty)
        #expect(OfertaMotor.ofertas(.imagen, recursos: try recursos(false), catalogo: catalogo).isEmpty)
    }

    // MARK: Optimizar espacio

    private func limpieza(_ ejecutor: Ejecutor) -> AlmacenLimpieza {
        AlmacenLimpieza(cliente: BackendCliente(ejecutor: ejecutor), firmador: FirmadorFalsoBrida())
    }

    @Test("La lista va de más a menos espacio y deja al final lo que no se puede quitar")
    func orden() async throws {
        let almacen = limpieza(Ejecutor())
        await almacen.cargar()
        let quitables = almacen.gruposQuitables, intocables = almacen.gruposIntocables
        #expect(quitables.compactMap(\.bytes) == quitables.compactMap(\.bytes).sorted(by: >))
        #expect(quitables.allSatisfy { $0.elementos.allSatisfy(\.ejecutable) })
        #expect(!intocables.isEmpty && intocables.allSatisfy { !$0.elementos.contains(where: \.ejecutable) })
        #expect((quitables + intocables).flatMap(\.elementos).count == almacen.respuesta?.elementos.count)
    }

    @Test("Cada línea dice qué es, cuándo se usó y cómo se vuelve a tener")
    func lineas() throws {
        let elementos = try Self.leer(RespuestaLimpiezaPreparar.self, "limpieza").elementos
        let motor = try #require(elementos.first { $0.tipo == "motor" && $0.ultimoUso != nil })
        #expect(PresentacionLimpieza.nombre(motor) == "ComfyUI")
        #expect(PresentacionLimpieza.queEs(motor).contains(try #require(TextosEspacio.fecha(motor.ultimoUso))))
        for elemento in elementos where elemento.ejecutable {
            #expect(PresentacionLimpieza.comoVuelve(elemento) != nil)
            #expect(elemento.pierde?.isEmpty == false)
            #expect(PresentacionLimpieza.queEs(elemento).first?.isUppercase == true)
        }
        let intocable = try #require(elementos.first { !$0.ejecutable })
        #expect(PresentacionLimpieza.queEs(intocable).lowercased() == intocable.motivoNoEjecutable?.lowercased())
    }

    @Test("Una revisión antigua o un archivo suelto de Hugging Face se llama como su modelo, no como su huella", arguments: [
        ("hub/models--Org--Qwen4-35B-A3B-GSQ-RCO-GGUF/snapshots/59927ab1c064", "revisiones que ya no usa nadie", "Qwen4 35B-A3B"),
        ("hub/blobs/f8/f89930c709b5", "ningún modelo lo usa ya (era de models--org--Muse-Glimmer-1.5-30B)", "Muse Glimmer 1.5 30B"),
        ("hub/blobs/f8/f89930c709b5", "ningún modelo lo usa ya", "f89930c709b5"),
    ])
    func nombreDeHuella(ruta: String, motivo: String, esperado: String) throws {
        let datos = try JSONSerialization.data(withJSONObject: [
            "id": "x", "tipo": "revision_antigua", "ruta": ruta, "motivo": motivo, "ejecutable": true])
        let elemento = try JSONDecoder().decode(ElementoLimpiezaContrato.self, from: datos)
        #expect(PresentacionLimpieza.nombre(elemento) == esperado)
        #expect(!PresentacionLimpieza.queEs(elemento).contains("models--"))
    }

    @Test("Un motor se llama igual que en Motores")
    func nombreDeMotor() throws {
        let datos = Data(#"{"id": "x", "tipo": "version_anterior_motor", "ruta": "motores/ollama/v1", "ejecutable": true, "nombre": "Ollama CLI (daemon)", "motor": "ollama"}"#.utf8)
        #expect(PresentacionLimpieza.nombre(try JSONDecoder().decode(ElementoLimpiezaContrato.self, from: datos)) == "Ollama")
    }

    @Test("«Vaciar» una conversación elige solo esa línea; una ruta que no está no elige nada")
    func vaciarConversacion() async throws {
        let almacen = limpieza(Ejecutor())
        await almacen.cargar()
        almacen.alternarSeleccion(id: try #require(almacen.gruposQuitables.first).primero.id)
        #expect(almacen.elegirSolo(ruta: "/muestra/cache/glimmer"))
        #expect(almacen.elementosSeleccionados.map(\.nombre) == ["Muse Glimmer 1.5"])
        #expect(!almacen.elegirSolo(ruta: "/no/esta"))
    }

    @Test("Al releer tras liberar se conserva lo conseguido y se suelta la selección")
    func releerTrasLiberar() async throws {
        let ejecutor = Ejecutor(), almacen = limpieza(ejecutor)
        await almacen.cargar()
        #expect(almacen.elegirSolo(ruta: "/muestra/cache/glimmer"))
        await almacen.prepararSeleccion()
        let huella = try #require(almacen.preparacionSeleccion?.confirmacion?.huella)
        await almacen.ejecutarLimpieza(confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.limpiezaEjecutar.rawValue, huella: huella))
        await almacen.cargar(conservandoResultado: true)
        #expect(almacen.ejecucion?.liberados == 4_200_000_000)
        #expect(almacen.seleccion.isEmpty)
        #expect(almacen.fase == .listo)
    }

    @Test("El resultado dice lo medido y lo que espera, sin alarmar por ello")
    func resultado() throws {
        let hecha = try Self.leer(RespuestaLimpiezaEjecutar.self, "limpieza_hecha")
        let frases = PresentacionLimpieza.resultado(hecha, balance: BalanceLimpieza(anunciado: 18_500_000_000, ejecucion: hecha))
        #expect(frases.count == 2)
        #expect(frases.first?.contains(FormatoNumeros.bytes(4_200_000_000)) == true)
        #expect(frases.last?.contains("Muse Glimmer 1.5") == true)
    }

    @Test("Parte a la papelera, parte del todo y algo omitido: no hay nada de lo que avisar", arguments: [
        (18, 4, 0, true), (0, 4, 7, true), (18, 1, 0, false), (0, 1, 0, false),
    ])
    func balanceMixto(enPapelera: Int, liberados: Int, omitido: Int, cuadra: Bool) throws {
        let giga = 1_000_000_000
        let quitado = [enPapelera, 4].filter { $0 > 0 }
            .map { #"{"id":"a","tipo":"motor","ruta":"/m","bytes":\#($0 * giga),"papelera":null}"# }.joined(separator: ",")
        let hecha = try JSONDecoder().decode(RespuestaLimpiezaEjecutar.self, from: Data(
            #"{"version_contrato":1,"estado":"ok","error":null,"modo":"papelera","liberados":\#(liberados * giga),"en_papelera":\#(enPapelera * giga),"borrados":[\#(quitado)]}"#.utf8))
        let balance = BalanceLimpieza(anunciado: (enPapelera + 4 + omitido) * giga, ejecucion: hecha)
        #expect((balance.estado == .coincide) == cuadra)
    }

    // MARK: Conversaciones

    @Test("El límite automático enseña su cifra; uno puesto a mano se ofrece aunque no esté en la lista")
    func limites() throws {
        let automatico = try Self.leer(RespuestaConversaciones.self, "conversaciones")
        #expect(PresentacionConversaciones.elegida(automatico) == nil)
        #expect(PresentacionConversaciones.opciones(automatico).first?.titulo.contains("49,4 GB") == true)
        #expect(PresentacionConversaciones.opciones(automatico).compactMap { $0.valor.flatMap { $0 > 0 ? $0 : nil } } == [14, 28, 56, 93, 186])
        #expect(PresentacionConversaciones.opciones(automatico).dropFirst().dropLast().map(\.titulo)
            == ["15 GB", "30,1 GB", "60,1 GB", "99,9 GB", "199,7 GB"])

        var datos = try #require(try JSONSerialization.jsonObject(with: Self.muestra("conversaciones")) as? [String: Any])
        datos["automatico"] = false
        datos["limite_gib"] = 37
        let fijo = try JSONDecoder().decode(RespuestaConversaciones.self, from: JSONSerialization.data(withJSONObject: datos))
        #expect(PresentacionConversaciones.elegida(fijo) == 37)
        #expect(PresentacionConversaciones.opciones(fijo).contains { $0.valor == 37 })
        #expect(PresentacionConversaciones.opciones(fijo).last?.valor == 0)
    }

    @Test("La que quedó de otra versión del motor se dice y no lleva parte del límite")
    func huerfana() throws {
        let base = #""ruta":"/c","motor":"mlx-serve","nombre_motor":"MLX-Serve","bytes":17179869184,"limite_gib":null"#
        func detalle(_ extra: String) throws -> String {
            let fila = try JSONDecoder().decode(ConversacionesDeModelo.self, from: Data("{\(base),\(extra)}".utf8))
            #expect(PresentacionConversaciones.parte(fila) == FormatoNumeros.bytes(17_179_869_184))
            return PresentacionConversaciones.detalle(fila)
        }
        let aviso = TextosZona02d.t("espacio.huerfana")
        #expect(try detalle(#""modelo":"uno","huerfana":true"#) == "MLX-Serve · \(aviso)")
        #expect(try detalle(#""modelo":"uno","huerfana":false"#) == "MLX-Serve")
        #expect(try !detalle(#""modelo":"uno","huerfana":true,"sin_modelo":true"#).contains(aviso), "ya se dice que no está el modelo")
        #expect(try detalle(#""modelo":null,"ajena":true"#) == TextosZona02d.t("espacio.ajena"))
    }

    @Test("Cambiar el límite lo envía al gestor y publica el reparto que contesta")
    func cambiarLimite() async throws {
        let ejecutor = Ejecutor(), almacen = AlmacenEspacio(cliente: BackendCliente(ejecutor: ejecutor))
        await almacen.fijarLimite(gib: 50)
        await almacen.fijarLimite(gib: nil)
        #expect(await ejecutor.recibido.map(\.orden) == [.conversacionesLimite(50), .conversacionesLimite(nil)])
        #expect(almacen.conversaciones?.conversaciones?.count == 4)
    }

    // MARK: Capturas

    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_ESPACIO"]

    @Test("Capturas en los dos temas, los dos anchos y los tres idiomas", .enabled(if: Self.ruta != nil))
    func capturar() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("espacio-\(UUID().uuidString)", isDirectory: true)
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
        for (idioma, codigo) in [(SeleccionIdiomaApp.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh-Hans")] {
            let ejecutor = Ejecutor(idioma: codigo)
            let cliente = BackendCliente(ejecutor: ejecutor)
            let entorno = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: temporal, ejecutor: ejecutor)
            entorno.almacen.motoresCatalogo.valor = try JSONDecoder().decode(
                RespuestaMotores.self, from: Self.muestra("motores", idioma: codigo))
            let filas = (entorno.almacen.motoresCatalogo.valor?.motores ?? []).map { FilaMotor($0) }
            let hoja = AlmacenDesinstalarMotor(cliente: cliente, firmador: FirmadorFalsoBrida())
            await hoja.preparar("comfyui")
            let liberada = limpieza(Ejecutor(idioma: codigo))
            await liberada.cargar()
            _ = liberada.elegirSolo(ruta: "/muestra/cache/glimmer")
            await liberada.prepararSeleccion()
            await liberada.ejecutarLimpieza(confirmacion: .trasClicExplicito(
                accion: AccionFirmableBrida.limpiezaEjecutar.rawValue, huella: String(repeating: "a", count: 64)))
            await liberada.cargar(conservandoResultado: true)
            let recursos = try Self.recursosDeVideo(otroInstalado: false)
            for oscuro in [false, true] {
                func guardar(_ nombre: String, _ ancho: CGFloat, _ alto: CGFloat, _ vista: AnyView) async throws {
                    try await CapturasInterfazTests.fotografiar(
                        vista.environment(\.locale, entorno.idioma.locale), ancho: ancho, alto: alto, oscuro: oscuro,
                        en: salida.appendingPathComponent("\(nombre)-\(Int(ancho))-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
                }
                for ancho: CGFloat in [1_100, 1_600] {
                    try await guardar("almacenamiento", ancho, 1_900, entorno.raiz {
                        VistaAlmacenamiento(cliente: cliente, firmador: FirmadorFalsoBrida())
                    })
                    try await guardar("motores", ancho, 760, entorno.raiz {
                        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                            ListaMotores(filas: filas, preparar: { _ in })
                            ForEach(filas) { fila in
                                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                                    Text(PresentacionEvento.motorPresentado(fila.id) ?? fila.id).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                                    DesinstalarMotorVista(fila: fila, instalar: {})
                                }
                            }
                        }
                        .padding(Estilo.margenContenido).frame(maxHeight: .infinity, alignment: .top)
                    })
                }
                try await guardar("liberado", 1_100, 1_000, entorno.raiz {
                    VistaLimpieza(midiendo: false, pedido: .constant(nil)) {}.environment(liberada)
                        .padding(Estilo.margenContenido).frame(maxHeight: .infinity, alignment: .top)
                })
                try await guardar("estudio-oferta", 1_100, 90, entorno.raiz {
                    OfertaMotorEstudio(modalidad: .video, recursos: recursos) {}.padding(Estilo.margenContenido)
                })
                try await guardar("desinstalar", 560, 560, entorno.raiz {
                    HojaDesinstalarMotor(desinstalacion: hoja, nombre: "ComfyUI").frame(maxHeight: .infinity, alignment: .top)
                })
            }
        }
    }
}

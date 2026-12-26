//
//  MotoresYProgramasTests.swift — regresiones de Motores y Programas. Solo
//  funciones puras y catálogos decodificados: ninguna prueba lanza el backend,
//  un benchmark ni una instalación.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@MainActor
@Suite("Motores y Programas", .estadoDePruebaPropio)
struct MotoresYProgramasTests {

    // MARK: - Medidas de la tabla

    @Test("Una medida de tiempo se dice en minutos y segundos, y debajo de qué es")
    func medidasDichas() {
        let audio = MedidaDicha(0.43, metrica: "rtf", unidad: "s de cálculo por s de audio")
        #expect(audio.cifra == "0,43 s" && audio.pie == "por segundo de audio")
        let video = MedidaDicha(154.19, metrica: "segundos_por_segundo_de_video", unidad: "s/s")
        #expect(video.cifra == FormatoNumeros.segundos(154.19) && video.pie == "por segundo de vídeo")
        #expect(video.texto == "\(FormatoNumeros.segundos(154.19)) por segundo de vídeo" && !video.texto.contains("s/s"))
        let respuesta = MedidaDicha(38.56, metrica: "latencia_p50_ms", unidad: "ms")
        #expect(respuesta.texto == "39 ms en responder")
        let tok = MedidaDicha(94.5, metrica: "tokens_por_s", unidad: "tok/s")
        #expect(tok.cifra == "94,5 tok/s" && tok.pie == nil && tok.texto == tok.cifra, "una unidad ya legible no se reescribe")
    }

    // MARK: - Tooltip de la fila de motores

    private func motorCatalogo(_ json: String) throws -> MotorCatalogo {
        try JSONDecoder().decode(MotorCatalogo.self, from: Data(json.utf8))
    }

    @Test("El tooltip dice las dos versiones, no lo que anotó el actualizador")
    func tooltipEstadoLargo() throws {
        let motor = try motorCatalogo(#"""
        {"id":"llamacpp","version_instalada":"b12778","version_disponible":"b12780",
         "origen_oficial":null,"sha256":null,
         "estado":"b12778 → b12780 (la anterior queda de respaldo)","salud":null,
         "modelos_compatibles":[]}
        """#)
        let fila = FilaMotor(motor)
        let ayuda = ListaMotores.ayudaFila(fila) { $0 }
        #expect(ayuda.contains("b12778") && ayuda.contains("b12780"))
        #expect(!ayuda.contains("respaldo"))
    }

    @Test("Un estado que ya cabe en la insignia no se repite en el tooltip")
    func tooltipEstadoCorto() throws {
        let motor = try motorCatalogo(#"""
        {"id":"ollama","version_instalada":"v0.40.18","version_disponible":null,
         "origen_oficial":null,"sha256":null,"estado":"Instalado","salud":null,
         "modelos_compatibles":[]}
        """#)
        let fila = FilaMotor(motor)
        #expect(!ListaMotores.ayudaFila(fila) { $0 }.contains("Estado del servicio"))
    }

    // MARK: - Harnesses en ventanas estrechas

    @Test("La fila de harness se pliega antes de recortar el modelo a dos letras")
    func harnessCompacta() {
        // 900×600: el contenido mide 787 pt y la celda de modelo solo cabía «Ink…ini».
        #expect(FilaInstanciaHarness.compacta(ancho: 787))
        // 1440: contenido 1191 pt, la fila completa cabe.
        #expect(!FilaInstanciaHarness.compacta(ancho: 1191))
        #expect(!FilaInstanciaHarness.compacta(ancho: FilaInstanciaHarness.anchoMinimoCompleto))
    }

    // MARK: - Catálogo del benchmark de texto

    private func modeloSnapshot(_ id: String, motor: String?, motores: [String]) -> ModeloSnapshot {
        ModeloSnapshot(idBackend: id, nombre: id, motor: motor, servidorPropio: false,
                       activo: false, trabajando: false, ramGib: nil, usuarios: [],
                       contexto: nil, vision: false, opcionesContexto: [],
                       razonamiento: nil, razonamientoForzar: false, nivelesRazonamiento: [],
                       motores: motores, motorElegido: motor, tokS: nil)
    }

    private func fila(_ id: String, motor: String?, motores: [String],
                      modalidades: [String]) -> FilaModelo {
        FilaModelo(resumen: ResumenModelo.construir(
            modelo: modeloSnapshot(id, motor: motor, motores: motores), medidas: nil, pruebas: []),
                   modalidades: modalidades)
    }

    private func motor(_ id: String, _ modalidades: [String]) throws -> MotorCatalogo {
        let objeto: [String: Any] = [
            "id": id, "version_instalada": NSNull(), "version_disponible": NSNull(),
            "origen_oficial": NSNull(), "sha256": NSNull(), "estado": "instalado",
            "salud": NSNull(), "modelos_compatibles": [], "modalidades": modalidades,
        ]
        let datos = try JSONSerialization.data(withJSONObject: objeto)
        return try JSONDecoder().decode(MotorCatalogo.self, from: datos)
    }

    @Test("El benchmark de texto no propone un modelo de imagen con un motor de música")
    func catalogoTexto() throws {
        let catalogo = try [
            motor("acestep", ["musica"]),
            motor("mflux", ["imagen"]),
            motor("llamacpp", ["texto", "codigo", "multimodal"]),
            motor("ollama", ["texto", "codigo"]),
            motor("atomic", ["texto", "multimodal"]),
        ]
        let almacen = AlmacenBenchmarks()
        almacen.cargarCatalogo(modelos: [
            fila("dreamshaper-xl", motor: "mflux", motores: ["mflux"], modalidades: ["imagen"]),
            fila("zeta-texto", motor: "llamacpp", motores: ["llamacpp", "ollama"], modalidades: ["texto"]),
            fila("otro-texto", motor: "atomic", motores: ["atomic"], modalidades: ["multimodal"]),
        ], motores: catalogo)

        #expect(almacen.modelos == ["otro-texto", "zeta-texto"])
        #expect(!almacen.modelos.contains("dreamshaper-xl"))
        #expect(almacen.modelo == "otro-texto")
        #expect(almacen.motor == "atomic")
        #expect(almacen.motores == ["atomic"])

        almacen.modelo = "zeta-texto"
        almacen.ajustarMotor()
        #expect(almacen.motor == "llamacpp")
        #expect(almacen.motores == ["llamacpp", "ollama"])
    }

    @Test("Un motor de otra modalidad no aparece como opción del benchmark de texto")
    func motoresFueraDeTexto() throws {
        let catalogo = try [motor("acestep", ["musica"]), motor("mflux", ["imagen"])]
        let almacen = AlmacenBenchmarks()
        almacen.cargarCatalogo(modelos: [
            fila("zeta", motor: "acestep", motores: ["acestep"], modalidades: ["texto"]),
        ], motores: catalogo)
        #expect(!almacen.motores.contains("acestep"))
        #expect(!almacen.motores.contains("mflux"))
        #expect(almacen.motor.isEmpty)
    }

    @Test("Un catálogo sin clasificar no deja la pantalla sin modelos")
    func sinClasificar() throws {
        let catalogo = try [motor("mflux", ["imagen"])]
        let almacen = AlmacenBenchmarks()
        almacen.cargarCatalogo(modelos: [
            fila("huerfano", motor: "mflux", motores: ["mflux"], modalidades: []),
        ], motores: catalogo)
        // El modelo sigue visible, pero no se inventa un motor de otra modalidad.
        #expect(almacen.modelos == ["huerfano"])
        #expect(almacen.motores.isEmpty)
        #expect(almacen.motor.isEmpty)
    }

    @Test("Un catálogo anterior sin modalidades conserva su motor declarado")
    func catalogoLegado() throws {
        let catalogo = try [motor("mflux", [])]
        let almacen = AlmacenBenchmarks()
        almacen.cargarCatalogo(modelos: [
            fila("huerfano", motor: "mflux", motores: ["mflux"], modalidades: []),
        ], motores: catalogo)
        #expect(almacen.modelos == ["huerfano"])
        #expect(almacen.motor == "mflux")
    }

    // MARK: - Avisos de caché en la instalación

    private func aviso(_ motor: String) -> AvisoCache {
        AvisoCache(id: "\(motor)-v2", modelo: "modelo", motor: motor, version: "v2",
                   versionAnterior: "v1", espera: 8.4, esperaAnterior: 5.1, cache: 0.30, cacheAnterior: 0.97)
    }

    /// Doble que reproduce una salida real no cero con JSON estructurado.
    private struct EjecutorConSalida: EjecutorBackend, Sendable {
        let datos: Data
        let codigo: Int32
        func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
            RespuestaRunner(orden: orden, codigoSalida: codigo, datos: datos)
        }
    }

    @Test("La propuesta rechazada muestra la causa del backend, no un error genérico")
    func propuestaRechazadaConCausa() async throws {
        // Captura real: `modelos-control motor-instalar acestep --json` sale con
        // código 1 y publica «motor no instalable desde el registro».
        let datos = try Fixture.datos("motor_rechazo_real")
        let instalacion = AlmacenInstalacionMotor(
            ejecutor: EjecutorConSalida(datos: datos, codigo: 1),
            firmador: FirmadorFalsoBrida()
        )
        await instalacion.preparar("acestep")
        #expect(instalacion.fase == .error)
        #expect(instalacion.errorTexto?.contains("motor no instalable desde el registro") == true)
        #expect(instalacion.errorTexto?.contains("No se pudo completar la instalación") == false)
    }

    @Test("Un aviso de caché de otro motor no se cuela en la instalación")
    func avisosDeOtroMotor() {
        let avisos = [aviso("ollama"), aviso("llamacpp")]
        #expect(PuertaInstalacionMotor.avisosAplicables(avisos, motor: "ollama").map(\.motor) == ["ollama"])
        #expect(PuertaInstalacionMotor.avisosAplicables(avisos, motor: "comfyui").isEmpty)
        // Sin propuesta no hay confirmación posible: nada que reconocer.
        #expect(PuertaInstalacionMotor.avisosAplicables(avisos, motor: nil).isEmpty)
    }
}

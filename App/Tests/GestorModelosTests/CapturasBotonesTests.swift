// portabilidad: fixture sintético — proxy, historial y rutas inventadas para fotografiar las preguntas y lo que se deshace
import BarraBrida
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

/// Estados a los que solo se llega pulsando: lo que se quita y se deshace, y lo que sí pregunta.
/// Solo con BRIDA_CAPTURAS_INTERFAZ=<carpeta>.
@Suite("Capturas de los botones", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasBotonesTests {
    nonisolated private static let carpeta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_INTERFAZ"]

    private func foto(_ nombre: String, _ vista: some View, alto: CGFloat = 560,
                      _ pulsar: (VistaPulsable) async throws -> Void) async throws {
        let salida = URL(fileURLWithPath: try #require(Self.carpeta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let pulsable = VistaPulsable(conCapasDePrueba(vista).background(Estilo.fondo), alto: alto)
        defer { pulsable.cerrar() }
        try await pulsar(pulsable)
        for oscuro in [false, true] {
            try await pulsable.fotografiar(oscuro: oscuro, en: salida.appending(path: "\(nombre)-\(oscuro ? "oscuro" : "claro").png"))
        }
    }

    @Test("Historial de estilos con una entrada recién quitada", .enabled(if: Self.carpeta != nil))
    func historial() async throws {
        let estilos = AlmacenEstilosEstudio(soloMemoria: true)
        for (segundo, prompt) in [(1_000, "Un zorro con bufanda en la nieve"), (90_000, "Una garza al alba, acuarela")] {
            estilos.registrarHistorial(EntradaHistorialEstudio(
                fecha: Date(timeIntervalSince1970: TimeInterval(segundo)), modalidad: .imagen, prompt: prompt))
        }
        try await foto("historial-deshacer", HojaHistorialEstudio(estilos: estilos, alRecuperar: { _ in })) {
            try await $0.pulsar(TextosZona02a.t("estilo.historial.quitar"))
        }
    }

    @Test("Quitar la credencial del proxy", .enabled(if: Self.carpeta != nil))
    func credencial() async throws {
        let json = #"{"estado":"ok","ajustes":{"proxy_http":"http://proxy.example:8080","proxy_http_credencial":true}}"#
        let almacen = AlmacenAjustesDescargas(cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
            .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8)))
        }))
        await almacen.cargar()
        try await foto("credencial-pregunta", VistaAjustesDescargas(almacen: almacen).padding(24), alto: 760) {
            try await $0.pulsar(TextosZona02c.t("comun.quitar"))
        }
    }

    @Test("Preparar la desinstalación con historial del portapapeles", .enabled(if: Self.carpeta != nil))
    func desinstalarConHistorial() async throws {
        let json = #"{"version_contrato":1,"estado":"ok","activas":true,"tareas":[]}"#
        let almacen = AlmacenTareasSegundoPlano(
            cliente: BackendCliente(ejecutor: EjecutorDoble { .success(RespuestaRunner(orden: $0, codigoSalida: 0, datos: Data(json.utf8))) }),
            quitarBarra: { true }, ponerBarra: {}, mirarHistorial: { true }, borrarHistorial: { true })
        try await foto("desinstalar-historial", TareasAjustesVista(almacen: almacen).padding(24), alto: 420) {
            try await $0.esperar("el historial") { almacen.hayHistorial }
        }
        almacen.conHistorial = true
        try await foto("desinstalar-historial-pregunta", TareasAjustesVista(almacen: almacen).padding(24), alto: 420) {
            try await $0.pulsar(TextosZona02c.t("tareas.desinstalar"))
        }
    }

    @Test("La barra al iniciar sesión, en cada situación", .enabled(if: Self.carpeta != nil))
    func inicioDeLaBarra() async throws {
        try await foto("inicio-barra", VStack(alignment: .leading, spacing: 14) {
            ForEach(Array([InicioBarra.Situacion.activo, .apagado, .bloqueado, .ubicacion, .fallo("")].enumerated()), id: \.offset) { _, situacion in
                InicioBarraVista(situacion: situacion, leer: { situacion }, cambiar: { _ in situacion })
            }
        }.padding(24), alto: 520) { _ in }
    }

    @Test("El permiso de controlar otras apps, antes y después de macOS 27.3", .enabled(if: Self.carpeta != nil))
    func permisoDeControlar() async throws {
        try await foto("permiso-controlar", VStack(alignment: .leading, spacing: 0) {
            ForEach([2, 3], id: \.self) { menor in
                FilaPermisoBrida(permiso: .accesibilidad, estado: .noSolicitado, ocupado: false, pendiente: true,
                                 macOS: OperatingSystemVersion(majorVersion: 27, minorVersion: menor, patchVersion: 0)) {}
            }
            FilaPermisoBrida(permiso: .microfono, estado: .concedido, ocupado: false) {}
        }.padding(24), alto: 420) { _ in }
    }

    @Test("Las utilidades de la barra de menús en Ajustes", .enabled(if: Self.carpeta != nil))
    func utilidadesDeLaBarra() async throws {
        for hay in [true, false] {
            try await foto("ajustes-utilidades-\(hay ? "con" : "sin")-barra", AjustesUtilidadesBarraVista(hayBarra: hay).padding(24), alto: 260) { _ in }
        }
        try await foto("paleta-utilidades", LazyVGrid(columns: Array(repeating: GridItem(.fixed(190), alignment: .leading), count: 4), spacing: 14) {
            ForEach(IdUtilidadBarra.allCases) { id in
                HStack(spacing: 10) { PlacaUtilidadBrida(id: id); Text(id.nombre).font(Estilo.cuerpo).foregroundStyle(Estilo.texto) }
            }
        }.padding(24), alto: 220) { _ in }
    }

    @Test("Descartar una generación", .enabled(if: Self.carpeta != nil))
    func descartar() async throws {
        let vista = AccionesGeneracionEfimeraVista(
            jobId: "a", efimero: true, guardada: false, terminada: true, salidaDisponible: true,
            huella: "h", ocupado: false, error: nil, confirmar: { _, _ in })
        try await foto("descartar-pregunta", vista.padding(24)) {
            try await $0.pulsar(TextosZona02b.texto("zona02b.generacionefimeravistaswift.010"))
        }
    }

    @Test("Conversión: los formatos no llegan, y una cancelación que falla", .enabled(if: Self.carpeta != nil))
    func conversion() async throws {
        let sinServicio = ErrorBackend.fallo(codigo: "doble", mensaje: "El servicio no contesta.")
        let doble = DobleConversion()
        doble.formatosError = sinServicio
        let almacen = AlmacenConversion(
            idModelo: "demo", nombreModelo: "Demo", cliente: doble, firmador: FirmadorConversionDoble(),
            resolutorOrigen: ResolutorOrigenDoble(url: URL(fileURLWithPath: "/modelos/demo.gguf")),
            abrirResultado: { _ in }, intervalo: .seconds(60))
        defer { almacen.cerrar() }
        try await foto("conversion-sin-formatos", VistaConversionBrida(conversion: almacen), alto: 420) {
            try await $0.esperar("el fallo") { almacen.errorFormatos != nil }
        }
        doble.formatosError = nil
        doble.cancelarError = sinServicio
        doble.formatosRespuesta = RespuestaFormatosConversion(formatos: [
            "gguf": ConversionFormato(cuantizaciones: ["q4_k_m"], motor: "llamacpp")])
        doble.planRespuesta = RespuestaPlanConversion(
            estado: "preparado", confirmacion: ConversionConfirmacion(requerida: true, huella: "h"))
        doble.ejecutarRespuesta = RespuestaPlanConversion(estado: "aceptado", jobId: "job")
        await almacen.cargarFormatos()
        await almacen.planificar()
        await almacen.confirmar(huella: "h", humana: .trasClicExplicito(
            accion: AccionFirmableBrida.conversionEjecutar.rawValue, huella: "h"))
        try await foto("conversion-sin-cancelar", VistaConversionBrida(conversion: almacen), alto: 420) {
            try await $0.pulsar(TextosZona02c.t("comun.cancelar"))
            try await $0.esperar("el fallo") { almacen.errorCancelacion != nil }
        }
    }

    @Test("Una versión de Brida preparada apaga lo que la perdería", .enabled(if: Self.carpeta != nil))
    func versionPreparada() async throws {
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent("act-\(UUID())", isDirectory: true)
        let almacen = AlmacenActualizacionBrida(
            preferencias: DefaultsDePrueba.nuevo(), raiz: raiz, destino: raiz, identificador: "demo",
            argumentos: ["Brida", "--seccion=ajustes", "--actualizacion=preparada"], versionInstalada: "1.0.0", origen: nil)
        try await foto("brida-preparada", PanelActualizacionBrida(almacen: almacen).padding(24)) { _ in }
    }

    @Test("Una actualización que no se pudo firmar", .enabled(if: Self.carpeta != nil))
    func actualizacionSinFirma() async throws {
        let preparado = """
        {"version_contrato":1,"elemento":"motor:demo","categoria":"motor","accion":"actualizar","estado":"preparado",
         "confirmacion":{"requerida":true,"huella":"h","confirmado":false},"efectos":[],"error":null}
        """
        let clave = """
        {"version_contrato":1,"registrada":true,"huella_clave":"sha256:abc","registrada_el":"2026-01-01",
         "modo":"obligatoria","algoritmo":"ecdsa-p256-sha256","max_desfase_s":600,"acciones":{},"error":null}
        """
        let almacen = AlmacenActualizacionesElemento(cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
            .success(RespuestaRunner(orden: orden, codigoSalida: 0,
                                     datos: Data((orden.argumentos[0] == "firma" ? clave : preparado).utf8)))
        }), firmador: FirmadorAMano(falla: true), simulacion: false)
        let elemento = try JSONDecoder().decode(ElementoActualizable.self, from: Data("""
        {"id":"motor:demo","categoria":"motor","nombre":"Demo","instalada":"v1","disponible":"v2","automatico":false,
         "estado":"actualizacion","canal":"estable","acciones":[{"id":"actualizar","habilitada":true,"motivo":null}],
         "autorizacion":{"estado":"sin_autorizacion","motivo":"","fecha_alta":null}}
        """.utf8))
        _ = await almacen.preparar(elemento)
        await almacen.confirmar(confirmacion: .trasClicExplicito(accion: "motor.instalar", huella: "h"))
        try await foto("actualizacion-sin-firma",
                       VistaActualizacionElemento(elemento: elemento, almacen: almacen, mostrarNombre: false).padding(24)) { _ in }
    }
}

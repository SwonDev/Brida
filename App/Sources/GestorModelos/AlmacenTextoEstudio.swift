//
//  AlmacenTextoEstudio.swift — estado del Estudio de Texto.
//
//  Generación directa de texto con los LLM locales instalados (llama.cpp, MLX, Splash,
//  oMLX…). No sustituye al Asistente: usa el contrato `texto-estudio --json-stdin` y
//  mantiene su propio borrador, resultado, métricas y errores, sin cola ni persistencia.
//

import AppKit
import Foundation
import GestorModelosCore
import Observation

/// Textos de la modalidad Texto (catálogo ES/EN/ZH con prefijo `estudio.texto.`).
nonisolated enum TextoEstudioTexto {
    private static let prefijo = "estudio.texto."

    static func texto(_ clave: String, respaldo: String) -> String {
        TextosBrida.texto(prefijo + clave, respaldo: respaldo)
    }

    static func formato(_ clave: String, respaldo: String, _ argumentos: CVarArg...) -> String {
        String(format: FormaPlural.elegir(texto(clave, respaldo: respaldo), argumentos.map { "\($0)" }), locale: IdiomaApp.localeActiva,
               arguments: argumentos)
    }
}

@Observable
@MainActor
final class AlmacenTextoEstudio {
    static let compartido = AlmacenTextoEstudio()

    enum Carga: Equatable { case sinLeer, cargando, listo, error(String) }

    let cliente: BackendCliente

    var carga: Carga = .sinLeer
    @ObservationIgnored let lectura = LecturaCompartida()
    /// Los del Estudio con la carga que dice `enMarcha`; sin ella, la de su propia lectura.
    var modelos: [ModeloTextoLocal] {
        guard let enMarcha else { return leidos }
        return leidos.map(enMarcha.aplicado(a:))
    }
    var leidos: [ModeloTextoLocal] = []
    /// Qué modelos están cargados ahora: la lectura común de la app.
    var enMarcha: ModelosEnMarcha?
    /// Reglas de los parámetros básicos que publica el contrato (o las del contrato local).
    var parametros: [String: ReglaParametroTexto] = [
        "temperatura": ReglaParametroTexto(min: 0, max: 2, defecto: 0.7, paso: 0.1, tipo: "real"),
        "top_p": ReglaParametroTexto(min: 0, max: 1, defecto: 0.95, paso: 0.05, tipo: "real"),
        "max_tokens": ReglaParametroTexto(min: 1, max: 4096, defecto: 512, paso: 1, tipo: "entero"),
    ]
    var modeloId: String = ""
    var prompt: String = ""
    var sistema: String = ""
    var temperatura: Double = 0.7
    var topP: Double = 0.95
    var maxTokens: Int = 512
    var generando = false
    private(set) var parando = false
    @ObservationIgnored private var tarea: Task<Void, Never>?
    /// El modelo elegido estaba apagado y se está encendiendo; hasta que responda no se escribe nada.
    private(set) var encendiendo: String?
    var texto: String?
    var modeloUsado: ModeloUsadoTexto?
    var metricas: MetricasTextoEstudio?
    var error: ErrorTextoEstudio?
    var errorEnvio: String?
    var copiado = false

    init(cliente: BackendCliente = BackendCliente()) {
        self.cliente = cliente
    }

    var modelo: ModeloTextoLocal? { modelos.first { $0.ident == modeloId } }

    /// Qué está haciendo Brida desde que se pulsa Generar.
    var textoFase: String {
        encendiendo.map { TextoEstudioTexto.formato("encendiendo", respaldo: "Encendiendo %@…", $0 as NSString) }
            ?? TextoEstudioTexto.texto("generando", respaldo: "Generando…")
    }

    var rangoTemperatura: ClosedRange<Double> { rango("temperatura", 0...2) }
    var rangoTopP: ClosedRange<Double> { rango("top_p", 0...1) }
    var rangoMaxTokens: ClosedRange<Double> { rango("max_tokens", 1...4096) }
    var pasoTemperatura: Double { parametros["temperatura"]?.paso ?? 0.1 }
    var pasoTopP: Double { parametros["top_p"]?.paso ?? 0.05 }

    private func rango(_ clave: String, _ respaldo: ClosedRange<Double>) -> ClosedRange<Double> {
        guard let regla = parametros[clave], regla.min <= regla.max else { return respaldo }
        return regla.min...regla.max
    }

    /// Causa concreta que impide generar texto; nil si todo está listo.
    var motivoBloqueoTexto: String? { motivoBloqueoTexto(conTexto: false) }

    func motivoBloqueoTexto(conTexto: Bool) -> String? {
        switch carga {
        case .sinLeer, .cargando:
            return TextoEstudioTexto.texto("bloqueo.carga", respaldo: "Espera un momento: Brida está mirando qué modelos de texto tienes.")
        case .error:
            return TextoEstudioTexto.texto("bloqueo.error", respaldo: "Brida no pudo ver qué modelos de texto tienes. Vuelve a intentarlo.")
        case .listo:
            break
        }
        guard !modelos.isEmpty else {
            return TextoEstudioTexto.texto(
                "bloqueo.sin_motor",
                respaldo: "No hay modelos de texto locales instalados. Descarga uno desde Hugging Face.")
        }
        guard modelo != nil else {
            return TextoEstudioTexto.texto("bloqueo.modelo", respaldo: "Elige un modelo de texto local.")
        }
        if !conTexto, prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return TextoEstudioTexto.texto("bloqueo.prompt", respaldo: "Escribe el prompt.")
        }
        if generando { return TextoEstudioTexto.texto("generando", respaldo: "Generando…") }
        return nil
    }

    /// Lee el estado de los LLM locales con `texto-estudio --json-stdin`. Solo lectura.
    func cargar(forzar: Bool = false, cargados: Set<String> = []) async {
        if !forzar, carga == .listo { return }
        if !forzar, carga == .cargando { return await lectura.esperar() }
        carga = .cargando
        await lectura.lanzar { [self] in await leerModelos(cargados: cargados) }
    }

    private func leerModelos(cargados: Set<String>) async {
        do {
            let respuesta = try await cliente.estadoTextoEstudio()
            aplicar(respuesta, cargados: cargados)
            if respuesta.estado == "ok" {
                carga = .listo
            } else {
                carga = .error(respuesta.error?.mensaje ?? TextoEstudioTexto.texto(
                    "error.contrato", respaldo: "El contrato de texto devolvió un error."))
            }
        } catch {
            carga = ErrorLegible.esCancelacion(error) ? .sinLeer : .error(Self.textoError(error))
        }
    }

    private func aplicar(_ respuesta: RespuestaTextoEstudio, cargados: Set<String>) {
        if !respuesta.modelos.isEmpty || respuesta.estado == "ok" { leidos = respuesta.modelos }
        if let reglas = respuesta.parametros, !reglas.isEmpty { parametros = reglas }
        if modelo == nil {
            let encendidos = cargados.union(modelos.filter(\.cargado).map(\.ident))
            modeloId = EleccionModelo.preferido(
                modelos.map(\.ident), cargados: encendidos,
                predeterminado: modelos.max { ($0.pesosGib ?? 0) < ($1.pesosGib ?? 0) }?.ident) ?? ""
        }
    }

    func elegirModelo(_ ident: String) {
        modeloId = ident
        copiado = false
    }

    /// Lo que hace el botón: escribir en una tarea que se puede parar.
    func empezar() {
        guard tarea == nil else { return }
        tarea = Task { [weak self] in
            await self?.generar()
            self?.tarea = nil
        }
    }

    /// Corta la orden: el servicio cierra la petición y el modelo deja de escribir. Lo que ya había en el lienzo sigue ahí.
    func parar() {
        guard generando, let tarea else { return }
        parando = true
        tarea.cancel()
    }

    /// Genera texto con el modelo elegido. Conserva el error tipado del contrato.
    func generar() async {
        guard motivoBloqueoTexto == nil, let modelo else { return }
        generando = true
        errorEnvio = nil
        error = nil
        copiado = false
        defer {
            generando = false
            parando = false
            encendiendo = nil
        }
        do {
            if !modelo.cargado {
                encendiendo = NombreModelo.visible(modelo.nombre).nombre
                let encendido = try await cliente.encenderTextoEstudio(modelo: modelo.ident)
                if !encendido.modelos.isEmpty { leidos = encendido.modelos }
                encendiendo = nil
                guard encendido.estado == "ok" else {
                    fallar(encendido.error)
                    return
                }
            }
            let respuesta = try await cliente.generarTextoEstudio(
                modelo: modelo.ident, prompt: prompt, sistema: sistema,
                temperatura: temperatura, topP: topP, maxTokens: maxTokens)
            if !respuesta.modelos.isEmpty { leidos = respuesta.modelos }
            if let reglas = respuesta.parametros, !reglas.isEmpty { parametros = reglas }
            if respuesta.estado == "ok", let resultado = respuesta.texto, !resultado.isEmpty {
                texto = resultado
                modeloUsado = respuesta.modelo
                metricas = respuesta.metricas
                error = nil
            } else {
                fallar(respuesta.error)
            }
        } catch {
            if parando || Task.isCancelled || ErrorLegible.esCancelacion(error) { return }
            errorEnvio = Self.textoError(error)
        }
    }

    private func fallar(_ causa: ErrorTextoEstudio?) {
        guard !parando else { return }
        error = causa ?? ErrorTextoEstudio(
            codigo: "motor",
            mensaje: TextoEstudioTexto.texto(
                "error.desconocido",
                respaldo: "El servicio de texto no devolvió un resultado válido."))
    }

    func copiar() {
        guard let texto, !texto.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(texto, forType: .string)
        copiado = true
    }

    static func textoError(_ error: Error) -> String {
        ErrorLegible.causa(error)
    }

    #if DEBUG && !BRIDA_SIN_CAPTURAS
    /// Siembra estados de captura (`--estudio=texto…`): inventario sintético, sin backend ni pesos.
    func prepararCaptura(_ escenario: String) {
        guard ArgumentosCaptura.esCaptura else { return }
        let fixture = SemillaCapturaTexto.modelos()
        let reglas = SemillaCapturaTexto.parametros()
        parametros = reglas
        switch escenario {
        case "texto-vacio":
            carga = .listo
            leidos = fixture
            modeloId = "qwen3-8b-4bit"
            prompt = ""
            texto = nil
            error = nil
            errorEnvio = nil
            metricas = nil
            modeloUsado = nil
        case "texto-cargando":
            carga = .cargando
            leidos = []
        case "texto-error":
            carga = .error(TextosZona02e.t("app.almacen-texto-estudio.no-pudo-leer-catalogo-modelos-locales"))
            leidos = []
        case "texto-sin-motor":
            carga = .listo
            leidos = []
            modeloId = ""
            prompt = "Escribe una analogía breve sobre aprender a programar."
            texto = nil
            error = nil
            errorEnvio = nil
        case "texto-apagado", "texto-encendiendo":
            carga = .listo
            leidos = fixture
            modeloId = "llama-3.1-8b-q4"
            prompt = "Escribe una lista de tres ideas para ahorrar batería en un portátil."
            generando = escenario == "texto-encendiendo"
            encendiendo = generando ? "Llama 3.1 8B" : nil
        case "texto-error-generacion":
            carga = .listo
            leidos = fixture
            modeloId = "qwen3-8b-4bit"
            prompt = "Explica en dos frases qué es un archivo de plantilla."
            texto = nil
            modeloUsado = nil
            metricas = nil
            errorEnvio = nil
            error = ErrorTextoEstudio(
                codigo: "ocupado",
                mensaje: TextosZona02e.t("app.almacen-texto-estudio.modelo-esta-respondiendo-ahora-mismo-espera"))
        default:
            carga = .listo
            leidos = fixture
            modeloId = "qwen3-8b-4bit"
            prompt = "Escribe una lista de tres ideas para ahorrar batería en un portátil."
            sistema = TextosZona02e.t("app.almacen-texto-estudio.responde-espanol-frases-breves")
            temperatura = 0.7
            topP = 0.95
            maxTokens = 512
            let muestra = SemillaCapturaTexto.textoMuestra
            texto = muestra
            modeloUsado = ModeloUsadoTexto(ident: "qwen3-8b-4bit", puerto: 8080, motor: "mlx-serve")
            metricas = MetricasTextoEstudio(
                caracteres: muestra.count,
                palabras: muestra.split { $0.isWhitespace }.count,
                tokensSalida: 68, duracionS: 0.82)
            error = nil
            errorEnvio = nil
        }
    }
    #endif
}

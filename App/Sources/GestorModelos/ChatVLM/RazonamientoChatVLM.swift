//
//  RazonamientoChatVLM.swift — razonamiento plegable en streaming, límite agotado y acciones de recuperación
//
//  Aísla la lógica y las subvistas de modelos razonadores para mantener
//  limpios `AlmacenChatVLM` y `VistaChatVLM` y reducir invalidaciones de SwiftUI.
//

import GestorModelosCore
import SwiftUI

enum LimiteTokensChatVLM {
    static let minimoSubida = 4_096
    static let maximoSubida = 32_768

    /// Duplica el límite actual asegurando un mínimo generoso y un tope seguro.
    static func siguienteLimite(actual: Int) -> Int {
        min(maximoSubida, max(minimoSubida, actual * 2))
    }
}

extension RazonamientoVLM {
    var titulo: String {
        switch self {
        case .auto: TextosZona02a.t("chat.razonamiento.auto")
        case .off: TextosZona02a.t("chat.razonamiento.off")
        case .low: TextosZona02a.t("chat.razonamiento.low")
        case .medium: TextosZona02a.t("chat.razonamiento.medium")
        case .high: TextosZona02a.t("chat.razonamiento.high")
        }
    }
}

extension MensajeConversacionVLM {
    /// Verdadero cuando el modelo agotó `max_tokens` (p. ej. razonando) sin emitir contenido.
    var agotadoRazonando: Bool {
        rol == .modelo && truncado && texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Se cortó y hay de dónde seguir.
    var sePuedeContinuar: Bool { rol == .modelo && (truncado || detenido && (!texto.isEmpty || tieneRazonamiento)) }

    var tieneRazonamiento: Bool {
        !(razonamiento?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
}

extension AlmacenChatVLM {
    /// Límite de tokens efectivo de la siguiente petición: el de este chat (Ajustes), o la
    /// subida puntual de «Continuar» o «Subir límite», recortado al máximo que declara el servicio.
    var limiteTokensActual: Int {
        let pedido = limiteTokensSesion ?? ajustesChatActuales.maxTokens
        // El máximo declarado es del servicio de conversar: con herramientas el modelo lo sirve otro.
        guard !usaHerramientas, let tope = servicio?.maxTokens else { return pedido }
        return min(pedido, tope)
    }

    /// Continúa la respuesta cuando el modelo agotó el límite, sin perder el hilo.
    /// El turno previo (razonamiento y contenido parciales) viaja en `solicitud(conversacion:)`;
    /// aquí además se garantiza margen para terminar: continuar con el mismo tope bajo
    /// volvería a cortarse.
    func continuarTrasLimite() async {
        aplicarLimiteTokensSesion(max(limiteTokensActual, LimiteTokensChatVLM.minimoSubida))
        let tieneContenidoParcial = !(conversacionActiva?.mensajes.last?.texto
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let instruccion = tieneContenidoParcial
            ? TextosZona02a.t("zona02a.chatvlmrazonamientochatvlmswift.001")
            : TextosZona02a.t("zona02a.chatvlmrazonamientochatvlmswift.002")
        await enviarSeguimiento(instruccion)
    }

    /// Sigue una respuesta que se quedó a medias, por el límite o porque la persona la detuvo.
    func continuarRespuesta() async {
        guard !ocupado, let ultima = conversacionActiva?.mensajes.last, ultima.sePuedeContinuar else { return }
        if ultima.truncado { return await continuarTrasLimite() }
        await enviarSeguimiento(TextosZona02a.t("zona02a.chatvlmrazonamientochatvlmswift.\(ultima.texto.isEmpty ? "002" : "001")"))
    }

    /// Sube el límite de tokens para la sesión y regenera la última respuesta.
    func subirLimiteYReintentar() async {
        guard !ocupado else { return }
        let nuevo = LimiteTokensChatVLM.siguienteLimite(actual: limiteTokensActual)
        aplicarLimiteTokensSesion(nuevo)
        if let perfil = perfilActivo {
            perfilActivo = ParametrosChatPerfil(
                modelo: perfil.modelo, motor: perfil.motor,
                temperatura: perfil.temperatura, topP: perfil.topP,
                topK: perfil.topK, repeticion: perfil.repeticion,
                minP: perfil.minP, semilla: perfil.semilla,
                presencia: perfil.presencia, frecuencia: perfil.frecuencia,
                maxTokens: nuevo, sistema: perfil.sistema,
                plantilla: perfil.plantilla, origenPlantilla: perfil.origenPlantilla,
                origen: perfil.origen, activo: perfil.activo
            )
        }
        await regenerar()
    }
}

/// Bloque plegable «Razonamiento» que funciona tanto en streaming como en mensajes guardados.
/// Plegado por defecto; muestra su propia métrica de tokens cuando está disponible.
struct BloqueRazonamientoChatVLM: View {
    let texto: String
    let tokensRazonamiento: Int?
    let enCurso: Bool
    let abiertoInicialmente: Bool

    init(texto: String, tokensRazonamiento: Int? = nil, enCurso: Bool = false, abiertoInicialmente: Bool = false) {
        self.texto = texto
        self.tokensRazonamiento = tokensRazonamiento
        self.enCurso = enCurso
        self.abiertoInicialmente = abiertoInicialmente
    }

    private var titulo: String {
        if enCurso {
            return TextosZona02a.t("zona02a.chatvlmrazonamientochatvlmswift.003")
        }
        if let tokensRazonamiento {
            return TextosZona02a.t("zona02a.chatvlmrazonamientochatvlmswift.004", String(describing: (FormatoNumeros.entero(tokensRazonamiento))))
        }
        return TextosZona02a.t("zona02a.chatvlmrazonamientochatvlmswift.005")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            DesplegableBrida(titulo, abierto: abiertoInicialmente) {
                Text(verbatim: texto)
                    .font(Estilo.descripcion)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                    .seleccionBrida()
                    .frame(maxWidth: VistaChatVLM.anchoParrafo, alignment: .leading)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(titulo)
    }
}

/// Aviso explícito cuando el modelo agota `max_tokens` razonando sin producir contenido.
/// Ofrece «Continuar» o «Subir el límite» para recuperar el turno sin dejar una burbuja vacía.
struct AvisoLimiteRazonamientoChatVLM: View {
    let limiteActual: Int
    let mostrarAcciones: Bool
    let alContinuar: () -> Void
    let alSubirLimite: () -> Void

    private var siguienteLimite: Int {
        LimiteTokensChatVLM.siguienteLimite(actual: limiteActual)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .top, spacing: Estilo.espacioControl) {
                IconoPixel(.aviso)
                    .foregroundStyle(Estilo.estadoTrabajando)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(TextosZona02a.t("razonamiento.limite.titulo"))
                        .font(Estilo.mono(13))
                        .foregroundStyle(Estilo.estadoTrabajando)
                    Text(TextosZona02a.t("razonamiento.limite.detalle", FormatoNumeros.entero(limiteActual), FormatoNumeros.entero(siguienteLimite)))
                        .font(Estilo.descripcion)
                        .foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if mostrarAcciones {
                HStack(spacing: Estilo.espacioControl) {
                    Button(TextosZona02a.t("comun.continuar"), action: alContinuar)
                        .buttonStyle(.bridaPrimario)
                        .accessibilityLabel(TextosZona02a.t("razonamiento.limite.continuar.accesible"))
                    Button(TextosZona02a.t("razonamiento.limite.subir"), action: alSubirLimite)
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02a.t("razonamiento.limite.subir.accesible", String(siguienteLimite)))
                }
            }
        }
        .margenCaja(Estilo.espacioTarjeta)
        .frame(maxWidth: VistaChatVLM.anchoParrafo, alignment: .leading)
        .cajaBrida()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("razonamiento.limite.titulo"))
    }
}

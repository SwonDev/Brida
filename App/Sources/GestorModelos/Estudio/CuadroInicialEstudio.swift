//
//  CuadroInicialEstudio.swift — el Estudio antes del primer resultado: escribir es lo primero
//
//  Sin nada que enseñar, el cuadro va en el centro del lienzo con el modelo y «Generar» dentro, y debajo tres ideas.
//  Los mandos esperan en «Ajustes» y salen solos si hace falta algo más que el texto. Al generar, el resultado ocupa
//  el centro y el cuadro baja a su franja.
//

import GestorModelosCore
import SwiftUI

/// Lo que el Estudio presta al lienzo vacío para que dibuje el cuadro en su sitio.
struct CuadroInicialEstudio {
    let franja: () -> AnyView
    let texto: String
    let mandosALaVista: Bool
    /// `nil` si los mandos hacen falta y no se pueden guardar.
    let alternarMandos: (() -> Void)?
}

extension EnvironmentValues {
    /// Solo lo hay en las modalidades que piden un texto.
    @Entry var cuadroInicial: CuadroInicialEstudio?
    /// La franja se está dibujando dentro del lienzo vacío.
    @Entry var franjaEnElCentro = false
    @Entry var mandosGuardados = false
    /// Lo que se elige para empezar está en el centro: en los mandos sobraría.
    @Entry var entradaEnElCentro = false
}

/// El lienzo está enseñando el cuadro en el centro: la franja de abajo sobra.
struct ClaveCuadroInicial: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

struct VistaCuadroInicialEstudio: View {
    let pregunta: String
    let nota: String?
    let ejemplos: [String]
    let cuadro: CuadroInicialEstudio
    let alElegir: (String) -> Void
    @Environment(\.alturaAreaContenido) private var altura

    static let ancho: CGFloat = 640

    /// Con un texto propio escrito, un ejemplo lo pisaría: se retiran sin mover el cuadro.
    private var ofreceEjemplos: Bool {
        let escrito = cuadro.texto.trimmingCharacters(in: .whitespacesAndNewlines)
        return escrito.isEmpty || ejemplos.contains(escrito)
    }

    var body: some View {
        VStack(spacing: Estilo.espacioSeccion) {
            VStack(spacing: Estilo.espacioControl) {
                Text(pregunta).font(Estilo.tituloVista).foregroundStyle(Estilo.texto)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                if let nota { Text(nota).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario) }
            }
            VStack(spacing: Estilo.espacioControl) {
                cuadro.franja().environment(\.franjaEnElCentro, true)
                // En una ventana baja, el cuadro importa más que las ideas.
                if !ejemplos.isEmpty, altura == 0 || altura >= 400 { ideas }
            }
        }
        .frame(maxWidth: Self.ancho)
        .padding(Estilo.espacioTarjeta)
        .fixedSize(horizontal: false, vertical: true)
        .preference(key: ClaveCuadroInicial.self, value: true)
    }

    private var ideas: some View {
        VStack(spacing: 0) {
            ForEach(Array(ejemplos.enumerated()), id: \.offset) { indice, ejemplo in
                if indice > 0 { ReglaBrida() }
                FilaPlanaChatVLM(texto: ejemplo) { alElegir(ejemplo) }
                    .accessibilityHint(TextosZona02c.t("estudio.ejemplo-ayuda"))
            }
        }
        .opacity(ofreceEjemplos ? 1 : 0)
        .allowsHitTesting(ofreceEjemplos)
        // Sin esto, Tab llega a los ejemplos ocultos y Espacio cambia lo que ya se ha escrito.
        .disabled(!ofreceEjemplos)
        .accessibilityHidden(!ofreceEjemplos)
    }
}

/// Qué falta además del texto, en cada modalidad. Con algo pendiente, los mandos salen solos.
@MainActor
enum MandosEstudio {
    static func hacenFalta(_ modalidad: ModalidadEstudio, estudio: AlmacenEstudio, texto: AlmacenTextoEstudio) -> Bool {
        // El aviso de una receta y su «Deshacer» están en los mandos, igual que la semilla que se repetirá.
        if estudio.avisoReceta(en: modalidad) != nil { return true }
        switch modalidad {
        case .imagen:
            if estudio.resolviendoComponentes { return false }
            return hayPiezasPendientes(estudio.estadoComponentesImagen) || estudio.semillaFija || estudio.motivoBloqueoDetalle(conTexto: true).motivo != nil
                || estudio.plantilla?.entradasRequeridas.isEmpty == false
        case .video:
            if estudio.estadoComponentesVideo.resolviendo { return false }
            return hayPiezasPendientes(estudio.estadoComponentesVideo) || estudio.semillaFija || estudio.motivoBloqueoVideoDetalle(conTexto: true).motivo != nil
                || estudio.plantillaVideo?.entradasRequeridas.isEmpty == false
        case .audio: return estudio.semillaAudioFija || estudio.motivoBloqueoAudio(conTexto: true) != nil
        case .sfx: return estudio.semillaSFXFija || estudio.motivoBloqueoSFX(conTexto: true) != nil
        case .texto: return texto.motivoBloqueoTexto(conTexto: true) != nil
        // La letra, la voz y las imágenes de referencia se eligen casi siempre: son parte de lo que se pide.
        case .musica, .voz, .tresD: return true
        }
    }

    /// Aunque ya se pueda generar, lo que `FaltaDelModelo` ofrece descargar tiene que verse.
    private static func hayPiezasPendientes(_ estado: AlmacenEstudio.ContextoComponentes) -> Bool {
        estado.error != nil || !estado.trabajos.isEmpty || (estado.respuesta.map { $0.estado != .completo } ?? false)
    }
}

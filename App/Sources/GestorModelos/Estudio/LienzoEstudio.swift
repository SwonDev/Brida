//
//  LienzoEstudio.swift — el sitio del resultado, igual de grande en todas las modalidades
//

import GestorModelosCore
import SwiftUI

/// Ocupa todo el alto que queda a la vista sobre la franja de crear, con o sin resultado: al llegar uno nada salta y
/// ni una imagen vertical obliga a desplazar para verla entera.
struct LienzoEstudio<Contenido: View>: View {
    /// Lo que va justo debajo y tiene que verse a la vez.
    var ocupado: CGFloat = 0
    /// Algo que puede medir más que el sitio (un texto, un reproductor con sus cifras) crece hacia abajo.
    var crece = false
    @ViewBuilder let contenido: Contenido
    @Environment(\.alturaAreaContenido) private var alturaAreaContenido

    private var alto: CGFloat {
        guard alturaAreaContenido > 0 else { return 320 }
        return max(220, alturaAreaContenido - 2 * Estilo.espacioTarjeta - ocupado)
    }

    var body: some View {
        ZStack {
            Estilo.relleno
            // Un error dentro del lienzo se centra en él, no en la sección entera.
            contenido.environment(\.alturaAreaContenido, alto).environment(\.sobrePlanoDeLectura, true).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: alto, maxHeight: crece ? nil : alto)
        .clipShape(Estilo.forma(.panel))
        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
    }
}

/// En qué punto está la creación que enseña un lienzo.
enum MomentoCreacion: Equatable {
    case nada, haciendo, acabada

    init(enMarcha: Bool, acabada: Bool) { self = enMarcha ? .haciendo : (acabada ? .acabada : .nada) }

    init(_ trabajo: TrabajoEstudio?) {
        self.init(enMarcha: trabajo.map { !$0.terminado } ?? false, acabada: trabajo?.estado == .completado)
    }

    /// Solo lo que se ha visto hacer: recuperar o elegir una creación de antes no se celebra.
    static func seCelebra(_ antes: MomentoCreacion, _ ahora: MomentoCreacion) -> Bool {
        antes == .haciendo && ahora == .acabada
    }
}

extension EnvironmentValues {
    /// Alto de la forma de onda: en el lienzo del Estudio es la protagonista.
    @Entry var altoOndaAudio: CGFloat = 96
}

/// Lienzo sin resultado: qué hacer y tres ideas que llenan el cuadro con un clic.
struct VacioLienzoEstudio<Dibujo: View>: View {
    let icono: IconoBrida
    let texto: String
    var nota: String?
    /// Título del cuadro cuando va en el centro; sin ella se usa `texto`.
    var pregunta: String?
    var ejemplos: [String] = []
    var alElegir: (String) -> Void = { _ in }
    @ViewBuilder let dibujo: Dibujo
    @Environment(\.cuadroInicial) private var cuadroInicial

    var body: some View {
        if let cuadroInicial, let pregunta {
            VistaCuadroInicialEstudio(pregunta: pregunta, nota: nota, ejemplos: ejemplos, cuadro: cuadroInicial, alElegir: alElegir)
        } else {
            sinCuadro
        }
    }

    private var sinCuadro: some View {
        ViewThatFits(in: .vertical) {
            cuerpo(conDibujo: true, ejemplos: ejemplos)
            cuerpo(conDibujo: false, ejemplos: ejemplos)
            cuerpo(conDibujo: false, ejemplos: [])
        }
        .padding(Estilo.espacioTarjeta)
    }

    private func cuerpo(conDibujo: Bool, ejemplos: [String]) -> some View {
        VStack(spacing: Estilo.espacioSeccion) {
            if conDibujo {
                if Dibujo.self == EmptyView.self {
                    IconoPixel(icono, tamano: .grande).foregroundStyle(Estilo.iconoTerciario)
                } else { dibujo }
            }
            VStack(spacing: Estilo.espacioControl) {
                Text(texto).font(Estilo.encabezado).foregroundStyle(Estilo.textoEnfasis)
                if let nota { Text(nota).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario) }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            if !ejemplos.isEmpty {
                VStack(spacing: Estilo.espacioControl) {
                    ForEach(ejemplos, id: \.self) { ejemplo in
                        BotonEjemploEstudio(texto: ejemplo) { alElegir(ejemplo) }
                        .accessibilityHint(TextosZona02c.t("estudio.ejemplo-ayuda"))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

extension VacioLienzoEstudio where Dibujo == EmptyView {
    init(icono: IconoBrida, texto: String, nota: String? = nil, pregunta: String? = nil, ejemplos: [String] = [],
         alElegir: @escaping (String) -> Void = { _ in }) {
        self.init(icono: icono, texto: texto, nota: nota, pregunta: pregunta, ejemplos: ejemplos, alElegir: alElegir) { EmptyView() }
    }
}

private struct BotonEjemploEstudio: View {
    let texto: String
    let accion: () -> Void
    @State private var encima = false

    var body: some View {
        Button(action: accion) {
            Text(texto).font(Estilo.descripcion).foregroundStyle(encima ? Estilo.texto : Estilo.textoCuerpo)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Estilo.espacioGrupo).padding(.vertical, Estilo.espacioControl)
                .frame(maxWidth: 420, alignment: .leading)
                .background(encima ? Estilo.rellenoHover : Estilo.superficie, in: Estilo.forma(.control))
                .overlay { Estilo.forma(.control).strokeBorder(encima ? Estilo.bordeControl : Estilo.linea, lineWidth: 1) }
                .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .onHover { encima = $0 }
    }
}

/// Tres peticiones reales por modalidad, para empezar sin pensar qué escribir.
enum EjemplosEstudio {
    static var imagen: [String] {
        [TextosZona02c.t("estudio.ejemplo.imagen-1"),
         TextosZona02c.t("estudio.ejemplo.imagen-2"),
         TextosZona02c.t("estudio.ejemplo.imagen-3")]
    }
    static var piezas: [String] {
        [TextosZona02c.t("piezas.ejemplo-1"),
         TextosZona02c.t("piezas.ejemplo-2"),
         TextosZona02c.t("piezas.ejemplo-3")]
    }
    static var video: [String] {
        [TextosZona02c.t("estudio.ejemplo.video-1"),
         TextosZona02c.t("estudio.ejemplo.video-2"),
         TextosZona02c.t("estudio.ejemplo.video-3")]
    }
    static var musica: [String] {
        [TextosZona02c.t("estudio.ejemplo.musica-1"),
         TextosZona02c.t("estudio.ejemplo.musica-2"),
         TextosZona02c.t("estudio.ejemplo.musica-3")]
    }
    static var sonido: [String] {
        [TextosZona02c.t("estudio.ejemplo.sonido-1"),
         TextosZona02c.t("estudio.ejemplo.sonido-2"),
         TextosZona02c.t("estudio.ejemplo.sonido-3")]
    }
    static var efectos: [String] {
        [TextosZona02c.t("estudio.ejemplo.efectos-1"),
         TextosZona02c.t("estudio.ejemplo.efectos-2"),
         TextosZona02c.t("estudio.ejemplo.efectos-3")]
    }
    static var voz: [String] {
        [TextosZona02c.t("estudio.ejemplo.voz-1"),
         TextosZona02c.t("estudio.ejemplo.voz-2"),
         TextosZona02c.t("estudio.ejemplo.voz-3")]
    }
    static var texto: [String] {
        [TextosZona02c.t("estudio.ejemplo.texto-1"),
         TextosZona02c.t("estudio.ejemplo.texto-2"),
         TextosZona02c.t("estudio.ejemplo.texto-3")]
    }
}

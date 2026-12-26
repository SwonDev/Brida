//
//  EstadosLienzoEstudio.swift — lo que cuenta el lienzo en las ocho modalidades: creando, no ha salido o falta instalar
//
//  Una sola frase por estado y siempre en el mismo sitio. «Parar» está donde se mira mientras se espera.
//

import GestorModelosCore
import SwiftUI

/// Por dónde va una creación.
struct AvanceCreacion: Equatable {
    /// Una sola frase: qué está haciendo, o en qué paso va si el motor los cuenta.
    var frase: String
    var fraccion: Double?
    var parando = false
    var puedeParar = true
    /// Por qué no se ha podido parar.
    var nota: String?

    init(frase: String, fraccion: Double? = nil, parando: Bool = false, puedeParar: Bool = true, nota: String? = nil) {
        self.frase = parando ? TextosZona02c.t("estudio.parando") : frase
        self.fraccion = fraccion
        self.parando = parando
        self.puedeParar = puedeParar && !parando
        self.nota = nota
    }

    /// `hechos` y `total` mandan sobre el nombre del paso: «Paso 12 de 20» no convive con «Preparando…».
    static func frase(hechos: Int?, total: Int?, paso: String?) -> String {
        if let hechos, let total, total > 1, hechos > 0 {
            return TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.028", ["\(hechos)", "\(total)"])
        }
        if let paso, !paso.isEmpty { return PalabrasServicio.texto(paso).primeraEnMayuscula }
        return TextosZona02c.t("estudio.avance.preparando")
    }
}

extension AlmacenEstudio {
    /// La creación en marcha que se ve en esa modalidad, desde que se pulsa «Generar».
    func avance(en modalidad: ModalidadEstudio) -> AvanceCreacion? {
        if let trabajo = trabajo(en: modalidad), !trabajo.terminado {
            let espera = trabajo.espera.map { ErrorLegible.legible($0.resumen()) }
            return AvanceCreacion(
                frase: espera ?? AvanceCreacion.frase(hechos: trabajo.hechos, total: trabajo.total, paso: trabajo.paso),
                fraccion: trabajo.fraccion, parando: trabajo.estado == .cancelando, puedeParar: trabajo.cancelable, nota: errorEnvio)
        }
        // Lo que se está mandando puede ser una fila de la cola de otra modalidad.
        guard enviando, idElementoActivoCola.flatMap({ colaEstudio.elemento($0)?.modalidad.modalidadEstudio }) ?? modalidad == modalidad else { return nil }
        return AvanceCreacion(frase: TextosZona02c.t("estudio.avance.preparando"), puedeParar: idElementoActivoCola != nil)
    }
}

extension String {
    /// «image style» → «Image style»: en inglés, la modalidad abre la frase.
    var primeraEnMayuscula: String { prefix(1).uppercased() + dropFirst() }
}

/// Lo que se ve mientras se crea. Con vista previa, ella manda y el avance va al pie, sobre su propia caja.
struct AvanceEnLienzo<Previa: View>: View {
    let avance: AvanceCreacion
    var modalidad: ModalidadEstudio? = nil
    let parar: () -> Void
    @ViewBuilder let previa: Previa

    var body: some View {
        if Previa.self == EmptyView.self {
            VStack(spacing: Estilo.espacioTarjeta) {
                if modalidad == .voz {
                    VoicePixel(estado: .pensando, nivel: nil, alineacion: .center)
                } else {
                    OrbesPensamiento(activo: true)
                }
                frase.font(Estilo.encabezado).multilineTextAlignment(.center)
                barra.frame(width: Estilo.escalado(260)).opacity(avance.fraccion == nil ? 0 : 1)
                nota.multilineTextAlignment(.center)
                boton
            }
            .frame(maxWidth: ContratoUX.anchoLectura)
            .padding(Estilo.espacioTarjeta)
            .accessibilityElement(children: .contain)
        } else {
            previa
                .overlay(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        HStack(spacing: Estilo.espacioGrupo) {
                            frase.font(Estilo.cuerpo)
                            Spacer(minLength: Estilo.espacioControl)
                            boton
                        }
                        if avance.fraccion != nil { barra }
                        nota
                    }
                    .padding(Estilo.espacioGrupo)
                    .background(Estilo.superficieOpaca, in: Estilo.forma(.control))
                    .overlay { Estilo.forma(.control).strokeBorder(Estilo.linea, lineWidth: 1).allowsHitTesting(false) }
                    .frame(maxWidth: 480)
                    .padding(Estilo.espacioTarjeta)
                    .accessibilityElement(children: .contain)
                }
        }
    }

    private var frase: some View {
        Text(verbatim: avance.frase).foregroundStyle(Estilo.texto).monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("b4.estudio.avance")
            .accessibilityAddTraits(.updatesFrequently)
    }

    private var barra: some View {
        BarraCapacidad(fraccion: avance.fraccion ?? 0, tinte: Estilo.acento, altura: 4, etiquetaAccesible: TextosZona02c.t("estudio.avance.accesible"))
    }

    @ViewBuilder
    private var nota: some View {
        if let nota = avance.nota, !nota.isEmpty {
            Text(ErrorLegible.legible(nota)).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var boton: some View {
        BotonPararCreacion(parando: avance.parando, accion: parar)
            .disabled(!avance.puedeParar)
            .opacity(avance.puedeParar || avance.parando ? 1 : 0)
            .accessibilityHidden(!avance.puedeParar && !avance.parando)
    }
}

extension AvanceEnLienzo where Previa == EmptyView {
    init(avance: AvanceCreacion, modalidad: ModalidadEstudio? = nil, parar: @escaping () -> Void) {
        self.init(avance: avance, modalidad: modalidad, parar: parar) { EmptyView() }
    }
}

struct BotonPararCreacion: View {
    let parando: Bool
    let accion: () -> Void

    var body: some View {
        Button(action: accion) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.detenerTrabajo)
                Text(TextosZona02c.t(parando ? "estudio.parando" : "estudio.parar"))
            }
        }
        .buttonStyle(.bridaSecundario)
        .keyboardShortcut(".", modifiers: .command)
        .fixedSize()
        .accessibilityIdentifier("b4.estudio.parar")
    }
}

/// Una creación que no salió, en el sitio del resultado.
struct FalloEnLienzo: View {
    let modalidad: ModalidadEstudio
    let fallo: FalloCreacion
    let reintentar: () -> Void

    var body: some View {
        EstadoSinDatos(titulo: Self.titulo(modalidad), causa: fallo.causa, esError: true, accion: TextosZona02c.t("estudio.fallo.reintentar"),
                       detalle: fallo.detalle, refrescar: reintentar)
            .centrado()
            .padding(.horizontal, Estilo.espacioTarjeta)
            .accessibilityIdentifier("b4.estudio.fallo")
    }

    static func titulo(_ modalidad: ModalidadEstudio) -> String {
        switch modalidad {
        case .imagen: TextosZona02c.t("estudio.fallo.titulo.imagen")
        case .video: TextosZona02c.t("estudio.fallo.titulo.video")
        case .voz: TextosZona02c.t("estudio.fallo.titulo.voz")
        case .musica: TextosZona02c.t("estudio.fallo.titulo.musica")
        case .sfx: TextosZona02c.t("estudio.fallo.titulo.efectos")
        case .audio: TextosZona02c.t("estudio.fallo.titulo.audio")
        case .texto: TextosZona02c.t("estudio.fallo.titulo.texto")
        case .tresD: TextosZona02c.t("estudio.fallo.titulo.3d")
        }
    }
}

/// El lienzo de una modalidad: creando, sin salir, vacío o con su resultado. Es la misma vista en todos los estados: al
/// acabar bien lo que se estaba haciendo lo celebra una vez con el gesto del estilo.
struct LienzoCreacion<Vacio: View, Resultado: View>: View {
    let modalidad: ModalidadEstudio
    var avance: AvanceCreacion?
    var fallo: FalloCreacion?
    let vacio: Bool
    var momento = MomentoCreacion.nada
    /// Lo que ya se puede ver de lo que se está creando.
    var previa: AnyView?
    let parar: () -> Void
    let reintentar: () -> Void
    @ViewBuilder let sinResultado: Vacio
    @ViewBuilder let resultado: Resultado

    var body: some View {
        Group {
            if let avance {
                LienzoEstudio {
                    if let previa {
                        AvanceEnLienzo(avance: avance, modalidad: modalidad, parar: parar) { previa }
                    } else {
                        AvanceEnLienzo(avance: avance, modalidad: modalidad, parar: parar)
                    }
                }
            } else if let fallo {
                LienzoEstudio { FalloEnLienzo(modalidad: modalidad, fallo: fallo, reintentar: reintentar) }
            } else if vacio {
                LienzoEstudio { sinResultado }
            } else {
                LienzoEstudio(crece: true) {
                    resultado
                        .padding(Estilo.espacioTarjeta)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .environment(\.altoOndaAudio, 168)
            }
        }
        .protagonista(al: momento, cuando: MomentoCreacion.seCelebra)
    }
}

/// La creación acabó y no hay nada que oír: se paró, o alguien quitó el archivo.
struct SonidoSinArchivo: View {
    let icono: IconoBrida
    let cancelado: Bool

    var body: some View {
        VStack(spacing: Estilo.espacioControl) {
            IconoPixel(icono, tamano: .grande).foregroundStyle(Estilo.iconoTerciario)
            Text(TextosZona02c.t(cancelado ? "estudio.sin-archivo.parada" : "estudio.sin-archivo.perdido"))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 240)
    }
}

// MARK: - Lo que falta

/// Qué falta para crear en esta modalidad y qué hace el botón que lo pone. Va en el sitio de «Generar».
struct FaltaEstudio {
    let frase: String
    let rotulo: String
    let instalar: () -> Void
}

extension EnvironmentValues {
    @Entry var faltaEstudio: FaltaEstudio?
}

/// El cuadro de siempre cuando aún falta el modelo: se puede ir escribiendo, y el botón lo instala.
struct LienzoSinModelo: View {
    let pregunta: String
    var ejemplos: [String] = []
    let falta: FaltaEstudio
    var alElegir: (String) -> Void = { _ in }
    @Environment(\.cuadroInicial) private var cuadro

    var body: some View {
        LienzoEstudio {
            if let cuadro {
                VistaCuadroInicialEstudio(pregunta: pregunta, nota: nil, ejemplos: ejemplos, cuadro: cuadro, alElegir: alElegir)
                    .environment(\.faltaEstudio, falta)
            }
        }
    }
}

/// Lo instala la puesta en marcha de siempre: enseña qué baja y cuánto ocupa antes de hacerlo.
struct FaltaCapacidadEstudio: View {
    let frase: String
    let capacidades: [CapacidadBrida]
    let pregunta: String
    var ejemplos: [String] = []
    var alElegir: (String) -> Void = { _ in }
    @Environment(AlmacenApp.self) private var app: AlmacenApp?

    var body: some View {
        let instalando = app?.puestaEnMarcha.instala(capacidades) ?? false
        LienzoSinModelo(pregunta: pregunta, ejemplos: ejemplos, falta: FaltaEstudio(
            frase: instalando ? TextosZona02b.texto("zona02b.puestaenmarcha.instalandose") : frase,
            rotulo: BotonInstalarLoQueFalta.titulo(instalando: instalando),
            instalar: { app?.pedirInstalacion(capacidades) }), alElegir: alElegir)
    }
}

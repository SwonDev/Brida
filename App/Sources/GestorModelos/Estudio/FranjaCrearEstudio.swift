//
//  FranjaCrearEstudio.swift — la composición común del Estudio: lienzo, mandos y lo que se pide
//
//  El resultado ocupa el sitio principal y los mandos van a su lado, como un inspector. Lo que se
//  pide y el botón de crear están fijos abajo: no dependen del desplazamiento ni de que haya modelo.
//

import SwiftUI

/// El resultado y, a su derecha, los mandos; en una ventana estrecha, los mandos van debajo.
struct LienzoConMandos<Lienzo: View, Mandos: View>: View {
    /// Lo que mide la columna estrecha: todo mando tiene que caber en ella.
    static var anchoMandos: CGFloat { 300 }
    static func anchoMandos(ancho: CGFloat) -> CGFloat { ancho >= 1_000 ? 340 : anchoMandos }
    /// Por debajo el lienzo sería más estrecho que los mandos.
    static func alLado(ancho: CGFloat) -> Bool { ancho >= 740 }

    @ViewBuilder let lienzo: Lienzo
    @ViewBuilder let mandos: Mandos
    @State private var ancho = AnchoDeLista.alMontar("estudio.lienzo", siNoSeSabe: 900)
    @Environment(\.mandosGuardados) private var guardados

    var body: some View {
        Group {
            if guardados || Self.alLado(ancho: ancho) {
                HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
                    lienzo.frame(maxWidth: .infinity, alignment: .topLeading)
                    if !guardados { EnSuTurno { mandos }.frame(width: Self.anchoMandos(ancho: ancho)) }
                }
            } else {
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    lienzo
                    EnSuTurno { mandos }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            ancho = $0
            AnchoDeLista.anotar($0, de: "estudio.lienzo")
        }
    }
}

/// Un parámetro con su nombre: al lado si cabe en la columna de mandos; si no, encima.
struct FilaMandoEstudio<Control: View>: View {
    let titulo: String
    var ayuda: String?
    let anchoTitulo: CGFloat
    @ViewBuilder let control: Control

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Estilo.espacioGrupo) {
                rotulo.frame(width: anchoTitulo, alignment: .leading)
                control.frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                rotulo
                control.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var rotulo: some View {
        Text(titulo).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis).tooltipBrida(ayuda)
    }
}

/// El cuadro de crear, igual en las ocho modalidades: en el centro del lienzo antes del primer resultado y en la franja de
/// abajo después. `prompt` es `nil` cuando lo elegido no pide texto (ampliar una imagen, transcribir un audio).
struct FranjaCrearEstudio<Boton: View, Detalle: View>: View {
    /// Lo que se pregunta en grande sin resultado, y el nombre del cuadro cuando está abajo.
    let pregunta: String
    var prompt: Binding<String>?
    /// De qué se parte cuando no se escribe: elegir la imagen o el audio, en el sitio del texto.
    var entrada: AnyView?
    var indicacion = ""
    /// Cuánto admite el motor, si lo dice: el contador va junto al cuadro.
    var maximo: Int?
    /// Lo que se le puede hacer al texto (mejorarlo, traducirlo), pegado al cuadro.
    /// `true` pide la versión corta, para una ventana estrecha.
    var herramientas: ((Bool) -> AnyView)?
    /// Propuestas y avisos sobre el texto, encima de él.
    var avisos: AnyView?
    var actividad = false
    var senales = SenalesEstadoHaz()
    /// El menú del modelo y lo que condiciona su uso, para el cuadro del centro cuando los mandos están guardados.
    var modelo: AnyView?
    var condicion: AnyView?
    let etiquetaAccesible: String
    @ViewBuilder let boton: Boton
    /// Por qué no se puede crear todavía, cuánto tardará o si cabe.
    @ViewBuilder let detalle: Detalle
    @State private var ancho: CGFloat = 900
    @State private var anchoCentrada: CGFloat = 900
    @State private var escribiendo = false
    @Environment(\.franjaEnElCentro) private var enElCentro
    @Environment(\.cuadroInicial) private var cuadro
    @Environment(\.faltaEstudio) private var falta

    private var sinTexto: Bool {
        prompt?.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
    }

    var body: some View {
        if enElCentro { centrada } else { fija }
    }

    /// El cuadro del lienzo vacío: el texto, el modelo y el botón, y nada más hasta que se escribe.
    private var centrada: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if falta == nil { avisos }
            VStack(alignment: .leading, spacing: 0) {
                if let prompt {
                    CampoPromptBrida(indicacion: indicacion, texto: prompt, lineas: 3...8, marco: false) { escribiendo = $0 }
                        .hazBordeTramado(actividad: actividad, senales: senales)
                        .accessibilityIdentifier("b4.estudio.prompt")
                } else if let entrada {
                    entrada.padding(Estilo.espacioGrupo).frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: Estilo.espacioControl) {
                    if falta == nil, cuadro?.mandosALaVista == false { modelo }
                    if falta == nil, let alternar = cuadro?.alternarMandos {
                        Button(TextosZona02c.t(cuadro?.mandosALaVista == true ? "estudio.ajustes-ocultar" : "estudio.ajustes"), action: alternar)
                            .buttonStyle(.bridaSecundario)
                            .fixedSize()
                            .accessibilityIdentifier("estudio.ajustes")
                    }
                    Spacer(minLength: 0)
                    if let falta {
                        Button(falta.rotulo, action: falta.instalar)
                            .buttonStyle(.bridaPrimario)
                            .fixedSize()
                            .accessibilityIdentifier("instalar-lo-que-falta")
                    } else {
                        boton.frame(minWidth: 160).fixedSize()
                    }
                }
                .padding(Estilo.espacioControl)
            }
            .cajaBrida(borde: escribiendo ? Estilo.acento : Estilo.bordeControl, grosor: escribiendo ? 2 : 1)
            // Reserva su sitio: al escribir la primera letra nada se mueve. El detalle empieza donde empieza el texto.
            // En un lienzo estrecho van una bajo otra: al lado, al detalle le quedaban unas pocas letras por línea.
            Group {
                if anchoCentrada < Estilo.escalado(620) {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        detalleCentrado.frame(maxWidth: .infinity, alignment: .leading)
                        if falta == nil, let herramientas { herramientas(true).fixedSize().visible(!sinTexto) }
                    }
                } else {
                    HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
                        detalleCentrado.frame(maxWidth: .infinity, alignment: .leading)
                        if falta == nil, let herramientas { herramientas(true).fixedSize().visible(!sinTexto) }
                    }
                }
            }
            .frame(minHeight: Estilo.altoControl, alignment: .top)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { anchoCentrada = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(etiquetaAccesible)
    }

    private var detalleCentrado: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            if let falta {
                Text(verbatim: falta.frase).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if cuadro?.mandosALaVista == false { condicion }
                detalle.visible(!sinTexto || cuadro?.alternarMandos == nil)
            }
        }
    }

    private var fija: some View {
        VStack(spacing: 0) {
            ReglaBrida(color: Estilo.lineaFuerte)
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                avisos
                if let prompt {
                    // A la derecha, lo que costará o lo que falta queda encima del botón: la franja mide lo mismo
                    // con aviso o sin él, y el lienzo no salta al escribir.
                    HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
                        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                            cabecera(prompt.wrappedValue.count)
                            CampoPromptBrida(indicacion: indicacion, texto: prompt, lineas: 2...5, llenaAlto: true)
                                .hazBordeTramado(actividad: actividad, senales: senales)
                                .accessibilityIdentifier("b4.estudio.prompt")
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            Spacer(minLength: 0)
                            detalle.frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.bottom, Estilo.espacioControl)
                            boton
                        }
                        // La misma columna que los mandos de arriba.
                        .frame(width: LienzoConMandos<EmptyView, EmptyView>.anchoMandos(ancho: ancho))
                    }
                    // Tres líneas de aviso y el botón.
                    .frame(minHeight: 88)
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(spacing: Estilo.espacioTarjeta) {
                        detalle.frame(maxWidth: .infinity, alignment: .leading)
                        // Donde está con texto: a la derecha, en la columna de los mandos.
                        boton.frame(width: LienzoConMandos<EmptyView, EmptyView>.anchoMandos(ancho: ancho))
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
            .padding(.horizontal, Estilo.espacioMargen)
            .padding(.vertical, Estilo.espacioGrupo)
        }
        .sinDibujoDetras(hastaElBorde: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(etiquetaAccesible)
    }

    /// La pregunta, lo que se le puede hacer al texto y cuánto lleva; las herramientas bajan a su fila si no caben.
    private func cabecera(_ escritos: Int) -> some View {
        ViewThatFits(in: .horizontal) {
            enFila(escritos, compactas: false)
            enFila(escritos, compactas: true)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                HStack(alignment: .firstTextBaseline) {
                    EtiquetaBrida(pregunta)
                    Spacer(minLength: Estilo.espacioControl)
                    if let maximo { contador(escritos, maximo) }
                }
                herramientas?(false).visible(!sinTexto)
            }
        }
    }

    private func enFila(_ escritos: Int, compactas: Bool) -> some View {
        HStack(spacing: compactas ? Estilo.espacioControl : Estilo.espacioGrupo) {
            EtiquetaBrida(pregunta).fixedSize()
            herramientas?(compactas).fixedSize().visible(!sinTexto)
            Spacer(minLength: 0)
            if let maximo { contador(escritos, maximo).fixedSize() }
        }
    }

    private func contador(_ escritos: Int, _ maximo: Int) -> some View {
        Text(TextosZona02c.t("estudio.prompt-contador", "\(escritos)", "\(maximo)"))
            .font(Estilo.procedencia).monospacedDigit()
            .foregroundStyle(escritos > maximo ? Estilo.estadoError : Estilo.textoSecundario)
    }
}

private extension View {
    /// Guarda su sitio sin dibujarse, anunciarse ni recibir el foco: Tab no se para en lo que no se ve.
    func visible(_ visible: Bool) -> some View {
        opacity(visible ? 1 : 0).allowsHitTesting(visible).disabled(!visible).accessibilityHidden(!visible)
    }
}

//
//  VistaEstudioMusica.swift — pestaña Música (MiniMax Music 3)
//
//  Prompt = estilo; letra obligatoria con secciones en líneas propias. Sin
//  negativo. El resultado es un WAV con forma de onda y métricas reales,
//  incluida la nota cuando el modelo termina antes de la duración pedida.
//

import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

struct EstudioMusica: View {
    /// Línea del modelo de música con su motor presentado («MTPLX · 1,2 GB»), nunca el id crudo.
    /// Lo que la barra fija anuncia de la salida antes de generar.
    struct SalidaMusica: Equatable {
        let estimacion: String
        let formatos: String
    }

    @Bindable var almacen: AlmacenEstudio

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
            switch almacen.carga {
            case .sinLeer, .cargando:
                EstadoCargando(seccion: TextosZona02d.t("estudio.musica.los-modelos-de-musica"), forma: .formulario)
            case .error(let causa):
                EstadoSinDatos(titulo: TextosZona02d.t("estudio.musica.no-se-pudo-leer-el-inventario"), causa: causa,
                               esError: true) { Task { await almacen.cargar(forzar: true) } }
            case .listo:
                if almacen.modelosMusica.isEmpty, almacen.plantillaMusica == nil {
                    FaltaCapacidadEstudio(frase: TextosZona02c.t("estudio.falta.musica"), capacidades: [.musica],
                                          pregunta: TextosZona02c.t("estudio.pregunta.musica"), ejemplos: EjemplosEstudio.musica) { almacen.prompt = $0 }
                } else {
                    LienzoConMandos {
                        ResultadoMusica(almacen: almacen)
                    } mandos: {
                        FormularioMusica(almacen: almacen)
                    }
                }
            }
            if almacen.modoMusica != .acompanamiento { bloqueCandidatos }
        }
    }

    /// Candidatos plegados por defecto: sin doble estado vacío cuando no hay
    /// modelos instalados, accesible con teclado y AX. ACE Music: ACE Music v1
    /// Flash es candidato real (ficha primero), ya no «En vigilancia».
    @ViewBuilder
    private var bloqueCandidatos: some View {
        let fichas = almacen.carga == .listo
            ? (almacen.recursos.map { PresentacionCandidatoMusical.fichas($0.recursos) } ?? [])
            : []
        let titulo = fichas.isEmpty ? TextosZona02d.t("estudio.musica.candidatos") : TextosZona02d.t("estudio.musica.candidatos-cuenta", "\(fichas.count)")
        DesplegableBrida(titulo) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                if fichas.isEmpty {
                    Text(TextosZona02d.t("estudio.musica.aun-no-hay-candidatos-de-musica"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                } else {
                    RejillaFilasIguales(minimo: 260, espacio: Estilo.espacioTarjeta) {
                        ForEach(fichas) { ficha in
                            FichaMusical(ficha: ficha)
                        }
                    }
                }
            }
        }
    }
}

extension AlmacenEstudio {
    /// Estimación y formatos de la salida, o `nil` sin un modelo que pueda generar en este modo.
    var salidaMusica: EstudioMusica.SalidaMusica? {
        guard let plantilla = plantillaMusica else { return nil }
        if modoMusica == .acompanamiento {
            return EstudioMusica.SalidaMusica(estimacion: TextosZona02d.t("estudio.acompanamiento.salida-duracion"),
                                              formatos: TextosZona02d.t("estudio.acompanamiento.salida-formato"))
        }
        // ACE Music: ACE Music no tiene pasos; solo se anuncian cuando la plantilla los declara.
        let pasos = plantilla.parametros["pasos"] != nil
            ? " · " + TextosZona02d.cantidad(pasosMusica, uno: "comun.paso-uno",
                                             varios: "comun.paso-otros") : ""
        let familiaACE = modeloMusica?.familia == "ace_music_flash"
        return EstudioMusica.SalidaMusica(
            estimacion: TextosZona02d.t("estudio.musica.estimacion", "\(PlanEstudio.formatear(duracionMusica, decimales: 0))", "\(pasos)"),
            formatos: familiaACE ? TextosZona02d.t("estudio.musica.flac-estereo-48-khz") : TextosZona02d.t("estudio.musica.wav-flac-estereo-44-1-khz"))
    }
}

/// Licencia del modelo y su advertencia de uso. Va en el bloque del modelo y dentro de la
/// hoja de confirmación del cover. Son hermanos sin contenedor propio: en el bloque del
/// modelo conservan el espaciado de su pila de origen.
struct LicenciaModeloMusica: View {
    let modelo: RecursoGenerar
    var enlace: URL? {
        guard modelo.familia == "ace_music_flash",
              modelo.licencia?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
              let direccion = modelo.licenciaURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !direccion.isEmpty,
              let url = URL(string: direccion),
              url.scheme?.lowercased() == "https",
              url.host != nil else { return nil }
        return url
    }

    var body: some View {
        let datos = PresentacionCandidatoMusical.datos(modelo)
        let licencia = datos.licencia
        Group {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                if let url = enlace {
                    Link(destination: url) {
                        Text(TextosZona02d.t("estudio.musica.licencia.ace"))
                            .font(Estilo.procedencia)
                            .foregroundStyle(Estilo.acento)
                    }
                    .buttonStyle(EstiloBotonPlanoBrida(margen: -4))
                    .accessibilityHint(TextosZona02d.t("estudio.musica.abre-la-licencia-de-ace-music"))
                } else {
                    // Si falta una URL segura, conserva el dato del registro sin anunciar un enlace.
                    Text(licencia.map { TextosZona02d.t("estudio.musica.licencia-con-valor", $0) } ?? TextosZona02d.t("estudio.musica.licencia-desconocida"))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
            }
            if let advertencia = datos.advertencia {
                Text(advertencia).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Contenido de la hoja «Confirmar audio del cover». La licencia va dentro: el velo de la
/// hoja atenúa la del formulario y es aquí donde se decide usar el audio.
struct HojaConfirmarAudioMusica: View {
    let almacen: AlmacenEstudio
    let almacenamiento: NombreAlmacenamiento

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02d.t("estudio.musica.copiar-el-audio", "\(almacenamiento.a)")).font(Estilo.encabezado)
            if let url = almacen.archivoPorConfirmar {
                Text(verbatim: NombresEstudio.archivoPropio(url.path)).font(Estilo.mono(12)).tooltipBrida(url.path)
            }
            if let modelo = almacen.modeloMusica {
                LicenciaModeloMusica(modelo: modelo)
            }
            Text(TextosZona02d.t(almacen.modoMusica == .acompanamiento
                                 ? "estudio.acompanamiento.copia-convertida" : "estudio.musica.copia-local-0600-el-original-no"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(TextosZona02d.t("comun.cancelar")) { almacen.cancelarArchivo() }.buttonStyle(.bridaSecundario)
                Spacer(minLength: 0)
                Button(TextosZona02d.t("estudio.musica.copiar-y-usar")) { almacen.confirmarArchivoAudioMusica() }
                    .buttonStyle(.bridaPrimario)
            }
        }
        .padding(Estilo.espacioGrupo).frame(minWidth: 400, idealWidth: 460)
    }
}

/// Ficha de un candidato musical: tres datos separados y la advertencia de
/// licencia como dato secundario, nunca como aviso bloqueante.
private struct FichaMusical: View {
    let ficha: PresentacionCandidatoMusical.Ficha

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(ficha.nombre).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                .lineLimit(1).truncationMode(.tail).tooltipBrida(ficha.nombre)
            FilaClaveValor(TextosZona02d.t("comun.revision"), ficha.revision, anchoClave: 76)
            FilaClaveValor(TextosZona02d.t("comun.licencia"), ficha.licencia, anchoClave: 76)
            FilaClaveValor(TextosZona02d.t("comun.runtime"), ficha.runtime, anchoClave: 76)
            if let origen = ficha.origen {
                FilaClaveValor(TextosZona02d.t("comun.origen"), origen, anchoClave: 76)
            }
            if let advertencia = ficha.advertenciaLicencia {
                Text(advertencia).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .margenCaja(Estilo.espacioGrupo)
        .cajaBrida()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(etiquetaAccesible)
    }

    private var etiquetaAccesible: String {
        if let origen = ficha.origen {
            return TextosZona02d.t("estudio.musica.ficha.accesible-origen",
                                   ficha.nombre, ficha.revision, ficha.licencia, ficha.runtime, origen)
        }
        return TextosZona02d.t("estudio.musica.ficha.accesible",
                               ficha.nombre, ficha.revision, ficha.licencia, ficha.runtime)
    }
}

struct FormularioMusica: View {
    @Bindable var almacen: AlmacenEstudio
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?
    @State private var mostrandoFormatoLetra = false

    private var acompana: Bool { almacen.modoMusica == .acompanamiento }
    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }

    var body: some View {
        PanelBrida {
            // Una regla solo separa dos bloques que se dibujan.
            PilaBloquesReglaBrida(bloques: [
                .init(id: "aviso", visible: almacen.avisoReceta(en: .musica) != nil,
                      contenido: AnyView(AvisoRecetaEstudio(almacen: almacen, texto: almacen.avisoReceta(en: .musica) ?? ""))),
                .init(id: "modelo", visible: true, contenido: acompana ? AnyView(BloqueMotorAcompanamiento(almacen: almacen)) : AnyView(bloqueModelo)),
                .init(id: "audio", visible: acompana || almacen.modoMusica == .cover, contenido: AnyView(entradaAudio)),
                .init(id: "letra", visible: !acompana, contenido: AnyView(editorLetra)),
                .init(id: "basico", visible: !acompana, contenido: AnyView(basico)),
                .init(id: "estilos", visible: true, contenido: AnyView(BloqueEstilosEstudio(
                    modalidad: .musica,
                    estilos: almacen.estilos,
                    alElegirEstilo: { almacen.aplicarEstilo($0, para: .musica) },
                    alAbrirGestion: { almacen.mostrandoGestionEstilos = true },
                    alAbrirHistorial: { almacen.mostrandoHistorialEstudio = true }
                ))),
                .init(id: "avanzado", visible: true, contenido: AnyView(AvanzadoEstudio(
                resumen: ResumenAvanzadoEstudio.texto(semillaFija: !acompana && almacen.semillaMusicaFija)) {
                    if acompana { ParametrosAcompanamiento(almacen: almacen) } else {
                        parametros
                        datosModelo
                    }
                })),
            ])
        }
    }

    private var bloqueModelo: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("comun.modelo"))
            MenuBrida(TextosZona02d.t("comun.modelo"), opciones: almacen.opciones(almacen.modelosMusica),
                      seleccion: Binding(get: { almacen.modeloMusicaId },
                                         set: { almacen.elegirModeloMusica($0) }),
                      mostrarEtiqueta: false, ajustaAlAncho: true)
            // La licencia y su advertencia siguen a la vista: condicionan el uso de la salida.
            if let modelo = almacen.modeloMusica { LicenciaModeloMusica(modelo: modelo) }
        }
    }

    @ViewBuilder
    private var datosModelo: some View {
        if let modelo = almacen.modeloMusica {
            let datos = PresentacionCandidatoMusical.datos(modelo)
            DatosEstudio([
                (TextosZona02d.t("comun.motor"), PresentacionEvento.motorPresentado(modelo.motor)),
                (TextosZona02c.t("estudio.peso-archivo"), modelo.bytes.map(FormatoNumeros.bytes)),
                (TextosZona02d.t("comun.revision"), datos.revision),
                ("SHA-256", datos.huella.flatMap { $0.isEmpty ? nil : String($0.prefix(12)) + "…" }),
                (TextosZona02d.t("comun.origen"), datos.origen),
                (TextosZona02c.t("estudio.lora.campo-archivo"), modelo.archivo ?? modelo.nombre),
            ])
        }
    }

    /// Lo que se escribe en la letra es la marca del modelo; el botón dice qué parte de la canción es.
    static func nombreSeccion(_ marca: String) -> String {
        switch marca {
        case "[verse]": TextosZona02d.t("estudio.musica.seccion.verse")
        case "[chorus]": TextosZona02d.t("estudio.musica.seccion.chorus")
        case "[bridge]": TextosZona02d.t("estudio.musica.seccion.bridge")
        default: TextosZona02d.t("estudio.musica.seccion.instrumental")
        }
    }

    private var editorLetra: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02d.t("estudio.musica.letra"))
                BotonFormatoLetra(mostrandoPopover: $mostrandoFormatoLetra)
                    .disabled(almacen.letraMusicaIgnorada)
                Spacer(minLength: 0)
                Text(TextosZona02d.cantidad(almacen.letra.count,
                                           uno: "estudio.musica.caracter-uno",
                                           varios: "estudio.musica.caracter-otros"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
            CampoPromptBrida(indicacion: TextosZona02d.t("estudio.musica.letra.indicacion"), texto: $almacen.letra,
                             lineas: 4...12)
                .disabled(almacen.letraMusicaIgnorada)
                .accessibilityHint(almacen.letraMusicaIgnorada
                    ? TextosZona02d.t("estudio.musica.la-letra-no-se-enviara-en")
                    : TextosZona02d.t("estudio.musica.escribe-la-letra-y-usa-los"))
            FlujoBrida(espacio: Estilo.espacioControl) {
                ForEach(PlanEstudio.seccionesMusica, id: \.self) { seccion in
                    Button(Self.nombreSeccion(seccion)) {
                        almacen.letra = almacen.letra.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !almacen.letra.isEmpty { almacen.letra += "\n" }
                        almacen.letra += seccion + "\n"
                    }
                    .buttonStyle(.bridaSecundario)
                    .disabled(almacen.letraMusicaIgnorada)
                    .fixedSize()
                    .tooltipBrida(TextosZona02d.t("estudio.musica.inserta-en-una-linea-propia", "\(seccion)"))
                }
            }
            if almacen.letraMusicaIgnorada {
                Text(TextosZona02d.t("estudio.musica.se-ignorara-la-letra-en-modo"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let motivo = PlanEstudio.motivoLetra(
                almacen.letra,
                requiereLetra: almacen.plantillaMusica?.requiereLetra == true
            ) {
                HStack(alignment: .top, spacing: Estilo.espacioControl) {
                    IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando)
                    Text(motivo).font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private var entradaAudio: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if acompana {
                EtiquetaBrida(TextosZona02d.t("estudio.acompanamiento.pista"))
                    .tooltipBrida(TextosZona02d.t("estudio.acompanamiento.pista-ayuda"))
                    .accessibilityHint(TextosZona02d.t("estudio.acompanamiento.pista-ayuda"))
            } else {
                EtiquetaBrida(TextosZona02d.t("estudio.musica.referencia-de-audio"))
                    .tooltipBrida(TextosZona02d.t("estudio.musica.sheetsage2-extrae-la-melodia-de-la"))
                    .accessibilityHint(TextosZona02d.t("estudio.musica.sheetsage2-extrae-la-melodia-de-la"))
            }
            if let entrada = almacen.entradaAudioMusica {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.reproducirVideo).foregroundStyle(Estilo.acento)
                    Text(verbatim: NombresEstudio.archivoPropio(entrada.nombre)).font(Estilo.mono(12)).lineLimit(2)
                        .tooltipBrida(entrada.nombre)
                    if entrada.bytes > 0 {
                        Text(FormatoNumeros.bytes(entrada.bytes))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    }
                    Spacer(minLength: 0)
                    Button(TextosZona02d.t("comun.quitar")) { almacen.entradaAudioMusica = nil }
                        .buttonStyle(.bridaSecundario)
                }
            }
            ZonaSoltarAudio(almacen: almacen)
            Text(acompana ? TextosZona02d.t("estudio.acompanamiento.pista-formatos",
                                            PlanEstudio.formatear(PistaAcompanamiento.segundosMaximos / 60, decimales: 1))
                          : TextosZona02d.t("estudio.musica.wav-flac-o-mp3-hasta", FormatoNumeros.bytes(PlanVoz.maxTamanoAudio)))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            if let error = almacen.errorEntrada {
                Text(ErrorLegible.legible(error)).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
            }
        }
        .hojaBrida(isPresented: Binding(
            get: { almacen.archivoPorConfirmar != nil },
            set: { if !$0 { almacen.cancelarArchivo() } }
        ), titulo: TextosZona02d.t(acompana ? "estudio.acompanamiento.confirmar-pista" : "estudio.musica.confirmar-audio-del-cover")) {
            HojaConfirmarAudioMusica(almacen: almacen, almacenamiento: almacenamiento)
        }
    }

    private var basico: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            fila(TextosZona02d.t("comun.duracion")) {
                CampoNumeroBrida(titulo: TextosZona02d.t("comun.duracion"), valor: almacen.duracionMusica, paso: 1,
                                 rango: 5...360, decimales: 0) {
                    almacen.duracionMusica = $0.rounded()
                }
            }
            if almacen.plantillaMusica?.parametros["instrumental"] != nil {
                fila(TextosZona02d.t("estudio.musica.instrumental")) {
                    MenuBrida(TextosZona02d.t("estudio.musica.instrumental"), opciones: (almacen.plantillaMusica?.parametros["instrumental"]?.valores ?? [])
                        .map { ($0, $0) }, seleccion: $almacen.instrumentalMusica, mostrarEtiqueta: false, ajustaAlAncho: true)
                }
            }
        }
    }

    private var parametros: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            EtiquetaBrida(TextosZona02d.t("comun.parametros"))
            if almacen.plantillaMusica?.parametros["pasos"] != nil {
                fila(TextosZona02d.t("estudio.musica.pasos")) {
                    CampoNumeroBrida(titulo: TextosZona02d.t("estudio.musica.pasos"), valor: Double(almacen.pasosMusica), paso: 1,
                                     rango: 1...30) { almacen.pasosMusica = Int($0.rounded()) }
                }
            }
            if almacen.plantillaMusica?.parametros["bpm"] != nil {
                fila(TextosZona02d.t("estudio.musica.bpm")) {
                    CampoNumeroBrida(titulo: TextosZona02d.t("estudio.musica.bpm"), valor: Double(almacen.bpmMusica), paso: 1,
                                     rango: 10...300) { almacen.bpmMusica = Int($0.rounded()) }
                }
                fila(TextosZona02d.t("estudio.musica.compas")) {
                    MenuBrida(TextosZona02d.t("estudio.musica.compas"), opciones: ["2", "3", "4", "6"].map { ($0, $0) },
                              seleccion: $almacen.compasMusica, mostrarEtiqueta: false, ajustaAlAncho: true)
                }
                fila(TextosZona02d.t("comun.idioma")) {
                    // El título es el nombre legible; el valor que viaja al backend
                    // sigue siendo el código crudo.
                    MenuBrida(TextosZona02d.t("comun.idioma"), opciones: IdiomaLegible.opciones(["es", "en", "fr", "de", "it", "pt", "ca", "ja", "ko", "zh", "unknown"]),
                              seleccion: $almacen.idiomaMusica, mostrarEtiqueta: false, ajustaAlAncho: true)
                }
                fila(TextosZona02d.t("estudio.musica.tonalidad")) {
                    MenuBrida(TextosZona02d.t("estudio.musica.tonalidad"), opciones: (almacen.plantillaMusica?.parametros["tonalidad"]?.valores ?? [])
                        .map { ($0, $0) }, seleccion: $almacen.tonalidadMusica, mostrarEtiqueta: false, ajustaAlAncho: true)
                }
            }
            fila(TextosZona02d.t("estudio.musica.semilla")) {
                ControlSemillaEstudio(
                    semilla: $almacen.semillaMusica,
                    bloqueada: $almacen.semillaMusicaFija,
                    alAleatorizar: { almacen.aleatorizarSemilla(en: .musica) },
                    alAlternarBloqueo: { almacen.bloquearSemilla(!almacen.semillaMusicaFija, en: .musica) }
                )
            }
        }
    }

    private func fila<C: View>(_ titulo: String, @ViewBuilder _ control: () -> C) -> some View {
        FilaMandoEstudio(titulo: titulo, anchoTitulo: 88, control: control)
    }
}

/// Botón de información del formato de letra: abre su popover y llega a VoiceOver
/// con la ayuda completa. El área de pulsación mide 28 × 28 pt, el tamaño de
/// control de DESIGN.md; el icono sigue en 12 pt.
struct BotonFormatoLetra: View {
    @Binding var mostrandoPopover: Bool

    var body: some View {
        Button {
            mostrandoPopover.toggle()
        } label: {
            IconoPixel(.informacion)
                .foregroundStyle(Estilo.textoSecundario)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .accessibilityLabel(TextosZona02d.t("estudio.musica.formato-de-letra"))
        .tooltipBrida(TextosZona02d.t("estudio.musica.formato-de-letra-secciones-en-lineas"))
        .popoverBrida(isPresented: $mostrandoPopover) {
            Text(TextosZona02d.t("estudio.musica.secciones-en-lineas-propias-verse-chorus"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 260, alignment: .leading)
                .padding(Estilo.espacioGrupo)
        }
    }
}

private struct ZonaSoltarAudio: View {
    @Bindable var almacen: AlmacenEstudio
    @State private var sobrevolando = false
    @State private var eligiendo = false

    var body: some View {
        FlujoBrida(espacio: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.abrirFuera)
                Text(TextosZona02d.t("estudio.musica.suelta-un-audio")).font(Estilo.ayuda)
            }
            .frame(minHeight: Estilo.altoControl)
            Button(TextosZona02d.t("estudio.musica.elegir-archivo")) { eligiendo = true }
                .buttonStyle(.bridaSecundario)
                .fixedSize()
        }
        .padding(Estilo.espacioControl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(sobrevolando ? Estilo.rellenoHover : Estilo.relleno, in: Estilo.forma(.control))
        .overlay {
            Estilo.forma(.control).strokeBorder(sobrevolando ? Estilo.acento : Estilo.linea,
                                     lineWidth: sobrevolando ? 2 : 1)
        }
        .onDrop(of: [.fileURL], isTargeted: $sobrevolando) { proveedores in
            guard let primero = proveedores.first else { return false }
            _ = primero.loadObject(ofClass: URL.self) { url, _ in
                if let url { Task { @MainActor in almacen.pedirArchivo(url) } }
            }
            return true
        }
        .fileImporter(isPresented: $eligiendo, allowedContentTypes: [.wav, .mp3] + [UTType(filenameExtension: "flac")].compactMap(\.self)) {
            if case .success(let url) = $0 { almacen.pedirArchivo(url) }
        }
    }
}

// MARK: - Barra fija

struct BarraAccionMusica: View {
    @Bindable var almacen: AlmacenEstudio

    var body: some View {
        FranjaCrearEstudio(
            pregunta: TextosZona02c.t("estudio.pregunta.musica"),
            prompt: $almacen.prompt,
            indicacion: TextosZona02d.t(almacen.modoMusica == .acompanamiento
                                        ? "estudio.acompanamiento.estilo-indicacion"
                                        : "estudio.musica.estilo-voz-instrumentos-y-tempo"),
            actividad: almacen.trabajoEnCurso, senales: almacen.senalesHazBorde,
            etiquetaAccesible: TextosZona02d.t("estudio.musica.acciones-del-estudio-de-musica")
        ) {
            Button {
                Task { await almacen.generarMusica() }
            } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.generarMusica)
                    Text(TextosZona02c.t("estudio.generar"))
                    Spacer(minLength: 0)
                    AtajoBotonBrida(TextosZona02d.t("comun.atajo-retorno"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bridaPrimario)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(almacen.motivoBloqueoMusica != nil)
            .accessibilityLabel(TextosZona02d.t("estudio.musica.generar-musica"))
            .accessibilityIdentifier("b4.estudio.generar.musica")
            .accessibilityHint(almacen.motivoBloqueoMusica ?? TextosZona02d.t("estudio.musica.encola-la-musica-con-comando-retorno"))
            .tooltipBrida(almacen.motivoBloqueoMusica ?? TextosZona02d.t("estudio.musica.encola-la-musica-retorno"))
        } detalle: {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                if let motivo = almacen.motivoBloqueoMusica, !almacen.enviando {
                    Text(motivo).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                EstimacionesEstudio([.tiempo(almacen.tiempoPrevisto)])
                if let salida = almacen.salidaMusica {
                    FlujoBrida(espacio: Estilo.espacioTarjeta) {
                        Text(salida.estimacion)
                        if almacen.modoMusica == .acompanamiento {
                            Text(salida.formatos)
                        } else {
                            Text(salida.formatos)
                                .tooltipBrida(TextosZona02d.t("estudio.musica.el-modelo-puede-terminar-antes-de"))
                                .accessibilityHint(TextosZona02d.t("estudio.musica.el-modelo-puede-terminar-antes-de"))
                        }
                    }
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
            }
        }
    }
}

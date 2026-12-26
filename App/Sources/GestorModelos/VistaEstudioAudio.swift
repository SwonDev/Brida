//
//  VistaEstudioAudio.swift — Estudio de audio general (texto a audio y transformación).
//

import AppKit
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

struct EstudioAudio: View {
    @Bindable var almacen: AlmacenEstudio
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?
    @Environment(AlmacenApp.self) private var app: AlmacenApp?

    private var almacenamiento: NombreAlmacenamiento { app?.nombreAlmacenamiento ?? .actual }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
            switch almacen.carga {
            case .sinLeer, .cargando:
                EstadoCargando(seccion: TextoEstudioAudio.texto(
                    "carga.modelos", respaldo: "los modelos de audio"))
            case .error(let causa):
                EstadoSinDatos(titulo: TextoEstudioAudio.texto(
                    "inventario.error.titulo", respaldo: "No se pudo leer el inventario de audio"),
                               causa: causa, esError: true) {
                    Task { await almacen.cargar(forzar: true) }
                }
            case .listo:
                if almacen.modelosAudio.isEmpty || almacen.recursos?.motores["comfyui"]?.instalado != true {
                    FaltaModeloDeSonido(almacen: almacen, modalidad: .audio, plantilla: almacen.plantillaPorInstalarAudio,
                                        pregunta: TextosZona02c.t("estudio.pregunta.audio"), ejemplos: EjemplosEstudio.sonido)
                } else {
                    LienzoConMandos {
                        ResultadoAudio(almacen: almacen)
                    } mandos: {
                        formulario
                    }
                }
            }
        }
        .task(id: almacen.modelosAudio.map(\.id)) {
            if almacen.modeloAudioId.isEmpty || almacen.modeloAudio == nil,
               let primero = almacen.recursos?.inicial(de: almacen.modelosAudio, tipo: .audio, modo: almacen.modoAudio) {
                almacen.elegirModeloAudio(primero.id)
            }
        }
    }

    var formulario: some View {
        PanelBrida {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                if let aviso = almacen.avisoReceta(en: .audio) { AvisoRecetaEstudio(almacen: almacen, texto: aviso) }
                bloqueModelo
                if almacen.modoAudio == .audio2audio { bloqueEntradaAudio }
                // Una pieza que falta impide generar: se dice fuera de «Avanzado».
                if almacen.codificadoresAudio.isEmpty { bloqueCodificador }
                basico
                BloqueEstilosEstudio(
                    modalidad: .audio,
                    estilos: almacen.estilos,
                    alElegirEstilo: { almacen.aplicarEstilo($0, para: .audio) },
                    alAbrirGestion: { almacen.mostrandoGestionEstilos = true },
                    alAbrirHistorial: { almacen.mostrandoHistorialEstudio = true }
                )
                ReglaBrida()
                AvanzadoEstudio(
                resumen: ResumenAvanzadoEstudio.texto(semillaFija: almacen.semillaAudioFija)) {
                    parametros
                    if !almacen.codificadoresAudio.isEmpty { bloqueCodificador }
                    DatosEstudio([
                        (TextosZona02d.t("comun.motor"), almacen.modeloAudio.flatMap { PresentacionEvento.motorPresentado($0.motor) }),
                        (TextosZona02c.t("estudio.peso-archivo"), almacen.modeloAudio?.bytes.map(FormatoNumeros.bytes)),
                        (TextosZona02c.t("estudio.lora.campo-archivo"), almacen.modeloAudio.map { $0.archivo ?? $0.nombre }),
                    ])
                    detalleLicencia
                }
                RecientesEstudio(almacen: almacen, modalidad: .audio)
            }
        }
    }

    private var bloqueModelo: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            let etiquetaModelo = TextoEstudioAudio.texto("modelo.label", respaldo: "Modelo de ambientes")
            EtiquetaBrida(etiquetaModelo)
            MenuBrida(etiquetaModelo, opciones: almacen.opciones(almacen.modelosAudio), seleccion: Binding(get: { almacen.modeloAudioId }, set: { almacen.elegirModeloAudio($0) }),
                      mostrarEtiqueta: false, ajustaAlAncho: true)
            LicenciaModeloAudio(almacen: almacen)
        }
    }

    private var bloqueEntradaAudio: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextoEstudioAudio.texto("entrada.label", respaldo: "Audio a transformar"))
            if let entrada = almacen.entradaAudioAudio {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.generarAudio).foregroundStyle(Estilo.acento)
                    Text(verbatim: NombresEstudio.archivoPropio(entrada.nombre)).font(Estilo.mono(12)).lineLimit(2)
                        .tooltipBrida(entrada.nombre)
                    if entrada.bytes > 0 {
                        Text(FormatoNumeros.bytes(entrada.bytes))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    }
                    Spacer(minLength: 0)
                    Button(TextoEstudioAudio.texto("entrada.quitar", respaldo: "Quitar")) {
                        almacen.entradaAudioAudio = nil
                    }
                    .buttonStyle(.bridaSecundario)
                }
            }
            ZonaSoltarAudioEstudio(almacen: almacen)
            Text(String(format: TextoEstudioAudio.texto("entrada.ayuda", respaldo: "WAV, FLAC o MP3 · hasta %@"),
                        FormatoNumeros.bytes(PlanVoz.maxTamanoAudio)))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            if let error = almacen.errorEntrada {
                Text(ErrorLegible.legible(error, respaldo: TextoEstudioAudio.texto(
                    "entrada.error", respaldo: "No se pudo usar ese archivo de audio.")))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .hojaBrida(isPresented: Binding(
            get: { almacen.archivoPorConfirmar != nil },
            set: { if !$0 { almacen.cancelarArchivo() } }
        ), titulo: TextoEstudioAudio.texto(
            "entrada.confirmar.titulo", respaldo: "Confirmar audio a transformar")) {
            HojaConfirmarAudioEstudio(almacen: almacen, almacenamiento: almacenamiento)
        }
    }

    @ViewBuilder
    private var bloqueCodificador: some View {
        if almacen.plantillaAudio?.componentes?["codificador"] != nil {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextoEstudioAudio.texto(
                    "codificador.label", respaldo: "Codificador de texto"))
                if almacen.codificadoresAudio.isEmpty {
                    Text(TextoEstudioAudio.texto(
                        "codificador.faltante",
                        respaldo: "Falta T5Gemma; Stable Audio 3 no puede generar sin este componente."))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(TextoEstudioAudio.texto(
                        "codificador.buscar", respaldo: "Buscar T5Gemma")) {
                            abrir("hf", consulta: "t5gemma_b_b_ul2.safetensors")
                        }
                        .buttonStyle(.bridaSecundario)
                } else if almacen.codificadoresAudio.count > 1 {
                    MenuBrida(TextoEstudioAudio.texto("codificador.menu", respaldo: "Codificador"),
                              opciones: almacen.opciones(almacen.codificadoresAudio),
                              seleccion: Binding(
                                get: { almacen.componentesElegidos["codificador"]
                                    ?? almacen.codificadoresAudio[0].id },
                                set: { almacen.componentesElegidos["codificador"] = $0 }),
                              mostrarEtiqueta: false, ajustaAlAncho: true)
                } else if let codificador = almacen.codificadorAudio {
                    Text(almacen.nombreVisible(codificador)).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                }
            }
        }
    }

    private var basico: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            let duracion = TextoEstudioAudio.texto("duracion", respaldo: "Duración")
            fila(duracion) {
                CampoNumeroBrida(titulo: duracion, valor: almacen.duracionAudio, paso: 1,
                                 rango: 1...120, decimales: 0) { almacen.duracionAudio = $0.rounded() }
            }
            if almacen.plantillaAudio?.parametros["denoise"] != nil {
                let denoise = TextoEstudioAudio.texto("denoise", respaldo: "Fuerza de transformación")
                fila(denoise) {
                    CampoNumeroBrida(titulo: denoise, valor: almacen.denoiseAudio, paso: 0.05,
                                     rango: 0.05...1.0, decimales: 2) {
                        almacen.denoiseAudio = $0
                    }
                }
            }
        }
    }

    private var parametros: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            EtiquetaBrida(TextoEstudioAudio.texto("parametros", respaldo: "Parámetros"))
            let pasos = TextoEstudioAudio.texto("pasos", respaldo: "Pasos")
            fila(pasos) {
                CampoNumeroBrida(titulo: pasos, valor: Double(almacen.pasosAudio), paso: 1,
                                 rango: 1...30) { almacen.pasosAudio = Int($0.rounded()) }
            }
            fila(TextoEstudioAudio.texto("semilla", respaldo: "Semilla")) {
                ControlSemillaEstudio(
                    semilla: $almacen.semillaAudio,
                    bloqueada: $almacen.semillaAudioFija,
                    alAleatorizar: { almacen.aleatorizarSemilla(en: .audio) },
                    alAlternarBloqueo: { almacen.bloquearSemilla(!almacen.semillaAudioFija, en: .audio) })
            }
        }
    }

    private func fila<C: View>(_ titulo: String, @ViewBuilder _ control: () -> C) -> some View {
        FilaMandoEstudio(titulo: titulo, anchoTitulo: 88, control: control)
    }

    /// La licencia condiciona el uso de lo que se crea: su nombre y sus términos no se pliegan.
    private var detalleLicencia: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(textoLicencia)
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            Text(TextoEstudioAudio.texto(
                "licencia.gemma.aviso",
                respaldo: "El codificador T5Gemma también se rige por Gemma Terms of Use."))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            if let url = URL(string: "https://ai.google.dev/gemma/terms") {
                Link(TextoEstudioAudio.texto(
                    "licencia.gemma.enlace", respaldo: "Leer los términos de Gemma"), destination: url)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.acento)
            }
        }
    }

    private var textoLicencia: String {
        let recomendacion = almacen.plantillaAudio?.modeloRecomendado
        var partes = [TextoEstudioAudio.texto(
            "licencia.descarga_publica",
            respaldo: "La descarga del repositorio de Comfy-Org es pública.")]
        if recomendacion?.terminosPrevios == true {
            partes.append(TextoEstudioAudio.texto(
                "licencia.confirma", respaldo: "Confirma los términos indicados antes de descargar."))
        }
        if recomendacion?.registroComercial == true {
            let limite = recomendacion?.limiteIngresosAnualesUSD
                .map { $0.formatted(.number.locale(IdiomaApp.localeActiva)) } ?? FormatoNumeros.entero(1_000_000)
            partes.append(TextoEstudioAudio.formato(
                "licencia.comercial.limite",
                respaldo: "El uso comercial requiere registro con Stability. La licencia comunitaria cubre hasta %@ USD de ingresos anuales; por encima hace falta una licencia Enterprise.",
                limite as NSString))
        } else {
            partes.append(TextoEstudioAudio.texto(
                "licencia.comercial.revisa",
                respaldo: "Revisa las condiciones comerciales de Stability antes de usar el modelo."))
        }
        return partes.joined(separator: " ")
    }

    private func abrir(_ id: String, consulta: String?) {
        guard let destino = Seccion.todasPorId[id] else { return }
        secciones?.solicitarControl(seccion: id, consulta: consulta)
        secciones?.seleccionar(destino)
    }
}

private struct ZonaSoltarAudioEstudio: View {
    @Bindable var almacen: AlmacenEstudio
    @State private var sobrevolando = false

    var body: some View {
        HStack(spacing: Estilo.espacioControl) {
            IconoPixel(.abrirFuera)
            Text(TextoEstudioAudio.texto("entrada.soltar", respaldo: "Suelta un audio"))
                .font(Estilo.ayuda)
        }
        .padding(.horizontal, Estilo.espacioControl)
        .frame(height: Estilo.altoControl)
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
    }
}

private struct HojaConfirmarAudioEstudio: View {
    let almacen: AlmacenEstudio
    let almacenamiento: NombreAlmacenamiento

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextoEstudioAudio.texto(
                "entrada.confirmar.titulo", respaldo: "Confirmar audio a transformar"))
                .font(Estilo.encabezado)
            if let url = almacen.archivoPorConfirmar {
                Text(verbatim: NombresEstudio.archivoPropio(url.path)).font(Estilo.mono(12)).tooltipBrida(url.path)
            }
            Text(TextoEstudioAudio.texto(
                "entrada.copiada",
                respaldo: "Copia local (0600). El original no se mueve ni se borra."))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(TextoEstudioAudio.texto("entrada.cancelar", respaldo: "Cancelar")) {
                    almacen.cancelarArchivo()
                }
                .buttonStyle(.bridaSecundario)
                Spacer(minLength: 0)
                Button(TextoEstudioAudio.texto("entrada.confirmar", respaldo: "Copiar y usar")) {
                    almacen.confirmarArchivoAudio()
                }
                .buttonStyle(.bridaPrimario)
            }
        }
        .padding(Estilo.espacioGrupo).frame(minWidth: 400, idealWidth: 460)
    }
}

/// La licencia condiciona el uso: se ve junto al modelo, también con los mandos guardados.
struct LicenciaModeloAudio: View {
    let almacen: AlmacenEstudio

    var body: some View {
        FlujoBrida(espacio: Estilo.espacioControl) {
            Text(TextoEstudioAudio.texto("licencia.nombre", respaldo: "Licencia Stability Community License"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            if let url = urlLicencia {
                Link(TextoEstudioAudio.texto("licencia.stability.enlace", respaldo: "Leer los términos de Stability"), destination: url)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.acento)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextoEstudioAudio.texto("licencia.accesible", respaldo: "Condiciones de descarga y uso del modelo"))
    }

    private var urlLicencia: URL? {
        guard let url = URL(string: almacen.plantillaAudio?.modeloRecomendado?.licenciaURL
                             ?? "https://stability.ai/community-license-agreement"),
              url.scheme == "https", url.host == "stability.ai" else { return nil }
        return url
    }
}

struct BarraAccionAudio: View {
    @Bindable var almacen: AlmacenEstudio

    var body: some View {
        FranjaCrearEstudio(
            pregunta: TextosZona02c.t("estudio.pregunta.audio"),
            prompt: $almacen.prompt,
            indicacion: TextoEstudioAudio.texto("descripcion.placeholder", respaldo: "Lluvia suave sobre un tejado, con un trueno lejano…"),
            actividad: almacen.trabajoEnCurso, senales: almacen.senalesHazBorde,
            modelo: AnyView(MenuBrida(TextoEstudioAudio.texto("modelo.label", respaldo: "Modelo"), opciones: almacen.opciones(almacen.modelosAudio),
                                      seleccion: Binding(get: { almacen.modeloAudioId }, set: { almacen.elegirModeloAudio($0) }),
                                      mostrarEtiqueta: false)),
            condicion: AnyView(LicenciaModeloAudio(almacen: almacen)),
            etiquetaAccesible: TextoEstudioAudio.texto(
                "acciones.accesible", respaldo: "Acciones del estudio de audio")
        ) {
            Button { Task { await almacen.generarAudio() } } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.generarAudio)
                    Text(almacen.modoAudio == .audio2audio ? TextosZona02d.t("estudio.transformar-audio") : TextosZona02c.t("estudio.generar"))
                    Spacer(minLength: 0)
                    AtajoBotonBrida(TextoEstudioAudio.texto(
                        "atajo.retorno", respaldo: "⌘ Retorno"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bridaPrimario)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(almacen.motivoBloqueoAudio != nil)
            .accessibilityIdentifier("b4.estudio.generar.audio")
            .accessibilityHint(almacen.motivoBloqueoAudio ?? TextoEstudioAudio.texto(
                "generar.accesible", respaldo: "Genera audio local"))
        } detalle: {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                if let motivo = almacen.motivoBloqueoAudio, !almacen.enviando {
                    Text(motivo).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                EstimacionesEstudio([.tiempo(almacen.tiempoPrevisto)])
                FlujoBrida(espacio: Estilo.espacioTarjeta) {
                Text(resumenParametros)
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                Text(almacen.modoAudio == .audio2audio
                     ? TextoEstudioAudio.texto(
                        "salida.formato.transform",
                        respaldo: "Salida FLAC · audio transformado")
                     : TextoEstudioAudio.texto(
                        "salida.formato", respaldo: "Salida FLAC · ambiente"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
            }
        }
    }

    private var resumenParametros: String {
        let segundos = PlanEstudio.formatear(almacen.duracionAudio, decimales: 0) as NSString
        let pasos = FormatoNumeros.plural(almacen.pasosAudio, TextosZona02e.t("app.vista-estudio-audio.paso"), TextosZona02e.t("app.vista-estudio-audio.pasos")) as NSString
        if almacen.modoAudio == .audio2audio, almacen.plantillaAudio?.parametros["denoise"] != nil {
            return TextoEstudioAudio.formato(
                "duracion.pasos.denoise", respaldo: "Dura %@ s · %@ · fuerza %@",
                segundos, pasos, PlanEstudio.formatear(almacen.denoiseAudio, decimales: 2) as NSString)
        }
        return TextoEstudioAudio.formato(
            "duracion.pasos", respaldo: "Dura %@ s · %@", segundos, pasos)
    }
}

struct ResultadoAudio: View {
    @Bindable var almacen: AlmacenEstudio

    private var audio: URL? {
        guard let ruta = almacen.trabajo(en: .audio)?.salidas.first(where: {
            let minuscula = $0.lowercased()
            return minuscula.hasSuffix(".flac") || minuscula.hasSuffix(".wav") || minuscula.hasSuffix(".mp3")
        }) else { return nil }
        return GaleriaGeneraciones.dentro(ruta, raiz: almacen.raizGaleria)
    }

    var body: some View {
        LienzoCreacion(modalidad: .audio, avance: almacen.avance(en: .audio), fallo: almacen.fallo(en: .audio),
                       vacio: almacen.trabajo(en: .audio) == nil, momento: MomentoCreacion(almacen.trabajo(en: .audio)),
                       parar: { Task { await almacen.cancelar() } }, reintentar: { Task { await almacen.reintentar(en: .audio) } }) {
            VacioLienzoEstudio(icono: .generarAudio, texto: TextoEstudioAudio.texto(
                "vacio", respaldo: "Describe un ambiente o transforma un audio y pulsa Generar"),
                nota: ModalidadEstudio.audio.descripcion,
                pregunta: TextosZona02c.t("estudio.pregunta.audio"), ejemplos: EjemplosEstudio.sonido) { almacen.prompt = $0 }
        } resultado: {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                if let audio, FileManager.default.fileExists(atPath: audio.path) {
                    ReproductorOndaAudio(url: audio, etiqueta: TextoEstudioAudio.texto(
                        "audio.etiqueta", respaldo: "audio generado"))
                    if let duracion = almacen.trabajo(en: .audio)?.metricas?.duracionAudioS {
                        Text(TextoEstudioAudio.formato(
                            "duracion.real", respaldo: "Duración real: %@ s",
                            PlanEstudio.formatear(duracion, decimales: 1) as NSString))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    }
                } else if let trabajo = almacen.trabajo(en: .audio) {
                    SonidoSinArchivo(icono: .generarAudio, cancelado: trabajo.estado == .cancelado)
                }
            }
        }
    }
}

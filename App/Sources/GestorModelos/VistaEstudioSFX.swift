//
//  VistaEstudioSFX.swift — Estudio de efectos de sonido breves.
//

import GestorModelosCore
import SwiftUI

struct EstudioSFX: View {
    @Bindable var almacen: AlmacenEstudio
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?
    @Environment(AlmacenApp.self) private var app: AlmacenApp?


    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
            switch almacen.carga {
            case .sinLeer, .cargando:
                EstadoCargando(seccion: TextoEstudioSFX.texto(
                    "carga.modelos", respaldo: "los modelos de efectos de sonido"))
            case .error(let causa):
                EstadoSinDatos(titulo: TextoEstudioSFX.texto(
                    "inventario.error.titulo", respaldo: "No se pudo leer el inventario SFX"),
                               causa: causa, esError: true) {
                    Task { await almacen.cargar(forzar: true) }
                }
            case .listo:
                if almacen.modelosSFX.isEmpty || almacen.recursos?.motores["comfyui"]?.instalado != true {
                    FaltaModeloDeSonido(almacen: almacen, modalidad: .sfx, plantilla: almacen.plantillaPorInstalarSFX,
                                        pregunta: TextosZona02c.t("estudio.pregunta.efectos"), ejemplos: EjemplosEstudio.efectos)
                } else {
                    LienzoConMandos {
                        ResultadoSFX(almacen: almacen)
                    } mandos: {
                        formulario
                    }
                }
            }
        }
        .task(id: almacen.modelosSFX.map(\.id)) {
            if almacen.modeloSFXId.isEmpty,
               let primero = almacen.recursos?.inicial(de: almacen.modelosSFX, tipo: .sfx, modo: .txt2sfx) {
                almacen.elegirModeloSFX(primero.id)
            }
        }
    }

    var formulario: some View {
        PanelBrida {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                if let aviso = almacen.avisoReceta(en: .sfx) { AvisoRecetaEstudio(almacen: almacen, texto: aviso) }
                bloqueModelo
                // Una pieza que falta impide generar: se dice fuera de «Avanzado».
                if almacen.codificadoresSFX.isEmpty { bloqueCodificador }
                basico
                BloqueEstilosEstudio(
                    modalidad: .sfx,
                    estilos: almacen.estilos,
                    alElegirEstilo: { almacen.aplicarEstilo($0, para: .sfx) },
                    alAbrirGestion: { almacen.mostrandoGestionEstilos = true },
                    alAbrirHistorial: { almacen.mostrandoHistorialEstudio = true }
                )
                ReglaBrida()
                AvanzadoEstudio(
                resumen: ResumenAvanzadoEstudio.texto(semillaFija: almacen.semillaSFXFija)) {
                    parametros
                    if !almacen.codificadoresSFX.isEmpty { bloqueCodificador }
                    DatosEstudio([
                        (TextosZona02d.t("comun.motor"), almacen.modeloSFX.flatMap { PresentacionEvento.motorPresentado($0.motor) }),
                        (TextosZona02c.t("estudio.peso-archivo"), almacen.modeloSFX?.bytes.map(FormatoNumeros.bytes)),
                        (TextosZona02c.t("estudio.lora.campo-archivo"), almacen.modeloSFX.map { $0.archivo ?? $0.nombre }),
                    ])
                    detalleLicencia
                }
                RecientesEstudio(almacen: almacen, modalidad: .sfx)
            }
        }
    }

    private var bloqueModelo: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            let etiquetaModelo = TextoEstudioSFX.texto("modelo.label", respaldo: "Modelo SFX")
            EtiquetaBrida(etiquetaModelo)
            MenuBrida(etiquetaModelo, opciones: almacen.opciones(almacen.modelosSFX), seleccion: Binding(get: { almacen.modeloSFXId }, set: { almacen.elegirModeloSFX($0) }),
                      mostrarEtiqueta: false, ajustaAlAncho: true)
            LicenciaModeloSFX(almacen: almacen)
        }
    }

    @ViewBuilder private var bloqueCodificador: some View {
        if almacen.plantillaSFX?.componentes?["codificador"] != nil {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextoEstudioSFX.texto("codificador.label", respaldo: "Codificador de texto"))
                if almacen.codificadoresSFX.isEmpty {
                    Text(TextoEstudioSFX.texto(
                        "codificador.faltante",
                        respaldo: "Falta T5Gemma; Stable Audio 3 Small-SFX no puede generar sin este componente."))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(TextoEstudioSFX.texto("codificador.buscar", respaldo: "Buscar T5Gemma")) {
                        abrir("hf", consulta: "t5gemma_b_b_ul2.safetensors")
                    }
                        .buttonStyle(.bridaSecundario)
                } else if almacen.codificadoresSFX.count > 1 {
                    MenuBrida(TextoEstudioSFX.texto("codificador.menu", respaldo: "Codificador"),
                              opciones: almacen.opciones(almacen.codificadoresSFX),
                              seleccion: Binding(
                                get: { almacen.componentesElegidos["codificador"] ?? almacen.codificadoresSFX[0].id },
                                set: { almacen.componentesElegidos["codificador"] = $0 }),
                              mostrarEtiqueta: false, ajustaAlAncho: true)
                } else if let codificador = almacen.codificadorSFX {
                    Text(almacen.nombreVisible(codificador)).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                }
            }
        }
    }

    private var basico: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            let duracion = TextoEstudioSFX.texto("duracion", respaldo: "Duración")
            fila(duracion) {
                CampoNumeroBrida(titulo: duracion, valor: almacen.duracionSFX, paso: 1,
                                 rango: 1...120, decimales: 0) { almacen.duracionSFX = $0.rounded() }
            }
        }
    }

    private var parametros: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            EtiquetaBrida(TextoEstudioSFX.texto("parametros", respaldo: "Parámetros"))
            let pasos = TextoEstudioSFX.texto("pasos", respaldo: "Pasos")
            fila(pasos) {
                CampoNumeroBrida(titulo: pasos, valor: Double(almacen.pasosSFX), paso: 1,
                                 rango: 1...30) { almacen.pasosSFX = Int($0.rounded()) }
            }
            fila(TextoEstudioSFX.texto("semilla", respaldo: "Semilla")) {
                ControlSemillaEstudio(
                    semilla: $almacen.semillaSFX,
                    bloqueada: $almacen.semillaSFXFija,
                    alAleatorizar: { almacen.aleatorizarSemilla(en: .sfx) },
                    alAlternarBloqueo: { almacen.bloquearSemilla(!almacen.semillaSFXFija, en: .sfx) })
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
            Text(TextoEstudioSFX.texto(
                "licencia.gemma.aviso",
                respaldo: "El codificador T5Gemma también se rige por Gemma Terms of Use."))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            if let url = URL(string: "https://ai.google.dev/gemma/terms") {
                Link(TextoEstudioSFX.texto(
                    "licencia.gemma.enlace", respaldo: "Leer los términos de Gemma"), destination: url)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.acento)
            }
        }
    }

    private var textoLicencia: String {
        let recomendacion = almacen.plantillaSFX?.modeloRecomendado
        var partes = [TextoEstudioSFX.texto(
            "licencia.descarga_publica", respaldo: "La descarga del repositorio de Comfy-Org es pública.")]
        if recomendacion?.terminosPrevios == true {
            partes.append(TextoEstudioSFX.texto(
                "licencia.confirma", respaldo: "Confirma los términos indicados antes de descargar."))
        }
        if recomendacion?.registroComercial == true {
            let limite = recomendacion?.limiteIngresosAnualesUSD
                .map { $0.formatted(.number.locale(IdiomaApp.localeActiva)) } ?? FormatoNumeros.entero(1_000_000)
            partes.append(TextoEstudioSFX.formato(
                "licencia.comercial.limite",
                respaldo: "El uso comercial requiere registro con Stability. La licencia comunitaria cubre hasta %@ USD de ingresos anuales; por encima hace falta una licencia Enterprise.",
                limite as NSString))
        } else {
            partes.append(TextoEstudioSFX.texto(
                "licencia.comercial.revisa", respaldo: "Revisa las condiciones comerciales de Stability antes de usar el modelo."))
        }
        return partes.joined(separator: " ")
    }

    private func abrir(_ id: String, consulta: String?) {
        guard let destino = Seccion.todasPorId[id] else { return }
        secciones?.solicitarControl(seccion: id, consulta: consulta)
        secciones?.seleccionar(destino)
    }
}

/// La licencia condiciona el uso: se ve junto al modelo, también con los mandos guardados.
struct LicenciaModeloSFX: View {
    let almacen: AlmacenEstudio

    var body: some View {
        FlujoBrida(espacio: Estilo.espacioControl) {
            Text(TextoEstudioSFX.texto("licencia.nombre", respaldo: "Licencia Stability Community License"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            if let url = urlLicencia {
                Link(TextoEstudioSFX.texto("licencia.stability.enlace", respaldo: "Leer los términos de Stability"), destination: url)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.acento)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextoEstudioSFX.texto("licencia.accesible", respaldo: "Condiciones de descarga y uso del modelo"))
    }

    private var urlLicencia: URL? {
        guard let url = URL(string: almacen.plantillaSFX?.modeloRecomendado?.licenciaURL
                             ?? "https://stability.ai/community-license-agreement"),
              url.scheme == "https", url.host == "stability.ai" else { return nil }
        return url
    }
}

struct BarraAccionSFX: View {
    @Bindable var almacen: AlmacenEstudio

    var body: some View {
        FranjaCrearEstudio(
            pregunta: TextosZona02c.t("estudio.pregunta.efectos"),
            prompt: $almacen.prompt,
            indicacion: TextoEstudioSFX.texto("descripcion.placeholder", respaldo: "Un golpe seco de madera, seguido por un breve eco…"),
            actividad: almacen.trabajoEnCurso, senales: almacen.senalesHazBorde,
            modelo: AnyView(MenuBrida(TextoEstudioSFX.texto("modelo.label", respaldo: "Modelo"), opciones: almacen.opciones(almacen.modelosSFX),
                                      seleccion: Binding(get: { almacen.modeloSFXId }, set: { almacen.elegirModeloSFX($0) }),
                                      mostrarEtiqueta: false)),
            condicion: AnyView(LicenciaModeloSFX(almacen: almacen)),
            etiquetaAccesible: TextoEstudioSFX.texto(
                "acciones.accesible", respaldo: "Acciones del estudio de efectos de sonido")
        ) {
            Button { Task { await almacen.generarSFX() } } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.generarSFX)
                    Text(TextosZona02c.t("estudio.generar"))
                    Spacer(minLength: 0)
                    AtajoBotonBrida(TextoEstudioSFX.texto("atajo.retorno", respaldo: "⌘ Retorno"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bridaPrimario)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(almacen.motivoBloqueoSFX != nil)
            .accessibilityIdentifier("b4.estudio.generar.sfx")
            .accessibilityHint(almacen.motivoBloqueoSFX ?? TextoEstudioSFX.texto(
                "generar.accesible", respaldo: "Genera un efecto de sonido local"))
        } detalle: {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                if let motivo = almacen.motivoBloqueoSFX, !almacen.enviando {
                    Text(motivo).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                EstimacionesEstudio([.tiempo(almacen.tiempoPrevisto)])
                FlujoBrida(espacio: Estilo.espacioTarjeta) {
                Text(TextoEstudioSFX.formato(
                    "duracion.pasos", respaldo: "Dura %@ s · %@",
                    PlanEstudio.formatear(almacen.duracionSFX, decimales: 0) as NSString,
                    FormatoNumeros.plural(almacen.pasosSFX, TextosZona02e.t("app.vista-estudio-audio.paso"), TextosZona02e.t("app.vista-estudio-audio.pasos")) as NSString))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                Text(TextoEstudioSFX.texto("salida.formato", respaldo: "Salida FLAC · efecto corto"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
            }
        }
    }
}

struct ResultadoSFX: View {
    @Bindable var almacen: AlmacenEstudio

    private var audio: URL? {
        guard let ruta = almacen.trabajo(en: .sfx)?.salidas.first(where: { $0.lowercased().hasSuffix(".flac") || $0.lowercased().hasSuffix(".wav") })
        else { return nil }
        return GaleriaGeneraciones.dentro(ruta, raiz: almacen.raizGaleria)
    }

    var body: some View {
        LienzoCreacion(modalidad: .sfx, avance: almacen.avance(en: .sfx), fallo: almacen.fallo(en: .sfx),
                       vacio: almacen.trabajo(en: .sfx) == nil, momento: MomentoCreacion(almacen.trabajo(en: .sfx)),
                       parar: { Task { await almacen.cancelar() } }, reintentar: { Task { await almacen.reintentar(en: .sfx) } }) {
            VacioLienzoEstudio(icono: .generarSFX, texto: TextoEstudioSFX.texto(
                "vacio", respaldo: "Describe un efecto y pulsa Generar"),
                nota: ModalidadEstudio.sfx.descripcion,
                pregunta: TextosZona02c.t("estudio.pregunta.efectos"), ejemplos: EjemplosEstudio.efectos) { almacen.prompt = $0 }
        } resultado: {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                if let audio, FileManager.default.fileExists(atPath: audio.path) {
                    ReproductorOndaAudio(url: audio, etiqueta: TextoEstudioSFX.texto(
                        "audio.etiqueta", respaldo: "efecto de sonido"))
                    if let duracion = almacen.trabajo(en: .sfx)?.metricas?.duracionAudioS {
                        Text(TextoEstudioSFX.formato(
                            "duracion.real", respaldo: "Duración real: %@ s",
                            PlanEstudio.formatear(duracion, decimales: 1) as NSString))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    }
                } else if let trabajo = almacen.trabajo(en: .sfx) {
                    SonidoSinArchivo(icono: .generarSFX, cancelado: trabajo.estado == .cancelado)
                }
            }
        }
    }
}

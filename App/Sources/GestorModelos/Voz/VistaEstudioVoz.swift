//
//  VistaEstudioVoz.swift — pestaña Voz del Estudio
//
//  Misma composición que el resto del Estudio: resultado, mandos a su lado,
//  franja fija con el texto y Generar, y galería. Los controles salen de `plantillas[]` y de las
// voces/idiomas publicados por el modelo; no se inventan valores ni botones
// para capacidades que el backend aún no sirve.
//

import AppKit
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

struct EstudioVoz: View {
    @Bindable var almacen: AlmacenEstudioVoz
    var estudio: AlmacenEstudio = .compartido

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
            switch almacen.carga {
            case .sinLeer, .cargando:
                EstadoCargando(seccion: TextosZona02d.t("voz.los-modelos-de-voz"), forma: .formulario)
            case .error(let causa):
                EstadoSinDatos(titulo: TextosZona02d.t("voz.no-se-pudo-leer-el-inventario"), causa: causa,
                               esError: true) { Task { await almacen.cargar(forzar: true) } }
            case .listo:
                if almacen.modos.isEmpty {
                    if let aviso = estudio.avisoReceta(en: .voz) { AvisoRecetaEstudio(almacen: estudio, texto: aviso) }
                    FaltaCapacidadEstudio(frase: TextosZona02c.t("estudio.falta.voz"), capacidades: [.tts],
                                          pregunta: TextosZona02c.t("estudio.pregunta.voz"), ejemplos: EjemplosEstudio.voz) { almacen.prompt = $0 }
                } else if let falta = almacen.capacidadPorInstalar, !almacen.esTiempoReal, ResultadoVoz(almacen: almacen).enBlanco {
                    if let aviso = estudio.avisoReceta(en: .voz) { AvisoRecetaEstudio(almacen: estudio, texto: aviso) }
                    FaltaCapacidadEstudio(frase: TextosZona02c.t("estudio.falta.voz"), capacidades: [falta],
                                          pregunta: BarraAccionVoz.pregunta(almacen.modo),
                                          ejemplos: almacen.modo == "tts" ? EjemplosEstudio.voz : []) { almacen.prompt = $0 }
                } else if almacen.esTiempoReal {
                    // En vivo la conversación es a la vez mandos y resultado: ocupa todo el ancho.
                    FormularioVoz(almacen: almacen, estudio: estudio)
                } else {
                    LienzoConMandos { ResultadoVoz(almacen: almacen) } mandos: { FormularioVoz(almacen: almacen, estudio: estudio) }
                }
                if !almacen.resumenSubtipos.isEmpty {
                    // Cuántos usos de voz están listos; cada uno, con su acción y su métrica, al desplegarlo.
                    DesplegableBrida(TextosZona02d.t("voz.subtipos-de-disponibles", "\(almacen.resumenSubtipos.filter(\.disponible).count)", "\(almacen.resumenSubtipos.count)")) {
                        SubtiposVozVista(estados: almacen.resumenSubtipos)
                    }
                }
            }
            GaleriaVozVista(almacen: almacen).destinoDesplazamiento("galeria")
        }
        .task {
#if !BRIDA_SIN_CAPTURAS
            if let escenario = ArgumentosCaptura.valor("estudio"), escenario.hasPrefix("voz") {
                await almacen.prepararCaptura(escenario)
            } else {
                await almacen.cargar()
            }
#else
            await almacen.cargar()
#endif
            // Se ha cerrado mientras cargaba: nadie pararía el seguimiento.
            guard !Task.isCancelled else { return }
            almacen.alAparecer()
        }
        .presencia(en: almacen.presencia, alIrse: { Task { await almacen.alSalir() } })
    }
}

/// Selector de submodos de Voz para la zona fija del Estudio: la misma
/// posición que Imagen, Vídeo y Música, fuera del scroll.
struct SelectorModosVoz: View {
    @Bindable var almacen: AlmacenEstudioVoz

    var body: some View {
        if !almacen.modos.isEmpty {
            SelectorBrida(
                opciones: [
                    ("tts", TextosZona02d.t("voz.texto-a-voz")), ("clonacion", TextosZona02d.t("voz.clonacion")), ("stt", TextosZona02d.t("comun.transcripcion")),
                    ("realtime", TextosZona02d.t("voz.tiempo-real")), ("conversion", TextosZona02d.t("voz.conversion")),
                ],
                seleccion: Binding(get: { almacen.modo },
                                   set: { almacen.elegir(modo: $0) }),
                etiquetaAccesible: TextosZona02d.t("voz.modo-de-generacion-de-voz"))
                .tooltipBrida(TextosZona02d.t("voz.modos-publicados-los-no-preparados-explican"))
        }
    }
}

// MARK: - Formulario

struct FormularioVoz: View {
    @Bindable var almacen: AlmacenEstudioVoz
    /// Donde vive el aviso de la receta que se cargó desde la Galería o el historial.
    var estudio: AlmacenEstudio = .compartido
    @Bindable var tiempoReal = AlmacenVozTiempoReal.compartido
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?
    @Environment(\.entradaEnElCentro) private var entradaEnElCentro
    // «Instalar» el motor que falta, con el flujo de `motor instalar` que ya usa el resto de la app (sin pantalla
    // nueva).
    @State private var instalacion = AlmacenInstalacionMotor()
    @State private var mostrandoInstalacion = false
    @State private var preparandoInstalacion = false

    @ViewBuilder
    private var avisoReceta: some View {
        if let aviso = estudio.avisoReceta(en: .voz) { AvisoRecetaEstudio(almacen: estudio, texto: aviso) }
    }

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }

    var body: some View {
        Group {
            if almacen.esTiempoReal {
                // La vista de tiempo real dibuja su propio panel: aquí no se anida otro.
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    avisoReceta
                    avisosArchivo
                    VistaVozTiempoReal(almacen: almacen, tiempoReal: tiempoReal)
                }
            } else {
                PanelBrida {
                    VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                        avisoReceta
                        avisosArchivo
                        if almacen.modo == "conversion", let motivo = almacen.motivoMotor {
                            AvisoConversionSinPreparar(texto: motivo)
                            if let motor = almacen.motorFaltante { botonInstalar(motor) }
                        } else {
                            // Un modo sin bloque propio no deja dos reglas seguidas.
                            PilaBloquesReglaBrida(bloques: [
                                .init(id: "modelo", visible: true, contenido: AnyView(bloqueModelo)),
                                .init(id: "modo", visible: ModosVoz.tieneContenido(almacen.modo, instrucciones: admiteInstrucciones)
                                      && !(almacen.modo == "stt" && entradaEnElCentro),
                                      contenido: AnyView(contenidoModo)),
                                .init(id: "basico", visible: !almacen.voces.isEmpty || !almacen.idiomas.isEmpty
                                      || almacen.plantilla?.parametros["velocidad"] != nil, contenido: AnyView(bloqueBasico)),
                                .init(id: "estilos", visible: true, contenido: AnyView(BloqueEstilosEstudio(
                                    modalidad: .voz,
                                    estilos: almacen.estilos,
                                    alElegirEstilo: { almacen.aplicarEstilo($0, estilos: almacen.estilos) },
                                    alAbrirGestion: { estudio.mostrandoGestionEstilos = true },
                                    alAbrirHistorial: { estudio.mostrandoHistorialEstudio = true }
                                ))),
                                .init(id: "avanzado", visible: almacen.plantilla != nil, contenido: AnyView(AvanzadoEstudio(
                resumen: ResumenAvanzadoEstudio.texto(
                    semillaFija: almacen.semillaFija && almacen.plantilla?.parametros["seed"] != nil)) {
                                    if !clavesFinas.isEmpty { bloqueParametros }
                                    datosModelo
                                })),
                            ])
                        }
                    }
                }
            }
        }
        .hojaBrida(isPresented: $mostrandoInstalacion, titulo: TextosZona02d.t("voz.instalar-motor")) {
            InstalacionMotorVista(instalacion: instalacion, avisos: [])
        }
        .onDisappear { instalacion.detenerObservador() }

    }

    @ViewBuilder
    private var avisosArchivo: some View {
        if let pendiente = almacen.archivoPorConfirmar {
            ConfirmacionArchivoVoz(nombre: pendiente.lastPathComponent, referencia: false) {
                almacen.confirmarArchivo()
            } cancelar: {
                almacen.cancelarArchivo()
            }
        }
        if let pendiente = almacen.archivoPorConfirmarReferencia {
            ConfirmacionArchivoVoz(nombre: pendiente.lastPathComponent, referencia: true) {
                almacen.confirmarArchivo(referencia: true)
            } cancelar: {
                almacen.cancelarArchivo(referencia: true)
            }
        }
    }

    private var bloqueModelo: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            // Cada plantilla es un modelo de voz distinto; el motor que lo ejecuta no se elige.
            if almacen.muestraSelectorMotor {
                EtiquetaBrida(TextosZona02d.t("comun.modelo"))
                MenuBrida(TextosZona02d.t("comun.modelo"), opciones: almacen.plantillas.map { ($0.id, almacen.tituloPlantilla($0)) },
                          seleccion: Binding(get: { almacen.plantilla?.id ?? "" },
                                             set: { almacen.elegir(plantilla: $0) }),
                          mostrarEtiqueta: false, ajustaAlAncho: true)
            }
            if almacen.usaVozDelMac {
                Text(TextosZona02d.t(almacen.muestraSelectorMotor ? "voz.mac.explicacion-con-motores" : "voz.mac.explicacion"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else if almacen.modelos.isEmpty {
                if !almacen.muestraSelectorMotor { EtiquetaBrida(TextosZona02d.t("comun.modelo")) }
                // El motivo completo vive en la barra fija, junto a Generar.
                Text(TextosZona02d.t("voz.sin-modelo-disponible"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if !almacen.muestraSelectorMotor || almacen.modelos.count > 1 {
                    let titulo = almacen.muestraSelectorMotor ? TextosZona02c.t("estudio.variante") : TextosZona02d.t("comun.modelo")
                    EtiquetaBrida(titulo).padding(.top, almacen.muestraSelectorMotor ? Estilo.espacioMicro : 0)
                    MenuBrida(titulo, opciones: almacen.modelos.map { ($0.id, $0.titulo) },
                              seleccion: Binding(get: { almacen.modeloId },
                                                 set: { almacen.elegir(modelo: $0) }),
                              mostrarEtiqueta: false, ajustaAlAncho: true)
                }
            }
            // Sin motor se ofrece instalarlo, aunque sus pesos sigan en disco; la causa la dice la barra.
            if let capacidad = almacen.capacidadPorInstalar {
                BotonInstalarLoQueFalta(capacidades: [capacidad])
            } else if let motor = almacen.motorFaltante {
                botonInstalar(motor)
            }
            // La comparación medida solo tiene sentido en Transcripción, no en TTS ni clonación.
            if almacen.modo == "stt", let texto = almacen.textoComparativa {
                EtiquetaBrida(TextosZona02d.t("voz.comparacion")).padding(.top, Estilo.espacioMicro)
                Text(texto)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .frame(maxWidth: 560, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(TextosZona02d.t("voz.comparacion-medida-de-transcripcion", "\(texto)"))
            }
        }
    }

    private func botonInstalar(_ motor: String) -> some View {
        Button(preparandoInstalacion ? TextosZona02d.t("voz.preparando") : TextosZona02d.t("voz.instalar-motor")) {
            guard !preparandoInstalacion else { return }
            preparandoInstalacion = true
            Task {
                await instalacion.preparar(motor)
                preparandoInstalacion = false
                mostrandoInstalacion = true
            }
        }
        .buttonStyle(.bridaSecundario)
        .disabled(preparandoInstalacion)
        .tooltipBrida(TextosZona02d.t("voz.abre-la-propuesta-de-instalacion-no"))
        .accessibilityLabel(almacen.plantilla.map {
            TextosZona02d.t("voz.preparar-la-instalacion-de", "\(almacen.tituloPlantilla($0))")
        } ?? TextosZona02d.t("voz.preparar-la-instalacion-del-motor"))
    }

    private var datosModelo: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            DatosEstudio([
                (TextosZona02d.t("comun.motor"), almacen.plantilla.flatMap { NombreModelo.motorPresentable($0.motor) }),
                (TextosZona02c.t("estudio.peso-archivo"), almacen.modelo?.bytes.map(FormatoNumeros.bytes)),
                (TextosZona02c.t("estudio.memoria"), almacen.modelo?.requisitos?.memoriaEstimadaBytes.flatMap { $0 > 0 ? FormatoNumeros.memoria($0) : nil }),
                (TextosZona02c.t("estudio.lora.campo-archivo"), almacen.modelo.flatMap { $0.archivo ?? $0.nombre }),
            ])
            if let descripcion = almacen.plantilla?.descripcion?.trimmingCharacters(in: .whitespacesAndNewlines), !descripcion.isEmpty {
                Text(descripcion).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var contenidoModo: some View {
        switch almacen.modo {
        case "tts": bloqueInstrucciones
        case "clonacion": bloqueClonacion
        case "stt": EntradaArchivoVoz(almacen: almacen, titulo: TextosZona02d.t("voz.bloque.audio-a-transcribir"), permiteGrabacion: true)
        case "conversion": bloqueConversion
        default: EmptyView()
        }
    }

    private var admiteInstrucciones: Bool { almacen.plantilla?.admiteInstrucciones == true }

    private var bloqueInstrucciones: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("voz.instrucciones-de-estilo"))
            CampoPromptBrida(indicacion: TextosZona02d.t("voz.tono-ritmo-o-estilo-opcional"),
                             texto: $almacen.instrucciones, lineas: 2...4)
            Text(TextosZona02d.t("voz.customvoice-maximo", "\(PlanVoz.maxInstrucciones)"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        }
    }

    private var bloqueClonacion: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EntradaArchivoVoz(almacen: almacen, titulo: TextosZona02d.t("voz.referencia-de-voz-3-s-o"), permiteGrabacion: true)
            EtiquetaBrida(TextosZona02d.t("voz.transcripcion-exacta-de-la-referencia")).padding(.top, Estilo.espacioMicro)
            CampoPromptBrida(indicacion: TextosZona02d.t("voz.escribe-palabra-por-palabra-lo-que"),
                             texto: $almacen.textoReferencia, lineas: 2...5)
            ReglaBrida()
            consentimientoVista
        }
    }

    private var bloqueConversion: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if !entradaEnElCentro { EntradaArchivoVoz(almacen: almacen, titulo: TextosZona02d.t("voz.audio-de-origen"), permiteGrabacion: true) }
            EntradaArchivoVoz(almacen: almacen, titulo: TextosZona02d.t("voz.voz-de-referencia"), permiteGrabacion: false, referencia: true)
            ReglaBrida()
            consentimientoVista
        }
    }

    /// Una casilla desmarcada y un valor explícito: la app no habilita nada
    /// hasta que la persona elige «Es mi voz» o «Tengo permiso de su dueño».
    private var consentimientoVista: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            InterruptorBrida(TextosZona02d.t("voz.confirmo-que-la-voz-es-mia"),
                             activo: Binding(get: { almacen.consentimiento != nil },
                                             set: { almacen.consentimiento = $0 ? .propia : nil }))
            if almacen.consentimiento != nil {
                MenuBrida(TextosZona02d.t("voz.autorizacion"), opciones: ConsentimientoVoz.allCases.map {
                    ($0, $0.texto)
                }, seleccion: Binding(get: { almacen.consentimiento ?? .propia },
                                      set: { almacen.consentimiento = $0 }),
                   mostrarEtiqueta: false, ajustaAlAncho: true)
                Text(TextosZona02d.t("voz.se-envia-solo-no-se-guarda", "\(almacen.consentimiento?.texto ?? "")"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Los ajustes finos que publica el motor; sin ninguno no se dibuja su título.
    private var clavesFinas: [String] {
        ["temperatura", "pasos", "ajuste_longitud", "cfg", "seed"].filter { almacen.plantilla?.parametros[$0] != nil }
    }

    /// Quién habla, en qué idioma y a qué ritmo.
    private var bloqueBasico: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if !almacen.voces.isEmpty {
                fila(TextosZona02d.t("comun.voz")) {
                    MenuBrida(TextosZona02d.t("comun.voz"), opciones: almacen.voces.map { ($0, almacen.tituloVoz($0)) },
                              seleccion: Binding(get: { almacen.parametros.texto("voz") ?? almacen.voces[0] },
                                                 set: { almacen.poner($0, parametro: "voz") }),
                              mostrarEtiqueta: false, ajustaAlAncho: true)
                }
            }
            if !almacen.idiomas.isEmpty {
                fila(TextosZona02d.t("comun.idioma")) {
                    MenuBrida(TextosZona02d.t("comun.idioma"), opciones: IdiomaLegible.opciones(almacen.idiomas),
                              seleccion: Binding(get: { almacen.parametros.texto("idioma") ?? almacen.idiomas[0] },
                                                 set: { almacen.poner($0, parametro: "idioma") }),
                              mostrarEtiqueta: false, ajustaAlAncho: true)
                }
            }
            parametroReal("velocidad", titulo: TextosZona02d.t("voz.velocidad"), paso: 0.1, decimales: 2)
        }
    }

    private var bloqueParametros: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            EtiquetaBrida(TextosZona02d.t("comun.parametros"))
            if let plantilla = almacen.plantilla {
                parametroReal("temperatura", titulo: TextosZona02d.t("voz.temperatura"), paso: 0.1, decimales: 2)
                parametroReal("pasos", titulo: TextosZona02d.t("estudio.musica.pasos"), paso: 1, decimales: 0)
                parametroReal("ajuste_longitud", titulo: TextosZona02d.t("voz.ajuste-de-longitud"), paso: 0.1, decimales: 2)
                parametroReal("cfg", titulo: TextosZona02d.t("estudio.video.cfg"), paso: 0.1, decimales: 2)
                if plantilla.parametros["seed"] != nil {
                    fila(TextosZona02d.t("estudio.musica.semilla")) {
                        ControlSemillaEstudio(
                            semilla: $almacen.semilla,
                            bloqueada: $almacen.semillaFija,
                            alAleatorizar: { almacen.aleatorizarSemilla() },
                            alAlternarBloqueo: {
                                if !almacen.semillaFija && almacen.semilla == 0 {
                                    almacen.aleatorizarSemilla()
                                } else {
                                    almacen.semillaFija.toggle()
                                }
                            }
                        )
                    }
                }
            }
        }
    }

    private func parametroReal(_ clave: String, titulo: String, paso: Double, decimales: Int) -> some View {
        guard let regla = almacen.plantilla?.parametros[clave],
              regla.esReal || regla.esEntero,
              let min = regla.min, let max = regla.max else { return AnyView(EmptyView()) }
        let valor = almacen.parametros.numero(clave) ?? regla.defecto?.numero ?? min
        return AnyView(fila(titulo) {
            CampoNumeroBrida(titulo: titulo, valor: valor, paso: paso, rango: min...max,
                             decimales: decimales) { almacen.poner($0, parametro: clave) }
        })
    }

    private func fila<C: View>(_ titulo: String, @ViewBuilder _ control: () -> C) -> some View {
        FilaMandoEstudio(titulo: titulo, anchoTitulo: 88, control: control)
    }
}

/// El audio del que se parte: elegirlo o grabarlo. En los mandos o, si no hay nada que escribir, en el centro.
struct EntradaArchivoVoz: View {
    @Bindable var almacen: AlmacenEstudioVoz
    let titulo: String
    let permiteGrabacion: Bool
    var referencia = false
    @State private var importando = false
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }

    var body: some View {
        let archivo = referencia ? almacen.archivoReferencia : almacen.archivo
        let error = referencia ? almacen.errorArchivoReferencia : almacen.errorArchivo
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(titulo)
            FlujoBrida(espacio: Estilo.espacioControl) {
                Button(TextosZona02d.t("voz.elegir-archivo")) {
                    importando = true
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02d.t("voz.elegir", "\(titulo.lowercased())"))
                if permiteGrabacion {
                    Button(almacen.grabando ? TextosZona02d.t("voz.detener-grabacion") : TextosZona02d.t("voz.grabar")) {
                        Task {
                            if almacen.grabando { await almacen.detenerGrabacion() }
                            else { await almacen.grabar() }
                        }
                    }
                    .buttonStyle(.bridaSecundario)
                    .disabled(almacen.pidiendoMicrofono)
                    .accessibilityLabel(almacen.grabando ? TextosZona02d.t("voz.detener-grabacion") : TextosZona02d.t("voz.grabar-con-el-microfono"))
                    .tooltipBrida(TextosZona02d.t("voz.brida-pide-permiso-al-sistema-solo"))
                }
            }
            if almacen.grabando {
                HStack(spacing: Estilo.espacioControl) {
                    VoicePixel(estado: .escuchando, nivel: nil, nivelEnVivo: { [almacen] in almacen.nivelGrabacion() })
                    Circle().fill(Estilo.estadoError).frame(width: 8, height: 8)
                    Text(TextosZona02d.t("voz.grabando-s", "\(FormatoNumeros.decimal(almacen.duracionGrabacion, fraccion: 0...1))"))
                        .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                }
                .accessibilityLabel(TextosZona02d.t("voz.grabando"))
            }
            if let aviso = almacen.avisoMic, almacen.permisoMicDenegado {
                Text(aviso)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(TextosZona02d.t("voz.microfono-denegado"))
            } else if let aviso = almacen.avisoMic {
                Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
            }
            if let archivo {
                HStack(alignment: .top, spacing: Estilo.espacioControl) {
                    IconoPixel(.generarVoz).foregroundStyle(Estilo.acento)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: NombresEstudio.archivoPropio(archivo.nombre)).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                        Text(TextosZona02d.t("comun.formato-dos-partes", "\(archivo.formato.rawValue.uppercased())", "\(FormatoNumeros.bytes(Int(archivo.bytes)))"))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    }
                    Spacer(minLength: 0)
                    Button(TextosZona02d.t("comun.quitar")) {
                        if referencia {
                            almacen.archivoReferencia = nil
                        } else {
                            almacen.archivo = nil
                            almacen.transcripcionMostrada = nil
                        }
                    }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02d.t("voz.quitar", "\(titulo.lowercased())"))
                }
                .padding(Estilo.espacioControl)
                .background(Estilo.relleno, in: Estilo.forma(.panel))
                .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
            }
            if let error {
                Text(ErrorLegible.legible(error)).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(TextosZona02d.t("voz.wav-flac-mp3-hasta-copia-temporal", "\(FormatoNumeros.bytes(Int(almacen.limiteAudio)))"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                    .tooltipBrida(TextosZona02d.t("voz.se-copia-se-comprueba-la-firma", "\(almacenamiento.en)"))
            }
        }
        .fileImporter(isPresented: $importando, allowedContentTypes: ["wav", "flac", "mp3"].compactMap { UTType(filenameExtension: $0) }) { resultado in
            switch resultado {
            case .success(let url): almacen.usar(archivo: url, referencia: referencia)
            case .failure:
                let causa = TextosZona02d.t("voz.no-se-pudo-abrir-el-archivo")
                if referencia { almacen.errorArchivoReferencia = causa } else { almacen.errorArchivo = causa }
            }
        }
    }
}

/// Confirmación en línea (sin hoja ni diálogo del sistema): nada se copia a
/// la biblioteca hasta que la persona lo aprueba.
struct ConfirmacionArchivoVoz: View {
    let nombre: String
    let referencia: Bool
    let usar: () -> Void
    let cancelar: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(referencia ? TextosZona02d.t("voz.confirmar-referencia") : TextosZona02d.t("voz.confirmar-audio"))
                .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: NombresEstudio.archivoPropio(nombre)).font(Estilo.mono(12)).foregroundStyle(Estilo.textoCuerpo)
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02d.t("voz.usar-este-archivo"), action: usar).buttonStyle(.bridaPrimario)
                    .accessibilityLabel(referencia ? TextosZona02d.t("voz.usar-este-archivo-como-voz-de")
                                                   : TextosZona02d.t("voz.usar-este-archivo-de-audio"))
                Button(TextosZona02d.t("comun.cancelar"), action: cancelar).buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02d.t("comun.cancelar"))
                Spacer(minLength: 0)
            }
        }
        .padding(Estilo.espacioControl)
        .background(Estilo.relleno, in: Estilo.forma(.control))
        .overlay { Estilo.forma(.control).strokeBorder(Estilo.acento, lineWidth: 1) }
        .accessibilityElement(children: .contain)
    }
}

/// Falta el motor o el modelo que convierte una voz en otra.
struct AvisoConversionSinPreparar: View {
    let texto: String

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.informacion).foregroundStyle(Estilo.acento)
                Text(TextosZona02d.t("voz.conversion-sin-preparar")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            Text(texto)
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Estilo.espacioTarjeta)
        .background(Estilo.relleno, in: Estilo.forma(.panel))
        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Barra fija de acción

struct BarraAccionVoz: View {
    @Bindable var almacen: AlmacenEstudioVoz

    /// Transcribir, convertir y hablar en vivo parten de un audio: no hay nada que escribir.
    private var pideTexto: Bool { ["tts", "clonacion"].contains(almacen.modo) }

    static func pregunta(_ modo: String) -> String {
        TextosZona02c.t(modo == "stt" ? "estudio.pregunta.transcribir" : modo == "conversion" ? "estudio.pregunta.conversion" : "estudio.pregunta.voz")
    }

    var body: some View {
        FranjaCrearEstudio(
            pregunta: Self.pregunta(almacen.modo),
            prompt: pideTexto ? $almacen.prompt : nil,
            entrada: AnyView(EntradaArchivoVoz(almacen: almacen, titulo: TextosZona02d.t(almacen.modo == "conversion" ? "voz.audio-de-origen" : "voz.bloque.audio-a-transcribir"),
                                               permiteGrabacion: true)),
            indicacion: TextosZona02d.t(almacen.modo == "clonacion" ? "voz.lo-que-debe-decir-la-voz-2" : "voz.lo-que-debe-decir-la-voz"),
            maximo: PlanVoz.maxTexto,
            etiquetaAccesible: TextosZona02d.t("voz.acciones-de-voz")
        ) {
            Button {
                if almacen.semillaFija { almacen.parametros.valores["seed"] = .numero(Double(almacen.semilla)) }
                else { almacen.parametros.valores.removeValue(forKey: "seed") }
                Task { await almacen.generar() }
            } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.lanzarGeneracion)
                    Text(TextosZona02c.t("estudio.generar"))
                    Spacer(minLength: 0)
                    AtajoBotonBrida(TextosZona02d.t("comun.atajo-retorno"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bridaPrimario)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(almacen.motivoBloqueo != nil)
            .accessibilityLabel(TextosZona02d.t("voz.generar-voz"))
            .accessibilityIdentifier("b4.estudio.generar.voz")
            .accessibilityHint(almacen.motivoBloqueo ?? TextosZona02d.t("voz.encola-la-generacion-con-comando-retorno"))
        } detalle: {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                if let motivo = almacen.motivoBloqueo, !almacen.enviando {
                    // La barra muestra la causa real; el motivo completo viaja en la ayuda.
                    nota(almacen.textoBarraBloqueo ?? motivo).tooltipBrida(motivo)
                }
                EstimacionesEstudio([.tiempo(almacen.tiempoPrevisto), .hecho(almacen.plantilla.map(almacen.tituloPlantilla) ?? "")])
            }
        }
    }

    private func nota(_ texto: String, color: Color = Estilo.textoSecundario) -> some View {
        Text(texto).font(Estilo.ayuda).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }
}

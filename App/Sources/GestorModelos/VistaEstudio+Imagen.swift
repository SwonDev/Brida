//
//  VistaEstudio+Imagen.swift — Imagen: formulario, resultado y galería
//
//  El lienzo manda: va grande y con los mandos al lado (modelo, estilos, parámetros y LoRA). El
//  prompt y Generar están en la franja fija. Solo se muestran los controles que declara la
//  plantilla del modelo elegido.
//

import GestorModelosCore
import SwiftUI

struct EstudioImagen: View {
    @Bindable var almacen: AlmacenEstudio

    var body: some View {
        PorPiezas(espacio: Estilo.espacioSeccion) {
            switch almacen.carga {
            case .sinLeer, .cargando:
                EstadoCargando(seccion: TextosZona02c.t("estudio.cargando-modelos-imagen"), forma: TextosZona02c.formaCarga("estudio.cargando-modelos-imagen"))
            case .error(let causa):
                EstadoSinDatos(titulo: TextosZona02c.t("estudio.error-inventario-generacion"), causa: causa,
                               esError: true) { Task { await almacen.cargar(forzar: true) } }
            case .listo:
                if almacen.sinModeloNiMotorDeImagen, almacen.modoImagen != .upscale {
                    FaltaCapacidadEstudio(frase: TextosZona02c.t("estudio.falta.imagen"), capacidades: [.imagen],
                                          pregunta: TextosZona02c.t("estudio.pregunta.imagen"), ejemplos: EjemplosEstudio.imagen) { almacen.prompt = $0 }
                } else if almacen.modelos.isEmpty, almacen.plantillasPorInstalar.isEmpty {
                    EstadoSinDatos(titulo: TextosZona02c.t("estudio.sin-modelo-compatible-titulo"),
                                   causa: TextosZona02c.t("estudio.sin-modelo-compatible-causa"),
                                   esError: false) { Task { await almacen.cargar(forzar: true) } }
                } else {
                    LienzoConMandos {
                        ResultadoImagen(almacen: almacen).destinoDesplazamiento("resultado")
                    } mandos: {
                        FormularioImagen(almacen: almacen)
                    }
                }
            }
            GaleriaGeneracionesVista(almacen: almacen).destinoDesplazamiento("galeria")
        }
        .task {
            // Solo en capturas: permite que «Generar» use la vía directa para
            // mostrar el error de envío (errorEnvio), en vez de la cola.
            if ArgumentosCaptura.esCaptura, ArgumentosCaptura.valor("sin-cola") != nil {
                almacen.colaEstudioCargada = false
            }
            await almacen.refrescarCabeAhora()
        }
    }
}

// MARK: - Formulario

struct FormularioImagen: View {
    @Bindable var almacen: AlmacenEstudio
    @Environment(\.entradaEnElCentro) private var entradaEnElCentro

    var body: some View {
        PanelBrida {
            PorPiezas(espacio: Estilo.espacioTarjeta) {
                if let aviso = almacen.avisoReceta(en: .imagen) { AvisoRecetaEstudio(almacen: almacen, texto: aviso) }
                bloqueModelo
                if let plantilla = almacen.plantilla {
                    if plantilla.entradasRequeridas.contains("imagen"), !entradaEnElCentro || BarraAccionEstudio.pideTexto(almacen) {
                        EntradaImagenVista(almacen: almacen)
                    }
                    if plantilla.requierePrompt == false {
                        Text(TextosZona02c.t("estudio.ampliacion-titulo"))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                            .tooltipBrida(TextosZona02c.t("estudio.ampliacion-tooltip"))
                    }
                    bloqueTamano
                    BloqueEstilosEstudio(
                        modalidad: .imagen,
                        estilos: almacen.estilos,
                        alElegirEstilo: { almacen.aplicarEstilo($0, para: .imagen) },
                        alAbrirGestion: { almacen.mostrandoGestionEstilos = true },
                        alAbrirHistorial: { almacen.mostrandoHistorialEstudio = true }
                    )
                    if plantilla.admiteNegativo { bloqueNegativo }
                } else if let modelo = almacen.modelo, modelo.motor != "comfyui" {
                    Text(TextosZona02c.t("estudio.sin-plantilla-modo"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if almacen.modelo != nil {
                    ReglaBrida()
                    AvanzadoEstudio(resumen: ResumenAvanzadoEstudio.texto(
                        almacen.loras, semillaFija: almacen.semillaFija && reglas["seed"] != nil)) { avanzado }
                }
                RecientesEstudio(almacen: almacen, modalidad: .imagen)
            }
        }
    }

    /// Con qué motor y con qué ajustes finos: nada de esto hace falta para pedir una imagen.
    @ViewBuilder
    private var avanzado: some View {
        if almacen.plantilla != nil {
            bloqueParametros
            if almacen.plantilla?.requierePrompt != false {
                TraducirAlGenerarEstudio(almacen: almacen, modalidad: .imagen)
            }
            LoRAEstudio(almacen: almacen).destinoDesplazamiento("lora")
        }
        compatibilidadMotor
        if almacen.modelo?.motor == "comfyui" { PiezasDelModelo(almacen: almacen) }
    }

    // MARK: Modelo

    private var bloqueModelo: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02c.t("b29.modelo"))
            MenuModeloImagen(almacen: almacen)
            // Con un modelo por descargar elegido ya hay un botón de descarga debajo.
            if almacen.eligeRecomendado, let recomendado = almacen.recomendado {
                RecomendadoEstudioVista(recomendado: recomendado)
            } else if almacen.modelos.isEmpty, almacen.plantillaPorInstalar == nil, almacen.modoImagen != .upscale {
                BotonInstalarLoQueFalta(capacidades: [.imagen])
            }
            if almacen.plantillaPorInstalar != nil {
                PanelLoteDescarga(almacen: almacen.loteDePlantilla(almacen.modeloId)) {
                    Task { await almacen.usarModeloOficialDescargado() }
                }
            } else if let condicion = almacen.plantilla?.modeloOficial.flatMap(CondicionLote.init) {
                FilaCondicionLote(condicion: condicion)
            }
            if almacen.modelo?.motor == "comfyui" { FaltaDelModelo(almacen: almacen) }
            FaltaLoRAEstudio(almacen: almacen)
        }
    }

    /// Motor que ejecutará el modelo y compatibilidad declarada por el backend.
    /// MFLUX solo se ofrece con familia declarada y peso instalado; sin peso,
    /// se explica y no hay botón. No instala ni desplaza sesiones.
    @ViewBuilder
    private var compatibilidadMotor: some View {
        if let modelo = almacen.modelo {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                DatosEstudio([
                    (TextosZona02c.t("recom.motor"), PlanEstudio.motorVisible(modelo)),
                    (TextosZona02c.t("conversion.cuantizacion"), PlanEstudio.cuantizacionDeclarada(modelo)),
                    (TextosZona02c.t("estudio.familia"), NombreFamiliaEstudio.visible(modelo.base ?? modelo.familia)),
                    (TextosZona02c.t("estudio.peso-archivo"), modelo.bytes.map(FormatoNumeros.bytes)),
                    (TextosZona02c.t("estudio.memoria"), PlanEstudio.memoriaDeclaradaBackend(modelo)),
                    (TextosZona02c.t("estudio.lora.campo-archivo"), modelo.archivo ?? modelo.nombre),
                ])
                if let alternativa = almacen.alternativaMFLUX {
                    Button(TextosZona02c.t("estudio.usar-rapida")) {
                        almacen.elegirModelo(alternativa.id)
                    }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02c.t("estudio.usar-rapida-accesible"))
                    .tooltipBrida(TextosZona02c.t("estudio.usar-rapida-tooltip"))
                } else if let motivo = almacen.motivoSinMFLUX {
                    Text(motivo)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let nota = almacen.notaMotorAlternativo {
                    Text(nota)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(TextosZona02c.t("estudio.motor-compatibilidad-accesible"))
        }
    }

    // MARK: Negativo

    private var bloqueNegativo: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02c.t("estudio.negativo"))
            CampoPromptBrida(indicacion: TextosZona02c.t("estudio.negativo-placeholder"), texto: $almacen.negativo, lineas: 1...4)
            ChipsNegativosEstudio(negativo: $almacen.negativo, admiteNegativo: true) { item in
                almacen.alternarNegativoPreestablecido(item, en: .imagen)
            }
        }
    }

    // MARK: Parámetros

    private var reglas: [String: ReglaParametroGenerar] { almacen.plantilla?.parametros ?? [:] }

    /// La forma de la imagen es lo único que casi siempre se elige.
    @ViewBuilder
    private var bloqueTamano: some View {
        if let plantilla = almacen.plantilla, reglas["ancho"] != nil, reglas["alto"] != nil {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                SelectorAspectoEstudio(
                    actual: almacen.relacionAspectoActual(para: .imagen)
                ) { aspecto in
                    almacen.aplicarRelacionAspecto(aspecto, en: .imagen)
                }
                fila(TextosZona02c.t("estudio.resolucion")) {
                    MenuBrida(TextosZona02c.t("estudio.resolucion"), opciones: opcionesResolucion(plantilla),
                              seleccion: Binding(get: { "\(almacen.parametros.ancho)x\(almacen.parametros.alto)" },
                                                 set: { clave in
                                                     let p = clave.split(separator: "x").compactMap { Int($0) }
                                                     if p.count == 2 { almacen.parametros.ancho = p[0]; almacen.parametros.alto = p[1] }
                                                 }),
                              mostrarEtiqueta: false, ajustaAlAncho: true)
                }
            }
        }
    }

    private var bloqueParametros: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(alignment: .firstTextBaseline) {
                EtiquetaBrida(TextosZona02c.t("estudio.parametros"))
                Spacer(minLength: Estilo.espacioControl)
                perfil
            }
            if almacen.plantilla != nil {
                if let regla = reglas["pasos"] {
                    fila(TextosZona02c.t("estudio.pasos")) {
                        CampoNumeroBrida(titulo: TextosZona02c.t("estudio.pasos"), valor: Double(almacen.parametros.pasos), paso: 1,
                                         rango: (regla.min ?? 1)...(regla.max ?? 100)) {
                            almacen.cambiarPasosImagen($0)
                        }
                    }
                }
                if let regla = reglas["cfg"] {
                    fila("CFG") {
                        CampoNumeroBrida(titulo: "CFG", valor: almacen.parametros.cfg ?? 0, paso: 0.5,
                                         rango: (regla.min ?? 0)...(regla.max ?? 30), decimales: 1) {
                            almacen.cambiarCFGImagen($0)
                        }
                    }
                }
                if let regla = reglas["guia"] {
                    fila(TextosZona02c.t("estudio.guia")) {
                        CampoNumeroBrida(titulo: TextosZona02c.t("estudio.guia"), valor: almacen.parametros.guia ?? 0, paso: 0.5,
                                         rango: (regla.min ?? 0)...(regla.max ?? 10), decimales: 1) {
                            almacen.cambiarGuiaImagen($0)
                        }
                    }
                }
                if let regla = reglas["sampler"], !regla.valores.isEmpty {
                    fila(TextosZona02c.t("estudio.muestreador"), tooltip: TextosZona02c.t("estudio.muestreador-tooltip")) {
                        MenuBrida(TextosZona02c.t("estudio.muestreador"), opciones: regla.valores.map { ($0, $0) },
                                  seleccion: Binding(get: { almacen.parametros.sampler ?? "" },
                                                     set: { almacen.parametros.sampler = $0 }),
                                  mostrarEtiqueta: false, ajustaAlAncho: true)
                    }
                }
                if let regla = reglas["scheduler"], !regla.valores.isEmpty {
                    fila(TextosZona02c.t("estudio.planificador"), tooltip: TextosZona02c.t("estudio.planificador-tooltip")) {
                        MenuBrida(TextosZona02c.t("estudio.planificador"), opciones: regla.valores.map { ($0, $0) },
                                  seleccion: Binding(get: { almacen.parametros.scheduler ?? "" },
                                                     set: { almacen.parametros.scheduler = $0 }),
                                  mostrarEtiqueta: false, ajustaAlAncho: true)
                    }
                }
                if let regla = reglas["denoise"] {
                    fila(TextosZona02c.t("estudio.denoise"), tooltip: TextosZona02c.t("estudio.denoise-tooltip")) {
                        CampoNumeroBrida(titulo: TextosZona02c.t("estudio.denoise"), valor: almacen.parametros.denoise, paso: 0.05,
                                         rango: (regla.min ?? 0)...(regla.max ?? 1), decimales: 2) {
                            almacen.parametros.denoise = $0
                        }
                    }
                }
                if let regla = reglas["factor"] {
                    fila(TextosZona02c.t("estudio.factor"), tooltip: TextosZona02c.t("estudio.factor-tooltip")) {
                        CampoNumeroBrida(titulo: TextosZona02c.t("estudio.factor"), valor: almacen.parametros.factor, paso: 0.25,
                                         rango: (regla.min ?? 1)...(regla.max ?? 4), decimales: 2) {
                            almacen.parametros.factor = $0
                        }
                    }
                }
                if let regla = reglas["metodo"], !regla.valores.isEmpty {
                    fila(TextosZona02c.t("estudio.metodo")) {
                        MenuBrida(TextosZona02c.t("estudio.metodo"), opciones: regla.valores.map { ($0, $0) },
                                  seleccion: Binding(get: { almacen.parametros.metodo },
                                                     set: { almacen.parametros.metodo = $0 }),
                                  mostrarEtiqueta: false, ajustaAlAncho: true)
                    }
                }
                if let regla = reglas["escala_final"] {
                    fila(TextosZona02c.t("estudio.escala-final"), tooltip: TextosZona02c.t("estudio.escala-final-tooltip")) {
                        CampoNumeroBrida(titulo: TextosZona02c.t("estudio.escala-final"), valor: almacen.parametros.escalaFinal, paso: 0.05,
                                         rango: (regla.min ?? 0.25)...(regla.max ?? 1), decimales: 2) {
                            almacen.parametros.escalaFinal = $0
                        }
                    }
                }
                if reglas["redactar"] != nil {
                    InterruptorBrida(TextosZona02c.t("estudio.redactar"), activo: $almacen.parametros.redactar)
                        .tooltipBrida(TextosZona02c.t("estudio.redactar-ayuda"))
                }
                if reglas["seed"] != nil { filaSemilla }
            }
        }
    }

    /// De los valores del motor a los que recomienda Brida, y al revés.
    @ViewBuilder
    private var perfil: some View {
        if almacen.usandoPerfilBrida {
            Button(TextosZona02c.t("recom.motor")) { almacen.restablecerPlantilla() }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02c.t("estudio.usar-motor-accesible"))
                .tooltipBrida(TextosZona02c.t("estudio.usar-motor-tooltip"))
        } else if almacen.perfil != nil {
            Button(TextosZona02c.t("estudio.recomendados")) { almacen.aplicarPerfilBrida() }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02c.t("estudio.recomendados-accesible"))
                .tooltipBrida(TextosZona02c.t("estudio.recomendados-tooltip"))
        }
    }

    private func opcionesResolucion(_ plantilla: PlantillaRecursoGenerar) -> [(valor: String, titulo: String)] {
        var opciones = PlanEstudio.resoluciones(plantilla).map { ("\($0.ancho)x\($0.alto)", "\($0.ancho) × \($0.alto)") }
        let actual = "\(almacen.parametros.ancho)x\(almacen.parametros.alto)"
        if !opciones.contains(where: { $0.0 == actual }) {
            opciones.insert((actual, "\(almacen.parametros.ancho) × \(almacen.parametros.alto)"), at: 0)
        }
        return opciones.map { (valor: $0.0, titulo: $0.1) }
    }

    private var filaSemilla: some View {
        fila(TextosZona02c.t("estudio.semilla"), tooltip: TextosZona02c.t("estudio.semilla-tooltip")) {
            ControlSemillaEstudio(
                semilla: $almacen.semilla,
                bloqueada: $almacen.semillaFija,
                alAleatorizar: { almacen.aleatorizarSemilla(en: .imagen) },
                alAlternarBloqueo: { almacen.bloquearSemilla(!almacen.semillaFija, en: .imagen) }
            )
        }
        .destinoDesplazamiento("semilla")
    }

    private func fila<C: View>(_ titulo: String, tooltip: String? = nil,
                               @ViewBuilder _ control: () -> C) -> some View {
        FilaMandoEstudio(titulo: titulo, ayuda: tooltip, anchoTitulo: 88, control: control)
    }
}

/// El modelo que Brida instalaría en este Mac: lo que ocupa, su licencia y el botón que abre su instalación.
struct RecomendadoEstudioVista: View {
    let recomendado: RecomendadoEstudio
    @Environment(AlmacenApp.self) private var app: AlmacenApp?

    var body: some View {
        let instalando = app?.puestaEnMarcha.instala([.imagen]) ?? false
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(TextosZona02c.t("lote.falta", FormatoNumeros.bytes(Int(recomendado.bytes))))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Estilo.espacioControl)
                Button(instalando ? BotonInstalarLoQueFalta.titulo(instalando: true) : TextosZona02c.t("lote.descargar")) {
                    app?.pedirInstalacion([.imagen], ligeras: recomendado.ligera ? [.imagen] : [])
                }
                .buttonStyle(.bridaPrimario)
                .accessibilityIdentifier("estudio-descargar-recomendado")
            }
            Text(TextosZona02c.t("estudio.recomendado", recomendado.licencia))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            if let condicion = recomendado.condicion {
                Text(condicion).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Los modelos instalados y los que se ofrecen sin tenerlos: el mismo menú en los mandos y en el cuadro del centro.
struct MenuModeloImagen: View {
    @Bindable var almacen: AlmacenEstudio

    var body: some View {
        MenuBrida(TextosZona02c.t("b29.modelo"),
                  opciones: (almacen.plantillaSinModelo != nil ? [("", TextosZona02c.t("estudio.sin-modelo-escala"))] : [])
                    + almacen.opciones(almacen.modelos)
                    + (almacen.ofreceRecomendado ? [(RecomendadoEstudio.id, TextosZona02c.t(
                        "estudio.oficial.sin-descargar", almacen.recomendado?.nombre ?? ""))] : [])
                    + almacen.plantillasPorInstalar.map {
                        (LoteBrida.plantilla($0), TextosZona02c.t("estudio.oficial.sin-descargar", $0.modeloOficial?.nombre ?? $0.id))
                    },
                  seleccion: Binding(get: { almacen.modeloId },
                                     set: { almacen.elegirModelo($0) }),
                  mostrarEtiqueta: false, ajustaAlAncho: true)
    }
}

// MARK: - Barra fija de acción

/// Pie opaco del área de parámetros. Hermana del scroll (no va dentro): la
/// acción principal y su orientación de coste están siempre a la vista, incluso
/// en una ventana de 900 × 600, sin tener que desplazarse hasta el final del
/// formulario. La etiqueta «Generar ⌘↩» hace visible el atajo, no solo el
/// modificador oculto del botón.
struct BarraAccionEstudio: View {
    @Bindable var almacen: AlmacenEstudio

    private var estimaciones: [EstimacionEstudio] {
        // Sin modelo y plantilla no hay plan que estimar: la barra no inventa cifras.
        guard almacen.modelo != nil, almacen.plantilla != nil else { return [] }
        return [
            .tiempo(almacen.tiempoPrevisto),
            .memoria(almacen.memoriaEstimadaImagen),
            .cabe(cabeAhora, motivo: almacen.motivoCabeImagen),
        ]
    }

    /// Mientras se comprueban las piezas del modelo no hay veredicto.
    private var cabeAhora: Bool? {
        if almacen.modelo?.motor == "comfyui",
           almacen.resolviendoComponentes || almacen.errorComponentes != nil
            || almacen.respuestaComponentes?.estado != .completo { return nil }
        return almacen.cabeAhoraImagen
    }

    static func pideTexto(_ almacen: AlmacenEstudio) -> Bool { almacen.plantilla?.requierePrompt != false && almacen.modoImagen != .upscale }

    static func pregunta(_ almacen: AlmacenEstudio) -> String {
        TextosZona02c.t(pideTexto(almacen) ? "estudio.pregunta.imagen" : "estudio.pregunta.imagen-entrada")
    }

    var body: some View {
        FranjaCrearEstudio(
            pregunta: Self.pregunta(almacen),
            prompt: Self.pideTexto(almacen) ? $almacen.prompt : nil,
            entrada: AnyView(EntradaImagenVista(almacen: almacen)),
            indicacion: TextosZona02c.t("estudio.describe-imagen"),
            maximo: PlanEstudio.maxPrompt,
            herramientas: { AnyView(HerramientasPromptEstudio(almacen: almacen, modalidad: .imagen, compactas: $0)) },
            avisos: AvisosPromptEstudio.siHay(almacen, .imagen),
            actividad: almacen.trabajoEnCurso, senales: almacen.senalesHazBorde,
            modelo: AnyView(MenuModeloImagen(almacen: almacen)),
            condicion: almacen.plantilla?.modeloOficial.flatMap(CondicionLote.init).map { AnyView(FilaCondicionLote(condicion: $0)) },
            etiquetaAccesible: TextosZona02c.t("estudio.acciones-accesible")
        ) {
            Button {
                Task { await almacen.generar() }
            } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.lanzarGeneracion)
                    Text(TextosZona02c.t("estudio.generar"))
                    Spacer(minLength: 0)
                    AtajoBotonBrida(TextosZona02c.t("estudio.atajo-generar"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bridaPrimario)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(almacen.motivoBloqueo != nil && !almacen.accionAutomaticaComponentes)
            .accessibilityLabel(TextosZona02c.t("estudio.generar"))
            .accessibilityIdentifier("b4.estudio.generar")
            .accessibilityHint(almacen.motivoBloqueo ?? TextosZona02c.t("estudio.encola-hint"))
            .tooltipBrida(almacen.motivoBloqueo ?? TextosZona02c.t("estudio.encola-tooltip"))
        } detalle: {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                // Durante la descarga automática `enviando` ya está activo; el
                // avance de `plan ejecutar` no debe quedar oculto.
                if let motivo = almacen.motivoVisibleAlGenerar { nota(motivo) }
                if let aplazado = almacen.trabajo?.aplazado { nota(TextosZona02c.t("estudio.aplazada", aplazado)) }
                ajusteDeMemoria
            }
        }
    }

    private func nota(_ texto: String, color: Color = Estilo.textoSecundario) -> some View {
        Text(texto).font(Estilo.ayuda).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var ajusteDeMemoria: some View {
        EstimacionesEstudio(estimaciones)
        if almacen.cabeAhoraImagen == false {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                nota(almacen.motivoCabeImagen ?? TextosZona02c.t("estudio.sin-memoria"), color: Estilo.estadoError)
                Button(TextosZona02c.t("estudio.ajustar-que-quepa")) { almacen.ajustarParaQueQuepa() }
                    .buttonStyle(.bridaSecundario)
                    .tooltipBrida(TextosZona02c.t("estudio.ajustar-tooltip"))
            }
        }
        if let aviso = almacen.avisoAjusteMemoria { nota(aviso) }
    }
}

enum NombreFamiliaEstudio {
    static func visible(_ familia: String?) -> String? {
        guard let familia = familia?.trimmingCharacters(in: .whitespacesAndNewlines), !familia.isEmpty else {
            return nil
        }
        return switch familia.lowercased().filter({ $0.isLetter || $0.isNumber }) {
        case "sd15", "sd15txt2img", "sd15img2img": "Stable Diffusion 1.5"
        case "sdxl", "sdxlbase", "sdxltext2img", "stablediffusionxl": "Stable Diffusion XL"
        case "flux", "flux1", "flux2": "FLUX"
        case "wan", "wan22": "Wan"
        case "qwenimage", "qwenimage21": "Qwen Image"
        case "ideogram46": "Ideogram 4.6"
        default: NombreModelo.presentable(familia)
        }
    }
}

//
//  VistaEstudio3D.swift — pestaña 3D del Estudio: malla con TRELLIS.2 o splat con IDOL
//
//  Misma composición que el resto del Estudio: resultado, mandos a su lado, franja
//  fija de Generar y galería. Sin prompt: los dos parten de una imagen y el
//  backend no admite texto.
//

import AppKit
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

struct Estudio3D: View {
    @Bindable var almacen: AlmacenEstudio3D
    var textos: AlmacenTextoEstudio = .compartido

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
            switch almacen.carga {
            case .sinLeer, .cargando:
                EstadoCargando(seccion: TextosZona02c.t("3d.cargando-inventario"), forma: TextosZona02c.formaCarga("3d.cargando-inventario"))
            case .error(let causa):
                EstadoSinDatos(titulo: TextosZona02c.t("3d.inventario-error"), causa: causa,
                               esError: true) { Task { await almacen.cargar(forzar: true) } }
            case .listo:
                if almacen.modo == .piezas {
                    EstudioPiezas(almacen: almacen, textos: textos)
                } else if almacen.plantilla == nil {
                    FaltaCapacidadEstudio(frase: TextosZona02c.t("estudio.falta.3d"), capacidades: [.tresD],
                                          pregunta: TextosZona02c.t("estudio.pregunta.3d"))
                } else {
                    LienzoConMandos { Resultado3D(almacen: almacen) } mandos: { Formulario3D(almacen: almacen) }
                }
            }
            Galeria3DVista(almacen: almacen).destinoDesplazamiento("galeria")
        }
        .task {
#if !BRIDA_SIN_CAPTURAS
            if let escenario = ArgumentosCaptura.valor("estudio"), escenario.hasPrefix("3d") {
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
        .presencia(en: almacen.presencia, alIrse: { almacen.detenerObservador() })
    }
}

struct Formulario3D: View {
    @Bindable var almacen: AlmacenEstudio3D
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?
    @Environment(\.entradaEnElCentro) private var entradaEnElCentro

    var body: some View {
        PanelBrida {
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                if let pendiente = almacen.archivoPorConfirmar {
                    ConfirmacionImagen3D(nombre: pendiente.lastPathComponent) {
                        almacen.confirmarArchivo()
                    } cancelar: { almacen.cancelarArchivo() }
                }
                PilaBloquesReglaBrida(bloques: bloques)
            }
        }
    }

    /// Bloques en orden. Los que no aplican no entran en la lista: así la regla entre sus vecinos se conserva.
    private var bloques: [PilaBloquesReglaBrida.Bloque] {
        var lista: [PilaBloquesReglaBrida.Bloque] = [
            .init(id: "modelo", visible: almacen.plantilla != nil, contenido: AnyView(bloqueModelo)),
            .init(id: "entrada", visible: !entradaEnElCentro, contenido: AnyView(EntradaImagen3D(almacen: almacen))),
            .init(id: "estilos", visible: true, contenido: AnyView(BloqueEstilosEstudio(
                modalidad: .tresD,
                estilos: almacen.estilos,
                alElegirEstilo: { almacen.aplicarEstilo($0, estilos: almacen.estilos) },
                alAbrirGestion: { AlmacenEstudio.compartido.mostrandoGestionEstilos = true },
                alAbrirHistorial: { AlmacenEstudio.compartido.mostrandoHistorialEstudio = true }
            ))),
        ]
        // Los preajustes son los de IDOL (pasos y gaussianos); TRELLIS.2 arranca con sus propios valores.
        if almacen.plantilla?.parametros["gaussianos"] != nil {
            lista.insert(.init(id: "preajustes", visible: true, contenido: AnyView(bloquePreajustes)), at: 2)
        }
        lista.append(.init(id: "avanzado", visible: almacen.plantilla != nil, contenido: AnyView(AvanzadoEstudio(
                resumen: ResumenAvanzadoEstudio.texto(
                    semillaFija: almacen.semillaFija && almacen.plantilla?.parametros["seed"] != nil)) {
            bloqueParametros
            bloqueFicha
        })))
        return lista
    }

    private var bloqueModelo: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02c.t("3d.modelo"))
            if almacen.plantillas.count > 1 {
                MenuBrida(TextosZona02c.t("3d.modelo"), opciones: almacen.plantillas.map { ($0.id, titulo($0)) },
                          seleccion: Binding(get: { almacen.plantilla?.id ?? "" }, set: { almacen.elegir(plantilla: $0) }),
                          mostrarEtiqueta: false, ajustaAlAncho: true)
            } else if let plantilla = almacen.plantilla {
                Text(verbatim: titulo(plantilla)).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
            }
            Text(TextosZona02c.t(almacen.plantilla?.modo == "img2mesh" ? "3d.modelo.malla-ayuda" : "3d.modelo.splat-ayuda"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            if almacen.motorInstalado, let pesos = almacen.pesos {
                PanelLoteDescarga(almacen: pesos) { Task { await almacen.cargar(forzar: true) } }
            } else {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    Text(TextosZona02c.t("3d.motor-ausente", modelo))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                    if almacen.algunMotorInstalado, let motores = Seccion.todasPorId["motores"] {
                        Button(TextosZona02c.t("3d.instalar", modelo)) { secciones?.seleccionar(motores) }
                            .buttonStyle(.bridaSecundario)
                            .accessibilityLabel(TextosZona02c.t("3d.abrir-motores", modelo))
                    } else {
                        BotonInstalarLoQueFalta(capacidades: [.tresD])
                    }
                }
            }
        }
    }

    private var modelo: String { almacen.plantilla.map(Plan3D.modeloVisible) ?? "" }

    private func titulo(_ plantilla: Plantilla3D) -> String { Self.titulo(plantilla, entre: almacen.plantillas) }

    /// El modelo por su nombre; qué da lo cuenta la línea de debajo. Dos recetas del mismo se distinguen por el motor.
    static func titulo(_ plantilla: Plantilla3D, entre todas: [Plantilla3D]) -> String {
        let nombre = Plan3D.modeloVisible(plantilla)
        let motor = PresentacionEvento.motorPresentado(plantilla.motor) ?? plantilla.motor
        guard motor != nombre, todas.contains(where: { $0.id != plantilla.id && Plan3D.modeloVisible($0) == nombre }) else { return nombre }
        return TextosZona02c.t("3d.modelo.con-motor", nombre, motor)
    }

    private var bloqueFicha: some View {
        let ficha = almacen.ficha
        // La ficha escribe lo que no sabe con este mismo texto; aquí no ocupa una fila.
        let sinDato = TextosZona02e.t("core.formato.sin-dato")
        func dato(_ valor: String) -> String? { valor == sinDato ? nil : valor }
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02c.t("3d.ficha", modelo))
            DatosEstudio([
                (TextosZona02c.t("3d.pesos"), dato(ficha.pesos)),
                (TextosZona02c.t("comun.formato"), dato(ficha.formato)),
                (TextosZona02c.t("comun.motor"), dato(ficha.motor)),
                (TextosZona02c.t("comun.licencia"), dato(ficha.licencia)),
                (TextosZona02c.t("3d.instalacion"), ficha.instalacion),
            ])
            if !ficha.puedePlanificarInstalacion {
                Text(TextosZona02c.t("3d.instalacion-aviso"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02c.t("3d.ficha", modelo))
    }

    private var bloquePreajustes: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02c.t("3d.preajuste"))
            SelectorBrida(
                opciones: Plan3D.preajustes.map { ($0.id, $0.titulo) },
                seleccion: Binding(
                    get: { almacen.preajuste },
                    set: { almacen.usar(preajuste: $0) }
                ),
                etiquetaAccesible: TextosZona02c.t("3d.preajuste-accesible")
            )
            if let elegido = Plan3D.preajustes.first(where: { $0.id == almacen.preajuste }) {
                Text(elegido.detalle).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var bloqueParametros: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            EtiquetaBrida(TextosZona02c.t("3d.parametros"))
            if let plantilla = almacen.plantilla {
                if let regla = plantilla.parametros["modo_entrada"], !regla.valores.isEmpty {
                    fila(TextosZona02c.t("3d.modo-entrada"), tooltip: TextosZona02c.t("3d.modo-entrada-tooltip")) {
                        MenuBrida(TextosZona02c.t("3d.modo-entrada"), opciones: regla.valores.map { ($0, etiquetaModoEntrada($0)) },
                                  seleccion: Binding(get: { almacen.parametros.texto("modo_entrada") ?? "synthetic" },
                                                     set: { almacen.poner($0, parametro: "modo_entrada") }),
                                  mostrarEtiqueta: false, ajustaAlAncho: true)
                    }
                }
                // la resolución del pipeline de TRELLIS.2-4B (512 rápido; 1024 con más detalle).
                if let regla = plantilla.parametros["pipeline"], !regla.valores.isEmpty {
                    fila(TextosZona02c.t("3d.resolucion"), tooltip: TextosZona02c.t("3d.resolucion-tooltip")) {
                        MenuBrida(TextosZona02c.t("3d.resolucion"), opciones: regla.valores.map { ($0, $0) },
                                  seleccion: Binding(get: { almacen.parametros.texto("pipeline") ?? regla.defecto?.texto ?? regla.valores.first ?? "" },
                                                     set: { almacen.poner($0, parametro: "pipeline") }),
                                  mostrarEtiqueta: false, ajustaAlAncho: true)
                    }
                }
                parametroEntero("pasos", titulo: TextosZona02c.t("3d.pasos"), plantilla: plantilla)
                parametroEntero("gaussianos", titulo: TextosZona02c.t("3d.gaussianos"), plantilla: plantilla)
                parametroReal("cfg", titulo: "CFG", plantilla: plantilla)
                if plantilla.parametros["seed"] != nil {
                    fila(TextosZona02c.t("3d.semilla")) {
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
                // La estimación es la fórmula de IDOL (gaussianos); TRELLIS.2-4B sin ella: sus cifras
                // publicadas son muestras del autor, no medidas de este Mac (INV-LORA-3D-01).
                if almacen.motorInstalado, plantilla.parametros["gaussianos"] != nil {
                    fila(TextosZona02c.t("3d.estimacion")) {
                        Text("\(Plan3D.estimacionMemoria(gaussianos: almacen.gaussianos)) · \(TextosZona02c.t("3d.estimado"))")
                            .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                            .tooltipBrida(Plan3D.ayudaEstimacion)
                    }
                }
            }
        }
    }

    private func parametroEntero(_ clave: String, titulo: String, plantilla: Plantilla3D) -> some View {
        guard let regla = plantilla.parametros[clave], let min = regla.min, let max = regla.max else {
            return AnyView(EmptyView())
        }
        let valor = Double(Int(almacen.parametros.numero(clave) ?? min))
        return AnyView(fila(titulo) {
            CampoNumeroBrida(titulo: titulo, valor: valor, paso: 1, rango: min...max) {
                almacen.poner($0, parametro: clave)
            }
        })
    }

    private func parametroReal(_ clave: String, titulo: String, plantilla: Plantilla3D) -> some View {
        guard let regla = plantilla.parametros[clave], let min = regla.min, let max = regla.max else {
            return AnyView(EmptyView())
        }
        return AnyView(fila(titulo) {
            CampoNumeroBrida(titulo: titulo, valor: almacen.parametros.numero(clave) ?? min, paso: 0.5,
                             rango: min...max, decimales: 1) { almacen.poner($0, parametro: clave) }
        })
    }

    private func fila<C: View>(_ titulo: String, tooltip: String? = nil,
                                @ViewBuilder _ control: () -> C) -> some View {
        FilaMandoEstudio(titulo: titulo, ayuda: tooltip, anchoTitulo: 96, control: control)
    }
}

/// Selector de imagen desde la Galería general: solo entradas dentro de la raíz de generaciones;
/// la copia a la biblioteca se confirma después. La imagen de la que sale el objeto. En los
/// mandos o, antes del primer resultado, en el centro.
struct EntradaImagen3D: View {
    @Bindable var almacen: AlmacenEstudio3D
    @State private var importando = false
    @State private var mostrandoGaleria = false
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }
    private var modelo: String { almacen.plantilla.map(Plan3D.modeloVisible) ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02c.t("3d.imagen-entrada"))
            FlujoBrida(espacio: Estilo.espacioControl) {
                Button(TextosZona02c.t("3d.elegir-imagen")) { importando = true }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02c.t("3d.elegir-imagen-accesible"))
                Button {
                    almacen.leerGaleriaImagenes()
                    mostrandoGaleria = true
                } label: {
                    HStack(spacing: Estilo.espacioControl) {
                        IconoPixel(.galeriaGeneraciones)
                        Text(TextosZona02c.t("3d.desde-galeria"))
                    }
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02c.t("3d.elegir-galeria-accesible"))
                .tooltipBrida(TextosZona02c.t("3d.usar-generada-antes", almacenamiento.en))
            }
            if let entrada = almacen.entrada {
                HStack(alignment: .top, spacing: Estilo.espacioControl) {
                    ImagenGeneracion(ruta: entrada.ruta, lado: 160, descripcion: TextosZona02c.t("3d.imagen-entrada"))
                        .frame(width: 56, height: 56).clipShape(Estilo.forma(.panel))
                        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(FormatoNumeros.bytes(entrada.bytes)) · \(entrada.desdeGaleria ? TextosZona02c.t("3d.de-la-galeria") : TextosZona02c.t("3d.copiada-en", almacenamiento.a))")
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button(TextosZona02c.t("3d.quitar")) { almacen.entrada = nil }
                        .buttonStyle(.bridaSecundario)
                }
                .padding(Estilo.espacioControl)
                .background(Estilo.relleno, in: Estilo.forma(.panel))
                .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
            }
            if let error = almacen.errorEntrada {
                Text(ErrorLegible.legible(error)).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(TextosZona02c.t("3d.formato-ayuda", FormatoNumeros.bytes(Plan3D.maximoImagen)))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                    .tooltipBrida(TextosZona02c.t("3d.fondo-tooltip", modelo))
            }
        }
        .fileImporter(isPresented: $importando, allowedContentTypes: ["png", "jpeg", "webp"].compactMap { UTType(filenameExtension: $0) }) { resultado in
            if case let .success(url) = resultado { almacen.usar(archivo: url) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            almacen.usar(archivo: url)
            return true
        }
        .hojaBrida(isPresented: $mostrandoGaleria, titulo: TextosZona02c.t("3d.hoja.imagenes-generadas")) {
            GaleriaEntradas3D(almacen: almacen, cerrar: { mostrandoGaleria = false })
        }
    }
}

private struct GaleriaEntradas3D: View {
    @Bindable var almacen: AlmacenEstudio3D
    let cerrar: () -> Void
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?
    @Environment(\.cerrarBrida) private var cerrarBrida

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02c.t("3d.imagenes-en", almacenamiento.en)).font(Estilo.encabezado)
            if almacen.galeriaImagenes.isEmpty {
                Text(TextosZona02c.t("3d.sin-imagenes")).font(Estilo.cuerpo)
                    .foregroundStyle(Estilo.textoSecundario)
            } else {
                Text(TextoGeneraciones.conteo(almacen.galeriaImagenes.count))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                ScrollView(.vertical) {
                    LazyVStack(spacing: Estilo.espacioControl) {
                        ForEach(almacen.galeriaImagenes) { entrada in
                            Button {
                                almacen.pedirImagenDeGaleria(entrada)
                                cerrar()
                                cerrarBrida()
                            } label: {
                                HStack(spacing: Estilo.espacioControl) {
                                    ImagenGeneracion(ruta: entrada.imagen.path, lado: 160,
                                                     descripcion: TextosZona02c.t("3d.miniatura"))
                                        .frame(width: 48, height: 48).clipped()
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: entrada.fechaTexto)
                                            .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                                        Text(entrada.resolucion ?? "")
                                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .margenCaja(Estilo.espacioControl)
                                .cajaBrida()
                            }
                            .buttonStyle(EstiloBotonPlanoBrida())
                            .accessibilityLabel(TextosZona02c.t("3d.imagen-galeria-de", entrada.fechaTexto))
                        }
                    }
                }
                .barrasEnMargenBrida()
                .frame(maxHeight: 320)
            }
            Button(TextosZona02c.t("comun.cancelar")) {
                cerrar()
                cerrarBrida()
            }
            .buttonStyle(.bridaSecundario)
        }
        .padding(Estilo.espacioGrupo)
        .frame(minWidth: 420, idealWidth: 480)
    }
}

struct ConfirmacionImagen3D: View {
    let nombre: String
    let usar: () -> Void
    let cancelar: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02c.t("3d.confirmar-imagen")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
            Text(verbatim: NombresEstudio.archivoPropio(nombre)).font(Estilo.mono(12)).foregroundStyle(Estilo.textoCuerpo)
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02c.t("3d.usar-esta-imagen"), action: usar).buttonStyle(.bridaPrimario)
                Button(TextosZona02c.t("comun.cancelar"), action: cancelar).buttonStyle(.bridaSecundario)
                Spacer(minLength: 0)
            }
        }
        .padding(Estilo.espacioControl)
        .background(Estilo.relleno, in: Estilo.forma(.control))
        .overlay { Estilo.forma(.control).strokeBorder(Estilo.acento, lineWidth: 1) }
    }
}

// MARK: - Barra fija

struct BarraAccion3D: View {
    @Bindable var almacen: AlmacenEstudio3D

    var body: some View {
        FranjaCrearEstudio(pregunta: TextosZona02c.t("estudio.pregunta.3d"), entrada: AnyView(EntradaImagen3D(almacen: almacen)),
                           etiquetaAccesible: TextosZona02c.t("3d.acciones-generacion")) {
            Button {
                Task { await almacen.generar() }
            } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.lanzarGeneracion)
                    Text(TextosZona02c.t("estudio.generar"))
                    Spacer(minLength: 0)
                    AtajoBotonBrida(TextosZona02c.t("3d.atajo-generar"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bridaPrimario)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(almacen.motivoBloqueo != nil)
            .accessibilityLabel(TextosZona02c.t("3d.generar-accesible"))
            .accessibilityIdentifier("b4.estudio.generar.3d")
            .accessibilityHint(almacen.motivoBloqueo ?? TextosZona02c.t("3d.generar-pista"))
        } detalle: {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                if let motivo = almacen.motivoBloqueo, !almacen.enviando { nota(motivo) }
                EstimacionesEstudio([
                    .tiempo(almacen.tiempoPrevisto),
                    .hecho(almacen.plantilla.map(Plan3D.modeloVisible) ?? ""),
                    .hecho(TextosZona02c.t(almacen.plantilla?.modo == "img2mesh" ? "3d.imagen-a-glb" : "3d.imagen-a-ply")),
                ])
                if let aviso = almacen.avisoSeleccionGaleria {
                    HStack(alignment: .top, spacing: Estilo.espacioControl) {
                        IconoPixel(.informacion).foregroundStyle(Estilo.textoSecundario)
                        nota(ErrorLegible.legible(aviso))
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(TextosZona02c.t("3d.aviso-accesible", aviso))
                }
            }
        }
    }

    private func nota(_ texto: String, color: Color = Estilo.textoSecundario) -> some View {
        Text(texto).font(Estilo.ayuda).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }
}

/// Nombre visible del modo de entrada de IDOL. La clave que recibe el backend no cambia.
private func etiquetaModoEntrada(_ valor: String) -> String {
    switch valor {
    case "synthetic": TextosZona02c.t("3d.modo.sintetica")
    case "real": TextosZona02c.t("3d.modo.real")
    default: valor
    }
}

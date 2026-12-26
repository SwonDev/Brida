//
//  VistaActividad.swift — peticiones en vivo, avisos y trabajos
//
//  El contenido de prompts y respuestas nunca se pide ni se muestra. Las
//  peticiones se consultan solo mientras esta sección está visible; el resto
//  de los bloques se lee al entrar y con «Actualizar». Composición: el
//  registro como línea temporal y, junto a él (o debajo, en ventana
//  estrecha), peticiones, avisos y trabajos.
//

import GestorModelosCore
import SwiftUI

struct VistaActividad: View {
    /// La que pide `brida://avisos`: abre la lista de avisos encima.
    static let pestanaAvisos = "avisos"

    @Environment(AlmacenApp.self) private var almacen
    @Environment(EstadoSecciones.self) private var estado
    @State private var peticionAAbortar: PeticionActiva?
    @State private var avisoAborto: String?
    @State private var ancho: CGFloat = 1000
    /// Historial unificado; se carga solo lectura al entrar en la sección.
    @State var historial = AlmacenHistorial()
    /// Centro de avisos: una sola lista para el vigilante y los trabajos.
    @State var centro = AlmacenCentroAvisos()
    /// Lo último que calculó el registro, para pintarlo al volver.
    @State var registro = CalculoRegistro()
    @State private var centroAbierto = false
    @AppStorage("actividad.historialPlegado") private var historialPlegado = true
    @AppStorage("actividad.panelesSecundariosPlegados") private var panelesSecundariosPlegados = true

    var body: some View {
        ContenedorSeccion {
            PorPiezas(espacio: Estilo.espacioTarjeta) {
                Button {
                    historialPlegado.toggle()
                } label: {
                    HStack(spacing: Estilo.espacioControl) {
                        IconoPixel(historialPlegado ? .desplegableCerrado : .desplegableAbierto)
                            .foregroundStyle(Estilo.textoSecundario)
                        Text(TextosZona02c.t("actividad.historial"))
                            .font(Estilo.procedencia)
                        if let cuantas = historial.cuantas { ConteoBrida(FormatoNumeros.entero(cuantas)) }
                    }
                }
                .buttonStyle(.bridaSecundario)
                if !historialPlegado {
                    VistaHistorial(historial: historial)
                }
                // Plegados son un solo botón: al lado del registro dejaría una columna vacía.
                if ancho / Estilo.escalaLetra >= 1240, !panelesSecundariosPlegados {
                    HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
                        panelRegistro.frame(maxWidth: .infinity, alignment: .topLeading)
                        EnSuTurno { panelesSecundarios }
                            .frame(width: Estilo.escalado(460), alignment: .topLeading)
                    }
                } else {
                    PorPiezas(espacio: Estilo.espacioTarjeta) {
                        panelRegistro
                        panelesSecundarios
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
        }
        .cabeceraBrida(
            subtitulo: TextosZona02c.t("actividad.para-que")
        )
        .task {
            // El registro, el historial y los avisos no dependen unos de otros: ninguno espera a los demás.
            async let registro: Void = leerRegistro()
            async let nombres: Void = almacen.cargarSiHaceFalta(.inventario)
            async let avisos: Void = leerAvisos()
            _ = await (registro, nombres, avisos)
#if !BRIDA_SIN_CAPTURAS
            SemillaCapturaVolumen.aplicarActividad(almacen)
#endif
        }
        .alActualizarBrida("actividad") {
            guard ArgumentosCaptura.historial() == nil else { return }
            Task {
                await historial.cargar()
                await centro.cargar()
                await centro.repararAutomaticamente()
            }
        }
        .onChange(of: almacen.cambiosDeAvisos) { Task { await centro.cargar() } }
        .presencia(en: almacen.presenciaActividad, alAparecer: { almacen.iniciarConsultaPeticiones() },
                   alCambiarActiva: { activa in
                       if activa { almacen.iniciarConsultaPeticiones() } else { almacen.detenerConsultaPeticiones() }
                   },
                   alIrse: { almacen.detenerConsultaPeticiones() })
        .onChange(of: estado.solicitudControlUI, initial: true) { _, pedido in
            guard let pedido, pedido.seccion == "actividad" else { return }
            defer { estado.consumirControl(pedido.id) }
            if pedido.pestana == Self.pestanaAvisos { centroAbierto = true }
        }
        .hojaBrida(isPresented: $centroAbierto, titulo: TextosZona02c.t("actividad.avisos"), anchoMaximo: 820) {
            VistaCentroAvisos(centro: centro)
        }
        .hojaBrida(item: $peticionAAbortar) { peticion in
            ConfirmacionAbortoVista(peticion: peticion, nombreModelo: almacen.nombreVisibleModelo(peticion.modelo)) {
                do {
                    try await almacen.abortarPeticion(
                        instancia: peticion.instancia ?? "", id: peticion.id
                    )
                    avisoAborto = nil
                } catch {
                    avisoAborto = TextosZona02c.t("actividad.error-aborto")
                    await almacen.cargarPeticiones()
                }
            }
        }
    }

    private func leerAvisos() async {
        await centro.cargar()
#if !BRIDA_SIN_CAPTURAS
        if let escenario = ArgumentosCaptura.centroAvisosSemilla() {
            SemillaCapturaCentro.aplicar(escenario, en: centro)
        } else {
            // Sin semilla de captura, lo autoreparable se
            // repara solo al leer el centro.
            await centro.repararAutomaticamente()
        }
#else
        // Lo autoreparable se repara solo al leer el centro.
        await centro.repararAutomaticamente()
#endif
        if ArgumentosCaptura.centroAvisosAbierto() { centroAbierto = true }
    }

    private func leerRegistro() async {
        guard ArgumentosCaptura.historial() == nil else {
#if !BRIDA_SIN_CAPTURAS
            SemillaCapturaHistorial.aplicar(ArgumentosCaptura.historial(), en: historial)
#endif
            return await almacen.cargarSiHaceFalta(Seccion.todasPorId["actividad"]!)
        }
        await LecturaAlEntrar.actividad(almacen, historial: historial)
    }

    /// Los paneles auxiliares quedan a un gesto para reservar el primer plano
    /// de Actividad al registro; al abrirlos conservan sus estados y acciones.
    private var panelesSecundarios: some View {
        PorPiezas(espacio: Estilo.espacioTarjeta) {
            Button {
                panelesSecundariosPlegados.toggle()
            } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(panelesSecundariosPlegados ? .desplegableCerrado : .desplegableAbierto)
                        .foregroundStyle(Estilo.textoSecundario)
                    Text(TextosZona02c.t("actividad.otros-datos"))
                        .font(Estilo.procedencia)
                }
            }
            .buttonStyle(.bridaSecundario)
            .sinDibujoDetras()

            if !panelesSecundariosPlegados {
                panelPeticiones
                panelAvisos
                BloqueTrabajos()
            }
        }
    }

    /// La misma cifra que Inicio y la barra: avisos vivos del vigilante.
    private var textoAvisos: String {
        ConteoAvisosBrida.texto(almacen.actividadSistema.valor?.vigilante)
    }

    // MARK: Peticiones

    private var panelPeticiones: some View {
        PanelBrida(titulo: TextosZona02c.t("actividad.panel-peticiones")) {
            if let avisoAborto {
                Text(avisoAborto)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            switch almacen.peticiones.fase {
            case .cargando:
                EstadoCargando(seccion: TextosZona02c.t("actividad.cargando-peticiones"), forma: TextosZona02c.formaCarga("actividad.cargando-peticiones"))
            case let .error(mensaje):
                EstadoSinDatos(
                    titulo: TextosZona02c.t("actividad.error-peticiones"),
                    causa: mensaje, esError: true,
                    detalle: almacen.peticiones.detalle
                ) { Task { await almacen.cargarPeticiones() } }
            case .vacio:
                Text(TextosZona02c.t("actividad.ninguna"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            case .listo, .obsoleto:
                ListaBrida(almacen.peticiones.valor ?? []) { peticion in
                    FilaPeticionActiva(peticion: peticion, nombreModelo: almacen.nombreVisibleModelo(peticion.modelo)) { peticionAAbortar = peticion }
                }
            }
        }
    }

    // MARK: Avisos

    private var panelAvisos: some View {
        PanelBrida(titulo: TextosZona02c.t("actividad.avisos")) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(textoAvisos)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                Spacer(minLength: 0)
                Button(TextosZona02c.t("actividad.abrir")) {
                    centroAbierto = true
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02c.t("actividad.abrir"))
            }
            if case let .error(mensaje) = almacen.actividadSistema.fase {
                EstadoSinDatos(
                    titulo: TextosZona02c.t("actividad.error-avisos"),
                    causa: mensaje, esError: true,
                    detalle: almacen.actividadSistema.detalle
                ) { Task { await almacen.cargarActividad() } }
            } else if let actividad = almacen.actividadSistema.valor {
                if actividad.avisos.isEmpty {
                    Text(TextosZona02c.t("actividad.ninguno"))
                        .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                } else {
                    ListaBrida(actividad.avisos) { FilaAvisoVigilante(aviso: $0, nombres: almacen.nombresModelos) }
                }
                if let vigilante = actividad.vigilante {
                    ReglaBrida()
                    FilaMemoriaVigilante(datos: vigilante)
                }
            } else {
                EstadoCargando(seccion: TextosZona02c.t("actividad.cargando-avisos"), forma: TextosZona02c.formaCarga("actividad.cargando-avisos"))
            }
        }
    }

    private var panelRegistro: some View {
        PanelBrida(titulo: TextosZona02c.t("actividad.panel-registro")) {
            if case let .error(mensaje) = almacen.actividadSistema.fase {
                EstadoSinDatos(
                    titulo: TextosZona02c.t("actividad.error-registro"),
                    causa: mensaje, esError: true,
                    detalle: almacen.actividadSistema.detalle
                ) { Task { await almacen.cargarActividad() } }
            } else if let actividad = almacen.actividadSistema.valor {
                PanelRegistroBrida(eventos: actividad.eventos, auditoriaAsistente: actividad.auditoriaAsistente, calculo: registro)
                if !actividad.auditoriaAsistente.isEmpty {
                    BloqueAsistenteActividad(registros: actividad.auditoriaAsistente)
                }
            } else {
                EstadoCargando(seccion: TextosZona02c.t("actividad.cargando-registro"), forma: TextosZona02c.formaCarga("actividad.cargando-registro"))
            }
        }
    }
}

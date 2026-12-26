//
//  VistaPuestaEnMarcha.swift — la puesta en marcha: para qué, qué se descarga, permisos y resultado
//
//  Nada se descarga ni se acepta hasta el botón que lo dice. La instalación sigue aunque se cierre la
//  hoja o la app; al volver se ve por dónde va.
//

import GestorModelosCore
import SwiftUI

struct VistaPuestaEnMarcha: View {
    @Environment(\.cerrarBrida) private var cerrar
    @Environment(AlmacenApp.self) private var app
    @Environment(PreferenciasApp.self) private var preferencias: PreferenciasApp?
    /// OMP y Tern, que se instalan con el mismo sí.
    var piezas = AlmacenPiezasBase.compartido
    @State private var propuesta: PropuestaPuestaEnMarcha?

    /// Vive en `AlmacenApp`: se crea una vez por proceso, no en cada apertura de la hoja.
    private var sesion: AlmacenAsistentePrimeraEjecucion { app.asistentePuestaEnMarcha }
    private var instalacion: AlmacenPuestaEnMarcha { app.puestaEnMarcha }

    // MARK: - Cuerpo

    var body: some View {
        VStack(spacing: 0) {
            cabecera
            ReglaBrida()
            HStack(alignment: .top, spacing: 0) {
                rail
                ReglaBrida(vertical: true)
                contenido
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            ReglaBrida()
            pie
        }
        .frame(minWidth: 880, idealWidth: 1000, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .background(Estilo.superficie)
        .onExitCommand { salir() }
        .task { await preparar() }
        .task { await instalacion.mirarMemoria() }
        .task(id: sesion.progreso.capacidades) {
            guard sesion.pantalla == .pasos, sesion.paso == .descarga else { return }
            await calcular()
        }
        .onChange(of: sesion.paso) { _, paso in
            if paso == .descarga { Task { await calcular() } }
        }
    }

    private var cabecera: some View {
        let enResumen = sesion.pantalla == .resumen
        return VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            // Lo que se pregunta es lo grande; dónde se está, su rótulo.
            EtiquetaBrida(TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.005"))
            if !finSinNada {
                Text(enResumen ? tituloResumen : sesion.paso.pregunta)
                    .font(Estilo.encabezado)
                    .foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
            }
            if !finSinNada, !enResumen || instalacion.comprobado {
                Text(enResumen ? detalleResumen : sesion.paso.detalle)
                    .font(Estilo.descripcion)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Estilo.espacioSeccion)
        .padding(.vertical, Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Estilo.superficie)
        .zIndex(1)
    }

    /// Haber pasado por un paso no es haberlo hecho: el visto sale de lo elegido, lo instalado y lo concedido.
    private var pasosHechos: Set<PasoAsistentePrimeraEjecucion> {
        ReglasAsistentePrimeraEjecucion.hechos(
            usos: sesion.progreso.usos,
            instalado: instalacion.estado?.capacidades.isEmpty == false && instalacion.porTerminar.isEmpty && !instalacion.enMarcha,
            permisos: PermisoBrida.allCases.map(sesion.estadoPermiso))
    }

    /// Se ha llegado al final sin instalar nada: lo cuenta el contenido, y la cabecera no lo repite.
    private var finSinNada: Bool {
        sesion.pantalla == .resumen && instalacion.comprobado && instalacion.estado?.capacidades.isEmpty != false
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(PasoAsistentePrimeraEjecucion.allCases, id: \.self) { paso in
                let descargando = paso == .descarga && instalacion.enMarcha
                let actual = sesion.pantalla == .pasos ? sesion.paso == paso : descargando
                // Aceptar la descarga no es tenerla: con algo parado, ese paso no está hecho.
                let parado = paso == .descarga && !descargando && !instalacion.porTerminar.isEmpty
                let hecho = pasosHechos.contains(paso)
                let omitido = sesion.progreso.omitidos.contains(paso)
                Button {
                    sesion.irAPaso(paso)
                } label: {
                    HStack(spacing: Estilo.espacioControl) {
                        Text(Estilo.numeraSecciones ? "[\(String(format: "%02d", paso.numero))]" : "\(paso.numero)")
                            .monospacedDigit()
                            .font(Estilo.mono(13))
                        Text(paso.titulo)
                            .font(Estilo.mono(13))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if descargando {
                            IconoPixel(.enCurso)
                        } else if hecho {
                            IconoPixel(.aplicado)
                        } else if omitido || parado {
                            IconoPixel(.aviso)
                        }
                    }
                    .foregroundStyle(actual ? Estilo.textoElegido() : ((hecho || omitido || parado) ? Estilo.texto : Estilo.textoSecundario))
                    .padding(.horizontal, Estilo.espacioGrupo)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: Estilo.conLetra(34))
                    .fondoElegido(actual, enFila: true)
                    .contentShape(Rectangle())
                }
                .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
                .accessibilityElement(children: .combine)
                .accessibilityLabel(TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.008", [String(describing: (paso.numero)), String(describing: (sesion.totalPasos)), String(describing: (paso.titulo))]))
                .accessibilityValue(descargando ? TextosZona02b.texto("zona02b.puestaenmarcha.paso-en-curso") : actual ? TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.009") : (hecho ? TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.010") : (omitido ? TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.011") : TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.012"))))
                .accessibilityIdentifier("puesta-en-marcha.paso.\(paso.numero)")
                .accessibilityAddTraits(actual ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, Estilo.espacioGrupo)
        .padding(.trailing, Estilo.espacioControl)
        .frame(width: Estilo.escalado(196))
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var contenido: some View {
        DesplazableBrida {
            Group {
                if sesion.pantalla == .resumen {
                    resumen
                } else {
                    switch sesion.paso {
                    case .uso: pasoUso
                    case .descarga: pasoDescarga
                    case .permisos: pasoPermisos
                    }
                }
            }
            .padding(Estilo.espacioSeccion)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Uso

    private var pasoUso: some View {
        RejillaFilasIguales(minimo: 190, espacio: Estilo.espacioGrupo, igualarAlturaGlobal: true, sinSuelta: true) {
            ForEach(UsoBrida.allCases, id: \.self) { uso in
                TarjetaUsoBrida(uso: uso, elegido: sesion.progreso.usos.contains(uso),
                                memoria: instalacion.memoriaQueFalta[uso]) {
                    sesion.alternarUso(uso)
                }
            }
        }
    }

    // MARK: - Descarga

    /// Lo elegido que ya tiene el sí de la persona, esté instalándose o instalado.
    private var yaAceptado: Bool {
        let aceptadas = Set(instalacion.estado?.capacidades.map(\.id) ?? [])
        let pedidas = sesion.progreso.capacidades
        return !pedidas.isEmpty && pedidas.allSatisfy(aceptadas.contains)
    }

    @ViewBuilder
    private var pasoDescarga: some View {
        if sesion.progreso.usos.isEmpty {
            EstadoSinDatos(titulo: TextosZona02b.texto("zona02b.puestaenmarcha.sin-uso"),
                           causa: TextosZona02b.texto("zona02b.puestaenmarcha.sin-uso-causa"), esError: false,
                           accion: TextosZona02b.texto("zona02b.puestaenmarcha.elegir-uso")) { sesion.irAPaso(.uso) }
        } else {
            VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
                if yaAceptado, propuesta == nil {
                    avance
                    FilaPrincipalPuestaEnMarcha(terminal: terminal, vaConElPlan: false, piezas: piezas)
                } else if let propuesta {
                    PlanPuestaEnMarchaVista(propuesta: propuesta, ademas: piezas.pesoPrincipal(terminal),
                                            nombres: NombresDelPrincipal(terminal: terminal, piezas: piezas)) {
                        // Junto a los totales, que lo suman, y antes de las licencias por aceptar: debajo de ellas no se vería.
                        FilaPrincipalPuestaEnMarcha(terminal: terminal, vaConElPlan: propuesta.plan?.pendiente == true, piezas: piezas)
                    }
                }
            }
        }
    }

    private var terminal: TerminalElegido { preferencias?.terminal ?? .tern }

    private var avance: some View {
        AvancePuestaEnMarchaVista(instalacion: instalacion, conReintentar: sesion.pantalla != .resumen,
                                  revisar: { _ in revisarPlan() }, alSalir: terminar)
    }

    private func calcular() async {
        guard !yaAceptado else { return propuesta = nil }
        let actual = propuesta ?? nuevaPropuesta()
        propuesta = actual
        await actual.pedir(sesion.progreso.capacidades)
    }

    /// Algo de lo aceptado ha cambiado: se enseña el plan nuevo antes de seguir.
    private func revisarPlan() {
        let nueva = nuevaPropuesta()
        propuesta = nueva
        sesion.irAPaso(.descarga)
        Task { await nueva.pedir(instalacion.porTerminar.map(\.id)) }
    }

    /// Empieza por el ligero, salvo donde ya se aceptó otro que aún no ha terminado.
    private func nuevaPropuesta() -> PropuestaPuestaEnMarcha {
        PropuestaPuestaEnMarcha([], ligeras: PropuestaPuestaEnMarcha.ligerasDeEntrada, conservando: instalacion.porTerminar, cliente: app.cliente)
    }

    // MARK: - Permisos

    @ViewBuilder
    private var pasoPermisos: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack {
                Text(TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.068"))
                    .font(Estilo.descripcion)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Estilo.espacioControl)
                Button(TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.069")) { Task { await sesion.leerPermisos() } }
                    .buttonStyle(.bridaSecundario)
                    .disabled(sesion.leyendoPermisos)
            }
            ForEach(PermisoBrida.allCases) { permiso in
                FilaPermisoBrida(permiso: permiso, estado: sesion.estadoPermiso(permiso),
                                 ocupado: sesion.pidiendoPermiso != nil,
                                 pendiente: sesion.debeOfrecerAjuste(permiso)) { Task { await sesion.pedirPermiso(permiso) } }
            }
            if let aviso = sesion.avisoPermiso {
                Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
            }
        }
        .task { if sesion.permisos.isEmpty { await sesion.leerPermisos() } }
        // Se dan en Ajustes del Sistema: al volver, la fila ya dice cómo quedaron.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await sesion.leerPermisos() }
        }
    }

    // MARK: - Resultado

    private var tituloResumen: String {
        guard instalacion.comprobado else { return TextosZona02b.texto("zona02b.puestaenmarcha.comprobando") }
        return switch instalacion.estado?.estado {
        case .enMarcha: TextosZona02b.texto("zona02b.puestaenmarcha.resumen-en-marcha")
        case .terminado: TextosZona02b.texto("zona02b.puestaenmarcha.resumen-terminado")
        case .pendiente, .requiereConfirmacion: TextosZona02b.texto("zona02b.puestaenmarcha.resumen-pendiente")
        case .sinPlan, nil: TextosZona02b.texto("zona02b.puestaenmarcha.resumen-nada")
        }
    }

    private var detalleResumen: String {
        switch instalacion.estado?.estado {
        case .enMarcha: TextosZona02b.texto("zona02b.puestaenmarcha.sigue-sola")
        case .terminado: TextosZona02b.texto("zona02b.puestaenmarcha.resumen-terminado-detalle")
        case .pendiente, .requiereConfirmacion: TextosZona02b.texto("zona02b.puestaenmarcha.resumen-pendiente-detalle")
        case .sinPlan, nil: TextosZona02b.texto("zona02b.puestaenmarcha.resumen-nada-detalle")
        }
    }

    @ViewBuilder
    private var resumen: some View {
        if !instalacion.comprobado {
            EstadoCargando(seccion: TextosZona02b.texto("zona02b.puestaenmarcha.lo-instalado"), forma: .lineas)
        } else if instalacion.estado?.capacidades.isEmpty == false {
            VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
                avance
                FilaPrincipalPuestaEnMarcha(terminal: terminal, vaConElPlan: false, piezas: piezas)
            }
        } else {
            EstadoSinDatos(titulo: TextosZona02b.texto("zona02b.puestaenmarcha.nada-instalado"),
                           causa: instalacion.error ?? TextosZona02b.texto("zona02b.puestaenmarcha.nada-instalado-causa"),
                           esError: instalacion.error != nil,
                           accion: TextosZona02b.texto("zona02b.puestaenmarcha.elegir-uso")) { sesion.irAPaso(.uso) }
        }
    }

    // MARK: - Pie

    private var pie: some View {
        HStack(spacing: Estilo.espacioControl) {
            InterruptorBrida(TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.080"), activo: Binding(
                get: { sesion.estaSilenciado },
                set: { sesion.marcarSilenciado($0) }))
            notaPie
            Spacer(minLength: Estilo.espacioControl)
            if sesion.pantalla != .pasos || sesion.paso != .uso {
                Button(TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.083")) { sesion.volver() }
                    .buttonStyle(.bridaSecundario)
            }
            if sesion.pantalla == .resumen, instalacion.sePuedeReintentar {
                Button(TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.089"), action: terminar)
                    .buttonStyle(.bridaSecundario)
                Button(TextosZona02b.texto("zona02b.puestaenmarcha.reintentar")) { Task { await instalacion.continuar() } }
                    .buttonStyle(.bridaPrimario)
                    .keyboardShortcut(.defaultAction)
                    .disabled(instalacion.ocupado)
                    .deshabilitadaPorCondicion(.descargar)
            } else if finSinNada {
                // La acción principal es la del contenido: elegir para qué.
                Button(TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.082"), action: terminar)
                    .buttonStyle(.bridaSecundario)
            } else if sesion.pantalla == .resumen {
                Button(instalacion.enMarcha ? TextosZona02b.texto("zona02b.puestaenmarcha.seguir-en-brida")
                                            : TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.089"), action: terminar)
                    .buttonStyle(.bridaPrimario)
                    .keyboardShortcut(.defaultAction)
            } else {
                Button(TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.084")) { sesion.saltar() }
                    .buttonStyle(.bridaSecundario)
                if sesion.paso == .descarga, let propuesta, propuesta.plan?.pendiente == true {
                    BotonAceptarPlan(propuesta: propuesta, instalacion: instalacion) {
                        Task { await piezas.instalarPrincipal(terminal) }
                        self.propuesta = nil
                        sesion.continuar(planResuelto: true)
                    }
                } else {
                    Button(TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.085")) {
                        sesion.continuar(planResuelto: planResuelto)
                    }
                    .buttonStyle(.bridaPrimario)
                    .disabled(!puedeContinuar)
                }
            }
        }
        .padding(.horizontal, Estilo.espacioSeccion)
        .padding(.vertical, Estilo.espacioGrupo)
        .background(Estilo.superficie)
        .zIndex(1)
    }

    /// Una sola nota en el pie: el error si lo hay, por qué no se puede continuar o cómo va la instalación.
    @ViewBuilder
    private var notaPie: some View {
        if let error = sesion.errorGuardado ?? (sesion.pantalla == .pasos ? instalacion.error : nil) {
            Text(error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                .fixedSize(horizontal: false, vertical: true)
        } else if sesion.pantalla == .pasos, sesion.paso == .descarga, let propuesta, MotivoSinAceptar.texto(propuesta, app) != nil {
            MotivoSinAceptar(propuesta: propuesta)
        } else if sesion.pantalla == .pasos, sesion.paso == .uso, !puedeContinuar {
            Text(TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.090")).font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        } else if sesion.pantalla == .pasos, let linea = instalacion.lineaAvance {
            Button(linea) { sesion.verResumen() }.buttonStyle(.bridaSecundario).monospacedDigit()
        }
    }

    /// No queda nada que descargar: ya está aceptado o todo lo elegido funciona.
    private var planResuelto: Bool {
        propuesta?.plan.map { !$0.pendiente } ?? yaAceptado
    }

    private var puedeContinuar: Bool {
        ReglasAsistentePrimeraEjecucion.puedeContinuar(desde: sesion.paso, progreso: sesion.progreso, planResuelto: planResuelto)
    }

    // MARK: - Acciones

    private func preparar() async {
        await instalacion.reanudar()
        if ArgumentosCaptura.valor("asistente-paso") == nil {
            let sinVer = sesion.quedaPendiente && sesion.progreso.completados.contains(.descarga)
                && instalacion.estado?.capacidades.isEmpty == false
            if !instalacion.porTerminar.isEmpty || sinVer {
                // Lo que se dejó instalando es lo primero que se quiere ver al volver.
                sesion.verResumen()
            } else if sesion.progreso.completado {
                sesion.irAPaso(.uso)
            }
        }
        await sesion.leerPermisos()
    }

    /// La salida conserva el progreso para reanudarlo en el siguiente arranque.
    private func salir() {
        sesion.guardar()
        cerrar()
    }

    private func terminar() {
        if instalacion.estado?.capacidades.isEmpty == false { sesion.completar() }
        salir()
    }
}

// MARK: - Piezas

/// Lo que se lee bajo el nombre de un uso: qué hace o, si no cabe, qué Mac necesita.
enum TarjetaUso {
    static func detalle(_ uso: UsoBrida, memoria: Double?) -> String {
        memoria.map { TextosZona02b.texto("zona02b.puestaenmarcha.memoria-minima", [FormatoNumeros.gib($0.rounded(.up))]) } ?? uso.detalle
    }
}

private struct TarjetaUsoBrida: View {
    let uso: UsoBrida
    let elegido: Bool
    /// GB que harían falta, si no cabe en este Mac.
    var memoria: Double?
    let accion: () -> Void

    private var detalle: String { TarjetaUso.detalle(uso, memoria: memoria) }

    @State private var encima = false
    @FocusState private var enfocado: Bool

    var body: some View {
        Button(action: accion) {
            HStack(alignment: .top, spacing: Estilo.espacioControl) {
                IconoPixel(uso.icono, tamano: .grande)
                    .foregroundStyle(elegido ? Estilo.acento : Estilo.textoSecundario)
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(uso.titulo).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                    Text(detalle).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                IconoPixel(elegido ? .casillaMarcada : .casillaVacia)
                    .foregroundStyle(elegido ? Estilo.acento : Estilo.textoSecundario)
            }
            .padding(Estilo.espacioTarjeta)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(encima ? Estilo.rellenoHover : Estilo.superficie, in: Estilo.forma(.control))
            .overlay {
                Estilo.forma(.control).strokeBorder(elegido ? Estilo.acento : Estilo.linea,
                                         lineWidth: elegido ? 2 : 1)
            }
            .anilloFocoBrida(enfocado, margen: -3)
            .contentShape(Rectangle())
        }
        .buttonStyle(EtiquetaSinAtenuarBrida())
        .focused($enfocado)
        .onHover { encima = $0 }
        .accessibilityLabel(uso.titulo)
        .accessibilityValue(elegido ? TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.048") : TextosZona02b.texto("zona02b.primeraejecucionvistapuestaenmar.100"))
        .accessibilityHint(detalle)
        .accessibilityAddTraits(elegido ? .isSelected : [])
    }
}

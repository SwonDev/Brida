//
//  VistaCapacidad.swift — lectura de capacidad, combinaciones y contexto.
//
//  Los valores se presentan tal como los devuelve `capacidad`. Las barras
//  visualizan cifras reales; no hay cálculo de huellas en la interfaz ni sondeo
//  periódico.
//

import GestorModelosCore
import SwiftUI

struct PanelCapacidad: View {
    enum Modo: Equatable {
        case inicio
        case modelo(String)
    }

    let modo: Modo
    /// Memoria que el inventario ya publica para un modelo de generación. La
    /// lectura de capacidad en vivo solo cubre los modelos de chat que Brida
    /// carga; con esta cifra la ficha no termina en un estado sin salida.
    var memoriaPrevistaGib: Double? = nil
    var aplicarContexto: ((Int) -> Void)?

    @Environment(AlmacenApp.self) private var almacen
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?
    @State private var reservaSeleccionada: ReservaCapacidad?
    @State private var combinacionSeleccionada = ""
    @State private var contextoSeleccionado = 0
    @State private var preparacionCalibracion: RespuestaCalibracionMemoria?
    @State private var mostrandoConfirmacion = false
    @State private var faseCalibracion = FaseCalibracion.inactiva
    @State private var jobCalibracion: String?

    private enum FaseCalibracion: Equatable {
        case inactiva, preparando, confirmando, consultando
        case trabajo(String)
        case fallo(String)
    }

    private var respuesta: RespuestaCapacidad? { almacen.capacidad.valor }
    private var usaFixtureCaptura: Bool { ArgumentosCaptura.capacidadH39() }
    private var modelo: ModeloCapacidad? {
        guard case .modelo(let id) = modo else { return nil }
        return respuesta?.modelos.first { $0.id == id }
    }

    var body: some View {
        Group {
            switch modo {
            case .inicio:
                contenidoInicio
            case .modelo(let id):
                contenidoModelo(id: id)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: respuesta?.combinaciones.keys.sorted() ?? [], initial: true) { _, _ in
            ajustarCombinacionSeleccionada()
        }
        .hojaBrida(isPresented: $mostrandoConfirmacion, titulo: TextosZona02d.t("capacidad.calibrar-memoria")) {
            if let preparacionCalibracion {
                ConfirmacionAccionVista(calibracion: preparacionCalibracion) { humana in
                    await confirmarCalibracion(preparacionCalibracion, humana: humana)
                }
            }
        }
    }

    private var mirarCabida: () async throws -> CabidaTareas {
        #if !BRIDA_SIN_CAPTURAS
        if usaFixtureCaptura { return { try SemillaCapturaCapacidad.cabida() } }
        #endif
        return { try await AgentesCliente().caben() }
    }

    // MARK: - Inicio

    private var contenidoInicio: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline) {
                EtiquetaBrida(usaFixtureCaptura ? TextosZona02d.t("capacidad.capacidad-demostracion") : TextosZona02d.t("capacidad.memoria-en-vivo"))
                Spacer(minLength: Estilo.espacioMicro)
                Button(TextosZona02d.t("comun.actualizar")) {
                    Task { await almacen.cargarCapacidad(reserva: reservaSeleccionada) }
                }
                .buttonStyle(.bridaSecundario)
                .disabled(almacen.capacidad.fase == .cargando)
                .accessibilityLabel(TextosZona02d.t("capacidad.actualizar-capacidad-de-memoria"))
            }

            if let respuesta {
                if usaFixtureCaptura {
                    Text(TextosZona02d.t("capacidad.instantanea-de-demostracion-de-la-capacidad"))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if almacen.capacidad.fase == .obsoleto, let marca = almacen.capacidad.marca {
                    AvisoObsoleto(marca: marca) {
                        Task { await almacen.cargarCapacidad(reserva: reservaSeleccionada) }
                    }
                }
                resumenMemoria(respuesta)
                modelosCargados(respuesta)
                if usaFixtureCaptura || AlmacenTareas.compartido != nil {
                    CabidaTareasVista(nombre: nombre, memoria: { valor($0) }, lectura: almacen.capacidad.marca?.capturado,
                                      mirar: mirarCabida)
                }
                reservasGeneracion(respuesta)
                if almacen.capacidad.fase == .cargando {
                    Text(TextosZona02d.t("capacidad.actualizando-lectura")).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
                DesplegableBrida(TextosZona02d.t("capacidad.planificador-de-modelos"), abierto: ArgumentosCaptura.planificadorH39Abierto()) {
                    planificador(respuesta)
                }
                DesplegableBrida(TextosZona02d.t("capacidad.modelos-disponibles")) {
                    listaModelos(respuesta)
                }
                if let marca = almacen.capacidad.marca {
                    Text(marca.etiqueta(TextosZona02d.t("capacidad.capacidad")))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .tooltipBrida(marca.fuente)
                }
            } else {
                switch almacen.capacidad.fase {
                case .cargando:
                    EstadoCargando(seccion: TextosZona02d.t("capacidad.la-capacidad-de-memoria"), forma: .lineas)
                case .error(let motivo):
                    EstadoSinDatos(titulo: TextosZona02d.t("capacidad.capacidad-no-disponible"), causa: motivo, esError: true,
                                   detalle: almacen.capacidad.detalle) {
                        Task { await almacen.cargarCapacidad(reserva: reservaSeleccionada) }
                    }
                case .vacio, .listo, .obsoleto:
                    EstadoSinDatos(
                        titulo: TextosZona02d.t("capacidad.la-capacidad-todavia-no-se-ha"),
                        causa: TextosZona02d.t("capacidad.brida-consulta-la-memoria-del-equipo"),
                        esError: false,
                        accion: TextosZona02d.t("capacidad.leer-capacidad")
                    ) {
                        Task { await almacen.cargarCapacidad(reserva: reservaSeleccionada) }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(usaFixtureCaptura ? TextosZona02d.t("capacidad.capacidad-de-memoria-de-demostracion") : TextosZona02d.t("capacidad.capacidad-de-memoria-en-vivo"))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func resumenMemoria(_ respuesta: RespuestaCapacidad) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(valor(respuesta.memoria.usadaGib))
                    .font(Estilo.tituloVista).foregroundStyle(Estilo.textoEnfasis).monospacedDigit()
                Text(TextosZona02d.t("capacidad.cableada-de", "\(valor(respuesta.memoria.totalGib))"))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                Spacer(minLength: 0)
            }
            CapacidadPixel(
                fraccion: fraccion(respuesta.memoria.usadaGib, de: respuesta.memoria.totalGib),
                tinte: Estilo.acento
            )
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Estilo.espacioControl) {
                    FilaClaveValor(TextosZona02d.t("capacidad.libre"), valor(Self.libre(respuesta.memoria)), anchoClave: 58, valorEnUnaLinea: true)
                    Spacer(minLength: Estilo.espacioControl)
                    FilaClaveValor(TextosZona02d.t("capacidad.para-modelos"), valor(respuesta.memoria.paraModelosGib), anchoClave: 96, valorEnUnaLinea: true)
                }
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    FilaClaveValor(TextosZona02d.t("capacidad.libre"), valor(Self.libre(respuesta.memoria)), anchoClave: 72, valorEnUnaLinea: true)
                    FilaClaveValor(TextosZona02d.t("capacidad.para-modelos"), valor(respuesta.memoria.paraModelosGib), anchoClave: 96, valorEnUnaLinea: true)
                }
            }
            if let presion = respuesta.memoria.presion {
                FilaClaveValor(TextosZona02d.t("capacidad.presion"), textoPresion(presion), anchoClave: 72)
            }
            FilaClaveValor(TextosZona02d.t("capacidad.reserva-del-sistema"), valor(respuesta.memoria.reservas.sistemaGib), anchoClave: 148)
            margenDinamico(respuesta)
            Text(TextosZona02d.t("capacidad.la-reserva-de-generacion-es-prevision"))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("capacidad.memoria-del-sistema"))
    }

    /// Lo que no está en uso; nil si no se pudo leer.
    private static func libre(_ memoria: MemoriaCapacidad) -> Double? {
        memoria.totalGib.flatMap { total in memoria.usadaGib.map { max(0, total - $0) } }
    }

    @ViewBuilder
    private func margenDinamico(_ respuesta: RespuestaCapacidad) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(TextosZona02d.t("capacidad.reserva-de-memoria-variable"))
            if let margen = respuesta.margenMemoria {
                FilaClaveValor(TextosZona02d.t("capacidad.presion-considerada"), margen.presion.map(textoPresion) ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 142)
                FilaClaveValor(TextosZona02d.t("capacidad.reserva"), valor(margen.sistemaGib), anchoClave: 142)
                FilaClaveValor(TextosZona02d.t("capacidad.techo-seguro"), valor(margen.techoSeguroGib), anchoClave: 142)
                Text(TextosZona02d.t("capacidad.la-reserva-cambia-segun-la-presion"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(TextosZona02d.t("capacidad.esta-lectura-no-publico-el-margen"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, Estilo.espacioControl)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("capacidad.margen-dinamico-de-memoria"))
    }

    private func modelosCargados(_ respuesta: RespuestaCapacidad) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(TextosZona02d.t("capacidad.modelos-de-generacion-cargados"))
            Text(TextosZona02d.t("capacidad.la-capacidad-mide-los-modelos-de"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            // Cuáles y con cuánta memoria lo dice la lectura común; de esta sale cuánto contexto llevan usado.
            let cargados = (almacen.enMarcha?.modelos ?? []).filter { $0.tipo == nil }
            if cargados.isEmpty {
                Text(TextosZona02d.t("capacidad.ningun-modelo-de-generacion-aparece-cargado"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            } else {
                ForEach(cargados) { modelo in
                    let kv = respuesta.modelos.first { $0.id == modelo.id }?.kvEnUso
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        HStack(spacing: Estilo.espacioControl) {
                            Text(nombre(modelo.id)).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                                .lineLimit(1).truncationMode(.middle)
                                .tooltipBrida(nombre(modelo.id))
                            Spacer(minLength: 0)
                            Text(valor(modelo.memoriaGib))
                                .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis).monospacedDigit()
                        }
                        Text(Self.lineaMotorKV(motor: modelo.motor, kv: textoKV(kv)))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(TextosZona02d.t("capacidad.huella", "\(nombre(modelo.id))", "\(valor(modelo.memoriaGib))", "\(textoKV(kv))"))
                }
            }
        }
    }

    private func reservasGeneracion(_ respuesta: RespuestaCapacidad) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(TextosZona02d.t("capacidad.reserva-de-generacion"))
            ForEach(ReservaCapacidad.allCases) { reserva in
                FilaClaveValor(reserva.titulo, valor(respuesta.memoria.reservas.generacion.valor(reserva)), anchoClave: 96)
            }
        }
    }

    private func listaModelos(_ respuesta: RespuestaCapacidad) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02d.t("capacidad.maximo-de-contexto-de-cada-modelo"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            ForEach(respuesta.modelos) { modelo in
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    HStack(spacing: Estilo.espacioControl) {
                        Text(nombre(modelo.id)).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                            .lineLimit(1).truncationMode(.middle)
                            .tooltipBrida(nombre(modelo.id))
                        Spacer(minLength: 0)
                        Text(estadoCabe(modelo.cabeAhora))
                            .font(Estilo.ayuda).foregroundStyle(colorCabe(modelo.cabeAhora))
                    }
                    HStack(spacing: Estilo.espacioControl) {
                        Text(TextosZona02d.t("capacidad.ahora", "\(modelo.contextoMaxAhora.map(FormatoNumeros.contexto) ?? TextosZona02d.t("comun.sin-dato"))"))
                        Text(TextosZona02d.t("capacidad.absoluto", "\(modelo.contextoMaxAbsoluto.map(FormatoNumeros.contexto) ?? TextosZona02d.t("comun.sin-dato"))"))
                    }
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    if modelo.cabeAhora == false {
                        Text(modelo.motivo.map { TextosZona02d.t("capacidad.motivo-del-servicio-local", "\($0)") } ?? TextosZona02d.t("capacidad.el-servicio-local-no-publico-cuanto"))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.estadoError)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func planificador(_ respuesta: RespuestaCapacidad) -> some View {
        let combinaciones = Array(respuesta.combinaciones(para: reservaSeleccionada).prefix(24))
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02d.t("capacidad.elige-una-propuesta-calculada-por-el"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            MenuBrida(
                TextosZona02d.t("capacidad.reserva"),
                opciones: opcionesReservas,
                seleccion: $reservaSeleccionada
            )
            if combinaciones.isEmpty {
                Text(TextosZona02d.t("capacidad.el-servicio-local-no-devolvio-combinaciones"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            } else {
                let opciones = combinaciones.enumerated().map { elemento in
                    let propuesta = elemento.element
                    let titulo = TextosZona02d.t("comun.formato-dos-partes", "\(elemento.offset + 1)", "\(FormatoNumeros.gib(propuesta.totalGib))")
                    return (propuesta.id, titulo)
                }
                MenuBrida(
                    TextosZona02d.t("capacidad.combinacion"),
                    opciones: opciones,
                    seleccion: $combinacionSeleccionada
                )
                if let elegida = combinaciones.first(where: { $0.id == combinacionSeleccionada }) ?? combinaciones.first {
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        ForEach(elegida.modelos) { parte in
                            FilaClaveValor(
                                nombre(parte.id),
                                TextosZona02d.t("comun.formato-dos-partes", "\(FormatoNumeros.contexto(parte.contexto))", "\(FormatoNumeros.gib(parte.gib))"),
                                anchoClave: 112
                            )
                        }
                        FilaClaveValor(TextosZona02d.t("capacidad.total-de-la-propuesta"), FormatoNumeros.gib(elegida.totalGib), anchoClave: 126)
                        Text(TextosZona02d.t("capacidad.esta-propuesta-cabe-con-la-reserva"))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .onChange(of: reservaSeleccionada) { _, reserva in
            Task { await almacen.cargarCapacidad(reserva: reserva) }
        }
        .onChange(of: combinaciones.map(\.id), initial: true) { _, ids in
            if !ids.contains(combinacionSeleccionada) { combinacionSeleccionada = ids.first ?? "" }
        }
    }

    // MARK: - Inspector del modelo

    /// Causa de «No cabe ahora» con las cifras del backend; sin cifras, lo dice sin inventarlas.
    private func causaNoCabe(_ modelo: ModeloCapacidad) -> String {
        // El veredicto lo da el servicio con lo que queda para modelos, no con la memoria libre del Mac.
        switch (modelo.necesitaGib, respuesta?.memoria.quedanParaModelosGib) {
        case let (necesita?, quedan?):
            return TextosZona02d.t("capacidad.necesita-y-quedan", FormatoNumeros.gib(necesita), FormatoNumeros.gib(max(0, quedan)))
        case let (necesita?, nil):
            return TextosZona02d.t("capacidad.necesita-y-el-servicio-local-no", "\(FormatoNumeros.gib(necesita))")
        default:
            return TextosZona02d.t("capacidad.el-servicio-local-no-informo-cuanta")
        }
    }

    private func contenidoModelo(id: String) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("capacidad.capacidad-y-contexto"))
            if almacen.capacidad.fase == .obsoleto, let marca = almacen.capacidad.marca {
                AvisoObsoleto(marca: marca) { Task { await almacen.cargarCapacidad() } }
            }
            if let modelo {
                let enMarcha = almacen.enMarcha?.modelo(modelo.id)
                HStack(spacing: Estilo.espacioControl) {
                    Text(estadoCabe(modelo.cabeAhora))
                        .font(Estilo.mono(13)).foregroundStyle(colorCabe(modelo.cabeAhora))
                    if enMarcha != nil { InsigniaBrida(TextosZona02d.t("capacidad.cargado"), tono: .activo) }
                }
                if modelo.cabeAhora == false {
                    // Causa con cifras reales y una acción para liberar memoria.
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        Text(causaNoCabe(modelo))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                        if let motores = Seccion.todasPorId["motores"] {
                            Button(TextosZona02d.t("capacidad.ver-modelos-cargados")) { secciones?.seleccionar(motores) }
                                .buttonStyle(.bridaSecundario)
                        }
                    }
                }
                FilaClaveValor(TextosZona02d.t("capacidad.contexto-max-ahora"), modelo.contextoMaxAhora.map(FormatoNumeros.contexto) ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 136,
                               ausente: modelo.contextoMaxAhora == nil ? DatoAusente(
                                   causa: TextosZona02d.t("capacidad.el-contexto-maximo-depende-de-la")) : nil)
                FilaClaveValor(TextosZona02d.t("capacidad.contexto-max-absoluto"), modelo.contextoMaxAbsoluto.map(FormatoNumeros.contexto) ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 136)
                FilaClaveValor(TextosZona02d.t("capacidad.contexto-del-modelo"), modelo.contextoMaximoModelo.map(FormatoNumeros.contexto) ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 136)
                FilaClaveValor(TextosZona02d.t("capacidad.huella-del-proceso"), valor(enMarcha?.memoriaGib), anchoClave: 136,
                               ausente: enMarcha?.memoriaGib == nil ? DatoAusente(
                                   causa: TextosZona02d.t("capacidad.la-huella-solo-se-mide-con")) : nil)
                if let kv = modelo.kvEnUso {
                    FilaClaveValor(TextosZona02d.t("capacidad.kv-en-uso"), textoKV(kv), anchoClave: 136)
                }
                FilaClaveValor(TextosZona02d.t("capacidad.base-modelo-motor"), valor(modelo.modeloMemoria.baseGib), anchoClave: 136)
                FilaClaveValor(TextosZona02d.t("capacidad.kv-por-token"), modelo.modeloMemoria.kvKibPorToken.map { TextosZona02d.t("capacidad.kib", "\(FormatoNumeros.decimal($0, fraccion: 1...2))") } ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 136)
                FilaClaveValor(TextosZona02d.t("capacidad.pico-de-generacion"), valor(modelo.modeloMemoria.picoGeneracionGib), anchoClave: 136)
                FilaClaveValor(TextosZona02d.t("x.ficha.fuente-boton"), PresentacionCapacidadGeneracion.fuente(modelo.modeloMemoria.fuente), anchoClave: 136)

                if !modelo.contextosDisponibles.isEmpty {
                    ReglaBrida()
                    MenuBrida(
                        TextosZona02d.t("capacidad.contexto"),
                        opciones: modelo.contextosDisponibles.map { ($0, FormatoNumeros.contexto($0)) },
                        seleccion: bindingContexto(modelo)
                    )
                    let contexto = contextoElegido(modelo)
                    FilaClaveValor(TextosZona02d.t("capacidad.coste-del-servicio-local"), valor(modelo.coste(contexto: contexto)), anchoClave: 136)
                    Text(TextosZona02d.t("capacidad.la-curva-incluye-base-kv-por"))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                    estadoContexto(modelo, contexto: contexto)
                    if let aplicarContexto, contexto != modelo.contextoConfigurado {
                        Button(TextosZona02d.t("capacidad.cambiar-contexto-a", "\(FormatoNumeros.contexto(contexto))")) {
                            aplicarContexto(contexto)
                        }
                        .buttonStyle(.bridaSecundario)
                    }
                } else {
                    Text(modelo.motivo ?? TextosZona02d.t("capacidad.el-servicio-local-no-publico-una"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }

                ReglaBrida()
                calibracion(modelo)
            } else if let memoriaPrevistaGib {
                capacidadGeneracion(memoriaPrevistaGib)
            } else {
                estadosGenerales(id: id)
            }
        }
        .onChange(of: modelo?.id, initial: true) { _, _ in contextoSeleccionado = 0 }
    }

    /// Capacidad de un modelo de generación: el dato real disponible es la estimación del
    /// inventario (sus componentes), no la curva de memoria de chat. Se dice de dónde sale.
    @ViewBuilder
    private func capacidadGeneracion(_ gib: Double) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            FilaClaveValor(TextosZona02d.t("capacidad.memoria-prevista"), FormatoNumeros.gib(gib), anchoClave: 136)
            Text(PresentacionCapacidadGeneracion.causa)
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            if let inventario = Seccion.todasPorId["inventario"] {
                Button(TextosZona02d.t("capacidad.ver-en-el-inventario")) { secciones?.seleccionar(inventario) }
                    .buttonStyle(.bridaSecundario)
            }
        }
    }

    private func estadosGenerales(id: String) -> some View {
        Group {
            switch almacen.capacidad.fase {
            case .cargando:
                EstadoCargando(seccion: TextosZona02d.t("capacidad.la-capacidad-de", "\(NombreModelo.presentable(id))"), forma: .lineas)
            case .error(let motivo):
                EstadoSinDatos(titulo: TextosZona02d.t("capacidad.capacidad-no-disponible"), causa: motivo, esError: true,
                                   detalle: almacen.capacidad.detalle) {
                    Task { await almacen.cargarCapacidad() }
                }
            case .obsoleto:
                Text(TextosZona02d.t("capacidad.ultima-lectura-sin-modelo"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            case .vacio, .listo:
                EstadoSinDatos(
                    titulo: TextosZona02d.t("capacidad.sin-capacidad-para-este-modelo"),
                    causa: TextosZona02d.t("capacidad.el-servicio-no-devolvio-una-curva", "\(NombreModelo.presentable(id))"),
                    esError: false
                )
            }
            Button(TextosZona02d.t("capacidad.actualizar-capacidad")) { Task { await almacen.cargarCapacidad() } }
                .buttonStyle(.bridaSecundario)
        }
    }

    @ViewBuilder
    private func estadoContexto(_ modelo: ModeloCapacidad, contexto: Int) -> some View {
        if let maximo = modelo.contextoMaxAhora {
            let cabe = contexto <= maximo
            Text(cabe
                 ? TextosZona02d.t("capacidad.cabe-ahora-con-de-contexto", "\(FormatoNumeros.contexto(contexto))")
                 : TextosZona02d.t("capacidad.no-cabe-ahora-con-ese-contexto", "\(FormatoNumeros.contexto(maximo))"))
                .font(Estilo.ayuda).foregroundStyle(cabe ? Estilo.estadoActivo : Estilo.estadoError)
                .fixedSize(horizontal: false, vertical: true)
            if !cabe, let motivo = modelo.motivo {
                Text(TextosZona02d.t("capacidad.motivo-del-servicio-local", "\(motivo)"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if let motivo = modelo.motivo {
            Text(TextosZona02d.t("capacidad.sin-confirmacion-de-capacidad", "\(motivo)"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(TextosZona02d.t("capacidad.el-servicio-local-no-publico-un"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        }
    }

    private func estaCargado(_ modelo: ModeloCapacidad) -> Bool { almacen.enMarcha?.modelo(modelo.id) != nil }

    private func calibracion(_ modelo: ModeloCapacidad) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Button(TextosZona02d.t("capacidad.calibrar")) {
                Task { await prepararCalibracion(modelo) }
            }
            .buttonStyle(.bridaSecundario)
            .disabled(estaCargado(modelo) || faseCalibracion == .preparando || faseCalibracion == .confirmando
                      || faseCalibracion == .consultando || !firmaActiva)
            .accessibilityLabel(TextosZona02d.t("capacidad.calibrar-memoria-de", "\(nombre(modelo.id))"))
            Text(estaCargado(modelo)
                 ? TextosZona02d.t("capacidad.no-se-calibra-mientras-el-modelo")
                 : TextosZona02d.t("capacidad.mide-contextos-locales-y-guarda-la"))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            if !firmaActiva {
                Text(TextosZona02d.t("capacidad.la-firma-local-no-esta-activa"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.estadoTrabajando)
            }
            switch faseCalibracion {
            case .inactiva:
                EmptyView()
            case .preparando:
                Text(TextosZona02d.t("capacidad.preparando-contextos-de-calibracion")).font(Estilo.ayuda)
            case .confirmando:
                Text(TextosZona02d.t("capacidad.enviando-la-confirmacion-firmada")).font(Estilo.ayuda)
            case .consultando:
                Text(TextosZona02d.t("capacidad.consultando-el-trabajo")).font(Estilo.ayuda)
            case .trabajo(let texto):
                Text(texto).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                if let jobCalibracion {
                    Button(TextosZona02d.t("capacidad.consultar-trabajo")) { Task { await consultarCalibracion(jobCalibracion) } }
                        .buttonStyle(.bridaSecundario)
                }
            case .fallo(let texto):
                Text(texto).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
            }
        }
    }

    private var firmaActiva: Bool {
        if case .activa = almacen.estadoFirmaBrida { return true }
        return false
    }

    private func prepararCalibracion(_ modelo: ModeloCapacidad) async {
        guard !estaCargado(modelo), firmaActiva else { return }
        faseCalibracion = .preparando
        do {
            let respuesta = try await almacen.cliente.prepararCalibracionMemoria(modelo: modelo.id)
            guard respuesta.estado == "preparado", respuesta.confirmacion?.requerida == true,
                  respuesta.confirmacion?.confirmado == false, respuesta.confirmacion?.huella.isEmpty == false else {
                faseCalibracion = .fallo(TextosZona02d.t("capacidad.el-servicio-local-no-devolvio-una"))
                return
            }
            preparacionCalibracion = respuesta
            faseCalibracion = .inactiva
            mostrandoConfirmacion = true
        } catch {
            faseCalibracion = .fallo(AlmacenApp.texto(error))
        }
    }

    private func confirmarCalibracion(
        _ preparada: RespuestaCalibracionMemoria, humana: ConfirmacionHumana
    ) async {
        guard let huella = preparada.confirmacion?.huella, !huella.isEmpty,
              humana.autoriza(accion: AccionFirmableBrida.memoriaCalibrar.rawValue, huella: huella) else {
            faseCalibracion = .fallo(TextosZona02d.t("capacidad.la-confirmacion-ya-no-coincide-con"))
            return
        }
        faseCalibracion = .confirmando
        do {
            let firma = try await almacen.firmador.firmar(
                accion: AccionFirmableBrida.memoriaCalibrar.rawValue,
                huella: huella,
                confirmacion: humana
            )
            let resultado = try await almacen.cliente.confirmarCalibracionMemoria(
                preparada: preparada, firma: firma
            )
            guard let job = resultado.jobId, !job.isEmpty else {
                faseCalibracion = .fallo(TextosZona02d.t("capacidad.el-servicio-local-no-devolvio-un"))
                return
            }
            jobCalibracion = job
            faseCalibracion = .trabajo(TextosZona02d.t("capacidad.trabajo-en-curso-consulta-el-estado", "\(PresentacionCapacidadGeneracion.estado(resultado.estado))"))
        } catch {
            faseCalibracion = .fallo(AlmacenApp.texto(error))
        }
    }

    private func consultarCalibracion(_ job: String) async {
        faseCalibracion = .consultando
        do {
            let estado = try await almacen.cliente.estadoTrabajo(jobId: job)
            guard estado.tipo == .calibrarMemoria else {
                faseCalibracion = .fallo(TextosZona02d.t("capacidad.el-identificador-no-corresponde-a-una"))
                return
            }
            let paso = estado.paso.map { " · \($0)" } ?? ""
            faseCalibracion = .trabajo(TextosZona02d.t("capacidad.trabajo-en-curso", "\(PresentacionCapacidadGeneracion.estado(estado.estado.rawValue))", "\(paso)"))
            if estado.estado == .completado {
                await almacen.cambioMemoriaPorEvento()
            }
        } catch {
            faseCalibracion = .fallo(AlmacenApp.texto(error))
        }
    }

    // MARK: - Presentación `capacidad`

    private var opcionesReservas: [(valor: ReservaCapacidad?, titulo: String)] {
        [(nil, TextosZona02d.t("capacidad.sin-reserva"))] + ReservaCapacidad.allCases.map { (Optional($0), $0.titulo) }
    }

    private func ajustarCombinacionSeleccionada() {
        guard let respuesta else { return }
        let ids = respuesta.combinaciones(para: reservaSeleccionada).map(\.id)
        if !ids.contains(combinacionSeleccionada) { combinacionSeleccionada = ids.first ?? "" }
    }

    /// Línea de motor y KV en uso de la tarjeta de Capacidad. Sin motor, dice «Motor sin dato».
    static func lineaMotorKV(motor: String?, kv: String) -> String {
        TextosZona02d.t("comun.formato-dos-partes", "\(PresentacionEvento.motorPresentado(motor) ?? TextosZona02d.t("capacidad.motor-sin-dato"))", "\(kv)")
    }

    private func nombre(_ id: String) -> String {
        guard let modelo = almacen.inventario.valor?.first(where: { $0.modelo.id == id })?.modelo else {
            return NombreModelo.visible(id).nombre
        }
        return PresentacionEvento.nombreDeModelo(nombre: modelo.nombre, id: id)
    }

    private func estadoCabe(_ cabe: Bool?) -> String {
        switch cabe {
        case true: TextosZona02d.t("capacidad.cabe-ahora")
        case false: TextosZona02d.t("capacidad.no-cabe-ahora")
        case nil: TextosZona02d.t("comun.sin-dato")
        }
    }

    private func colorCabe(_ cabe: Bool?) -> Color {
        switch cabe {
        case true: Estilo.estadoActivo
        case false: Estilo.estadoError
        case nil: Estilo.textoSecundario
        }
    }

    private func valor(_ numero: Double?) -> String {
        numero.map(FormatoNumeros.gib) ?? TextosZona02d.t("comun.sin-dato")
    }

    private func fraccion(_ valor: Double?, de total: Double?) -> Double? {
        guard let valor, let total, total > 0 else { return nil }
        return min(1, max(0, valor / total))
    }

    private func textoKV(_ kv: KVEnUsoCapacidad?) -> String {
        guard let kv else { return TextosZona02d.t("capacidad.kv-en-uso-sin-dato") }
        // Concordancia de número: «1 ranura», «2 ranuras», «1 token».
        let tokens = kv.tokens.map { FormatoNumeros.plural($0, TextosZona02e.t("app.vista-capacidad-b28.token"), TextosZona02e.t("app.vista-capacidad-b28.tokens")) } ?? TextosZona02d.t("capacidad.tokens-sin-dato")
        let contexto = kv.nCtx.map(FormatoNumeros.contexto) ?? TextosZona02d.t("comun.sin-dato-minuscula")
        let ranuras = kv.ranuras.map { FormatoNumeros.plural($0, TextosZona02e.t("app.vista-capacidad-b28.ranura"), TextosZona02e.t("app.vista-capacidad-b28.ranuras")) } ?? TextosZona02d.t("capacidad.ranuras-sin-dato")
        return TextosZona02d.t("capacidad.kv-contexto", "\(tokens)", "\(contexto)", "\(ranuras)")
    }

    private func textoPresion(_ presion: String) -> String {
        switch presion.lowercased() {
        case "normal", "ok": TextosZona02d.t("capacidad.normal")
        case "warn", "warning": TextosZona02d.t("capacidad.alta")
        case "critical", "critica", "crítica": TextosZona02d.t("capacidad.critica")
        default: presion
        }
    }

    private func contextoElegido(_ modelo: ModeloCapacidad) -> Int {
        guard modelo.contextosDisponibles.contains(contextoSeleccionado) else {
            if let configurado = modelo.contextoConfigurado,
               modelo.contextosDisponibles.contains(configurado) { return configurado }
            return modelo.contextosDisponibles.first ?? 0
        }
        return contextoSeleccionado
    }

    private func bindingContexto(_ modelo: ModeloCapacidad) -> Binding<Int> {
        Binding(
            get: { contextoElegido(modelo) },
            set: { contextoSeleccionado = $0 }
        )
    }
}

/// Textos de la capacidad de un modelo de generación, separados para probarlos sin UI.
enum PresentacionCapacidadGeneracion {
    static var causa: String { TextosZona02d.t("capacidad.generacion.causa") }

    /// Estado crudo de un trabajo del backend, con su etiqueta del idioma activo.
    static func estado(_ estado: String) -> String {
        switch estado {
        case "aceptado": TextosZona02d.t("capacidad.aceptado")
        case "ejecutando": TextosZona02d.t("capacidad.en-curso")
        case "completado": TextosZona02d.t("capacidad.completado")
        case "fallido": TextosZona02d.t("capacidad.fallido")
        case "cancelado": TextosZona02d.t("capacidad.cancelado")
        case "cancelando": TextosZona02d.t("capacidad.cancelando")
        default: estado
        }
    }

    /// Fuente cruda de una cifra de memoria, con su etiqueta del idioma activo.
    static func fuente(_ fuente: String?) -> String {
        switch fuente {
        case "medido": TextosZona02d.t("capacidad.medido")
        case "medido en un contexto": TextosZona02d.t("capacidad.medido-en-un-contexto")
        case "estimado": TextosZona02d.t("capacidad.estimado")
        case "estimado con una medida previa": TextosZona02d.t("capacidad.estimado-con-una-medida-previa")
        case "desconocido", nil: TextosZona02d.t("x.estado.desconocido")
        default: fuente ?? TextosZona02d.t("x.estado.desconocido")
        }
    }
}

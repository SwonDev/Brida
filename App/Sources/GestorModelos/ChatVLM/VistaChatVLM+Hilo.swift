//
//  VistaChatVLM+Hilo.swift — los mensajes de la conversación
//
//  El hilo va sobre el mismo lienzo que el resto de Brida. Lo de la persona va en un bloque a la derecha; la
//  respuesta, a todo el ancho de la columna y sin borde, para que el código y las tablas sean lo único que lo lleva;
//  donde el fondo se nota, sobre su plano de lectura. Cada estado se dice una vez y dentro del hilo.
//

import GestorModelosCore
import SwiftUI

extension VistaChatVLM {
    /// Ancho de un párrafo; el código y las tablas usan la columna entera.
    static let anchoParrafo = VistaMarkdownChatVLM.anchoParrafo

    /// ⌘F encuentra en lo que se ve; la barra y el hilo leen la misma lista.
    var halladosEnHilo: [UUID] {
        interfaz.buscandoEnHilo ? BusquedaHiloChatVLM.hallados(interfaz.consultaHilo, en: almacen.conversacionActiva?.mensajes ?? []) : []
    }

    var hilo: some View {
        ScrollViewReader { lector in
            desplazable
                .onChange(of: interfaz.halladoEnHilo) { _, id in
                    guard let id else { return }
                    siguiendoHilo = false
                    lector.scrollTo(id, anchor: .center)
                }
        }
        .onChange(of: interfaz.buscandoEnHilo) { _, buscando in if !buscando { campoEnfocado = true } }
        .onChange(of: vueltaAVersion) { _, vuelta in volverALaVersion(vuelta) }
        .overlay(alignment: .bottom) {
            if !siguiendoHilo { botonIrAlFinal.transition(.opacity) }
        }
        .animation(MovimientoBrida.fundido(.estandar, reducir: reducir), value: siguiendoHilo)
        .overlay(alignment: .topTrailing) {
            if interfaz.buscandoEnHilo {
                BarraBuscarHilo(texto: $interfaz.consultaHilo, hallados: halladosEnHilo, actual: $interfaz.halladoEnHilo,
                                vecesPedida: almacen.vecesBuscarEnHilo, cerrar: { interfaz.dejarDeBuscarEnHilo() })
                    .padding(Estilo.espacioControl)
            }
        }
    }

    private var botonIrAlFinal: some View {
        Button {
            siguiendoHilo = true
            bajarAlFinal()
        } label: {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.ordenDescendente).accessibilityHidden(true)
                Text(TextosZona02a.t("chat.ir-al-final"))
            }
        }
        .buttonStyle(.bridaSecundario)
        .cajaFlotanteBrida(borde: Estilo.lineaFuerte)
        .padding(.bottom, Estilo.espacioControl)
        .accessibilityIdentifier("chat.ir-al-final")
    }

    private var desplazable: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
                ForEach(almacen.conversacionActiva?.mensajes.filter(\.visibleEnChat) ?? []) { mensaje in
                    Group {
                        if mensaje.rol == .usuario { mensajePersona(mensaje) } else { respuesta(mensaje) }
                    }
                    .onHover { puntero.atender($0, mensaje.id) }
                    .overlay {
                        if interfaz.halladoEnHilo == mensaje.id, interfaz.buscandoEnHilo {
                            Estilo.forma(.panel).strokeBorder(Estilo.acento, lineWidth: Estilo.grosorFoco)
                                .padding(-Estilo.espacioControl).allowsHitTesting(false)
                        }
                    }
                    .id(mensaje.id)
                    // La pregunta sube desde el cuadro. La respuesta ya estaba a la vista mientras se escribía:
                    // al guardarse ocupa su sitio sin volver a entrar.
                    .transition(mensaje.rol == .usuario ? .asymmetric(insertion: .aviso(reducir: reducir), removal: AnyTransition(SaleEnSeco())) : .identity)
                }
                if almacen.streaming { respuestaEnCurso.id("chat-stream") }
                if case let .error(motivo) = almacen.estado { fallo(motivo.texto).id("chat-error") }
                // Herramientas y tarjetas del turno, justo debajo de la respuesta que las pide.
                if VistaHerramientasChatVLM.tieneAlgo(almacen) { VistaHerramientasChatVLM(almacen: almacen) }
            }
            // Solo se anima la pregunta que se manda. Al guardarse la respuesta, el relevo es seco: con animación, la que se
            // iba y la guardada se leían una encima de otra. Cambiar de conversación tampoco arrastra nada.
            .transaction(value: almacen.conversacionActivaID) { $0.animation = nil }
            .animation(MovimientoBrida.fundido(.estandar, reducir: reducir),
                       value: almacen.conversacionActiva?.mensajes.count { $0.rol == .usuario })
            .frame(maxWidth: Self.anchoColumna)
            .padding(.horizontal, Estilo.espacioMargen)
            // La barra de buscar va encima: el primer mensaje le deja sitio.
            .padding(.top, interfaz.buscandoEnHilo ? Estilo.espacioSeccion + 56 : Estilo.espacioSeccion)
            .frame(maxWidth: .infinity)
        }
        .barrasBrida()
        // El hilo nace al abrir una conversación: empieza por lo último, no por el principio.
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .scrollPosition($posicionHilo)
        .onScrollPhaseChange { _, fase in moviendoAMano = fase != .idle }
        .onScrollGeometryChange(for: PlegadoCabecera.Medida.self) {
            .init(bajado: $0.contentOffset.y + $0.contentInsets.top, contenido: $0.contentSize.height, visible: $0.containerSize.height)
        } action: { antes, ahora in
            let siguiente = PlegadoCabecera.siguiente(cabeceraRecogida, de: antes, a: ahora, aMano: moviendoAMano)
            if siguiente != cabeceraRecogida { cabeceraRecogida = siguiente }
            let sigue = SeguimientoHilo.siguiente(siguiendoHilo, de: antes, a: ahora, aMano: moviendoAMano)
            if sigue != siguiendoHilo { siguiendoHilo = sigue }
        }
        .onChange(of: almacen.conversacionActivaID) { _, _ in
            siguiendoHilo = true
            bajarAlFinal()
        }
        .onChange(of: almacen.conversacionActiva?.mensajes.count) { _, _ in
            // Lo que se acaba de mandar se ve siempre.
            if almacen.conversacionActiva?.mensajes.last?.rol == .usuario, almacen.ocupado { siguiendoHilo = true }
            seguirSiToca()
        }
        .onChange(of: almacen.respuestaEnCurso.count) { _, _ in seguirSiToca() }
        // El mensaje guardado sustituye a la respuesta en curso y mide otra cosa.
        .onChange(of: almacen.streaming) { _, sigue in if !sigue { seguirSiToca() } }
    }

    private func seguirSiToca() { if siguiendoHilo { bajarAlFinal() } }

    /// Al borde, no a un elemento: la altura de una respuesta larga se sabe después de pedirlo, sobre todo con la ventana
    /// detrás, y el borde se sigue cuando cambia.
    private func bajarAlFinal() { posicionHilo.scrollTo(edge: .bottom) }

    // MARK: - Mensajes

    private func mensajePersona(_ mensaje: MensajeConversacionVLM) -> some View {
        VStack(alignment: .trailing, spacing: Estilo.espacioMicro) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                if !mensaje.imagenes.isEmpty {
                    FlujoBrida(espacio: Estilo.espacioControl) {
                        ForEach(Array(mensaje.imagenes.enumerated()), id: \.element.id) { posicion, referencia in
                            Button {
                                interfaz.visorImagenes = VisorImagenesChatVLM(imagenes: mensaje.imagenes, indice: posicion)
                            } label: {
                                imagen(referencia)
                            }
                            .buttonStyle(EstiloBotonPlanoBrida())
                            .tooltipBrida(TextosZona02a.t("chat.imagen.ampliar"))
                            .accessibilityLabel(TextosZona02a.t("chat.imagen.ver", String(posicion + 1),
                                                               String(mensaje.imagenes.count), referencia.nombre))
                            .accessibilityHint(TextosZona02a.t("chat.imagen.ampliar"))
                        }
                    }
                }
                ForEach(mensaje.documentos) { documento in
                    HStack(spacing: Estilo.espacioControl) {
                        IconoPixel(.planificarDescarga).foregroundStyle(Estilo.textoSecundario).accessibilityHidden(true)
                        Text(TextosZona02a.t("chat.documento.nombre", documento.etiquetaTipo, documento.nombre))
                            .font(Estilo.descripcion).foregroundStyle(Estilo.textoEnfasis)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(TextosZona02a.t("chat.documento.accesible", documento.etiquetaTipo, documento.nombre))
                }
                if !mensaje.texto.isEmpty {
                    Text(verbatim: mensaje.texto)
                        .font(Estilo.conversacion).foregroundStyle(Estilo.texto)
                        .fixedSize(horizontal: false, vertical: true)
                        .seleccionBrida()
                }
            }
            .padding(.horizontal, Estilo.espacioTarjeta)
            .padding(.vertical, Estilo.espacioGrupo)
            .background(Estilo.relleno, in: Estilo.forma(.panel))
            .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: Estilo.grosorLinea) }
            acciones(de: mensaje).sinDibujoDetras()
        }
        .frame(maxWidth: Self.anchoParrafo, alignment: .trailing)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("chat.mensaje.usuario"))
    }

    private func respuesta(_ mensaje: MensajeConversacionVLM) -> some View {
        let ultima = almacen.conversacionActiva?.mensajes.last?.id == mensaje.id
        return VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            planoDeRespuesta {
                if let pensamiento = mensaje.razonamiento, !pensamiento.isEmpty {
                    BloqueRazonamientoChatVLM(texto: pensamiento, tokensRazonamiento: mensaje.metricas?.tokensRazonamiento,
                                              enCurso: false, abiertoInicialmente: almacen.desplegarRazonamientoEnCaptura)
                }
                if let pasos = mensaje.pasos {
                    PasosAsistenteVista(
                        pasos: ResumenPasosAsistente.alDia(pasos.pasos, vigentes: Set(almacen.confirmaciones.map(\.id))),
                        segundos: pasos.segundos)
                }
                if !mensaje.texto.isEmpty {
                    VistaMarkdownChatVLM(texto: mensaje.texto, clave: mensaje.id.uuidString,
                                         copiado: copiado, copiar: copiarBloque)
                }
                if let busqueda = mensaje.busqueda { FuentesRespuestaVista(busqueda: busqueda) }
                avisoFinal(mensaje, ultima: ultima)
            }
            VStack(alignment: .leading, spacing: 0) {
                acciones(de: mensaje)
                if FilasMetricasChatVLM.muestranEn(harness: almacen.harness),
                   !mensaje.texto.isEmpty || mensaje.tieneRazonamiento || mensaje.truncado {
                    VistaMetricasRespuestaChatVLM(
                        modelo: modeloDe(mensaje), metricas: mensaje.metricas)
                }
            }
            .sinDibujoDetras()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("chat.mensaje.asistente"))
    }

    /// Quien escribió esta respuesta; en las antiguas, que no lo guardaban, el de la conversación.
    private func modeloDe(_ mensaje: MensajeConversacionVLM) -> String {
        nombreModelo(mensaje.modelo ?? almacen.conversacionActiva?.modelo ?? "")
    }

    /// Lo que se lee de una respuesta, sobre un plano que no deja asomar el dibujo del fondo. Es el mismo mientras se
    /// escribe y al acabar: el relevo no mueve nada.
    private func planoDeRespuesta(@ViewBuilder _ contenido: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo, content: contenido)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, Estilo.espacioMicro)
            .planoDeLectura()
    }

    /// Por qué una respuesta no está entera, si no lo está.
    @ViewBuilder
    private func avisoFinal(_ mensaje: MensajeConversacionVLM, ultima: Bool) -> some View {
        if mensaje.agotadoRazonando {
            AvisoLimiteRazonamientoChatVLM(
                limiteActual: almacen.limiteTokensActual,
                mostrarAcciones: ultima && !almacen.ocupado && !almacen.respondeOtraVentana,
                alContinuar: { Task { await almacen.continuarTrasLimite() } },
                alSubirLimite: { Task { await almacen.subirLimiteYReintentar() } }
            )
        } else if mensaje.truncado {
            nota(TextosZona02a.t("chat.respuesta.limite-tokens"), Estilo.estadoTrabajando)
            botonContinuar(mensaje, ultima: ultima)
        } else if mensaje.detenido {
            nota(TextosZona02a.t(mensaje.texto.isEmpty ? "chat.respuesta.cancelada.sin-texto"
                                                       : "chat.respuesta.cancelada.parcial"), Estilo.textoSecundario)
                .accessibilityLabel(TextosZona02a.t("chat.respuesta.cancelada"))
            botonContinuar(mensaje, ultima: ultima)
        } else if mensaje.texto.isEmpty {
            nota(TextosZona02a.t("chat.respuesta.vacia"), Estilo.textoSecundario)
        }
    }

    @ViewBuilder
    private func botonContinuar(_ mensaje: MensajeConversacionVLM, ultima: Bool) -> some View {
        if ultima, !almacen.ocupado, !almacen.respondeOtraVentana, mensaje.sePuedeContinuar {
            Button(TextosZona02a.t("comun.continuar")) { Task { await almacen.continuarRespuesta() } }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02a.t("chat.continuar.accesible"))
        }
    }

    private func nota(_ texto: String, _ color: Color) -> some View {
        Text(verbatim: texto).font(Estilo.descripcion).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Acciones

    /// Copiar y repetir a la vista; lo demás, en el menú.
    private func acciones(de mensaje: MensajeConversacionVLM) -> some View {
        let esPersona = mensaje.rol == .usuario
        let libre = !almacen.ocupado, editable = libre && !almacen.respondeOtraVentana
        let leyendo = interfaz.lectura.estaLeyendo(mensaje: mensaje.id)
        var otras: [AccionMenuBrida] = []
        if libre {
            otras.append(AccionMenuBrida(titulo: TextosZona02a.t("chat.ramificar")) { _ = almacen.ramificar(desde: mensaje.id) })
            if !mensaje.texto.isEmpty {
                otras.append(AccionMenuBrida(titulo: TextosZona02a.t("chat.recordar")) { _ = almacen.recordarMensaje(mensaje.id) })
            }
        }
        if !mensaje.texto.isEmpty {
            otras.append(AccionMenuBrida(titulo: TextosZona02a.t("chat.seleccion.citar")) { citarEnElChat(mensaje.texto) })
            if !esPersona {
                otras.append(AccionMenuBrida(titulo: TextosZona02a.t(leyendo ? "chat.seleccion.dejar-leer" : "chat.seleccion.leer")) {
                    alternarLecturaEnVozAlta(mensaje)
                })
            }
        }
        return HStack(spacing: Estilo.espacioMicro) {
            if esPersona { HoraMensajeChatVLM(mensaje: mensaje, modelo: nil, puntero: puntero) }
            if let versiones = mensaje.versiones {
                VersionesMensajeVista(versiones: versiones, mensaje: mensaje.id, foco: $versionEnfocada, lector: $versionLeida) { indice in
                    cambiarVersion(a: indice, desde: versiones.actual, de: mensaje.id)
                }
                    .disabled(!editable || almacen.mensajeEnEdicion != nil || !almacen.confirmaciones.isEmpty)
            }
            if !mensaje.texto.isEmpty {
                let hecho = copiado == mensaje.id.uuidString
                BotonDiscretoChatVLM(titulo: TextosZona02a.t(hecho ? "chat.copiado" : "comun.copiar"),
                                     icono: hecho ? .cabe : .copiar) {
                    copiarBloque(mensaje.id.uuidString, ContenidoCopiableChatVLM.texto(mensaje))
                }
                .accessibilityLabel(TextosZona02a.t(esPersona ? "chat.copiar.mensaje" : "chat.copiar.respuesta"))
            }
            if !esPersona, !mensaje.texto.isEmpty {
                BotonDiscretoChatVLM(titulo: TextosZona02a.t(leyendo ? "chat.seleccion.dejar-leer" : "chat.seleccion.leer"),
                                     icono: leyendo ? .detenerTrabajo : .leerEnVozAlta) {
                    alternarLecturaEnVozAlta(mensaje)
                }
                .accessibilityLabel(TextosZona02a.t(leyendo ? "chat.seleccion.dejar-leer" : "chat.seleccion.leer"))
                .accessibilityHint(TextosZona02a.t("chat.seleccion.leer-ayuda"))
            }
            if esPersona, editable, almacen.confirmaciones.isEmpty {
                BotonDiscretoChatVLM(titulo: TextosZona02a.t("chat.editar"), icono: .actualizacionManual) {
                    almacen.iniciarEdicion(mensaje.id)
                }
                .accessibilityLabel(TextosZona02a.t("chat.editar.accesible"))
                .accessibilityHint(TextosZona02a.t("chat.editar.hint"))
            }
            if !esPersona, editable, almacen.conversacionActiva?.mensajes.last?.id == mensaje.id {
                BotonDiscretoChatVLM(titulo: TextosZona02a.t("chat.regenerar"), icono: .usarReceta) {
                    Task { await almacen.regenerar() }
                }
                .accessibilityLabel(TextosZona02a.t("chat.regenerar.accesible"))
            }
            if !otras.isEmpty {
                MenuAccionesBrida(TextosZona02a.t("chat.mensaje.mas"), acciones: otras, estiloIconoFila: true,
                                  iconoSiempreVisible: true)
            }
            if !esPersona { HoraMensajeChatVLM(mensaje: mensaje, modelo: mensaje.modelo.map(nombreModelo), puntero: puntero) }
        }
        // El icono del primer botón queda a plomo con el texto del mensaje.
        .padding(.leading, esPersona ? 0 : -Estilo.espacioControl)
    }

    /// La respuesta de otra versión es otro mensaje en el mismo sitio, con sus propias flechas.
    private func cambiarVersion(a indice: Int, desde anterior: Int, de id: UUID) {
        let conTeclado = versionEnfocada?.mensaje == id, conLector = versionLeida?.mensaje == id
        guard let sitio = almacen.conversacionActiva?.mensajes.firstIndex(where: { $0.id == id }), almacen.mostrarVersion(indice, de: id),
              let mensajes = almacen.conversacionActiva?.mensajes, mensajes.indices.contains(sitio),
              let versiones = mensajes[sitio].versiones else { return }
        let avanza = indice > anterior
        let destino = PasoVersionChatVLM(mensaje: mensajes[sitio].id, siguiente: avanza ? indice + 1 < versiones.total : indice == 0)
        if conTeclado || conLector { vueltaAVersion = VueltaAVersionChatVLM(destino: destino, conTeclado: conTeclado, conLector: conLector) }
        AccessibilityNotification.Announcement(
            TextosZona02a.t("chat.version.accesible", String(versiones.actual + 1), String(versiones.total))).post()
    }

    func volverALaVersion(_ vuelta: VueltaAVersionChatVLM?) {
        guard let vuelta else { return }
        if vuelta.conTeclado { versionEnfocada = vuelta.destino }
        if vuelta.conLector { versionLeida = vuelta.destino }
        vueltaAVersion = nil
    }

    // MARK: - En curso y fallo

    private var respuestaEnCurso: some View {
        planoDeRespuesta {
            if !almacen.razonamientoEnCurso.isEmpty {
                BloqueRazonamientoChatVLM(texto: almacen.razonamientoEnCurso, tokensRazonamiento: nil,
                                          enCurso: almacen.respuestaEnCurso.isEmpty, abiertoInicialmente: false)
            }
            pasosEnCurso(acabada: false)
            ZStack(alignment: .topLeading) {
                if almacen.respuestaEnCurso.isEmpty {
                    HStack(spacing: Estilo.espacioControl) {
                        OrbesPensamiento(activo: true)
                        Text(verbatim: textoEspera).font(Estilo.conversacion).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                            .cambioDeEstado(textoEspera)
                    }
                    .accessibilityElement(children: .combine)
                    .transition(.asymmetric(insertion: .opacity, removal: AnyTransition(SaleEnSeco())))
                } else {
                    VistaMarkdownChatVLM(texto: almacen.respuestaEnCurso, clave: "en-curso", enCurso: true,
                                         copiado: copiado, copiar: copiarBloque)
                        .transition(.asymmetric(insertion: .entraDesde(.bottom, reducir: reducir), removal: AnyTransition(SaleEnSeco())))
                }
            }
            // Solo la llegada de la primera palabra; lo que se va escribiendo después no se anima.
            .animation(MovimientoBrida.fundido(.estandar, reducir: reducir), value: almacen.respuestaEnCurso.isEmpty)
            if let busqueda = almacen.busquedaEnCurso { FuentesRespuestaVista(busqueda: busqueda) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("chat.streaming.accesible"))
    }

    @ViewBuilder
    private func pasosEnCurso(acabada: Bool) -> some View {
        let pasos = ResumenPasosAsistente.pasos(almacen.herramientasEnCurso, acabada: acabada)
        if !pasos.isEmpty { PasosAsistenteVista(pasos: pasos) }
    }

    /// Qué está pasando mientras no llega texto: la espera nunca es silencio.
    private var textoEspera: String {
        if almacen.estado == .iniciando {
            return TextosZona02a.t("chat.espera.cargando", almacen.modelo.map(nombreModelo) ?? TextosZona02a.t("chat.el-modelo"))
        }
        if almacen.turnoConHerramientas, let modelo = almacen.modelo, !almacen.modelosCargados.contains(modelo),
           almacen.razonamientoEnCurso.isEmpty, almacen.herramientasEnCurso.isEmpty, almacen.buscandoEnInternet == nil {
            return TextosZona02a.t("chat.espera.cargando", nombreModelo(modelo))
        }
        if let consulta = almacen.buscandoEnInternet { return TextosZona02a.t("chat.internet.buscando", consulta) }
        if !almacen.razonamientoEnCurso.isEmpty { return TextosZona02a.t("chat.espera.razonando") }
        let conImagenes = almacen.conversacionActiva?.mensajes.last?.imagenes.isEmpty == false
        return TextosZona02a.t(conImagenes ? "chat.enviando.con-imagenes" : "chat.espera.pensando")
    }

    private func nombreModelo(_ id: String) -> String {
        opcionesModelo.first { $0.valor == id }?.titulo ?? NombreModelo.presentable(id)
    }

    private func fallo(_ motivo: String) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            // Lo que llegó a escribirse antes del fallo.
            if !almacen.herramientasEnCurso.isEmpty || !almacen.respuestaEnCurso.isEmpty {
                planoDeRespuesta {
                    pasosEnCurso(acabada: true)
                    if !almacen.respuestaEnCurso.isEmpty {
                        VistaMarkdownChatVLM(texto: almacen.respuestaEnCurso, clave: "respuesta-parcial",
                                             copiado: copiado, copiar: copiarBloque)
                    }
                }
            }
            HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
                IconoPixel(.error).foregroundStyle(Estilo.estadoError).padding(.top, 3).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    Text(verbatim: motivo).font(Estilo.cuerpo).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                    if almacen.conversacionActiva?.mensajes.last?.rol == .usuario {
                        Text(TextosZona02a.t("chat.error.reintentar-ayuda"))
                            .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(TextosZona02a.t("comun.reintentar")) { Task { await almacen.reintentar() } }
                            .buttonStyle(.bridaSecundario)
                            .accessibilityLabel(TextosZona02a.t("chat.reintentar.accesible"))
                    }
                }
            }
            .margenCaja(Estilo.espacioTarjeta)
            .frame(maxWidth: Self.anchoParrafo, alignment: .leading)
            .cajaBrida()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("chat.error.accesible"))
    }

    private func imagen(_ referencia: ReferenciaImagenConversacionVLM) -> some View {
        Group {
            if let imagen = ValidadorImagenChatVLM.previsualizar(referencia) {
                Image(nsImage: imagen).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 240, maxHeight: 180)
            } else {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.imagenNoDisponible).foregroundStyle(Estilo.textoSecundario)
                    Text(TextosZona02a.t("chat.imagen.vista-previa-no-disponible"))
                        .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Acción de un mensaje: icono y palabra, sin borde, para que manden las palabras de la conversación.
struct BotonDiscretoChatVLM: View {
    let titulo: String
    let icono: IconoBrida
    let accion: () -> Void
    @State private var encima = false

    var body: some View {
        Button(action: accion) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(icono).accessibilityHidden(true)
                Text(verbatim: titulo).font(Estilo.fuente(.boton))
            }
            .foregroundStyle(encima ? Estilo.texto : Estilo.textoSecundario)
            .padding(.horizontal, Estilo.espacioControl)
            .frame(minHeight: Estilo.altoControl)
            .fondoDeFila(encima)
            .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .onHover { encima = $0 }
    }
}

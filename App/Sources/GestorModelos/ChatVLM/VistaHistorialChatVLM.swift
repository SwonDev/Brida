//
//  VistaHistorialChatVLM.swift — la hoja del historial: buscar, ordenar en carpetas, exportar y borrar conversaciones
//

import AppKit
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

/// Un tramo de la lista: las fijadas y, debajo, por cuándo se habló por última vez.
struct GrupoHistorialChat: Identifiable, Equatable {
    enum Tramo: String { case fijadas, hoy, ayer, semana, mes, antes, resultados }
    let id: Tramo
    var conversaciones: [ConversacionVLM]

    var titulo: String? { id == .resultados ? nil : TextosZona02a.t("chat.tramo.\(id.rawValue)") }

    /// Respeta el orden en que llegan. Un reloj atrasado puede dejar una conversación en el futuro: cuenta como de hoy.
    static func agrupar(_ conversaciones: [ConversacionVLM], ahora: Date = .now, calendario: Calendar = .current) -> [Self] {
        let hoy = calendario.startOfDay(for: ahora)
        func tramo(_ conversacion: ConversacionVLM) -> Tramo {
            if conversacion.fijada { return .fijadas }
            let dia = calendario.startOfDay(for: conversacion.actualizada)
            switch calendario.dateComponents([.day], from: dia, to: hoy).day ?? 0 {
            case ...0: return .hoy
            case 1: return .ayer
            case ...7: return .semana
            case ...30: return .mes
            default: return .antes
            }
        }
        return conversaciones.reduce(into: []) { grupos, conversacion in
            let suyo = tramo(conversacion)
            if let indice = grupos.firstIndex(where: { $0.id == suyo }) {
                grupos[indice].conversaciones.append(conversacion)
            } else {
                grupos.append(Self(id: suyo, conversaciones: [conversacion]))
            }
        }
    }
}

/// Lo último que se dijo, en una frase y sin las marcas de Markdown.
enum ExtractoConversacion {
    static let limite = 160

    static func texto(_ mensajes: [MensajeConversacionVLM]) -> String {
        if let ultimo = mensajes.last(where: { !$0.texto.allSatisfy(\.isWhitespace) })?.texto {
            // Solo se analiza el principio: una respuesta puede tener miles de palabras y la fila enseña dos renglones.
            let plano = TextoVozAltaBrida.plano(String(ultimo.prefix(limite * 4)))
            let limpio = (plano.isEmpty ? ultimo : plano).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return limpio.count > limite ? String(limpio.prefix(limite - 1)) + "…" : limpio
        }
        let imagenes = mensajes.flatMap(\.imagenes).map(\.nombre).filter { !$0.isEmpty }
        return imagenes.isEmpty ? TextosZona02a.t("chat.sin-mensajes") : TextosZona02a.t("chat.imagenes.lista", imagenes.joined(separator: ", "))
    }
}

/// La papelera de cada fila, siempre a la vista: pide confirmación antes de borrar.
private struct BotonBorrarConversacion: View {
    let titulo: String
    let accion: () -> Void
    @State private var encima = false
    @FocusState private var enfocado: Bool

    var body: some View {
        Button(action: accion) {
            IconoPixel(.borrarGuardado)
                .foregroundStyle(encima ? Estilo.estadoError : Estilo.textoSecundario)
                .frame(width: 28, height: 28)
                .background(encima ? Estilo.rellenoHover : Color.clear, in: Circle())
                .anilloFocoBrida(enfocado, forma: .circulo)
                .contentShape(Circle())
        }
        .buttonStyle(EtiquetaSinAtenuarBrida())
        .focused($enfocado)
        .onHover { encima = $0 }
        .tooltipBrida(TextosZona02a.t("chat.borrar.titulo"))
        .accessibilityLabel(TextosZona02a.t("chat.borrar.accesible", titulo))
    }
}

struct VistaHistorialChatVLM: View {
    @Bindable var almacen: AlmacenChatVLM
    let nuevaCarpeta: () -> Void
    @State private var seleccionando: Bool
    @State private var elegidas: Set<UUID>
    @State private var avisoExportacion: String?
    @State private var errorAviso = false
    @Environment(\.openWindow) private var openWindow
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?

    /// Con `elegidas`, se abre ya con esas marcadas.
    init(almacen: AlmacenChatVLM, nuevaCarpeta: @escaping () -> Void, elegidas: Set<UUID> = []) {
        self.almacen = almacen
        self.nuevaCarpeta = nuevaCarpeta
        _elegidas = State(initialValue: elegidas)
        _seleccionando = State(initialValue: !elegidas.isEmpty)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(TextosZona02a.t("chat.historial.titulo")).font(Estilo.mono(17)).foregroundStyle(Estilo.textoEnfasis)
                    Text(TextosZona02a.t("chat.historial.descripcion"))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
                Spacer(minLength: Estilo.espacioControl)
                Button(TextosZona02a.t("comun.importar-archivo")) { importarHistorialJSON() }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityHint(TextosZona02a.t("chat.importar.hint"))
                Button(TextosZona02a.t("comun.cerrar")) { almacen.mostrandoHistorial = false }
                    .buttonStyle(.bridaSecundario)
            }
            .padding(.horizontal, Estilo.espacioTarjeta)
            .padding(.vertical, Estilo.espacioControl)
            ReglaBrida()
            HStack(spacing: 0) {
                panelCarpetas
                    .frame(minWidth: 210, idealWidth: 280, maxWidth: 320)
                Rectangle().fill(Estilo.linea).frame(width: 1)
                panelConversaciones
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
            }
        }
        .background(Estilo.superficie)
        .frame(minWidth: 760, idealWidth: 1_120, maxWidth: .infinity,
               minHeight: 540, idealHeight: 680, alignment: .topLeading)
    }

    private var panelCarpetas: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(TextosZona02a.t("chat.carpetas")).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                Spacer(minLength: 0)
                Button {
                    almacen.limpiarMensajeHistorial()
                    almacen.nombreCarpetaEdicion = ""
                    nuevaCarpeta()
                } label: {
                    IconoPixel(.crearCarpeta)
                }
                .buttonStyle(EstiloBotonPlanoBrida(margen: -4))
                .foregroundStyle(Estilo.acento)
                .accessibilityLabel(TextosZona02a.t("chat.carpeta.crear-titulo"))
                .accessibilityHint(TextosZona02a.t("chat.crear-carpeta.hint"))
            }
            .padding(.horizontal, Estilo.espacioControl)
            .padding(.vertical, 12)
            ScrollView {
                VStack(spacing: 2) {
                    filaCarpeta(TextosZona02a.t("chat.carpeta.todas"), recuento: almacen.conversaciones.count, filtro: .todas)
                    filaCarpeta(TextosZona02a.t("chat.carpeta.sin-carpeta"), recuento: almacen.conversaciones.filter { $0.carpetaID == nil }.count,
                                filtro: .sinCarpeta, destinoDrop: nil, admiteArrastre: true)
                    ForEach(almacen.carpetas) { carpeta in
                        filaCarpeta(carpeta.nombre,
                                    recuento: almacen.conversaciones.filter { $0.carpetaID == carpeta.id }.count,
                                    filtro: .carpeta(carpeta.id), destinoDrop: carpeta.id, admiteArrastre: true,
                                    carpeta: carpeta)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
            }
            .barrasBrida()
            Spacer(minLength: 0)
            Text(TextosZona02a.t("zona02a.chatvlmvistachatvlmswift.003"))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
                .padding(Estilo.espacioControl)
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private func filaCarpeta(_ titulo: String,
                             recuento: Int,
                             filtro: FiltroCarpetaConversacionesVLM,
                             destinoDrop: UUID? = nil,
                             admiteArrastre: Bool = false,
                             carpeta: CarpetaConversacionesVLM? = nil) -> some View {
        let seleccionada = almacen.filtroCarpeta == filtro
        return HStack(spacing: 4) {
            Button { almacen.filtroCarpeta = filtro } label: {
                HStack(spacing: 8) {
                    Text(titulo).font(Estilo.cuerpo).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 2)
                    Text("\(recuento)").font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
                .foregroundStyle(seleccionada ? Estilo.textoEnfasis : Estilo.texto)
                .padding(.horizontal, 9)
                .frame(minHeight: 34)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fondoDeFila(seleccionada)
                .contentShape(Rectangle())
            }
            .buttonStyle(EstiloBotonPlanoBrida())
            .accessibilityLabel(TextosZona02a.t("chat.carpeta.accesible", titulo, String(recuento)))
            if let carpeta {
                MenuAccionesBrida(TextosZona02a.t("chat.carpeta.acciones"), acciones: [
                    AccionMenuBrida(titulo: TextosZona02a.t("chat.menu.exportar-markdown")) {
                        exportarCarpeta(carpeta, formato: .markdown)
                    },
                    AccionMenuBrida(titulo: TextosZona02a.t("chat.menu.exportar-archivo")) {
                        exportarCarpeta(carpeta, formato: .json)
                    },
                    AccionMenuBrida(titulo: TextosZona02a.t("chat.carpeta.renombrar")) {
                        almacen.pedirRenombradoCarpeta(carpeta.id)
                    },
                    AccionMenuBrida(titulo: TextosZona02a.t("chat.borrar-carpeta.titulo"), destructiva: true) {
                        almacen.pedirBorradoCarpeta(carpeta.id)
                    },
                ], estiloIconoFila: true, iconoSiempreVisible: true, alinearMenuDerecha: true,
                   identificadorCaptura: "historial-carpeta")
                .accessibilityLabel(TextosZona02a.t("chat.carpeta.acciones.accesible", carpeta.nombre))
            }
        }
        .dropDestination(for: String.self) { elementos, _ in
            guard admiteArrastre, let id = elementos.first.flatMap(UUID.init(uuidString:)),
                  almacen.conversaciones.contains(where: { $0.id == id }) else { return false }
            // Arrastrar una de las elegidas las lleva a todas.
            mover(elegidas.contains(id) ? elegidas : [id], a: destinoDrop)
            return true
        }
    }

    private var panelConversaciones: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                CampoBusquedaBrida(texto: $almacen.busquedaConversaciones,
                                   indicacion: TextosZona02a.t("chat.buscar.indicacion"),
                                   etiquetaAccesibleCampo: TextosZona02a.t("chat.buscar.accesible"))
                    .onChange(of: almacen.busquedaConversaciones) { _, _ in almacen.cambiarConsultaHistorial() }
                if seleccionando { mandosSeleccion } else { mandosLista }
            }
            .padding(.horizontal, Estilo.espacioTarjeta)
            .padding(.top, Estilo.espacioTarjeta)
            if !almacen.borradasHacePoco.isEmpty { avisoBorradas }
            if almacen.busquedaPorSignificadoNoDisponible {
                Text(TextosZona02a.t("chat.significado.no-disponible"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                    .padding(.horizontal, Estilo.espacioTarjeta)
                    .accessibilityLabel(TextosZona02a.t("chat.significado.no-disponible.accesible"))
            }
            if let error = almacen.mensajeHistorial {
                HStack(alignment: .top, spacing: Estilo.espacioControl) {
                    Text(error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(TextosZona02a.t("comun.cerrar")) { almacen.limpiarMensajeHistorial() }
                        .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
                        .foregroundStyle(Estilo.textoSecundario)
                }
                .padding(.horizontal, Estilo.espacioTarjeta)
                .accessibilityElement(children: .contain)
            }
            AvisoExportacionHistorial(texto: $avisoExportacion, esError: $errorAviso)
            ContenidoConversacionesHistorial(
                almacen: almacen,
                filaConversacion: { filaConversacion($0) },
                estadoVacio: { estadoVacioHistorial }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var estadoVacioHistorial: some View {
        if almacen.busquedaPorSignificadoActiva && !almacen.busquedaPorSignificadoNoDisponible {
            estadoHistorial(TextosZona02a.t("chat.historial.coincidencias-titulo"), detalle: TextosZona02a.t("chat.historial.sin-significado"))
        } else if !almacen.busquedaConversaciones.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            estadoHistorial(TextosZona02a.t("chat.historial.coincidencias-titulo"), detalle: TextosZona02a.t("chat.historial.prueba"))
        } else if !almacen.conversaciones.isEmpty {
            estadoHistorial(TextosZona02a.t("chat.historial.carpeta-vacia-titulo"), detalle: TextosZona02a.t("chat.historial.carpeta-vacia-detalle"))
        } else if let error = almacen.mensajeHistorial {
            estadoHistorial(TextosZona02a.t("chat.historial.error-cargar"), detalle: error)
        } else {
            estadoHistorial(TextosZona02a.t("chat.historial.vacio-titulo"), detalle: TextosZona02a.t("chat.historial.vacio-detalle"))
        }
    }

    private func estadoHistorial(_ titulo: String, detalle: String) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(titulo).font(Estilo.mono(14)).foregroundStyle(Estilo.textoEnfasis)
            Text(detalle).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .padding(Estilo.espacioTarjeta)
    }

    private func filaConversacion(_ item: ConversacionVLM) -> some View {
        let visibles = item.mensajes.filter(\.visibleEnChat)
        let elegida = elegidas.contains(item.id)
        return HStack(alignment: .top, spacing: Estilo.espacioControl) {
            if seleccionando {
                CasillaSeccionBrida(activa: elegida, etiqueta: item.titulo) { alternar(item.id) }
            }
            Button {
                if seleccionando { alternar(item.id) } else {
                    almacen.abrir(item.id)
                    almacen.mostrandoHistorial = false
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    tituloDeFila(item)
                    Text(resumen(item, mensajes: visibles.count))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).lineLimit(1)
                    Text(ExtractoConversacion.texto(visibles))
                        .font(Estilo.cuerpo).foregroundStyle(Estilo.texto).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
            .draggable(item.id.uuidString)
            .accessibilityLabel(TextosZona02a.t(seleccionando ? "chat.elegir.accesible" : "chat.abrir.accesible", item.titulo))
            .accessibilityAddTraits(elegida ? .isSelected : [])
            if !seleccionando {
                BotonBorrarConversacion(titulo: item.titulo) { almacen.conversacionParaBorrar = item.id }
                MenuAccionesBrida(TextosZona02a.t("chat.conversacion.acciones"), acciones: accionesConversacion(item),
                                  estiloIconoFila: true, iconoSiempreVisible: true, alinearMenuDerecha: true,
                                  identificadorCaptura: "historial-conversacion")
                    .accessibilityLabel(TextosZona02a.t("chat.carpeta.acciones.accesible", item.titulo))
            }
        }
        .padding(.vertical, 11)
        .fondoDeFila(elegida, vuelo: EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
        .overlay(alignment: .bottom) { Rectangle().fill(Estilo.linea).frame(height: 1) }
        .menuContextualBrida(accionesConversacion(item))
    }

    private func tituloDeFila(_ item: ConversacionVLM) -> some View {
        HStack(spacing: 7) {
            Text(item.titulo).font(Estilo.mono(13)).foregroundStyle(Estilo.textoEnfasis).lineLimit(1)
            if item.id == almacen.conversacionActivaID {
                Text(TextosZona02a.t("chat.abierta-ahora")).font(Estilo.procedencia).foregroundStyle(Estilo.acento)
            }
            if almacen.tieneBorrador(item.id) {
                Text(TextosZona02a.t("chat.sin-enviar")).font(Estilo.procedencia).foregroundStyle(Estilo.estadoTrabajando)
                    .accessibilityLabel(TextosZona02a.t("chat.sin-enviar.accesible"))
            }
            if item.fijada {
                Text(TextosZona02a.t("chat.fijada")).font(Estilo.procedencia).foregroundStyle(Estilo.estadoActivo)
                    .accessibilityLabel(TextosZona02a.t("chat.fijada.accesible"))
            }
            ForEach(item.etiquetas, id: \.self) { etiqueta in
                Text(etiqueta)
                    .font(Estilo.etiqueta)
                    .foregroundStyle(Estilo.textoEnfasis)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Estilo.relleno, in: Estilo.forma(.panel))
                    .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                    .accessibilityLabel(TextosZona02a.t("chat.etiqueta.accesible", etiqueta))
            }
        }
    }

    private func resumen(_ item: ConversacionVLM, mensajes: Int) -> String {
        TextosZona02a.t("chat.conversacion.resumen", FormatoNumeros.fechaAbreviada(item.actualizada), NombreModelo.presentable(item.modelo),
                        HarnessChat.titulo(item.harness.flatMap(HarnessChat.init(rawValue:))), String(mensajes))
    }

    // MARK: - Mandos

    private var mandosLista: some View {
        HStack(spacing: Estilo.espacioControl) {
            Button(TextosZona02a.t("chat.buscar-significado")) {
                Task { @MainActor in await almacen.buscarConversacionesPorSignificado() }
            }
            .buttonStyle(.bridaSecundario)
            .disabled(almacen.busquedaConversaciones.allSatisfy(\.isWhitespace) || almacen.buscandoPorSignificado)
            .accessibilityLabel(TextosZona02a.t("chat.buscar-significado"))
            .accessibilityHint(TextosZona02a.t("chat.buscar-significado.hint"))
            Spacer(minLength: 0)
            Button(TextosZona02a.t("chat.seleccionar")) { empezarSeleccion([]) }
                .buttonStyle(.bridaSecundario)
                .disabled(almacen.conversacionesFiltradas.isEmpty)
                .accessibilityHint(TextosZona02a.t("chat.seleccionar.hint"))
            MenuAccionesBrida(TextosZona02a.t("chat.exportar"), acciones: accionesExportar { exportarFiltroActual(formato: $0) },
                              alinearMenuDerecha: true)
                .disabled(almacen.conversacionesFiltradas.isEmpty)
                .accessibilityLabel(TextosZona02a.t("chat.exportar.accesible"))
        }
    }

    /// Con varias elegidas: cuántas son y lo que se puede hacer con ellas a la vez.
    private var mandosSeleccion: some View {
        let visibles = Set(almacen.conversacionesFiltradas.map(\.id))
        let todas = !visibles.isEmpty && visibles.isSubset(of: elegidas)
        return FlujoBrida(espacio: Estilo.espacioControl) {
            Text(TextosZona02a.t("chat.elegidas", String(elegidas.count)))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoEnfasis).monospacedDigit()
                .frame(minHeight: Estilo.altoControl)
            Button(TextosZona02a.t(todas ? "chat.elegir.ninguna" : "chat.elegir.todas")) {
                elegidas = todas ? elegidas.subtracting(visibles) : elegidas.union(visibles)
            }
            .buttonStyle(.bridaSecundario)
            MenuAccionesBrida(TextosZona02a.t("chat.mover"), acciones: accionesMover(elegidas, desde: nil))
                .disabled(elegidas.isEmpty)
            MenuAccionesBrida(TextosZona02a.t("chat.exportar"), acciones: accionesExportar { formato in
                exportarHistorial(almacen.conversaciones.filter { elegidas.contains($0.id) }, carpetaNombre: nil,
                                  nombre: TextosZona02a.t("chat.exportar.nombre-historial"), formato: formato)
            })
            .disabled(elegidas.isEmpty)
            Button(TextosZona02a.t("comun.borrar")) { almacen.conversacionesParaBorrar = elegidas }
                .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
                .disabled(elegidas.isEmpty)
                .keyboardShortcut(.delete, modifiers: .command)
                .accessibilityLabel(TextosZona02a.t("chat.borrar-varias.titulo", String(elegidas.count)))
            Button(TextosZona02a.t("chat.seleccionar.hecho")) { terminarSeleccion() }
                .buttonStyle(.bridaSecundario)
        }
        // Las que se borran, o cambian de sitio desde otra ventana, dejan de estar elegidas.
        .onChange(of: almacen.conversaciones.map(\.id)) { _, vigentes in
            elegidas.formIntersection(vigentes)
            if vigentes.isEmpty { terminarSeleccion() }
        }
    }

    /// Lo borrado se puede recuperar mientras la hoja sigue abierta.
    private var avisoBorradas: some View {
        HStack(spacing: Estilo.espacioControl) {
            Text(TextosZona02a.t("chat.borradas", String(almacen.borradasHacePoco.count)))
                .font(Estilo.ayuda).foregroundStyle(Estilo.texto)
            Button(TextosZona02a.t("chat.borradas.recuperar")) { almacen.recuperarBorradas() }
                .buttonStyle(.bridaSecundario)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Estilo.espacioTarjeta)
        .accessibilityElement(children: .contain)
    }

    // MARK: - Elegir varias

    private func empezarSeleccion(_ ids: Set<UUID>) {
        elegidas = ids
        seleccionando = true
    }

    private func terminarSeleccion() {
        seleccionando = false
        elegidas = []
    }

    private func alternar(_ id: UUID) {
        if elegidas.remove(id) == nil { elegidas.insert(id) }
    }

    private func mover(_ ids: Set<UUID>, a carpeta: UUID?) {
        for id in ids { almacen.moverConversacion(id: id, a: carpeta) }
    }

    private func accionesMover(_ ids: Set<UUID>, desde actual: UUID??) -> [AccionMenuBrida] {
        [AccionMenuBrida(titulo: TextosZona02a.t("chat.mover.sin-carpeta"), habilitada: actual != .some(nil), abreGrupo: true) { mover(ids, a: nil) }]
            + almacen.carpetas.map { carpeta in
                AccionMenuBrida(titulo: TextosZona02a.t("chat.mover.a", carpeta.nombre), habilitada: actual != .some(carpeta.id)) {
                    mover(ids, a: carpeta.id)
                }
            }
    }

    private func accionesExportar(_ exportar: @escaping (FormatoExportacionHistorial) -> Void) -> [AccionMenuBrida] {
        [AccionMenuBrida(titulo: TextosZona02a.t("chat.menu.como-markdown")) { exportar(.markdown) },
         AccionMenuBrida(titulo: TextosZona02a.t("chat.menu.como-archivo")) { exportar(.json) }]
    }

    private func accionesConversacion(_ item: ConversacionVLM) -> [AccionMenuBrida] {
        [
            AccionMenuBrida(titulo: TextosZona02a.t("chat.renombrar")) { almacen.pedirRenombrado(item.id) },
            AccionMenuBrida(titulo: TextosZona02a.t(item.fijada ? "chat.desfijar" : "chat.fijar")) { almacen.alternarFijacion(item.id) },
            AccionMenuBrida(titulo: TextosZona02a.t("chat.seleccionar")) { empezarSeleccion(elegidas.union([item.id])) },
            AccionMenuBrida(titulo: TextosZona02a.t("comun.abrir-ficha-ventana-separada")) { abrirFicha(item) },
        ] + accionesMover([item.id], desde: .some(item.carpetaID)) + [
            AccionMenuBrida(titulo: TextosZona02a.t("chat.menu.exportar-markdown"), abreGrupo: true) { exportarConversacion(item, formato: .markdown) },
            AccionMenuBrida(titulo: TextosZona02a.t("chat.menu.exportar-archivo")) { exportarConversacion(item, formato: .json) },
            AccionMenuBrida(titulo: TextosZona02a.t("chat.borrar.titulo"), destructiva: true, abreGrupo: true) {
                almacen.conversacionParaBorrar = item.id
            },
        ]
    }

    private func abrirFicha(_ item: ConversacionVLM) {
        let ficha = IdFichaUniversal(tipo: .chat, referencia: item.id.uuidString, titulo: item.titulo)
        guard ficha.valido else { return }
        secciones?.solicitarFicha(ficha)
        openWindow(id: VentanaFichaUniversalScene.id, value: ficha)
    }

    // MARK: - Exportar e importar

    private func exportarConversacion(_ conversacion: ConversacionVLM, formato: FormatoExportacionHistorial) {
        exportarHistorial([conversacion], carpetaNombre: nil, nombre: conversacion.titulo, formato: formato)
    }

    private func exportarCarpeta(_ carpeta: CarpetaConversacionesVLM, formato: FormatoExportacionHistorial) {
        let conversaciones = ExportadorHistorialChatVLM.conversacionesDeCarpeta(carpeta, en: almacen.conversaciones)
        exportarHistorial(conversaciones, carpetaNombre: carpeta.nombre, nombre: carpeta.nombre, formato: formato)
    }

    private func exportarFiltroActual(formato: FormatoExportacionHistorial) {
        let nombre: String
        let carpetaNombre: String?
        switch almacen.filtroCarpeta {
        case .todas: nombre = TextosZona02a.t("chat.exportar.nombre-historial"); carpetaNombre = nil
        case .sinCarpeta: nombre = TextosZona02a.t("chat.exportar.nombre-sin-carpeta"); carpetaNombre = nil
        case .carpeta(let id):
            carpetaNombre = almacen.carpetas.first(where: { $0.id == id })?.nombre
            nombre = carpetaNombre ?? TextosZona02a.t("chat.historial.titulo")
        }
        exportarHistorial(almacen.conversacionesFiltradas, carpetaNombre: carpetaNombre, nombre: nombre, formato: formato)
    }

    private func exportarHistorial(_ conversaciones: [ConversacionVLM],
                                   carpetaNombre: String?,
                                   nombre: String,
                                   formato: FormatoExportacionHistorial) {
        guard let (texto, error) = ExportacionHistorialChatVLM.guardar(conversaciones, carpetaNombre: carpetaNombre, nombre: nombre,
                                                                       formato: formato) else { return }
        mostrarAvisoHistorial(texto, error: error)
    }

    private func importarHistorialJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let valores = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard valores.isRegularFile == true, valores.isSymbolicLink != true,
                  let bytes = valores.fileSize, bytes <= ExportadorHistorialChatVLM.limiteDocumento else {
                mostrarAvisoHistorial(TextosZona02a.t("chat.importar.no-regular", FormatoNumeros.bytes(ExportadorHistorialChatVLM.limiteDocumento)), error: true)
                return
            }
            let datos = try Data(contentsOf: url, options: [.mappedIfSafe])
            guard datos.count <= ExportadorHistorialChatVLM.limiteDocumento else {
                mostrarAvisoHistorial(TextosZona02a.t("chat.importar.limite", FormatoNumeros.bytes(ExportadorHistorialChatVLM.limiteDocumento)), error: true)
                return
            }
            if almacen.importarJSON(datos) {
                mostrarAvisoHistorial(almacen.mensajeHistorial)
                almacen.limpiarMensajeHistorial()
            } else {
                mostrarAvisoHistorial(almacen.mensajeHistorial ?? TextosZona02a.t("chat.importar.error"), error: true)
                almacen.limpiarMensajeHistorial()
            }
        } catch {
            mostrarAvisoHistorial(TextosZona02a.t("chat.importar.error.leer"), error: true)
        }
    }

    private func mostrarAvisoHistorial(_ texto: String?, error: Bool = false) {
        avisoExportacion = texto
        errorAviso = error
    }
}

enum FormatoExportacionHistorial: Equatable { case markdown, json }

/// Pregunta dónde y escribe el archivo, que solo lee la persona.
enum ExportacionHistorialChatVLM {
    /// Lo que hay que decir al acabar; `nil` si se ha cancelado.
    static func guardar(_ conversaciones: [ConversacionVLM], carpetaNombre: String?, nombre: String,
                        formato: FormatoExportacionHistorial) -> (texto: String, error: Bool)? {
        guard !conversaciones.isEmpty else { return (TextosZona02a.t("chat.exportar.sin-conversaciones"), true) }
        let ext = formato == .json ? "json" : "md"
        let contenido: Data
        do {
            switch formato {
            case .json: contenido = try ExportadorHistorialChatVLM.json(conversaciones: conversaciones, carpetaNombre: carpetaNombre)
            case .markdown: contenido = Data(ExportadorHistorialChatVLM.markdown(conversaciones: conversaciones, carpetaNombre: carpetaNombre).utf8)
            }
        } catch {
            return (TextosZona02a.t("chat.exportar.error.preparar"), true)
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .plainText]
        panel.nameFieldStringValue = "\(nombre).\(ext)"
        panel.isExtensionHidden = false
        panel.message = TextosZona02a.t("chat.exportar.panel.mensaje")
        guard panel.runModal() == .OK, let destino = panel.url else { return nil }
        do {
            try contenido.write(to: destino, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destino.path)
            return (TextosZona02a.t("chat.exportar.guardada", destino.lastPathComponent), false)
        } catch {
            return (TextosZona02a.t("chat.exportar.error.guardar"), true)
        }
    }
}

/// Resultado de exportar o importar. Recibe enlaces porque el estado es de la vista que abre
/// la hoja, y la hoja solo se entera de sus cambios si los lee una vista suya.
struct AvisoExportacionHistorial: View {
    @Binding var texto: String?
    @Binding var esError: Bool

    var body: some View {
        if let aviso = texto {
            HStack(spacing: Estilo.espacioControl) {
                Text(aviso).font(Estilo.ayuda)
                    .foregroundStyle(esError ? Estilo.estadoError : Estilo.estadoActivo)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(TextosZona02a.t("comun.cerrar")) { texto = nil }
                    .buttonStyle(EstiloBotonPlanoBrida(margen: -2)).foregroundStyle(Estilo.textoSecundario)
            }
            .padding(.horizontal, Estilo.espacioTarjeta)
            .accessibilityElement(children: .contain)
        }
    }
}

/// Mantiene la lectura del almacén dentro de un `body` propio al presentarse
/// dentro de la capa `AnyView` de `.hojaBrida`.
private struct ContenidoConversacionesHistorial<Fila: View, EstadoVacio: View>: View {
    @Bindable var almacen: AlmacenChatVLM
    let filaConversacion: (ConversacionVLM) -> Fila
    let estadoVacio: () -> EstadoVacio

    /// Por significado manda el parecido: las fechas romperían ese orden.
    private var grupos: [GrupoHistorialChat] {
        almacen.busquedaPorSignificadoActiva
            ? [GrupoHistorialChat(id: .resultados, conversaciones: almacen.conversacionesFiltradas)]
            : GrupoHistorialChat.agrupar(almacen.conversacionesFiltradas)
    }

    @ViewBuilder
    var body: some View {
        if almacen.buscandoPorSignificado {
            VStack(spacing: Estilo.espacioControl) {
                OrbesPensamiento(activo: true)
                Text(TextosZona02a.t("chat.buscando-significado")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
        } else if almacen.estado == .cargando {
            VStack(spacing: Estilo.espacioControl) {
                OrbesPensamiento(activo: true)
                Text(TextosZona02a.t("chat.cargando-historial")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
        } else if almacen.conversacionesFiltradas.isEmpty {
            estadoVacio()
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(grupos) { grupo in
                        if let titulo = grupo.titulo {
                            Text(titulo).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, grupo.id == grupos.first?.id ? 0 : Estilo.espacioTarjeta)
                                .padding(.bottom, Estilo.espacioMicro)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(grupo.conversaciones) { filaConversacion($0) }
                    }
                }
                .padding(.horizontal, Estilo.espacioTarjeta)
            }
            .barrasBrida()
        }
    }
}

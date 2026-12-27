//
//  VistaDescubrirX.swift — novedades de lo que sigue la persona, y un buscador de X
//
//  Arriba, la caja para buscar en X. Debajo, lo que Brida ha encontrado, agrupado por el interés que lo trae, o los
//  resultados de esa búsqueda. Nada se guarda sin un clic.
//

import GestorModelosCore
import SwiftUI

struct VistaDescubrirX: View {
    let modelo: ModeloX
    @Bindable var descubridor: DescubridorX
    let alEntrar: () -> Void
    let alVerGuardada: (UUID) -> Void
    var alVerEnlaces: () -> Void = {}
    @State private var viendoIntereses = false
    @FocusState private var foco: String?
    @State private var filaActiva: String?
    @Environment(\.desplazadorFocoFilas) private var desplazador

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            buscador
            if descubridor.busqueda == .ninguna {
                novedades
            } else {
                VistaLecturaX(modelo: modelo, descubridor: descubridor, alEntrar: alEntrar, alVerGuardada: alVerGuardada)
            }
        }
        .frame(maxWidth: MedidasListaX.ancho, alignment: .leading)
        .task { await descubridor.cargar() }
        .task(id: descubridor.novedades?.buscando) { await descubridor.seguirBuscando() }
        .onAppear { AvisosX.compartidos.viendoDescubrir = true }
        .onDisappear {
            AvisosX.compartidos.viendoDescubrir = false
            Task { await descubridor.darPorVistas() }
        }
        .hojaBrida(isPresented: $viendoIntereses, titulo: TextosZona02e.t("x.intereses"), anchoMaximo: 520) {
            HojaInteresesX(descubridor: descubridor) { viendoIntereses = false }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("descubrir-x")
    }

    private var buscador: some View {
        HStack(spacing: Estilo.espacioControl) {
            CampoTextoBrida(TextosZona02e.t("x.descubrir.campo"), texto: $descubridor.texto).onSubmit(descubridor.buscarEnX)
            MenuBrida(TextosZona02e.t("x.orden"),
                      opciones: [(true, TextosZona02e.t("x.descubrir.recientes")), (false, TextosZona02e.t("x.descubrir.destacadas"))],
                      seleccion: $descubridor.recientes, mostrarEtiqueta: false)
                .onChange(of: descubridor.recientes) { if case .buscar = descubridor.busqueda.peticion { descubridor.buscarEnX() } }
            Button(TextosZona02e.t("x.descubrir.buscar"), action: descubridor.buscarEnX)
                .buttonStyle(.bridaPrimario)
                .disabled(PeticionX.escrita(descubridor.texto, recientes: descubridor.recientes) == nil)
        }
    }

    // MARK: - Novedades

    @ViewBuilder
    private var novedades: some View {
        if let leidas = descubridor.novedades {
            cabecera(leidas)
            if let causa = descubridor.causa {
                Text(causa).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError).fixedSize(horizontal: false, vertical: true)
            }
            if !leidas.activo {
                EstadoSinDatos(titulo: TextosZona02e.t("x.descubrir.apagado"), causa: TextosZona02e.t("x.descubrir.apagado-causa"), esError: false,
                               accion: TextosZona02e.t("x.descubrir.encender"),
                               refrescar: { Task { await descubridor.activar(true) } }, icono: .buscar)
                    .centrado()
            } else if descubridor.grupos.isEmpty {
                vacio(leidas)
            } else {
                lista
            }
        } else if let causa = descubridor.causa {
            EstadoSinDatos(titulo: TextosZona02e.t("x.descubrir.fallo"), causa: causa, esError: true) { Task { await descubridor.cargar() } }
                .centrado()
        } else {
            EstadoCargando(seccion: TextosZona02e.t("x.descubrir.cargando"))
        }
    }

    private func cabecera(_ leidas: DescubiertoX) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            FlujoBrida(espacio: Estilo.espacioControl) {
                Text(Self.segun(leidas.intereses)).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                    .frame(minHeight: Estilo.altoControl)
                Button(TextosZona02e.t("x.intereses.menu")) { viendoIntereses = true }.buttonStyle(.bridaSecundario)
                if leidas.activo {
                    Button(TextosZona02e.t("x.descubrir.actualizar")) { Task { await descubridor.buscarNovedades() } }
                        .buttonStyle(.bridaSecundario)
                        .disabled(leidas.buscando || leidas.intereses.isEmpty)
                }
                if leidas.buscando {
                    InsigniaBrida(TextosZona02e.t("x.descubrir.buscando"), tono: .trabajando)
                } else if let cuando = FormatoNumeros.parsearFecha(leidas.actualizado) {
                    Text(TextosZona02e.t("x.descubrir.actualizado", FormatoNumeros.fecha(cuando)))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
            }
            // Lo que dice el servicio y lo que falló: una línea, sin tapar lo encontrado.
            ForEach([leidas.aviso, leidas.sin_respuesta.isEmpty ? nil
                        : TextosZona02e.t("x.descubrir.sin-respuesta", FormatoNumeros.unirFrases(leidas.sin_respuesta))].compactMap(\.self), id: \.self) { linea in
                Text(linea).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static func segun(_ intereses: [DescubiertoX.Interes]) -> String {
        let nombres = intereses.prefix(3).map(\.nombre)
        guard !nombres.isEmpty else { return TextosZona02e.t("x.intereses.ninguno") }
        let resto = intereses.count - nombres.count
        let dichos = nombres.joined(separator: ", ")
        return resto == 0 ? TextosZona02e.t("x.intereses.segun", dichos) : TextosZona02e.t("x.intereses.segun-mas", dichos, FormatoNumeros.entero(resto))
    }

    @ViewBuilder
    private func vacio(_ leidas: DescubiertoX) -> some View {
        if leidas.buscando {
            InsigniaBrida(TextosZona02e.t("x.descubrir.buscando"), tono: .trabajando).frame(maxWidth: .infinity, minHeight: 200)
        } else if leidas.intereses.isEmpty {
            EstadoSinDatos(titulo: TextosZona02e.t("x.descubrir.sin-intereses"), causa: TextosZona02e.t("x.descubrir.sin-intereses-causa"), esError: false,
                           accion: TextosZona02e.t("x.intereses.anadir")) { viendoIntereses = true }
                .centrado()
        } else {
            EstadoSinDatos(titulo: TextosZona02e.t("x.descubrir.nada"), causa: TextosZona02e.t("x.descubrir.nada-causa"), esError: false,
                           accion: TextosZona02e.t("x.descubrir.actualizar")) { Task { await descubridor.buscarNovedades() } }
                .centrado()
        }
    }

    private enum Renglon {
        case grupo(DescubridorX.Grupo)
        case hallazgo(DescubiertoX.Hallazgo)

        var id: String {
            switch self {
            case let .grupo(grupo): "grupo-\(grupo.id)"
            case let .hallazgo(hallazgo): hallazgo.id
            }
        }
    }

    private var lista: some View {
        let renglones = descubridor.grupos.flatMap { [Renglon.grupo($0)] + $0.hallazgos.map(Renglon.hallazgo) }
        let orden = descubridor.grupos.flatMap(\.hallazgos).map(\.id)
        return FilasRecicladas(renglones, id: \.id, altoEstimado: 84) { renglon, sitio in
            switch renglon {
            case let .grupo(grupo): cabeceraGrupo(grupo, primera: sitio == 0)
            case let .hallazgo(hallazgo): fila(hallazgo, orden)
            }
        }
        .focusSection()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lista-novedades-x")
    }

    private func cabeceraGrupo(_ grupo: DescubridorX.Grupo, primera: Bool) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(verbatim: grupo.interes ?? TextosZona02e.t("x.descubrir.guardado")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                Text(FormatoNumeros.entero(grupo.hallazgos.count))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
            }
            .padding(.horizontal, Estilo.espacioControl)
            ReglaBrida()
        }
        .padding(.top, primera ? 0 : Estilo.espacioSeccion)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func fila(_ hallazgo: DescubiertoX.Hallazgo, _ orden: [String]) -> some View {
        FilaDescubiertaX(id: hallazgo.id, nueva: hallazgo.nuevo, guardada: guardada(hallazgo), foco: $foco, acciones: acciones(hallazgo),
                         etiqueta: [hallazgo.titulo, detalle(hallazgo)].joined(separator: ". "),
                         alAbrir: { modelo.abrirEnlace(hallazgo.enlace) }, alGuardar: { guardar(hallazgo) }, alMover: { mover($0, orden) }) {
            Text(verbatim: hallazgo.titulo).font(Estilo.valorTarjeta).foregroundStyle(Estilo.texto).lineLimit(2).multilineTextAlignment(.leading)
            if let descripcion = hallazgo.descripcion, !descripcion.isEmpty {
                Text(verbatim: descripcion).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).lineLimit(2).multilineTextAlignment(.leading)
            }
            Text(detalle(hallazgo)).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit().lineLimit(1)
        }
    }

    private func mover(_ direccion: DireccionNavegacionFilas, _ orden: [String]) -> Bool {
        let indices = Dictionary(orden.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { una, _ in una })
        return NavegacionFilasBrida.mover(direccion, desde: foco ?? filaActiva, ids: orden, indicesPorID: indices, columnas: 1,
                                          foco: $foco, activa: &filaActiva, desplazador: desplazador)
    }

    private func detalle(_ hallazgo: DescubiertoX.Hallazgo) -> String {
        [TextosZona02e.t("x.descubrir.clase.\(hallazgo.clase.rawValue)"), hallazgo.fuente,
         hallazgo.datos?.estrellas.map { ModeloX.cuantas("x.ficha.estrellas", $0) },
         hallazgo.datos?.descargas.map { TextosZona02e.t("x.descubrir.descargas", FormatoNumeros.entero($0)) },
         hallazgo.datos?.lenguaje, FormatoNumeros.parsearFecha(hallazgo.fecha).map { FormatoNumeros.dia($0) }].compactMap(\.self).joined(separator: " · ")
    }

    private func acciones(_ hallazgo: DescubiertoX.Hallazgo) -> [AccionMenuBrida] {
        var acciones = [
            AccionMenuBrida(titulo: TextosZona02d.t("comun.abrir")) { modelo.abrirEnlace(hallazgo.enlace) },
            AccionMenuBrida(titulo: TextosZona02e.t("x.recursos.copiar")) {
                modelo.copiar(hallazgo.enlace.absoluteString, dicho: TextosZona02e.t("x.recursos.copiado"))
            },
            AccionMenuBrida(titulo: TextosZona02e.t("x.descubrir.que-dicen")) {
                descubridor.texto = hallazgo.titulo
                descubridor.buscarEnX()
            },
        ]
        if hallazgo.guardado {
            // Una publicación guardada se quita desde su ficha, con las demás.
            if hallazgo.clase != .publicacion || !guardada(hallazgo) {
                acciones.append(AccionMenuBrida(titulo: TextosZona02d.t("comun.quitar"), abreGrupo: true) { Task { _ = await descubridor.soltar(hallazgo) } })
            }
        } else {
            acciones += [
                AccionMenuBrida(titulo: TextosZona02e.t("x.descubrir.no-interesa"), abreGrupo: true) {
                    Task { if await descubridor.descartar(hallazgo) { modelo.confirmar(TextosZona02e.t("x.descubrir.descartada")) } }
                },
                AccionMenuBrida(titulo: TextosZona02e.t("x.intereses.silenciar", hallazgo.interes)) {
                    Task {
                        if await descubridor.silenciar(hallazgo.interes) {
                            modelo.confirmar(TextosZona02e.t("x.intereses.silenciado-aviso", hallazgo.interes))
                        }
                    }
                },
            ]
        }
        return acciones
    }

    /// Una publicación puede haberse quitado desde su ficha: manda lo que hay en la lista.
    private func guardada(_ hallazgo: DescubiertoX.Hallazgo) -> Bool {
        hallazgo.clase == .publicacion ? modelo.guardada(hallazgo.enlace) != nil : hallazgo.guardado
    }

    /// Una publicación de X se guarda con las demás; lo otro, en Repositorios y enlaces. Si ya lo está, lleva allí.
    private func guardar(_ hallazgo: DescubiertoX.Hallazgo) {
        if guardada(hallazgo) { return ver(hallazgo) }
        Task {
            if hallazgo.guardado { return await modelo.guardarEnlaces(de: hallazgo.enlace.absoluteString) }
            if await descubridor.guardar(hallazgo), hallazgo.clase == .publicacion {
                await modelo.guardarEnlaces(de: hallazgo.enlace.absoluteString)
            }
        }
    }

    private func ver(_ hallazgo: DescubiertoX.Hallazgo) {
        guard hallazgo.clase == .publicacion else { return alVerEnlaces() }
        if let suya = modelo.guardada(hallazgo.enlace) { alVerGuardada(suya) }
    }
}

/// Una fila de Descubrir: pulsarla abre su página; «Guardar» y el menú van fuera de su etiqueta.
struct FilaDescubiertaX<Contenido: View>: View {
    let id: String
    var nueva = false
    let guardada: Bool
    let foco: FocusState<String?>.Binding
    let acciones: [AccionMenuBrida]
    let etiqueta: String
    let alAbrir: () -> Void
    let alGuardar: () -> Void
    let alMover: (DireccionNavegacionFilas) -> Bool
    @ViewBuilder let contenido: Contenido

    @State private var encima = false
    private static var lateral: CGFloat { 132 }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: alAbrir) {
                HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
                    Circle().fill(nueva ? Estilo.acento : .clear).frame(width: 6, height: 6)
                        .frame(width: MedidasListaX.margen, height: MedidasListaX.margen)
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) { contenido }
                        .frame(maxWidth: MedidasListaX.texto, alignment: .leading)
                    Spacer(minLength: 0)
                    Color.clear.frame(width: Self.lateral, height: MedidasListaX.altoAcciones)
                }
                .padding(.vertical, Estilo.espacioGrupo)
                .padding(.horizontal, Estilo.espacioControl)
                .fondoDeFila(encima)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(FocoBotonFilaBrida(foco: foco, fila: id, abrir: alAbrir, volver: {}, mover: alMover, espacio: alGuardar))
            .overlay(alignment: .topTrailing) {
                HStack(spacing: Estilo.espacioMicro) {
                    Button(TextosZona02e.t(guardada ? "x.descubrir.guardada" : "x.descubrir.guardar"), action: alGuardar)
                        .buttonStyle(.bridaSecundario)
                        .accessibilityAddTraits(guardada ? [.isSelected] : [])
                    MenuAccionesBrida(TextosZona02e.t("x.fila.acciones"), acciones: acciones, estiloIconoFila: true,
                                      iconoSiempreVisible: true, alinearMenuDerecha: true, icono: .masAcciones)
                }
                .padding(.trailing, Estilo.espacioControl)
                .padding(.top, Estilo.espacioControl)
            }
            .onHover { encima = $0 }
            .menuContextualBrida(acciones)
            .anilloFocoFilaBrida(id: id, foco: foco)
            .accessibilityLabel(nueva ? TextosZona02e.t("x.descubrir.nueva", etiqueta) : etiqueta)
            .accessibilityHint(TextosZona02e.t("x.descubrir.abre-fuera"))
            ReglaBrida()
        }
    }
}

//
//  VistaX.swift — sección X: lo guardado en este Mac y el navegador de X con sesión propia
//
//  Solo se guarda lo que la persona pide: una publicación, un enlace copiado o todos sus marcadores.
//  La vista pinta el estado del modelo y del importador; no decide qué se guarda.
//

import AppKit
import GestorModelosCore
import SwiftUI

struct VistaX: View {
    enum Modo: String, CaseIterable, Sendable {
        case guardados
        case enlaces
        case descubrir
        case navegador
    }

    @State var modelo = ModeloX(porSignificado: ModeloX.enElServicio)
    @State private var sesion = SesionWebX.compartida
    private let drenaje = DrenajeBuzonX.compartido
    private let analizador = AnalizadorGuardadosX.compartido
    var importador = ImportadorMarcadoresX.compartido
    @State var chat = ChatGuardadosX.compartido
    var descubridor = DescubridorX.compartido
    @State private var viendoCategorias = false
    @State private var categoriaEnEdicion: UUID?
    @State private var organizando = false
    @State private var organizador = OrganizadorCategoriasX()
    @State private var moviendo = false
    /// Las que se están etiquetando; `nil` si ninguna.
    @State private var etiquetando: Etiquetando?
    /// Se abrió la página de entrar para traer los marcadores: en cuanto haya sesión, se traen.
    @State private var trasEntrar = false
    private let captura = CapturaAlVueloX.compartida
    private let completador = CompletadorX.compartido
    /// Las quitadas que no vuelven al traer los marcadores; solo se ofrece dejarlas volver si hay alguna.
    @State private var quitadas = 0
    private let sincronizador = SincronizadorMarcadoresX.compartido
    /// `--x=navegador` (solo capturas) abre directamente el navegador, con la muestra local de pruebas.
    @State var modo: Modo = ArgumentosCaptura.valor("x").flatMap(Modo.init(rawValue:)) ?? .guardados
    /// `--barra=plegada` (solo capturas) pliega también la barra de filtros, como la variante «barra-plegada».
    @State private var barraPlegada = ArgumentosCaptura.barraPlegada()
    @State private var vistaTabla: ModoVistaBrida = .lista
    @State private var confirmarCierre = false
    @Environment(EstadoSecciones.self) private var secciones

    private struct Etiquetando: Identifiable {
        let ids: Set<UUID>
        var id: Set<UUID> { ids }
    }

    /// El distintivo «Datos de demostración» solo aparece cuando hay semilla de capturas.
    private var esDemostracion: Bool {
        #if BRIDA_CAPTURAS
        return SemillaMarcadoresX.escenario() != nil
        #else
        return false
        #endif
    }

    var body: some View {
        Group {
            switch modo {
            case .guardados, .enlaces, .descubrir:
                ContenedorSeccion {
                    VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                        FlujoBrida(espacio: Estilo.espacioControl) {
                            selectorModo
                            accionesGuardados
                        }
                        VistaImportacionX(importador: importador, alVerFuera: verFueraDeX, alEntrar: entrarEnX)
                        if let aviso = drenaje.aviso {
                            VistaAvisoBuzonX(titulo: drenaje.tituloAviso, causa: aviso, alCerrar: drenaje.descartarAviso)
                        }
                        if modelo.fase == .listo, modo != .descubrir {
                            let marcando = !modelo.seleccion.isEmpty && modo == .guardados
                            // Las marcadas ocupan el sitio de los filtros. Si no caben en su alto, la cabecera crece: nunca tapan la lista.
                            ZStack(alignment: .topLeading) {
                                barraFiltros.opacity(marcando ? 0 : 1).disabled(marcando).accessibilityHidden(marcando)
                                if marcando { barraSeleccion }
                            }
                        }
                    }
                } contenido: {
                    if modo == .descubrir {
                        VistaDescubrirX(modelo: modelo, descubridor: descubridor, alEntrar: {
                            sesion.volverAEntrar()
                            modo = .navegador
                        }, alVerGuardada: { id in
                            modo = .guardados
                            modelo.abrir(id)
                        }, alVerEnlaces: { modo = .enlaces })
                    } else if modo == .enlaces, modelo.fase == .listo || modelo.fase == .vacio && hayGuardadoEnDescubrir {
                        VistaEnlacesX(modelo: modelo, descubridor: descubridor) { id in
                            modo = .guardados
                            modelo.abrir(id)
                        }
                    } else {
                        VistaXGuardados(modelo: modelo, analizador: analizador, alTraerMarcadores: traerMarcadores,
                                        alPreguntar: { chat.abrir(sobre: modelo) },
                                        alEditarCategoria: { abrirCategorias($0) },
                                        alOrganizar: { organizando = true }, alEtiquetar: { etiquetando = Etiquetando(ids: $0) },
                                        trayendo: importador.enMarcha)
                    }
                }
                .inspectorAdaptativo(abierto: $chat.abierto, medidas: .chat) {
                    PanelChatGuardadosX(modelo: modelo, chat: chat)
                }
                .avisoFlotanteX(modelo.aviso, alRecuperar: { Task { await modelo.recuperarQuitadas() } })
            case .navegador:
                navegador
            }
        }
        .cabeceraBrida(subtitulo: TextosZona02d.t("x.subtitulo"),
                       demostracion: esDemostracion)
        .task {
            await LecturaAlEntrar.leer(modelo) { await modelo.cargar() }
            if !esDemostracion, !ArgumentosCaptura.esCaptura { await descubridor.cargar() }
            #if BRIDA_CAPTURAS
            // Solo capturas (`--semilla-x`): el escenario sintético sustituye lo leído.
            if let escenario = SemillaMarcadoresX.escenario() {
                modelo.semillarCaptura(escenario)
            }
            #endif
            // Lo que se leyó con la sección cerrada también se reparte.
            if !esDemostracion, !ArgumentosCaptura.esCaptura { organizarSolas() }
        }
        .onAppear {
            sesion.alRecibirCaptura = { datos in
                Task {
                    await modelo.recibirCaptura(datos, admiteMarcadas: captura.activa)
                    analizador.solicitar()
                }
            }
            analizador.alLeerVarias = {
                await modelo.cargar()
                await organizarSiToca()
            }
        }
        .onDisappear { analizador.alLeerVarias = nil }
        .onChange(of: secciones.solicitudControlUI, initial: true) { _, pedido in
            guard let pedido, pedido.seccion == "x" else { return }
            if pedido.pestana == "navegador", let valor = pedido.consulta,
               let url = URL(string: valor) {
                modo = .navegador
                sesion.navegarAlCompositor(url)
            } else if pedido.pestana == "marcadores" {
                traerMarcadores()
            } else if pedido.pestana == "guardado", let id = pedido.consulta.flatMap(UUID.init(uuidString:)) {
                modo = .guardados
                modelo.abrir(id)
            } else if let elegido = pedido.pestana.flatMap(Modo.init(rawValue:)) {
                modo = elegido
            }
            secciones.consumirControl(pedido.id)
        }
        .onChange(of: modo, initial: true) { _, modo in chat.descubridor = modo == .descubrir ? descubridor : nil }
        .onChange(of: drenaje.pasadasConGuardados) { Task { await modelo.cargar() } }
        .onChange(of: completador.cambios) {
            analizador.solicitar()
            Task { await modelo.cargar() }
        }
        // X puede entrar sin cambiar de página: se mira si ya hay sesión en vez de esperar a que lo diga.
        .task(id: trasEntrar) {
            while trasEntrar {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                if await sesion.haySesion() {
                    trasEntrar = false
                    importador.descartar()
                    importador.empezar()
                    if modo != .navegador { sesion.apartar() }
                }
            }
        }
        .onChange(of: importador.estado) { _, estado in
            if estado == .terminado(.sinSesion), modo == .navegador { trasEntrar = true }
        }
        .onChange(of: importador.pasadas) {
            Task { await modelo.cargar() }
        }
        // Mientras se traen, lo que va llegando se ve llegar.
        .task(id: importador.enMarcha) {
            var vistas = importador.cuenta.nuevas, espera = Duration.seconds(2)
            while importador.enMarcha {
                do { try await Task.sleep(for: espera) } catch { return }
                if importador.cuenta.nuevas != vistas {
                    vistas = importador.cuenta.nuevas
                    // Con miles guardadas, volver a leerlas ocupa una parte pequeña del tiempo.
                    espera = max(.seconds(2), await ContinuousClock().measure { await modelo.cargar() } * 10)
                }
            }
        }
        .task(id: modelo.consulta) {
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            await modelo.buscarPorSignificado()
        }
        .task(id: modelo.elementos.count) {
            quitadas = await modelo.quitadas()
            guard !esDemostracion, !ArgumentosCaptura.esCaptura else { return }
            completador.completar(modelo.elementos)
        }
        .onChange(of: analizador.leyendo) { _, leyendo in if !leyendo { organizarSolas() } }
        .onChange(of: modelo.identificadores, initial: true) { _, ids in sesion.guardadas = ids }
        .onChange(of: analizador.cambios) { Task { await modelo.cargar() } }
        .alActualizarBrida("x") { Task { await modelo.cargar() } }
        .hojaBrida(isPresented: $viendoCategorias, titulo: TextosZona02e.t("x.categorias"), anchoMaximo: 640) {
            HojaCategoriasX(modelo: modelo, enEdicion: categoriaEnEdicion)
        }
        .hojaBrida(isPresented: $organizando, titulo: TextosZona02e.t("x.organizar"), anchoMaximo: 640) {
            HojaOrganizarX(modelo: modelo, analizador: analizador, organizador: organizador) { organizando = false }
        }
        .hojaBrida(isPresented: $moviendo, titulo: TextosZona02e.t("x.coleccion.mover-a"), anchoMaximo: 420) {
            HojaMoverX(modelo: modelo, ids: modelo.seleccion) { moviendo = false }
        }
        .hojaBrida(item: $etiquetando, titulo: TextosZona02e.t("x.etiquetas"), anchoMaximo: 460) { suyas in
            HojaEtiquetasX(modelo: modelo, ids: suyas.ids) { etiquetando = nil }
        }
        .dialogoBrida(
            TextosZona02d.t("x.cerrar-sesion"),
            isPresented: $confirmarCierre,
            mensaje: TextosZona02d.t("x.cerrar-sesion.mensaje"),
            confirmar: AccionDialogoBrida(titulo: TextosZona02d.t("x.cerrar-sesion.titulo"), destructiva: true) {
                Task { await sesion.cerrarSesion() }
            }
        )
    }

    private func abrirCategorias(_ id: UUID? = nil) {
        categoriaEnEdicion = id
        viendoCategorias = true
    }

    /// La primera vez se ve el navegador, porque puede haber que entrar en X. Después, lo nuevo se trae sin salir de aquí.
    private func traerMarcadores() {
        importador.empezar()
        if sincronizador.estrenado, modo != .navegador { sesion.apartar() } else { modo = .navegador }
    }

    private func entrarEnX() {
        importador.descartar()
        sesion.volverAEntrar()
        modo = .navegador
        trasEntrar = true
    }

    /// Con bastantes sin categoría y el modelo libre, las crea sin que nadie lo pida. Se deshace con ⌘Z.
    private func organizarSolas() {
        Task { await organizarSiToca() }
    }

    private func organizarSiToca() async {
        guard !esDemostracion, organizador.toca(para: modelo) else { return }
        let nuevas = await organizador.organizarSolas(modelo, con: analizador)
        if nuevas > 0 { modelo.confirmar(ModeloX.cuantas("x.organizar.solas-hechas", nuevas)) }
    }

    private func verFueraDeX() {
        importador.descartar()
        modelo.consulta = ""
        modelo.filtros = FiltrosX()
        modelo.filtros.soloFueraDeX = true
        modo = .guardados
    }

    private var hayGuardadoEnDescubrir: Bool { descubridor.novedades?.hallazgos.contains { $0.guardado && $0.clase != .publicacion } == true }

    private var accionesGuardados: some View {
        HStack(spacing: Estilo.espacioControl) {
            // Con la lista vacía, este botón ya está en medio de la pantalla.
            if modelo.fase != .vacio, modo != .descubrir {
                Button(TextosZona02e.t(sincronizador.estrenado ? "x.marcadores.traer-nuevo" : "x.marcadores.traer"), action: traerMarcadores)
                    .buttonStyle(EstiloBotonBrida(tipo: sincronizador.estrenado ? .secundario : .primario))
                    .tooltipBrida(TextosZona02e.t("x.marcadores.ayuda"))
                    .disabled(importador.enMarcha)
            }
            if modelo.fase == .listo || modo == .descubrir, !chat.abierto {
                Button(TextosZona02e.t("x.chat.preguntar")) { chat.abrir(sobre: modelo) }
                    .buttonStyle(.bridaSecundario)
                    .tooltipBrida(TextosZona02e.t("x.chat.preguntar-ayuda"))
            }
            MenuAccionesBrida(TextosZona02e.t("x.mas"), acciones: masAcciones, icono: .masAcciones)
            if let ultima = importador.ultima, !importador.enMarcha, !chat.abierto, modo != .descubrir {
                Text(TextosZona02e.t("x.marcadores.ultima", FormatoNumeros.fecha(ultima)))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
        }
    }

    private var masAcciones: [AccionMenuBrida] {
        var acciones = [AccionMenuBrida(titulo: TextosZona02e.t("x.enlaces.guardar")) {
            let texto = NSPasteboard.general.string(forType: .string) ?? ""
            Task {
                await modelo.guardarEnlaces(de: texto)
                analizador.solicitar()
            }
        }]
        if modelo.fase == .listo {
            acciones += [AccionMenuBrida(titulo: TextosZona02e.t("x.categorias.menu")) { abrirCategorias() },
                         AccionMenuBrida(titulo: TextosZona02e.t("x.organizar.menu")) { organizando = true }]
            let visibles = modelo.filtrados
            acciones.append(AccionMenuBrida(titulo: TextosZona02e.t("x.enlaces.copiar"), habilitada: !visibles.isEmpty, abreGrupo: true) {
                modelo.copiarEnlaces(de: Set(visibles.map(\.id)))
            })
            acciones += exportaciones(visibles)
        }
        // Lo que Brida hace sola, y cómo apagarlo.
        acciones += [
            AccionMenuBrida(titulo: TextosZona02e.t("x.al-vuelo"), marcada: captura.activa, abreGrupo: true) { captura.activa.toggle() },
            AccionMenuBrida(titulo: TextosZona02e.t("x.organizar.solas"), marcada: organizador.solas) { organizador.solas.toggle() },
        ]
        acciones.append(AccionMenuBrida(titulo: TextosZona02e.t("x.completar.solas"), marcada: completador.activo) { completador.activo.toggle() })
        if sincronizador.estrenado {
            acciones.append(AccionMenuBrida(titulo: TextosZona02e.t("x.marcadores.solos"), marcada: sincronizador.activo) {
                sincronizador.activo.toggle()
            })
        }
        if sincronizador.estrenado {
            acciones.append(AccionMenuBrida(titulo: TextosZona02e.t("x.fuera.comprobar"), habilitada: !importador.enMarcha, abreGrupo: true) {
                importador.empezar(entera: true)
                sesion.apartar()
            })
        }
        if quitadas > 0 {
            acciones.append(AccionMenuBrida(titulo: ModeloX.cuantas("x.quitadas.volver", quitadas), abreGrupo: true) {
                Task {
                    if let causa = await modelo.dejarVolverQuitadas() { modelo.avisar(causa) } else {
                        quitadas = 0
                        modelo.confirmar(TextosZona02e.t("x.quitadas.volveran"))
                    }
                }
            })
        }
        return acciones
    }

    private func exportaciones(_ elementos: [ElementoX]) -> [AccionMenuBrida] {
        ExportacionX.allCases.map { formato in
            AccionMenuBrida(titulo: TextosZona02e.t("x.exportar.\(formato.rawValue)"), habilitada: !elementos.isEmpty) {
                modelo.exportar(elementos, como: formato)
            }
        }
    }

    /// Lo que se puede hacer con las marcadas; ocupa el sitio de los filtros mientras haya alguna.
    private var barraSeleccion: some View {
        let ids = modelo.seleccion
        return FlujoBrida(espacio: Estilo.espacioControl) {
            Text(ModeloX.cuantas("x.seleccion", ids.count))
                .font(Estilo.mono(12)).foregroundStyle(Estilo.texto).monospacedDigit()
                .frame(minHeight: Estilo.altoControl)
            Button(TextosZona02e.t("x.etiquetas.menu")) { etiquetando = Etiquetando(ids: ids) }
            MenuAccionesBrida(TextosZona02e.t("x.categoria"), acciones: modelo.categorias.map { categoria in
                let dentro = ids.allSatisfy { modelo.categoriasDe[$0]?.contains(categoria.id) == true }
                return AccionMenuBrida(titulo: categoria.titulo, marcada: dentro) {
                    Task { await modelo.poner(ids, en: categoria.id, !dentro).map(modelo.avisar) }
                }
            })
            .disabled(modelo.categorias.isEmpty)
            MenuAccionesBrida(TextosZona02e.t("x.mas"), acciones: masDeMarcadas(ids))
            Button(TextosZona02d.t("comun.quitar")) { Task { await modelo.quitar(ids) } }
                .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
            Button(TextosZona02e.t("x.seleccion.hecho")) { modelo.seleccion = [] }
        }
        .buttonStyle(.bridaSecundario)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("seleccion-guardados-x")
    }

    private func masDeMarcadas(_ ids: Set<UUID>) -> [AccionMenuBrida] {
        let destacadas = modelo.elementos.filter { ids.contains($0.id) }.allSatisfy { $0.marcador?.favorita == true }
        return [
            AccionMenuBrida(titulo: TextosZona02e.t("x.seleccion.todas"), habilitada: ids.count < modelo.filtrados.count) {
                modelo.seleccion = Set(modelo.filtrados.map(\.id))
            },
            AccionMenuBrida(titulo: TextosZona02e.t(destacadas ? "x.favorita.quitar" : "x.favorita.poner"), abreGrupo: true) {
                Task { await modelo.destacar(ids, !destacadas).map(modelo.avisar) }
            },
            AccionMenuBrida(titulo: TextosZona02e.t("x.coleccion.mover-a")) { moviendo = true },
            AccionMenuBrida(titulo: TextosZona02e.t("x.enlaces.copiar"), abreGrupo: true) { modelo.copiarEnlaces(de: ids) },
        ] + exportaciones(modelo.filtrados.filter { ids.contains($0.id) })
    }

    private var selectorModo: some View {
        SelectorBrida(
            opciones: [(valor: Modo.guardados, titulo: TextosZona02d.t("x.modo.guardados")),
                       (valor: Modo.enlaces, titulo: TextosZona02e.t("x.modo.enlaces")),
                       (valor: Modo.descubrir, titulo: descubridor.nuevas > 0
                           ? TextosZona02e.t("x.modo.descubrir-nuevas", FormatoNumeros.entero(descubridor.nuevas)) : TextosZona02e.t("x.modo.descubrir")),
                       (valor: Modo.navegador, titulo: TextosZona02d.t("x.modo.navegador"))],
            seleccion: $modo,
            etiquetaAccesible: TextosZona02d.t("x.vista")
        )
    }

    /// El visor WebKit necesita toda la altura: no va dentro del desplazamiento de la sección.
    private var navegador: some View {
        VStack(alignment: .leading, spacing: 0) {
            selectorModo
                .padding(.horizontal, Estilo.espacioMargen)
                .padding(.bottom, Estilo.espacioGrupo)
            ReglaBrida()
            VistaXNavegador(sesion: sesion, modelo: modelo, importador: importador,
                            alTraerMarcadores: traerMarcadores, alVerGuardados: { modo = .guardados },
                            alVer: { id in
                                modo = .guardados
                                modelo.abrir(id)
                            },
                            alCerrarSesion: { confirmarCierre = true })
                .padding(.horizontal, Estilo.espacioMargen)
                .padding(.vertical, Estilo.espacioTarjeta)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var barraFiltros: some View {
        BarraFiltrosBrida(
            consulta: Bindable(modelo).consulta,
            indicacion: TextosZona02d.t("x.buscar"),
            seccion: "X",
            activos: filtrosActivos,
            vista: $vistaTabla,
            recuento: filtroActivo ? TextosZona02d.t("x.recuento",
                                                      "\(FormatoNumeros.entero(modelo.filtrados.count))",
                                                      "\(FormatoNumeros.entero(modelo.elementos.count))") : "",
            plegada: $barraPlegada,
            mostrarVista: false,
            limpiar: { modelo.filtros = FiltrosX() }
        ) {
            MenuBrida(TextosZona02e.t("x.orden"), opciones: OrdenX.allCases.map { ($0, $0.titulo) }, seleccion: Bindable(modelo).orden)
            if modo == .guardados {
                MenuBrida(TextosZona02e.t("x.agrupar"),
                          opciones: ModeloX.Agrupacion.allCases.map { ($0, Self.titulo($0)) },
                          seleccion: Bindable(modelo).agrupacion)
            }
            Button { modelo.filtros.soloFavoritas.toggle() } label: {
                RotuloFavoritasX(activas: modelo.filtros.soloFavoritas)
            }
            .buttonStyle(.bridaSecundario)
            .tooltipBrida(TextosZona02e.t("x.favoritas"))
            .accessibilityLabel(TextosZona02e.t("x.favoritas"))
            .disabled(modelo.recuentos.favoritas == 0 && !modelo.filtros.soloFavoritas)
            .accessibilityAddTraits(modelo.filtros.soloFavoritas ? [.isSelected] : [])
        } filtros: {
            FiltrosPanelX(modelo: modelo)
        }
    }

    /// El recuento solo aporta cuando algo filtra la lista; sin filtro repetiría la pestaña.
    private var filtroActivo: Bool { !modelo.consulta.isEmpty || !modelo.filtros.vacio }

    private static func titulo(_ agrupacion: ModeloX.Agrupacion) -> String {
        switch agrupacion {
        case .categoria: TextosZona02e.t("x.categoria")
        case .tema: TextosZona02e.t("x.tema")
        case .coleccion: TextosZona02d.t("comun.coleccion")
        case .ninguna: TextosZona02e.t("x.agrupar.nada")
        }
    }

    private var filtrosActivos: [FiltroActivoBrida] {
        let filtros = modelo.filtros
        var activos: [FiltroActivoBrida] = modelo.categorias.filter { filtros.categorias.contains($0.id) }.map { categoria in
            FiltroActivoBrida(id: "categoria-\(categoria.id)", titulo: categoria.titulo) { modelo.filtros.categorias.remove(categoria.id) }
        }
        if filtros.sinCategoria {
            activos.append(FiltroActivoBrida(id: "sin-categoria", titulo: TextosZona02e.t("x.categoria.sin")) { modelo.filtros.sinCategoria = false })
        }
        if filtros.soloFavoritas {
            activos.append(FiltroActivoBrida(id: "favoritas", titulo: TextosZona02e.t("x.favoritas")) { modelo.filtros.soloFavoritas = false })
        }
        if filtros.soloFueraDeX {
            activos.append(FiltroActivoBrida(id: "fuera-de-x", titulo: TextosZona02e.t("x.fuera")) { modelo.filtros.soloFueraDeX = false })
        }
        activos += filtros.etiquetas.sorted().map { etiqueta in
            FiltroActivoBrida(id: "etiqueta-\(etiqueta)", titulo: "#\(etiqueta)") { modelo.filtros.etiquetas.remove(etiqueta) }
        }
        activos += TemaX.allCases.filter(filtros.temas.contains).map { tema in
            FiltroActivoBrida(id: "tema-\(tema.rawValue)", titulo: tema.titulo) { modelo.filtros.temas.remove(tema) }
        }
        activos += filtros.colecciones.sorted().map { coleccion in
            FiltroActivoBrida(id: "coleccion-\(coleccion)", titulo: ColeccionX.titulo(coleccion)) { modelo.filtros.colecciones.remove(coleccion) }
        }
        activos += filtros.autores.sorted().map { autor in
            FiltroActivoBrida(id: "autor-\(autor)", titulo: ModeloX.autor(autor)) { modelo.filtros.autores.remove(autor) }
        }
        activos += ContenidoX.allCases.filter(filtros.contenido.contains).map { cosa in
            FiltroActivoBrida(id: "contenido-\(cosa.rawValue)", titulo: cosa.titulo) { modelo.filtros.contenido.remove(cosa) }
        }
        if let plazo = filtros.plazo {
            activos.append(FiltroActivoBrida(id: "plazo", titulo: plazo.titulo) { modelo.filtros.plazo = nil })
        }
        activos += ModeloX.FiltroInvestigacionX.allCases.filter(filtros.investigacion.contains).map { filtro in
            FiltroActivoBrida(id: "investigacion-\(filtro.rawValue)", titulo: filtro.titulo) { modelo.filtros.investigacion.remove(filtro) }
        }
        return activos
    }
}

/// «Favoritas» en la barra: con su palabra mientras cabe y solo el corazón cuando no, como el resto de la barra.
private struct RotuloFavoritasX: View {
    let activas: Bool
    @Environment(\.controlesRotulados) private var rotulados

    var body: some View {
        HStack(spacing: Estilo.espacioControl) {
            IconoPixel(activas ? .favoritoActivo : .favorito)
                .foregroundStyle(activas ? Estilo.acento : Estilo.iconoTerciario)
            if rotulados { Text(TextosZona02e.t("x.favoritas")) }
        }
    }
}

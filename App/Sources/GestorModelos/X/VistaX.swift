//
//  VistaX.swift — sección X: lo guardado en este Mac y el navegador de X con sesión propia
//
//  Guardar es un gesto del usuario sobre una publicación concreta: no hay recorridos ni
//  importaciones automáticas. La vista pinta el estado del modelo; no decide qué se guarda.
//

import GestorModelosCore
import SwiftUI

struct VistaX: View {
    enum Modo: String, CaseIterable, Sendable {
        case guardados
        case navegador
    }

    @State var modelo = ModeloX()
    @State private var sesion = SesionWebX.compartida
    private let drenaje = DrenajeBuzonX.compartido
    private let analizador = AnalizadorGuardadosX.compartido
    /// `--x=navegador` (solo capturas) abre directamente el navegador, con la muestra local de pruebas.
    @State private var modo: Modo = ArgumentosCaptura.valor("x") == "navegador" ? .navegador : .guardados
    /// `--barra=plegada` (solo capturas) pliega también la barra de filtros, como la variante «barra-plegada».
    @State private var barraPlegada = ArgumentosCaptura.barraPlegada()
    @State private var vistaTabla: ModoVistaBrida = .lista
    @State private var confirmarCierre = false
    @Environment(EstadoSecciones.self) private var secciones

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
            case .guardados:
                ContenedorSeccion {
                    VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                        selectorModo
                        if let aviso = drenaje.aviso {
                            VistaAvisoBuzonX(titulo: drenaje.tituloAviso, causa: aviso, alCerrar: drenaje.descartarAviso)
                        }
                        if modelo.fase == .listo {
                            barraFiltros
                        }
                    }
                } contenido: {
                    VistaXGuardados(modelo: modelo, analizador: analizador) { modo = .navegador }
                }
            case .navegador:
                navegador
            }
        }
        .cabeceraBrida(subtitulo: TextosZona02d.t("x.subtitulo"),
                       demostracion: esDemostracion)
        .task {
            await LecturaAlEntrar.leer(modelo) { await modelo.cargar() }
            #if BRIDA_CAPTURAS
            // Solo capturas (`--semilla-x`): el escenario sintético sustituye lo leído.
            if let escenario = SemillaMarcadoresX.escenario() {
                modelo.semillarCaptura(escenario)
            }
            #endif
        }
        .onAppear {
            sesion.alRecibirCaptura = { datos in
                Task {
                    await modelo.recibirCaptura(datos)
                    analizador.solicitar()
                }
            }
        }
        .onChange(of: secciones.solicitudControlUI, initial: true) { _, pedido in
            guard let pedido, pedido.seccion == "x" else { return }
            if pedido.pestana == "navegador", let valor = pedido.consulta,
               let url = URL(string: valor) {
                modo = .navegador
                sesion.navegarAlCompositor(url)
            } else if pedido.pestana == "guardado", let id = pedido.consulta.flatMap(UUID.init(uuidString:)) {
                modo = .guardados
                modelo.abrir(id)
            }
            secciones.consumirControl(pedido.id)
        }
        .onChange(of: drenaje.pasadasConGuardados) { Task { await modelo.cargar() } }
        .onChange(of: analizador.cambios) { Task { await modelo.cargar() } }
        .alActualizarBrida("x") { Task { await modelo.cargar() } }
        .dialogoBrida(
            TextosZona02d.t("x.cerrar-sesion"),
            isPresented: $confirmarCierre,
            mensaje: TextosZona02d.t("x.cerrar-sesion.mensaje"),
            confirmar: AccionDialogoBrida(titulo: TextosZona02d.t("x.cerrar-sesion.titulo"), destructiva: true) {
                Task { await sesion.cerrarSesion() }
            }
        )
    }

    private var selectorModo: some View {
        SelectorBrida(
            opciones: [(valor: Modo.guardados, titulo: TextosZona02d.t("x.modo.guardados")), (valor: Modo.navegador, titulo: TextosZona02d.t("x.modo.navegador"))],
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
            VistaXNavegador(sesion: sesion, modelo: modelo) { confirmarCierre = true }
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
            mostrarVista: false
        ) {
            MenuBrida(TextosZona02e.t("x.agrupar"),
                      opciones: ModeloX.Agrupacion.allCases.map { ($0, Self.titulo($0)) },
                      seleccion: Bindable(modelo).agrupacion)
        } filtros: {
            filtroTema
            filtroColeccion
            filtroAutor
            filtroInvestigacion
        }
    }

    /// El recuento solo aporta cuando algo filtra la lista; sin filtro repetiría la pestaña.
    private var filtroActivo: Bool {
        !modelo.consulta.isEmpty || modelo.autorElegido != nil || modelo.investigacionElegida != nil
            || modelo.temaElegido != nil || modelo.coleccionElegida != nil
    }

    private static func titulo(_ agrupacion: ModeloX.Agrupacion) -> String {
        switch agrupacion {
        case .tema: TextosZona02e.t("x.tema")
        case .coleccion: TextosZona02d.t("comun.coleccion")
        }
    }

    private var filtrosActivos: [FiltroActivoBrida] {
        var activos: [FiltroActivoBrida] = []
        if let tema = modelo.temaElegido {
            activos.append(FiltroActivoBrida(id: "tema", titulo: tema.titulo) { modelo.temaElegido = nil })
        }
        if let coleccion = modelo.coleccionElegida {
            activos.append(FiltroActivoBrida(id: "coleccion", titulo: ColeccionX.titulo(coleccion)) { modelo.coleccionElegida = nil })
        }
        if let autor = modelo.autorElegido {
            activos.append(FiltroActivoBrida(id: "autor", titulo: ModeloX.autor(autor)) { modelo.autorElegido = nil })
        }
        if let filtro = modelo.investigacionElegida {
            activos.append(FiltroActivoBrida(id: "investigacion",
                                             titulo: tituloFiltroInvestigacion(filtro)) {
                modelo.investigacionElegida = nil
            })
        }
        return activos
    }

    private var filtroTema: some View {
        VStack(alignment: .leading, spacing: 0) {
            EtiquetaBrida(TextosZona02e.t("x.tema"))
                .padding(.bottom, Estilo.espacioMicro)
            FiltroOpcionBrida(titulo: TextosZona02d.t("x.filtro.todos"), recuento: modelo.elementos.count,
                              elegida: modelo.temaElegido == nil) {
                modelo.temaElegido = nil
            }
            ForEach(modelo.temas, id: \.tema) { tema, recuento in
                FiltroOpcionBrida(titulo: tema.titulo, recuento: recuento, elegida: modelo.temaElegido == tema) {
                    modelo.temaElegido = tema
                }
            }
        }
        .padding(Estilo.espacioTarjeta)
    }

    private var filtroColeccion: some View {
        VStack(alignment: .leading, spacing: 0) {
            EtiquetaBrida(TextosZona02d.t("comun.coleccion"))
                .padding(.bottom, Estilo.espacioMicro)
            FiltroOpcionBrida(titulo: TextosZona02d.t("x.filtro.todas"), recuento: modelo.elementos.count,
                              elegida: modelo.coleccionElegida == nil) {
                modelo.coleccionElegida = nil
            }
            ForEach(modelo.colecciones) { coleccion in
                FiltroOpcionBrida(titulo: coleccion.titulo, recuento: coleccion.recuento,
                                  elegida: modelo.coleccionElegida == coleccion.nombre) {
                    modelo.coleccionElegida = coleccion.nombre
                }
            }
        }
        .padding(Estilo.espacioTarjeta)
    }

    private var filtroInvestigacion: some View {
        VStack(alignment: .leading, spacing: 0) {
            EtiquetaBrida(TextosZona02d.t("x.investigacion"))
                .padding(.bottom, Estilo.espacioMicro)
            FiltroOpcionBrida(titulo: TextosZona02d.t("x.filtro.todas"), recuento: modelo.elementos.count,
                              elegida: modelo.investigacionElegida == nil) {
                modelo.investigacionElegida = nil
            }
            ForEach(ModeloX.FiltroInvestigacionX.allCases, id: \.rawValue) { filtro in
                FiltroOpcionBrida(titulo: tituloFiltroInvestigacion(filtro),
                                  recuento: modelo.cuentaInvestigacion(filtro),
                                  elegida: modelo.investigacionElegida == filtro) {
                    modelo.investigacionElegida = filtro
                }
            }
        }
        .padding(Estilo.espacioTarjeta)
    }

    private func tituloFiltroInvestigacion(_ filtro: ModeloX.FiltroInvestigacionX) -> String {
        guard let estado = filtro.estado else { return PresentacionMarcadorX.sinMarcador }
        return PresentacionMarcadorX.etiquetaInvestigacion(estado)
    }

    private var filtroAutor: some View {
        VStack(alignment: .leading, spacing: 0) {
            EtiquetaBrida(TextosZona02d.t("x.autor"))
                .padding(.bottom, Estilo.espacioMicro)
            FiltroOpcionBrida(titulo: TextosZona02d.t("x.filtro.todos"), recuento: modelo.elementos.count,
                              elegida: modelo.autorElegido == nil) {
                modelo.autorElegido = nil
            }
            ForEach(modelo.autores) { autor in
                FiltroOpcionBrida(titulo: ModeloX.autor(autor.usuario), recuento: autor.recuento,
                                  elegida: modelo.autorElegido == autor.usuario) {
                    modelo.autorElegido = autor.usuario
                }
            }
        }
        .padding(Estilo.espacioTarjeta)
    }
}

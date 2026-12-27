//
//  VistaAjustes.swift — preferencias de la app, retención, exportación y marca
//
//  Un panel por grupo, con filas «etiqueta · control» separadas por reglas.
//  La retención y Prometheus se leen del backend con verbos acotados; el estado
//  de las cuentas vive solo en su sección, para no duplicarlo. Nada de esto toca LaunchAgents ni políticas.
//
//  La zona fija lleva el buscador. Cada panel declara su ficha de búsqueda en su propio archivo; el índice
//  se compone de lo que la rejilla registra y el resultado lleva al control y lo resalta.
//

import GestorModelosCore
import SwiftUI

struct VistaAjustes: View {
    let estado: EstadoSecciones
    @Environment(AlmacenApp.self) private var almacen
    @Environment(PreferenciasApp.self) private var preferencias
    @Environment(IdiomaApp.self) private var idioma
    @Environment(\.openWindow) private var openWindow

    @State private var consulta = ""
    @State private var fichas: [FichaIndiceAjustes] = []
    @State private var ancla: AnclaDesplazamiento?
    @State private var resaltado: String?
    @State private var versionResaltado = 0
    @State private var editorAtajos = false
    /// Ya están todos los paneles, también los que quedan bajo el pliegue.
    @State private var montada = false

    private var memoria: MemoriaSecciones { estado.memoria }

    private var resultados: [ResultadoIndiceAjustes] {
        IndiceAjustes.buscar(consulta, en: fichas)
    }

    var body: some View {
        ContenedorSeccion(ancla: ancla) {
            busqueda.quietaDurantePrueba()
        } contenido: {
            PorPiezas(espacio: Estilo.espacioTarjeta) {
                AjustesEstilosVista(preferencias: preferencias).fichaAjustes(.tema)
                // Todas las tarjetas en el mismo reparto: una a todo el ancho en medio dejaba un hueco encima.
                ColumnasQueSeAsientan(minimo: Estilo.anchoPanelIdeal, espacio: Estilo.espacioTarjeta, alAcabar: { montada = true }) {
                    AjustesIconosColeccionVista(preferencias: preferencias).fichaAjustes(.icono)
                    AjustesIdiomaVista().fichaAjustes(.idioma(locale: idioma.locale))
                    texto.fichaAjustes(.texto)
                    AjustesMovimientoVista(preferencias: preferencias).fichaAjustes(.movimiento)
                    AjustesFondoVista(preferencias: preferencias).fichaAjustes(.fondo)
                    AjustesContenidoVista().fichaAjustes(.contenido)
                    AjustesGeneracionEfimeraVista(preferencias: preferencias).fichaAjustes(.generaciones)
                    RetencionAjustesVista(preferencias: preferencias).fichaAjustes(.retencion)
                    CacheAjustesVista(almacen: memoria.cache).fichaAjustes(.cache)
                    RendimientoAjustesVista(almacen: memoria.rendimiento).fichaAjustes(.rendimiento)
                    AlmacenamientoAjustesVista(modelo: memoria.almacenamientoAjustes).fichaAjustes(.almacenamiento)
                    AjustesNotificacionesVista()
                        .fichaAjustes(.avisos(activos: preferencias.avisosActivados))
                    AjustesSpotlightVista().fichaAjustes(.spotlight)
                    AjustesActualizacionesVista(almacen: memoria.actualizacionesAjustes)
                        .fichaAjustes(.actualizaciones)
                        .destinoDesplazamiento("ajustes-actualizaciones")
                    PanelActualizacionBrida()
                        .fichaAjustes(.actualizacionApp)
                        .destinoDesplazamiento("ajustes-actualizacion-app")
                    AjustesSonidosVista().fichaAjustes(.sonidos)
                    AjustesUtilidadesBarraVista().fichaAjustes(.utilidadesBarra)
                    TareasAjustesVista(almacen: memoria.tareas).fichaAjustes(.tareas)
                    ConversacionesNuevasAjustesVista(preferencias: preferencias).fichaAjustes(.conversacionesNuevas)
                    VistaAjustesControlMac().fichaAjustes(.controlMac)
                    VistaAjustesModoSeguro().fichaAjustes(.modoSeguro)
                    VistaAjustesRegistroRecuperacion().fichaAjustes(.registroRecuperacion)
                    TerminalAjustesVista(preferencias: preferencias).fichaAjustes(.terminal)
                    PuertosAjustesVista(almacen: memoria.puertos).fichaAjustes(.puertos)
                    RedLocalAjustesVista(almacen: memoria.redLocal).fichaAjustes(.redLocal)
                    PrometheusAjustesVista(preferencias: preferencias).fichaAjustes(.prometheus)
                    PrivacidadAjustesBoton().fichaAjustes(.privacidad)
                    cuentas.fichaAjustes(.cuentas)
                    manual.fichaAjustes(.manual)
                    atajos.fichaAjustes(.atajos)
                    AcercaBridaVista(preferencias: preferencias).fichaAjustes(.acerca)
                    AjustesRestablecimientoVista().fichaAjustes(.restablecer)
                    AjustesPrimeraEjecucionVista().fichaAjustes(.primeraEjecucion)
                    AjustesImportarExportarVista(importacion: memoria.importacion).fichaAjustes(.copia).anclaAjuste("copia.panel")
                }
            }
        }
        .cabeceraBrida(subtitulo: TextosZona02c.t("ajustes.subtitulo"))
        .environment(\.ajusteResaltado, resaltado)
        .onPreferenceChange(ClaveIndiceAjustes.self) { fichas = $0 }
        .task {
            await LecturaAlEntrar.ajustes(almacen)
            MedicionArranque.registrar("datos-listos", seccion: "ajustes", origen: "vivo")
        }
        .task { await sembrarBusquedaDeCaptura() }
        .task { await abrirPanelDeCaptura() }
        .onChange(of: estado.solicitudControlUI, initial: true) { _, pedido in
            guard let pedido, pedido.seccion == "ajustes", let anclaPedida = pedido.pestana else { return }
            estado.consumirControl(pedido.id)
            Task { await irAAnclaPedida(anclaPedida) }
        }
        .task {
            // Captura: `--ajustes-ancla=<id>` deja Ajustes desplazado a esa ancla.
            guard let id = ArgumentosCaptura.valor("ajustes-ancla") else { return }
            await esperarFichas()
            ancla = AnclaDesplazamiento(id: id, destino: .rejilla, version: 1)
        }
    }

    // MARK: - Buscador

    private var busqueda: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
                CampoBusquedaBrida(
                    texto: $consulta,
                    indicacion: TextosZona02c.t("ajustes.buscar"),
                    etiquetaAccesibleCampo: TextosZona02c.t("ajustes.buscar"),
                    alEnviar: irAlPrimero)
                if !consulta.isEmpty {
                    Text(resultados.count == 1 ? TextosZona02c.t("ajustes.una-coincidencia") : TextosZona02c.t("ajustes.coincidencias", String(resultados.count)))
                        .font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoSecundario)
                        .fixedSize()
                }
                Spacer(minLength: 0)
            }
            if !consulta.isEmpty { listaDeResultados }
        }
    }

    @ViewBuilder
    private var listaDeResultados: some View {
        if resultados.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(.vacio)
                    .foregroundStyle(Estilo.iconoTerciario)
                    .accessibilityHidden(true)
                Text(TextosZona02c.t("ajustes.sin-coincidencias"))
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(resultados.prefix(5)) { resultado in
                    Button {
                        ir(resultado)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                            Text(resultado.entrada.control)
                                .font(Estilo.mono(12))
                                .foregroundStyle(Estilo.texto)
                                .lineLimit(1)
                                .tooltipBrida(resultado.entrada.control)
                            Spacer(minLength: Estilo.espacioGrupo)
                            Text(resultado.panel)
                                .font(Estilo.procedencia)
                                .foregroundStyle(Estilo.textoSecundario)
                                .lineLimit(1)
                                .tooltipBrida(resultado.panel)
                        }
                        .padding(.vertical, Estilo.espacioMicro)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(EstiloBotonPlanoBrida())
                    .accessibilityLabel(TextosZona02c.t("ajustes.ir-a", resultado.entrada.control, resultado.panel))
                    ReglaBrida()
                }
            }
        }
    }

    private func irAlPrimero() {
        guard let primera = resultados.first else { return }
        ir(primera)
    }

    private func ir(_ resultado: ResultadoIndiceAjustes) {
        consulta = ""
        resaltar(resultado.entrada.id, en: resultado.ancla)
    }

    /// Desplaza hasta el panel y lo resalta un momento.
    private func resaltar(_ id: String, en panel: String) {
        versionResaltado &+= 1
        let version = versionResaltado
        resaltado = id
        ancla = AnclaDesplazamiento(id: panel, destino: .rejilla, version: version)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard version == versionResaltado else { return }
            resaltado = nil
        }
    }

    /// Los paneles tardan en estar, y más con el Mac ocupado: antes no hay adónde ir y la petición se perdería.
    private func esperarFichas() async {
        for _ in 0..<100 {
            if montada, !fichas.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    /// Lleva al panel que pide el menú o el control de UI y lo resalta un momento.
    private func irAAnclaPedida(_ id: String) async {
        await esperarFichas()
        resaltar(id, en: id)
    }

    /// Evidencia reproducible: la captura puede sembrar la consulta y saltar al
    /// primer resultado con `--ajustes-buscar` y `--ajustes-ir=1`.
    private func sembrarBusquedaDeCaptura() async {
        guard let pedido = ArgumentosCaptura.busquedaAjustes() else { return }
        consulta = pedido
        await esperarFichas()
        guard ArgumentosCaptura.irAlPrimerAjuste() else { return }
        try? await Task.sleep(for: .milliseconds(200))
        irAlPrimero()
    }

    /// Captura `--ajustes=cache` o `--ajustes=actualizacion`: desplaza y resalta ese
    /// panel igual que el buscador.
    private func abrirPanelDeCaptura() async {
        let anclaPanel: String
        switch ArgumentosCaptura.panelAjustesPedido() {
        case "cache": anclaPanel = "cache.panel"
        case "actualizacion": anclaPanel = "actualizacion-app.panel"
        default: return
        }
        await esperarFichas()
        resaltado = anclaPanel
        ancla = AnclaDesplazamiento(id: anclaPanel, destino: .rejilla, version: 1)
    }

    // MARK: - Paneles propios

    private var texto: some View {
        PanelBrida(titulo: TextosZona02c.t("ajustes.texto-titulo"),
                   detalle: TextosZona02c.t("ajustes.texto-detalle")) {
            SelectorBrida(
                opciones: Estilo.TamanoTexto.allCases.map { ($0, $0.titulo) },
                seleccion: Binding(get: { preferencias.tamanoTexto }, set: { preferencias.tamanoTexto = $0 }),
                etiquetaAccesible: TextosZona02c.t("ajustes.texto-accesible"))
            Text(TextosZona02c.t("ajustes.texto-explicacion"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .anclaAjuste("texto.panel")
    }

    private var cuentas: some View {
        PanelBrida(titulo: TextosZona02c.t("ajustes.cuentas-titulo"),
                   detalle: TextosZona02c.t("ajustes.cuentas-detalle")) {
            Button(TextosZona02c.t("ajustes.cuentas-abrir")) {
                if let seccion = Seccion.todasPorId["cuentas"] { estado.seleccionar(seccion) }
            }
            .accessibilityLabel(TextosZona02c.t("ajustes.cuentas-abrir-accesible"))
        }
        .anclaAjuste("cuentas.panel")
    }

    private var manual: some View {
        PanelBrida(titulo: TextosZona02c.t("ajustes.manual-titulo"),
                   detalle: TextosZona02c.t("ajustes.manual-detalle")) {
            Button(TextosZona02c.t("ajustes.manual-abrir")) {
                openWindow(id: ManualBrida.identificadorVentana)
            }
            .accessibilityLabel(TextosZona02c.t("ajustes.manual-abrir-accesible"))
            Text(TextosZona02c.t("ajustes.manual-ayuda"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .anclaAjuste("manual.panel")
    }

    private var atajos: some View {
        // Valores vigentes: si el usuario reasigna un atajo, esta fila lo refleja.
        let documentacion = preferencias.atajos.documentacion
        return PanelBrida(titulo: TextosZona02c.t("ajustes.atajos-titulo")) {
            FilaClaveValor(documentacion["seccion"] ?? "", TextosZona02c.t("ajustes.atajos-seccion"), anchoClave: Estilo.anchoClaveMedia)
            FilaClaveValor(documentacion["buscar"] ?? "", TextosZona02c.t("ajustes.atajos-buscar"), anchoClave: Estilo.anchoClaveMedia)
            FilaClaveValor(documentacion["columnas"] ?? "", TextosZona02c.t("ajustes.atajos-columnas"), anchoClave: Estilo.anchoClaveMedia)
            FilaClaveValor(documentacion["actualizar"] ?? "", TextosZona02c.t("ajustes.atajos-actualizar"), anchoClave: Estilo.anchoClaveMedia)
            FilaClaveValor("⌃↩", TextosZona02c.t("ajustes.atajos-seleccion"), anchoClave: Estilo.anchoClaveMedia)
            Button(TextosZona02c.t("ajustes.atajos-cambiar")) { editorAtajos = true }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02c.t("ajustes.atajos-accesible"))
                .anclaAjuste("atajos.editor")
                .padding(.top, Estilo.espacioMicro)
        }
        .id("atajos.panel")
        .hojaBrida(isPresented: $editorAtajos, titulo: TextosZona02c.t("ajustes.atajos-hoja")) {
            VistaAyudaBrida(atajos: preferencias.atajos)
        }
    }
}

extension Estilo.TamanoTexto {
    var titulo: String {
        switch self {
        case .estandar: TextosZona02c.t("ajustes.texto-estandar")
        case .amplio: TextosZona02c.t("ajustes.texto-amplio")
        case .grande: TextosZona02c.t("ajustes.texto-grande")
        case .muyGrande: TextosZona02c.t("ajustes.texto-muy-grande")
        case .maximo: TextosZona02c.t("ajustes.texto-maximo")
        }
    }
}

// MARK: - Índice de los paneles propios de esta pantalla

extension FichaIndiceAjustes {
    static var texto: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "texto", titulo: TextosZona02c.t("ajustes.texto-titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "texto.panel", control: TextosZona02c.t("ajustes.texto-titulo"),
                    terminos: ["texto", "tipografía", "tipografia", "letra", "tamaño", "tamano",
                               "grande", "amplio", "máximo", "maximo", "accesibilidad"]),
            ])
    }

    static var cuentas: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "cuentas", titulo: TextosZona02c.t("ajustes.cuentas-titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "cuentas.panel", control: TextosZona02c.t("ajustes.cuentas-titulo"),
                    terminos: ["cuentas", "cuenta", "tokens", "hugging face", "civitai",
                               "llavero", "credenciales", "vincular"]),
            ])
    }

    static var manual: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "manual", titulo: TextosZona02c.t("ajustes.manual-titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "manual.panel", control: TextosZona02c.t("ajustes.manual-control"),
                    terminos: ["manual", "ayuda", "documentación", "documentacion", "guía", "guia"]),
            ])
    }

    static var atajos: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "atajos", titulo: TextosZona02c.t("ajustes.atajos-titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "atajos.editor", control: TextosZona02c.t("ajustes.atajos-control"),
                    terminos: ["atajos", "atajo", "teclado", "comandos", "comando",
                               "reasignar", "cambiar", "editor", "combinación", "combinacion"],
                    ancla: "atajos.panel"),
            ])
    }
}

#Preview {
    VistaAjustes(estado: EstadoSecciones())
}

//
//  ColumnaFiltrosHF.swift — columna fija de filtros del Hub
//
//  A partir de 1100 pt la columna vive FUERA del desplazamiento de los
//  resultados: es una HStack hermana del listado, no un desplegable dentro de
//  la zona fija. Por debajo de ese ancho el mismo contenido se abre como panel
//  superpuesto desde el botón «Filtros». Todos los controles son de Brida.
//

import GestorModelosCore
import SwiftUI

extension Estilo {
    /// Alto de `CampoBusquedaBrida`: la cabecera de la columna de filtros lo comparte.
    static let altoCampoBusqueda: CGFloat = 32
}

/// Tareas del resultado actual, agrupadas por la modalidad que publica
/// `explorar`.
struct GrupoTareasHF: Sendable, Equatable, Identifiable {
    let modalidad: String
    let tareas: [String]

    var id: String { modalidad }
    /// Etiqueta de la tabla de modalidades de DESIGN.md («Audio/voz», «Sin clasificar»…).
    var titulo: String { PresentacionModalidad.titulo(modalidad) }

    static func agrupar(_ items: [ItemCatalogo]) -> [GrupoTareasHF] {
        var grupos: [String: Set<String>] = [:]
        for item in items {
            guard let tarea = item.tarea, !tarea.isEmpty else { continue }
            grupos[item.modalidad ?? "", default: []].insert(tarea)
        }
        return grupos.keys.sorted().map {
            GrupoTareasHF(modalidad: $0, tareas: grupos[$0]?.sorted() ?? [])
        }
    }
}

/// Columna fija con Tareas, Idiomas, Librería, Apps, Tamaño y Capacidad.
/// Margen interior de 24 pt a la izquierda, el mismo que separa el título de
/// la sección de la barra lateral; 16 pt a la derecha antes de la regla.
/// Todas las casillas son `InterruptorBrida` (mono 12) y cada grupo arranca
/// en la misma vertical que su casilla.
struct ColumnaFiltrosHF: View {
    @Binding var filtros: FiltrosExplorador
    let grupos: [GrupoTareasHF]
    let bibliotecas: [String]
    /// Alto del contenido de la zona fija vecina: la regla bajo «Filtros»
    /// queda a la misma altura que la regla bajo el campo de búsqueda.
    var altoCabecera: CGFloat = Estilo.altoCampoBusqueda
    /// Dentro del menú «Filtros» de la barra: solo el contenido, sin cabecera ni desplazamiento propios.
    var enPopover = false

    var body: some View {
        if enPopover {
            contenido
        } else {
        VStack(alignment: .leading, spacing: 0) {
            EtiquetaBrida(TextosZona02a.t("zona02a.columnafiltroshfswift.001"))
                .frame(height: Estilo.altoCampoBusqueda)
                .frame(height: max(altoCabecera, Estilo.altoCampoBusqueda), alignment: .top)
                .padding(.leading, Estilo.espacioMargen)
                .padding(.bottom, Estilo.espacioGrupo)
                .accessibilityAddTraits(.isHeader)
            ReglaBrida()
            ScrollView {
                contenido
            }
            .barrasBrida()
        }
        .background(Estilo.superficie)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("filtros.titulo"))
        }
    }

    private var contenido: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    tareas
                    ReglaBrida()
                    FiltroIdiomasHF(idiomas: $filtros.idiomasHF)
                    ReglaBrida()
                    cabe
                    // Los filtros de detalle nacen plegados: con la columna a
                    // media altura «Capacidad» quedaba cortada por el borde y la
                    // barra de desplazamiento solo se insinuaba. Siguen aquí, a
                    // un clic, y los activos se leen en los chips del listado.
                    ReglaBrida()
                    DesplegableBrida(TextosZona02a.t("filtros.mas-filtros"), abierto: ArgumentosCaptura.appsHFAbiertas()) {
                        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                            librerias
                            ReglaBrida()
                            licencias
                            ReglaBrida()
                            apps
                            ReglaBrida()
                            parametros
                        }
                    }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, enPopover ? 0 : Estilo.espacioMargen)
        .padding(.trailing, Estilo.espacioTarjeta)
        .padding(.vertical, Estilo.espacioTarjeta)
        .padding(.bottom, Estilo.espacioGrupo)
    }

    private var tareas: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02a.t("filtros.tareas"))
            if grupos.isEmpty {
                Text(TextosZona02a.t("filtros.busca-tareas"))
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(grupos) { grupo in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(grupo.titulo)
                            .font(Estilo.fuente(.boton))
                            .foregroundStyle(Estilo.textoSecundario)
                            .padding(.vertical, Estilo.espacioMicro)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(grupo.tareas, id: \.self) { tarea in
                            CasillaFiltroHF(tarea, activo: Binding(
                                get: { filtros.tarea == tarea },
                                set: { filtros.tarea = $0 ? tarea : nil }
                            ))
                            .accessibilityLabel(TextosZona02a.t("filtros.tarea", tarea))
                        }
                    }
                }
            }
        }
    }

    private var librerias: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02a.t("filtros.libreria"))
            MenuBrida(TextosZona02a.t("filtros.libreria"),
                      opciones: [(nil, TextosZona02a.t("filtros.sin-filtro"))] + bibliotecas.map { (Optional($0), $0) },
                      seleccion: $filtros.libreria, mostrarEtiqueta: false)
                .accessibilityLabel(TextosZona02a.t("filtros.libreria"))
        }
    }

    /// Licencias publicadas por el Hub, dentro de la columna fija: el filtro de
    /// licencia de HF deja de estar fuera del panel. Lista cerrada, sin campo libre.
    private var licencias: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02a.t("filtros.licencia"))
            MenuBrida(TextosZona02a.t("filtros.licencia"),
                      opciones: [(nil, TextosZona02a.t("filtros.sin-filtro"))] + Self.licenciasHF.map { (Optional($0), $0) },
                      seleccion: $filtros.licencia, mostrarEtiqueta: false)
                .accessibilityLabel(TextosZona02a.t("filtros.licencia"))
        }
    }

    /// Valores de licencia cerrados que el backend `explorar` acepta tal cual.
    static let licenciasHF = ["apache-2.0", "mit", "bsd-3-clause", "llama3.1", "other"]

    private var apps: some View {
        FiltroAppsHF(apps: $filtros.apps)
    }

    private var parametros: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02a.t("filtros.tamano-modelo"))
            MenuBrida(TextosZona02a.t("filtros.tamano"),
                      opciones: [(nil, TextosZona02a.t("filtros.cualquiera"))] + TamanoFiltro.allCases.map { (Optional($0), $0.titulo()) },
                      seleccion: $filtros.tamano, mostrarEtiqueta: false)
                .accessibilityLabel(TextosZona02a.t("filtros.tamano-modelo"))
        }
    }

    private var cabe: some View {
        VStack(alignment: .leading, spacing: 0) {
            EtiquetaBrida(TextosZona02a.t("filtros.capacidad")).padding(.bottom, Estilo.espacioControl - Estilo.espacioMicro)
            CasillaFiltroHF(TextosZona02a.t("filtros.solo-cabe"), activo: Binding(
                get: { filtros.cabeAhora ?? false },
                set: { filtros.cabeAhora = $0 ? true : nil }
            ))
        }
    }
}

/// Sugerencias rápidas más una etiqueta HF que la persona puede escribir.
struct FiltroAppsHF: View {
    @Binding var apps: [String]
    @State private var appNueva = ""

    private var opciones: [String] {
        Array(Set(SolicitudesCatalogo.appsHFSugeridas + apps)).sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(TextosZona02a.t("filtros.apps-locales"))
            ForEach(opciones, id: \.self) { app in
                InterruptorBrida(app, activo: Binding(
                    get: { apps.contains(app) },
                    set: { activo in
                        if activo {
                            if !apps.contains(app) { apps.append(app) }
                        } else {
                            apps.removeAll { $0 == app }
                        }
                    }
                ))
            }
            HStack(spacing: Estilo.espacioMicro) {
                CampoTextoBrida(TextosZona02a.t("filtros.etiqueta-hf"), texto: $appNueva)
                Button(TextosZona02a.t("filtros.anadir")) { anadir() }
                    .buttonStyle(.bridaSecundario)
                    .disabled(SolicitudesCatalogo.appHFValida(appNueva) == nil || apps.count >= 50)
            }
        }
    }

    private func anadir() {
        guard let app = SolicitudesCatalogo.appHFValida(appNueva), !apps.contains(app), apps.count < 50 else {
            return
        }
        apps.append(app)
        appNueva = ""
    }
}

/// `InterruptorBrida` con la casilla en la vertical de las etiquetas: el
/// interruptor lleva 4 pt de relleno para el fondo de hover, que aquí se
/// compensan para que casilla y título de grupo arranquen en el mismo punto.
struct CasillaFiltroHF: View {
    let titulo: String
    @Binding var activo: Bool

    init(_ titulo: String, activo: Binding<Bool>) {
        self.titulo = titulo
        _activo = activo
    }

    var body: some View {
        InterruptorBrida(titulo, activo: $activo)
            .padding(.horizontal, -Estilo.espacioMicro)
    }
}

struct FiltroIdiomasHF: View {
    @Binding var idiomas: [String]

    static let maximo = 5
    static let multilingue = "multilingual"
    /// Código del Hub → nombre traducido en el catálogo de la zona.
    static var opciones: [(codigo: String, nombre: String)] {
        [
            ("en", TextosZona02a.t("filtros.idioma.en")), ("es", TextosZona02a.t("filtros.idioma.es")),
            ("fr", TextosZona02a.t("filtros.idioma.fr")), ("de", TextosZona02a.t("filtros.idioma.de")),
            ("it", TextosZona02a.t("filtros.idioma.it")), ("pt", TextosZona02a.t("filtros.idioma.pt")),
            ("zh", TextosZona02a.t("filtros.idioma.zh")), ("ja", TextosZona02a.t("filtros.idioma.ja")),
            ("ko", TextosZona02a.t("filtros.idioma.ko")), ("ru", TextosZona02a.t("filtros.idioma.ru")),
            ("ar", TextosZona02a.t("filtros.idioma.ar")),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            EtiquetaBrida(TextosZona02a.t("filtros.idiomas")).padding(.bottom, Estilo.espacioControl - Estilo.espacioMicro)
            Grid(alignment: .leading, horizontalSpacing: Estilo.espacioControl, verticalSpacing: 0) {
                ForEach(Array(stride(from: 0, to: Self.opciones.count, by: 2)), id: \.self) { inicio in
                    GridRow {
                        casilla(Self.opciones[inicio])
                        if inicio + 1 < Self.opciones.count {
                            casilla(Self.opciones[inicio + 1])
                        } else {
                            Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                        }
                    }
                }
            }
            CasillaFiltroHF(TextosZona02a.t("filtros.multilingue"), activo: Binding(
                get: { idiomas == [Self.multilingue] },
                set: { idiomas = Self.alternar(Self.multilingue, activo: $0, en: idiomas) }
            ))
            .accessibilityLabel(TextosZona02a.t("filtros.idioma-multilingue"))
            Text(TextosZona02a.t("filtros.limite-idiomas"))
                .font(Estilo.procedencia)
                .foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Estilo.espacioMicro)
        }
    }

    private func casilla(_ opcion: (codigo: String, nombre: String)) -> some View {
        let marcado = idiomas.contains(opcion.codigo)
        return CasillaFiltroHF(opcion.nombre, activo: Binding(
            get: { idiomas.contains(opcion.codigo) },
            set: { idiomas = Self.alternar(opcion.codigo, activo: $0, en: idiomas) }
        ))
        .disabled(!marcado && Self.lleno(idiomas))
        .accessibilityLabel(TextosZona02a.t("filtros.idioma", opcion.nombre))
    }

    /// Ya hay cinco idiomas concretos: el resto de casillas se deshabilita.
    static func lleno(_ idiomas: [String]) -> Bool {
        idiomas.filter { $0 != multilingue }.count >= maximo
    }

    /// Regla del Hub: «multilingual» excluye a los demás y viceversa; nunca más de cinco.
    static func alternar(_ codigo: String, activo: Bool, en idiomas: [String]) -> [String] {
        guard activo else { return idiomas.filter { $0 != codigo } }
        if codigo == multilingue { return [multilingue] }
        var resultado = idiomas.filter { $0 != multilingue }
        if !resultado.contains(codigo), resultado.count < maximo { resultado.append(codigo) }
        return resultado
    }
}

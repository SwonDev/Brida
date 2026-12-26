//
//  VistaSemantica.swift — búsqueda por significado sobre `busqueda_semantica`
//
//  La consulta viaja por el Runner con `buscar-semantico --json-stdin`.
//  Zona fija: campo, ámbitos y una línea con el estado del servicio local;
//  debajo, los resultados con su modo y procedencia tal cual los publica el
//  servicio. Nada de red directa, índices propios ni arranque del servicio.
//

import GestorModelosCore
import SwiftUI

/// Fila de la lista de resultados. La identidad es ámbito + documento: el mismo documento puede
/// llegar por dos ámbitos (catálogo e inventario), y con el id solo SwiftUI descartaba la segunda fila.
struct FilaSemantica: Identifiable {
    let resultado: ResultadoSemantico
    var id: String { "\(resultado.ambito)|\(resultado.id)" }
}

enum PresentacionAmbito {
    /// A 1100 px quedan visibles los tres ámbitos que se usan por defecto.
    static let primarios = ["catalogo", "inventario", "recomendaciones"]
    /// El resto sigue disponible en el menú «Más»; nunca se pierde un ámbito de
    /// `busqueda_semantica`.
    static var secundarios: [String] {
        EstadoBusqueda.ambitos.filter { !primarios.contains($0) }
    }

    /// Nombres de usuario de los ámbitos cerrados que publica
    /// `busqueda_semantica`.
    static func nombre(_ ambito: String) -> String {
        switch ambito {
        case "catalogo": return TextosZona02d.t("semantica.ambito.catalogo")
        case "detectados": return TextosZona02d.t("semantica.ambito.detectados")
        case "fichas": return TextosZona02d.t("semantica.ambito.fichas")
        default: return PalabrasServicio.texto(ambito)
        }
    }

    /// Qué entra en cada ámbito, en palabras de la persona. Sin jerga de
    /// `busqueda_semantica`.
    static func ayuda(_ ambito: String) -> String {
        switch ambito {
        case "catalogo": return TextosZona02d.t("semantica.ayuda.catalogo")
        case "inventario": return TextosZona02d.t("semantica.ayuda.inventario")
        case "recomendaciones": return TextosZona02d.t("semantica.ayuda.recomendaciones")
        case "descargas": return TextosZona02d.t("semantica.ayuda.descargas")
        case "actividad": return TextosZona02d.t("semantica.ayuda.actividad")
        case "detectados": return TextosZona02d.t("semantica.ayuda.detectados")
        case "fichas": return TextosZona02d.t("semantica.ayuda.fichas")
        default: return TextosZona02d.t("semantica.datos-locales", "\(ambito)")
        }
    }

    /// Etiqueta breve para el menú «Más»: el panel tiene poco ancho y los nombres
    /// largos de los ámbitos secundarios se recortaban. El nombre completo sigue
    /// en los chips, el estado y las etiquetas accesibles de los resultados.
    static func nombreMenu(_ ambito: String) -> String {
        switch ambito {
        case "detectados": return TextosZona02d.t("semantica.menu.detectados")
        case "fichas": return TextosZona02d.t("semantica.menu.fichas")
        default: return nombre(ambito)
        }
    }

    /// Consultas de ejemplo para una página en blanco: se pueden pulsar.
    static var ejemplos: [String] {
        [
            TextosZona02d.t("semantica.ejemplo.vision"),
            TextosZona02d.t("semantica.ejemplo.motor"),
            TextosZona02d.t("semantica.ejemplo.voz"),
        ]
    }
}

struct VistaSemantica: View {
    @Environment(AlmacenApp.self) private var almacen
    @Environment(PreferenciasApp.self) private var preferencias

    private var busqueda: EstadoBusqueda { almacen.busqueda }
    private var vacia: Bool { busqueda.consulta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// Barra de filtros plegable: se recuerda entre sesiones como en las demás secciones.
    @AppStorage("busqueda.semantica.barraPlegada") private var barraPlegada = false
    /// Frescura, cobertura y reindexado del índice de búsqueda semántica. Solo
    /// lectura automática al abrir y la acción explícita «Reindexar»; escribir
    /// la consulta no lo toca.
    @State var indice = EstadoIndiceSemantico()

    var body: some View {
        ContenedorSeccion {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                BarraFiltrosBrida(
                    consulta: Binding(get: { almacen.busqueda.consulta }, set: { almacen.busqueda.consulta = $0 }),
                    indicacion: TextosZona02d.t("semantica.consulta"),
                    seccion: TextosZona02d.t("semantica.seccion"),
                    activos: activos,
                    vista: .constant(.rejilla),
                    plegada: $barraPlegada,
                    mostrarVista: false,
                    alEnviar: buscar,
                    etiquetaBotonBusqueda: TextosZona02d.t("comun.buscar"),
                    iconoBotonBusqueda: .buscar,
                    etiquetaAccesibleCampo: TextosZona02d.t("semantica.campo-accesible"),
                    mostrarMenuFiltros: false,
                    orden: { EmptyView() },
                    filtros: { EmptyView() })
                ambitos
                lineaEstado
                EstadoIndiceSemanticoVista(indice: indice)
                    .fixedSize(horizontal: false, vertical: true)
                if hayFacetas {
                    // El icono de filtros abre las facetas; su nombre queda en tooltip.
                    DesplegableBrida(TextosZona02d.t("semantica.filtrar-faceta"), icono: .filtrar) {
                        FacetasSemanticasVista()
                            .padding(.top, Estilo.espacioControl)
                    }
                }
                AvisosBusquedaVista()
            }
        } contenido: {
            ResultadosSemanticosVista(preferencias: preferencias)
        }
        .cabeceraBrida(subtitulo: TextosZona02d.t("semantica.subtitulo"))
        // Solo para capturas de render: `--semantica-consulta=<texto>` lanza esa consulta al abrir.
        .task {
            MedicionArranque.registrar("datos-listos", seccion: "semantica", origen: "listo")
            await LecturaAlEntrar.leer(indice) { await indice.cargar() }
            guard let consulta = ArgumentosCaptura.valor("semantica-consulta") else { return }
            await almacen.buscarSemantico(consulta: consulta)
            MedicionArranque.registrar("datos-listos", seccion: "semantica", origen: "vivo")
        }
    }

    /// Facetas activas como chips quitables: las fijadas y las interpretadas de la consulta.
    private var activos: [FiltroActivoBrida] {
        let chips = FacetasSemanticasVisibles.chips(
            filtros: busqueda.filtros,
            interpretadas: busqueda.respuesta?.facetasFiltros ?? FiltrosFacetas())
        return chips.map { chip in
            FiltroActivoBrida(id: chip.clave, titulo: tituloCorto(chip)) {
                Task {
                    if chip.interpretada { await almacen.quitarFaceta(chip.clave) }
                    else { await almacen.quitarFiltro(chip.clave) }
                }
            }
        }
    }

    /// Título del chip sin el nombre de la faceta: el valor basta en la barra.
    private func tituloCorto(_ chip: ChipFacetaSemantica) -> String {
        if chip.clave == "cabe" { return TextosZona02d.t("semantica.cabe") }
        // El separador de «Faceta: valor» cambia con el idioma (dos puntos ASCII o de ancho completo).
        let separador = TextosZona02d.t("voz.texto-2", "", "")
        if !separador.isEmpty,
           let rango = chip.titulo.range(of: separador),
           rango.lowerBound != chip.titulo.startIndex {
            return String(chip.titulo[rango.upperBound...])
        }
        return chip.titulo
    }

    /// Hay facetas que mostrar solo si el backend publicó recuentos no vacíos.
    private var hayFacetas: Bool {
        (busqueda.respuesta?.recuentos ?? [:]).values.contains { !$0.isEmpty }
    }

    private func buscar() {
        guard !vacia else { return }
        Task { await almacen.buscarSemantico() }
    }

    /// Los tres ámbitos principales se ven siempre; los demás van a «Más» para que
    /// la fila no se parta a 1100 px. Todos siguen siendo alternables.
    private var ambitos: some View {
        FlujoBrida(espacio: Estilo.espacioControl) {
            ForEach(PresentacionAmbito.primarios, id: \.self) { ambito in
                InterruptorBrida(
                    PresentacionAmbito.nombre(ambito),
                    activo: Binding(
                        get: { busqueda.ambitos.contains(ambito) },
                        set: { _ in almacen.alternarAmbito(ambito) }))
                    .fixedSize()
            }
            MenuAccionesBrida(TextosZona02d.t("comun.mas"), acciones: accionesAmbitos, identificadorCaptura: "Ambitos")
                .accessibilityLabel(TextosZona02d.t("semantica.mas-ambitos"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var accionesAmbitos: [AccionMenuBrida] {
        PresentacionAmbito.secundarios.map { ambito in
            AccionMenuBrida(
                titulo: PresentacionAmbito.nombreMenu(ambito),
                marcada: busqueda.ambitos.contains(ambito)
            ) {
                almacen.alternarAmbito(ambito)
            }
        }
    }

    /// Una línea de estado con icono: el servicio local y el modo se leen en
    /// compacto, y el recuento va al lado. El tooltip conserva el detalle.
    @ViewBuilder
    private var lineaEstado: some View {
        if case let .error(mensaje) = busqueda.fase {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                InsigniaBrida(TextosZona02d.t("comun.error"), tono: .error)
                Text(mensaje).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if case .inactivo = busqueda.fase {
            EmptyView()
        } else {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(iconoEstado)
                    .foregroundStyle(colorEstado)
                    .tooltipBrida(textoEstado)
                    .accessibilityHidden(true)
                if case .listo = busqueda.fase, let respuesta = busqueda.respuesta {
                    Text(textoEstado)
                        .font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoSecundario)
                        .lineLimit(1)
                    ConteoBrida(FormatoNumeros.entero(respuesta.resultados.count))
                        .accessibilityLabel(
                            TextosZona02d.t(respuesta.resultados.count == 1 ? "semantica.resultado-uno" : "semantica.resultado-otros",
                                            FormatoNumeros.entero(respuesta.resultados.count), textoEstado))
                } else {
                    Text(TextosZona02d.t("semantica.buscando"))
                        .font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoSecundario)
                }
            }
        }
    }

    private var iconoEstado: IconoBrida {
        switch busqueda.fase {
        case .buscando: return .enCurso
        case .listo: return .aplicado
        case .inactivo, .error: return .informacion
        }
    }

    private var colorEstado: Color {
        switch busqueda.fase {
        case .buscando: return Estilo.estadoTrabajando
        case .listo: return Estilo.estadoActivo
        case .inactivo, .error: return Estilo.iconoTerciario
        }
    }

    private var textoEstado: String {
        switch busqueda.fase {
        case .buscando:
            return TextosZona02d.t("semantica.buscando-servicio")
        case .listo:
            guard let respuesta = busqueda.respuesta else { return TextosZona02d.t("semantica.servicio-sin-respuesta") }
            let modo = PresentacionFaceta.modo(modo: respuesta.modo, textoLibre: respuesta.textoLibre ?? "")
            return TextosZona02d.t("semantica.servicio-modo", modo.prefix(1).uppercased() + String(modo.dropFirst()))
        case .inactivo, .error:
            return TextosZona02d.t("semantica.servicio-sin-consultar")
        }
    }
}

//
//  ResultadosSemanticosVista — resultados de `busqueda_semantica` con modo y
//  procedencia visibles
//
//  Se reutiliza en la sección (dentro del scroll de `ContenedorSeccion`) y en
//  el panel global (`compacto`, con su propio scroll): una sola presentación
//  de la respuesta, sin reorganizar ni inferir puntuaciones.
//

import GestorModelosCore
import SwiftUI

struct ResultadosSemanticosVista: View {
    @Environment(AlmacenApp.self) private var almacen
    let preferencias: PreferenciasApp
    var compacto = false

    private var respuesta: RespuestaBusquedaSemantica? { almacen.busqueda.respuesta }

    var body: some View {
        if compacto {
            ScrollView { contenido.frame(maxWidth: .infinity, alignment: .topLeading) }.barrasBrida()
                .scrollEdgeEffectHidden(true, for: .all)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            contenido.frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private var contenido: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            estado
            if let respuesta, !respuesta.resultados.isEmpty {
                if let aviso = respuesta.aviso, !aviso.isEmpty {
                    Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // Sin título de panel: el estado ya dice el modo y el recuento.
                ListaBrida(respuesta.resultados.map(FilaSemantica.init)) { fila($0.resultado) }
            }
        }
    }

    @ViewBuilder
    private var estado: some View {
        switch almacen.busqueda.fase {
        case .inactivo:
            if compacto {
                Text(textoInactivoBusqueda(compacto: true, ambitos: almacen.busqueda.ambitos))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            } else {
                vacioInicial
            }
        case .buscando:
            EstadoCargando(seccion: TextosZona02c.t("semantica.cargando-resultados"), forma: TextosZona02c.formaCarga("semantica.cargando-resultados"))
        case let .error(mensaje):
            if esConsultaInvalida(mensaje) {
                EstadoSinDatos(titulo: TextosZona02c.t("semantica.revisa-consulta"), causa: mensaje, esError: true)
            } else {
                EstadoSinDatos(titulo: TextosZona02c.t("semantica.no-se-pudo-buscar"), causa: mensaje, esError: true) {
                    Task { await almacen.buscarSemantico() }
                }
            }
        case .listo:
            if respuesta?.resultados.isEmpty == true {
                EstadoSinDatos(
                    titulo: TextosZona02c.t("semantica.sin-resultados"),
                    causa: TextosZona02c.t("semantica.prueba-otra-consulta"),
                    esError: false
                ) { Task { await almacen.buscarSemantico() } }
            }
        }
    }

    /// Vacío inicial: solo lo que no se ve en la barra. El campo es la acción.
    private var vacioInicial: some View {
        HStack(spacing: Estilo.espacioControl) {
            IconoPixel(.vacioSemantica, tamano: .grande)
                .foregroundStyle(Estilo.iconoTerciario)
                .accessibilityHidden(true)
            Text(TextosZona02c.t("semantica.sin-consulta"))
                .font(Estilo.cuerpo)
                .foregroundStyle(Estilo.textoSecundario)
        }
        .sinDibujoDetras()
        .padding(.vertical, Estilo.espacioSeccion)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fila(_ resultado: ResultadoSemantico) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    Text(resultado.titulo).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: Estilo.espacioControl)
                    Text(FormatoNumeros.decimal(resultado.puntuacion, fraccion: 2...2))
                        .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis).monospacedDigit()
                        .accessibilityLabel(TextosZona02c.t("semantica.afinidad", FormatoNumeros.decimal(resultado.puntuacion, fraccion: 2...2)))
                }
                HStack(spacing: Estilo.espacioControl) {
                    Text(ambitosDe(resultado))
                        .font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoSecundario)
                        .lineLimit(1)
                    if resultado.facetas?.cabe == true {
                        let estimado = esCabeEstimado(resultado.facetas)
                        InsigniaBrida(TextosZona02c.t("semantica.cabe"), tono: estimado ? .desconocido : .activo)
                            .tooltipBrida(textoCabe(resultado.facetas))
                        Text(estimado ? TextosZona02c.t("semantica.estimado") : TextosZona02c.t("semantica.medido"))
                            .font(Estilo.procedencia)
                            .foregroundStyle(Estilo.textoSecundario)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(etiquetaAccesibleResultado(resultado))
            if !descripcionPlegada(resultado).isEmpty {
                DesplegableBrida(TextosZona02c.t("semantica.descripcion-y-procedencia"), icono: .informacion) {
                    Text(descripcionPlegada(resultado))
                        .font(Estilo.ayuda)
                        .foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, Estilo.espacioMicro)
                }
            }
        }
        .tooltipBrida(descripcionPlegada(resultado))
    }

    /// La descripción y la procedencia no se leen siempre: viajan en el tooltip.
    private func descripcionPlegada(_ resultado: ResultadoSemantico) -> String {
        [resultado.fragmento, resultado.procedencia?.abreviandoCarpetaPersonal]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// Ámbitos del resultado en una sola línea, sin repetir el mismo nombre.
    private func ambitosDe(_ resultado: ResultadoSemantico) -> String {
        var vistos: Set<String> = []
        return (resultado.ambitos ?? [resultado.ambito])
            .map(PresentacionAmbito.nombre)
            .filter { vistos.insert($0).inserted }
            .joined(separator: " · ")
    }
}

/// Qué puede hacer la persona ahora mismo. El panel ⌘K no tiene el selector de
/// ámbitos de la sección, así que nombra los ámbitos reales en vez de pedir que
/// se elijan donde no se puede. Pura para probarla sin ventanas.
func textoInactivoBusqueda(compacto: Bool, ambitos: [String]) -> String {
    guard compacto else {
        return TextosZona02c.t("semantica.ayuda-consulta")
    }
    guard !ambitos.isEmpty else {
        return TextosZona02c.t("semantica.ayuda-sin-ambitos")
    }
    let nombres = ambitos.map(PresentacionAmbito.nombre).joined(separator: ", ")
    return TextosZona02c.t("semantica.ayuda-con-ambitos", nombres)
}

/// Una consulta inválida no es un fallo de lectura: se corrige y se repite.
/// Pura para poder probarla sin abrir ventanas.
func esConsultaInvalida(_ mensaje: String) -> Bool {
    mensaje == AlmacenApp.mensajeSinAmbitos || mensaje == AlmacenApp.mensajeConsultaLarga
}

/// Etiqueta accesible de un resultado: el ámbito se lee con su nombre de
/// usuario («Catálogo»), nunca con el identificador interno de
/// `busqueda_semantica`.
func etiquetaAccesibleResultado(_ resultado: ResultadoSemantico) -> String {
    let ambitos = (resultado.ambitos ?? [resultado.ambito]).map(PresentacionAmbito.nombre).joined(separator: ", ")
    let base = TextosZona02c.t("semantica.accesible-resultado", resultado.titulo, ambitos)
    guard resultado.facetas?.cabe == true else { return base }
    return TextosZona02c.t("semantica.accesible-resultado-con-faceta", base, textoCabe(resultado.facetas))
}

/// La fuente del «cabe» se decide con el dato crudo del contrato (cabeFuente), no
/// con un texto de presentación que pueda traducirse.
func esCabeEstimado(_ facetas: FacetasDocumento?) -> Bool {
    facetas?.cabeFuente == "estimado"
}

/// Texto del «cabe» para el tooltip y la etiqueta accesible, en el idioma activo.
func textoCabe(_ facetas: FacetasDocumento?) -> String {
    TextosZona02c.t(esCabeEstimado(facetas) ? "semantica.cabe-estimado" : "semantica.cabe-medido")
}

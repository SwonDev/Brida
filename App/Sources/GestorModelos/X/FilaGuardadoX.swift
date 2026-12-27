//
//  FilaGuardadoX.swift — una publicación guardada en la lista
//
//  Es un botón: una parada de Tab, con el aro, las flechas y Return/Escape de `NavegacionTecladoFilas`. A la izquierda,
//  un punto si falta por leer; al pasar el puntero o al haber marcadas, su casilla. La casilla, el corazón y el menú van en
//  capas fuera de la etiqueta: ningún botón queda dentro de otro. Saber si el puntero está encima es cosa de cada fila:
//  recorrer la lista no la vuelve a montar entera.
//

import GestorModelosCore
import SwiftUI

struct FilaGuardadoX: View {
    let elemento: ElementoX
    let marcada: Bool
    /// Hay alguna marcada: todas enseñan su casilla.
    let marcando: Bool
    let abierta: Bool
    /// El modelo la está leyendo ahora.
    let analizando: Bool
    let foco: FocusState<String?>.Binding
    let acciones: () -> [AccionMenuBrida]
    let alPulsar: () -> Void
    let alAbrir: () -> Void
    let alMarcar: () -> Void
    let alDestacar: () -> Void
    let alVolver: () -> Void
    let alMover: (DireccionNavegacionFilas) -> Bool
    /// ⇧ y una flecha: marca también la de al lado.
    let alExtender: (Int) -> Void

    @State private var encima = false

    private var favorita: Bool { elemento.marcador?.favorita == true }

    var body: some View {
        Button(action: alPulsar) {
            HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
                // Sitio de la casilla o del punto, siempre el mismo: marcar no mueve los textos.
                Color.clear.frame(width: MedidasListaX.margen, height: MedidasListaX.margen)
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    HStack(spacing: Estilo.espacioControl) {
                        Text(VistaXGuardados.procedencia(elemento))
                            .font(Estilo.procedencia).foregroundStyle(marcada ? Estilo.textoElegido() : Estilo.textoSecundario).lineLimit(1)
                        estado
                    }
                    Text(VistaXGuardados.titular(elemento))
                        .font(Estilo.valorTarjeta).foregroundStyle(marcada ? Estilo.textoElegido() : Estilo.texto)
                        // Abierta y sin resumen, la ficha enseña el texto entero justo debajo.
                        .lineLimit(abierta && elemento.marcador?.resumen == nil ? 1 : 3)
                        .multilineTextAlignment(.leading)
                    if !abierta { detalles }
                }
                .frame(maxWidth: MedidasListaX.texto, alignment: .leading)
                Spacer(minLength: 0)
                miniatura
                Color.clear.frame(width: MedidasListaX.lateral, height: MedidasListaX.altoAcciones)
            }
            .padding(.vertical, Estilo.espacioGrupo)
            .padding(.horizontal, Estilo.espacioControl)
            .fondoDeFila(!marcada && (encima || abierta))
            .fondoElegido(marcada, enFila: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(FocoBotonFilaBrida(foco: foco, fila: elemento.id.uuidString, abrir: alAbrir, volver: alVolver, mover: alMover, espacio: alMarcar))
        .onKeyPress(keys: [.upArrow, .downArrow]) { tecla in
            guard tecla.modifiers.contains(.shift) else { return .ignored }
            alExtender(tecla.key == .upArrow ? -1 : 1)
            return .handled
        }
        .overlay(alignment: .topLeading) {
            casilla
                .padding(.leading, Estilo.espacioControl)
                .padding(.top, Estilo.espacioGrupo)
        }
        .overlay(alignment: .topTrailing) {
            EnDosTiempos {
                HStack(spacing: Estilo.espacioMicro) {
                    BotonFavoritaX(favorita: favorita, enMarcada: marcada, alCambiar: alDestacar)
                    MenuAccionesBrida(TextosZona02e.t("x.fila.acciones"), acciones: acciones(), estiloIconoFila: true,
                                      iconoSiempreVisible: true, tintaIconoFila: marcada ? Estilo.tinta(elegida: true).icono : nil,
                                      alinearMenuDerecha: true, icono: .masAcciones)
                }
            }
            .padding(.trailing, Estilo.espacioControl)
            .padding(.top, Estilo.espacioControl)
        }
        .onHover { encima = $0 }
        .menuContextualBrida(acciones())
        .anilloFocoFilaBrida(id: elemento.id.uuidString, foco: foco)
        .accessibilityIdentifier("fila-guardado-x")
        .accessibilityLabel(VistaXGuardados.etiquetaFila(elemento))
        .accessibilityAddTraits(abierta || marcada ? [.isSelected] : [])
        .accessibilityActions {
            Button(TextosBrida.texto("x.guardados.ver-ficha", respaldo: "Ver ficha"), action: alAbrir)
            Button(TextosZona02e.t("x.seleccionar"), action: alMarcar)
        }
    }

    @ViewBuilder
    private var casilla: some View {
        if marcando || encima {
            Button(action: alMarcar) {
                IconoPixel(marcada ? .casillaMarcada : .casillaVacia)
                    .foregroundStyle(marcada ? Estilo.textoElegido() : Estilo.textoSecundario)
                    .frame(width: MedidasListaX.margen, height: MedidasListaX.margen)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .accessibilityLabel(TextosZona02e.t("x.seleccionar"))
            .accessibilityHidden(true)
        } else if porLeer, !analizando {
            Circle().fill(Estilo.acento).frame(width: 6, height: 6)
                .frame(width: MedidasListaX.margen, height: MedidasListaX.margen)
                .tooltipBrida(PresentacionMarcadorX.etiquetaInvestigacion(.pendiente))
                .accessibilityHidden(true)
        }
    }

    private var porLeer: Bool {
        elemento.marcador?.investigacion ?? .pendiente == .pendiente && elemento.marcador?.integracion ?? .noPropuesta == .noPropuesta
    }

    /// Lo ya leído no lleva nada: su resumen lo dice. Con palabras, lo que falló o lo que se lee ahora.
    @ViewBuilder
    private var estado: some View {
        if analizando {
            InsigniaBrida(PresentacionMarcadorX.etiquetaInvestigacion(.enCurso), tono: .trabajando)
        } else if !porLeer, let insignia = PresentacionMarcadorX.insigniaEnLista(elemento, analizando: nil) {
            InsigniaBrida(insignia.texto, tono: insignia.tono)
        }
    }

    /// Sus etiquetas o, si no tiene, lo que nombra; y la nota de la persona.
    @ViewBuilder
    private var detalles: some View {
        if let etiquetas = elemento.marcador?.etiquetas, !etiquetas.isEmpty {
            Text(verbatim: etiquetas.map { "#\($0)" }.joined(separator: "  ")).font(Estilo.procedencia).foregroundStyle(marcada ? Estilo.textoElegido() : Estilo.textoCuerpo)
                .lineLimit(1).truncationMode(.tail)
        } else if let nombradas = VistaXGuardados.nombradas(elemento) {
            Text(nombradas).font(Estilo.procedencia).foregroundStyle(marcada ? Estilo.textoElegido() : Estilo.textoCuerpo)
                .lineLimit(1).truncationMode(.tail)
        }
        if let nota = elemento.marcador?.nota {
            Text(TextosZona02e.t("x.nota.en-lista", nota.replacing("\n", with: " ")))
                .font(Estilo.descripcion).foregroundStyle(marcada ? Estilo.textoElegido() : Estilo.textoCuerpo).lineLimit(1)
        }
    }

    /// Solo si la publicación trae imagen: un hueco vacío no dice nada.
    @ViewBuilder
    private var miniatura: some View {
        if !abierta, let url = elemento.miniatura {
            ImagenCivitai(url: url, descripcion: TextosZona02e.t("x.miniatura"), compacta: true, seccion: "x")
                .id(url)
                .frame(width: MedidasListaX.miniatura.width, height: MedidasListaX.miniatura.height)
                .clipShape(Estilo.forma(.control))
                .accessibilityHidden(true)
        }
    }
}

/// El corazón de una publicación, igual en la lista y en la ficha.
struct BotonFavoritaX: View {
    let favorita: Bool
    /// En una fila marcada el fondo está relleno: el acento no se vería.
    var enMarcada = false
    let alCambiar: () -> Void

    private var titulo: String { TextosZona02e.t(favorita ? "x.favorita.quitar" : "x.favorita.poner") }

    var body: some View {
        Button(action: alCambiar) {
            IconoPixel(favorita ? .favoritoActivo : .favorito)
                .foregroundStyle(enMarcada ? Estilo.tinta(elegida: true).icono : favorita ? Estilo.acento : Estilo.iconoTerciario)
                .frame(width: MedidasListaX.altoAcciones, height: MedidasListaX.altoAcciones)
                .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .tooltipBrida(titulo)
        .accessibilityLabel(titulo)
        .accessibilityAddTraits(favorita ? [.isSelected] : [])
    }
}

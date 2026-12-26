//
//  PiezasProyecto.swift — las piezas con las que se enseña un proyecto: su fila, sus paneles y lo que hay dentro
//
//  Un panel dice qué es, cuántas cosas hay y cómo añadir otra, en su primera línea. Vacío ocupa esa línea y una frase.
//

import GestorModelosCore
import SwiftUI

/// Fila de un proyecto o de una plantilla en la lista de la izquierda.
struct FilaListaProyectos: View {
    let nombre: String
    let detalle: String
    let color: Color
    let elegida: Bool
    var sinGuardar = false
    let elegir: () -> Void
    @State private var encima = false

    var body: some View {
        let tinta = Estilo.tinta(elegida: elegida)
        Button(action: elegir) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                // Sobre un relleno del color del propio punto, el filo es lo que lo deja ver.
                Circle().fill(color)
                    .overlay { if elegida { Circle().strokeBorder(tinta.texto, lineWidth: 1) } }
                    .frame(width: 9, height: 9)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(nombre).font(Estilo.mono(13)).foregroundStyle(tinta.texto).lineLimit(2)
                    Text(sinGuardar ? TextosZona02b.texto("zona02b.proyectos.sin-guardar") : detalle)
                        .font(Estilo.ayuda).foregroundStyle(tinta.secundario)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(Estilo.espacioControl)
            .padding(.trailing, Estilo.espacioControl)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fondoElegido(elegida, reposo: encima ? Estilo.rellenoHover : .clear, enFila: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .onHover { encima = $0 }
        .accessibilityLabel([nombre, detalle, sinGuardar ? TextosZona02b.texto("zona02b.proyectos.sin-guardar") : nil]
            .compactMap(\.self).joined(separator: ", "))
        .accessibilityAddTraits(elegida ? [.isSelected] : [])
    }
}

/// Un panel de lo que hay en el proyecto.
struct PanelDeProyecto<Accion: View, Contenido: View>: View {
    let titulo: String
    var recuento = 0
    /// Lo que se dice cuando no hay nada.
    var vacio: String?
    @ViewBuilder let accion: Accion
    @ViewBuilder let contenido: Contenido

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                Text(titulo).font(Estilo.tituloPanel).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
                if recuento > 0 { ConteoBrida(FormatoNumeros.entero(recuento)) }
                Spacer(minLength: Estilo.espacioControl)
                accion
            }
            .frame(minHeight: Estilo.altoControl)
            if let vacio {
                Text(vacio).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 560, alignment: .leading)
            }
            contenido
        }
        .margenCaja(Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .cajaBrida()
    }
}

/// Las filas de un panel. Con muchas se enseñan las primeras y el resto queda a un clic.
struct FilasDeProyecto<Elemento: Identifiable, Fila: View>: View {
    let elementos: [Elemento]
    /// Lo que dice VoiceOver de «Ver más»: de qué.
    let nombre: String
    @ViewBuilder let fila: (Elemento) -> Fila
    @State private var todas = false

    private static var visibles: Int { 6 }

    var body: some View {
        // Una de más no merece un botón: ocupa lo mismo que ella.
        let caben = elementos.count <= Self.visibles + 1
        let aLaVista = todas || caben ? elementos : Array(elementos.prefix(Self.visibles))
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(aLaVista) { elemento in
                fila(elemento).padding(.vertical, Estilo.espacioControl)
                if elemento.id != aLaVista.last?.id { ReglaBrida() }
            }
        }
        if !caben {
            let resto = FormatoNumeros.entero(elementos.count - Self.visibles)
            Button(todas ? TextosZona02a.t("ficha.mapa.ver-menos") : TextosZona02a.t("ficha.mapa.ver-mas", resto)) { todas.toggle() }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(todas ? TextosZona02a.t("ficha.mapa.ver-menos-de", nombre)
                                    : TextosZona02a.t("ficha.mapa.ver-mas-de", resto, nombre))
        }
    }
}

/// Una cosa del proyecto: qué es, un detalle y lo que se puede hacer con ella.
struct FilaDeProyecto<Visual: View, Acciones: View>: View {
    let titulo: String
    let detalle: String
    var ausente = false
    @ViewBuilder let visual: Visual
    @ViewBuilder let acciones: Acciones

    var body: some View {
        HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
            visual
            VStack(alignment: .leading, spacing: 2) {
                Text(titulo).font(Estilo.mono(13)).foregroundStyle(ausente ? Estilo.textoSecundario : Estilo.texto)
                    .lineLimit(2)
                    .tooltipBrida(titulo)
                if !detalle.isEmpty {
                    Text(detalle).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Estilo.espacioControl) { acciones }.fixedSize()
        }
        .accessibilityElement(children: .contain)
    }
}

/// La imagen de una creación o, si no es de verse, el icono de lo que es.
struct MiniaturaCreacion: View {
    let creacion: ResultadoGaleriaProyecto?
    var lado: CGFloat = 44

    var body: some View {
        Group {
            if let imagen = creacion?.imagen {
                ImagenLocalCache(ruta: imagen, lado: 128, descripcion: "").scaledToFill()
            } else {
                IconoPixel(Self.icono(creacion?.tipo)).foregroundStyle(Estilo.iconoTerciario)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Estilo.relleno)
            }
        }
        .frame(width: lado, height: lado)
        .marcoBrida(pieza: .control)
        .accessibilityHidden(true)
    }

    private static func icono(_ tipo: String?) -> IconoBrida {
        ModalidadBrida.desdeClave(tipo == "audio_voz" ? "voz" : tipo)?.icono ?? .galeriaGeneraciones
    }
}

/// Lo que hay en la Galería y aún no está en el proyecto, para añadirlo.
struct HojaAnadirCreaciones: View {
    let resultados: AlmacenResultadosProyecto
    let nombresCatalogo: [String: String]
    let enlazadas: Set<String>
    let anadir: (ResultadoGaleriaProyecto) -> Void
    @Environment(\.cerrarBrida) private var cerrar

    var body: some View {
        let quedan = resultados.filtrados.filter { !enlazadas.contains($0.referencia) }
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            CampoBusquedaBrida(
                texto: Binding { resultados.consulta } set: { resultados.actualizarConsulta($0, nombresCatalogo: nombresCatalogo) },
                indicacion: TextosZona02b.texto("zona02b.proyectos.creaciones.buscar"))
            if resultados.cargando {
                EstadoCargando(seccion: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.157"), forma: .lineas)
            } else if let error = resultados.errorTexto {
                EstadoSinDatos(titulo: TextosZona02b.texto("zona02b.proyectos.creaciones.sin-galeria"), causa: error, esError: true) {
                    Task { await resultados.cargar(nombresCatalogo: nombresCatalogo) }
                }
            } else if quedan.isEmpty {
                Text(resultados.filtrando
                     ? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.160", [resultados.consulta])
                     : resultados.total == 0 ? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.162")
                     : TextosZona02b.texto("zona02b.proyectos.creaciones.ya-estan"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(quedan) { creacion in
                            let titulo = ResultadosGaleriaProyectos.titulo(creacion, nombresCatalogo: nombresCatalogo)
                            FilaDeProyecto(titulo: titulo, detalle: creacion.detalle) {
                                MiniaturaCreacion(creacion: creacion)
                            } acciones: {
                                Button(TextosZona02b.texto("zona02b.proyectos.anadir")) { anadir(creacion) }
                                    .buttonStyle(.bridaSecundario)
                                    .accessibilityLabel("\(TextosZona02b.texto("zona02b.proyectos.anadir")): \(titulo), \(creacion.detalle)")
                            }
                            .padding(.vertical, Estilo.espacioControl)
                            if creacion.id != quedan.last?.id { ReglaBrida() }
                        }
                    }
                    .padding(.trailing, Estilo.espacioControl)
                }
                .barrasBrida()
            }
            HStack {
                Spacer(minLength: 0)
                Button(TextosZona02b.texto("zona02b.proyectos.listo")) { cerrar() }
                    .buttonStyle(.bridaPrimario)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 520, idealWidth: 620, minHeight: 320, idealHeight: 560)
        .onDisappear { resultados.limpiarConsulta(nombresCatalogo: nombresCatalogo) }
    }
}

extension ResultadoGaleriaProyecto {
    /// «Imagen · 24/12/26 10:00».
    @MainActor var detalle: String {
        [TextosGaleria.subtituloTipo(tipo), fechaTexto].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

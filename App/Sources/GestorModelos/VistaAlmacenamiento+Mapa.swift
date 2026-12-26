//
//  VistaAlmacenamiento+Mapa.swift — qué ocupa el disco, a escala
//
//  Bloques proporcionales a los bytes que informa el servicio, del más grande al más pequeño y del acento a la
//  caja. Al elegir uno se ve qué hay dentro, allí mismo, y se puede abrir en Inventario.
//

import GestorModelosCore
import SwiftUI

struct MapaAlmacenamiento: View {
    let respuesta: RespuestaAlmacenamiento
    let entradas: [EntradaMapa]
    let midiendo: Bool
    @Binding var seleccion: BloqueMapa?
    @Environment(EstadoSecciones.self) private var secciones
    @Environment(\.self) private var entorno
    @State private var eje: EjeMapa = .modalidad

    private static let alto: CGFloat = 220
    /// El mapa con su selector y su leyenda, mientras se mide.
    static let altoReservado: CGFloat = alto + 84
    /// Aire entre bloques: los separa la caja, no un borde.
    private static let hueco: CGFloat = 3
    /// Del bloque más grande al más pequeño. Lo que pasa del último comparte su tono y se distingue por su nombre.
    private static let pasos = [0.9, 0.62, 0.4, 0.24, 0.14]

    /// El tono de una categoría, el mismo en su bloque y en la leyenda.
    static func relleno(_ indice: Int) -> Color { EscalaAcento.color(pasos[min(max(0, indice), pasos.count - 1)]) }

    static func rotulo(sobre relleno: Color, en entorno: EnvironmentValues) -> Color {
        EscalaAcento.rotulo(sobre: relleno, en: entorno)
    }

    var body: some View {
        let bloques = PresentacionMapa.bloques(entradas, eje: eje).filter { $0.bytes > 0 }
        let total = PresentacionMapa.total(bloques)
        let resto = max(0, (respuesta.volumen?.usadoBytes ?? total) - total)
        PanelBrida(titulo: TextosZona02d.t("almacenamiento.mapa-titulo"),
                   detalle: entradas.isEmpty ? nil : resumen(total: total, resto: resto)) {
            if entradas.isEmpty, midiendo {
                EstadoCargando(seccion: TextosZona02d.t("almacenamiento.midiendo"), forma: .lineas)
                    .frame(minHeight: Self.altoReservado, alignment: .top)
            } else if bloques.isEmpty {
                Text(TextosZona02d.t("almacenamiento.mapa-vacio"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                SelectorBrida(opciones: EjeMapa.allCases.map { ($0, $0.titulo) },
                              seleccion: Binding(get: { eje }, set: { nuevo in
                                  eje = nuevo
                                  seleccion = nil
                              }),
                              etiquetaAccesible: TextosZona02d.t("almacenamiento.mapa-agrupar"))
                    .tooltipBrida(PresentacionMapa.notaModalidad)
                mapa(bloques)
                leyenda(bloques)
                if let elegido = seleccion { dentro(elegido) }
            }
        }
    }

    private func resumen(total: Int64, resto: Int64) -> String {
        resto > 0
            ? TextosZona02d.t("almacenamiento.mapa-resumen-con-resto", FormatoNumeros.bytes(total), FormatoNumeros.bytes(resto))
            : TextosZona02d.t("almacenamiento.mapa-resumen", FormatoNumeros.bytes(total))
    }

    private func mapa(_ bloques: [BloqueMapa]) -> some View {
        let indices = Dictionary(uniqueKeysWithValues: bloques.enumerated().map { ($0.element.id, $0.offset) })
        return GeometryReader { area in
            let dibujo = PresentacionMapa.layout(bloques, ancho: Double(area.size.width), alto: Double(Self.alto))
            ZStack(alignment: .topLeading) {
                ForEach(dibujo, id: \.bloque.id) { pieza in
                    bloque(pieza.bloque, rect: pieza.rect, relleno: Self.relleno(indices[pieza.bloque.id] ?? 0))
                }
            }
            .frame(width: area.size.width, height: Self.alto, alignment: .topLeading)
        }
        .frame(height: Self.alto)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("almacenamiento.mapa-por", eje.titulo.lowercased()))
    }

    private func bloque(_ bloque: BloqueMapa, rect: RectMapa, relleno: Color) -> some View {
        let elegido = seleccion?.id == bloque.id
        let ancho = max(2, CGFloat(rect.ancho) - Self.hueco), alto = max(2, CGFloat(rect.alto) - Self.hueco)
        // Un bloque estrecho no admite la esquina de un panel: con la de un medidor, relleno y marco casan.
        let forma = Estilo.forma(min(ancho, alto) >= 44 ? .control : .medidor)
        let tinta = Self.rotulo(sobre: relleno, en: entorno)
        let nombre = Self.titulo(bloque), ocupa = FormatoNumeros.bytes(bloque.bytes)
        return Button {
            seleccion = elegido ? nil : bloque
        } label: {
            forma.fill(relleno)
                .overlay(alignment: .topLeading) {
                    // Nombre y tamaño si caben enteros; si no, solo el nombre, o nada: lo dicen la leyenda y la ayuda.
                    ViewThatFits(in: [.horizontal, .vertical]) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(nombre).font(Estilo.mono(13))
                            Text(ocupa).font(Estilo.procedencia).monospacedDigit()
                        }
                        Text(nombre).font(Estilo.procedencia)
                        Color.clear
                    }
                    .foregroundStyle(tinta)
                    .lineLimit(1)
                    .padding(Estilo.espacioControl)
                }
                .overlay {
                    if elegido {
                        forma.strokeBorder(Estilo.texto, lineWidth: 2)
                        forma.inset(by: 2).strokeBorder(Estilo.superficieOpaca, lineWidth: 1)
                    }
                }
                .frame(width: ancho, height: alto)
                .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .tooltipBrida(TextosZona02d.t("comun.formato-dos-partes", nombre, ocupa))
        .accessibilityLabel(TextosZona02d.t("inicio.texto-2", nombre, ocupa))
        .accessibilityAddTraits(elegido ? [.isSelected] : [])
        // Fuera del botón: el clic, el foco y VoiceOver van con el bloque a su sitio.
        .offset(x: CGFloat(rect.x), y: CGFloat(rect.y))
    }

    private func leyenda(_ bloques: [BloqueMapa]) -> some View {
        FlujoBrida(espacio: Estilo.espacioGrupo) {
            ForEach(Array(bloques.enumerated()), id: \.element.id) { indice, bloque in
                HStack(spacing: Estilo.espacioMicro + 2) {
                    Estilo.forma(.medidor).fill(Self.relleno(indice))
                        .overlay { Estilo.forma(.medidor).strokeBorder(Estilo.bordeControl, lineWidth: 1) }
                        .frame(width: 10, height: 10)
                    Text(TextosZona02d.t("comun.formato-dos-partes", Self.titulo(bloque),
                                         FormatoNumeros.bytes(bloque.bytes)))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoCuerpo).monospacedDigit()
                        .lineLimit(1)
                }
                .fixedSize()
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: Lo de dentro

    private static let primeros = 6

    /// Lo que hay en el bloque elegido, de más a menos, justo debajo del mapa.
    private func dentro(_ bloque: BloqueMapa) -> some View {
        let suyas = Self.porModelo(bloque, de: entradas)
        let otras = suyas.dropFirst(Self.primeros)
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(Self.titulo(bloque)).font(Estilo.valorTarjeta).foregroundStyle(Estilo.texto).lineLimit(1)
                Spacer(minLength: 0)
                Button(TextosZona02d.t("almacenamiento.ver-en-inventario")) {
                    if let consulta = bloque.consultaInventario { secciones.filtroInventario = consulta }
                    secciones.seleccionar(.inventario)
                }
                .buttonStyle(.bridaSecundario)
                Button(TextosZona02d.t("comun.cerrar")) { seleccion = nil }
                    .buttonStyle(.bridaSecundario)
            }
            ForEach(suyas.prefix(Self.primeros), id: \.nombre) { filaDentro($0.nombre, $0.bytes, queEs: $0.queEs) }
            if !otras.isEmpty {
                filaDentro(TextosZona02d.cantidad(otras.count, uno: "almacenamiento.mapa-otra", varios: "almacenamiento.mapa-otras"),
                           otras.map(\.bytes).reduce(0, +))
            }
        }
        .padding(.top, Estilo.espacioControl)
        .accessibilityElement(children: .contain)
    }

    /// Lo del bloque, de más a menos. Un modelo repartido en varias descargas es una sola línea.
    static func porModelo(_ bloque: BloqueMapa, de entradas: [EntradaMapa]) -> [(nombre: String, bytes: Int64, queEs: String?)] {
        let ids = Set(bloque.entradas)
        let suyas = entradas.filter { ids.contains($0.id) && $0.bytes > 0 }
        return Dictionary(grouping: suyas, by: nombre)
            .map { (nombre: $0.key, bytes: $0.value.reduce(0) { $0 + $1.bytes }, queEs: $0.value.lazy.compactMap(\.queEs).first) }
            .sorted { ($0.bytes, $1.nombre) > ($1.bytes, $0.nombre) }
    }

    private func filaDentro(_ nombre: String, _ bytes: Int64, queEs: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(nombre).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo).lineLimit(1).truncationMode(.middle)
                if let queEs {
                    Text(verbatim: queEs).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Text(FormatoNumeros.bytes(bytes)).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis).monospacedDigit().fixedSize()
        }
        .accessibilityElement(children: .combine)
    }

    /// Agrupado por motor, el título es su identificador; en los otros dos ejes ya son palabras.
    static func titulo(_ bloque: BloqueMapa) -> String {
        guard bloque.id.hasPrefix(EjeMapa.motor.rawValue), bloque.motores.contains(bloque.titulo) else { return bloque.titulo }
        return PresentacionEvento.motorPresentado(bloque.titulo) ?? bloque.titulo
    }

    /// Un modelo, por su nombre; una carpeta o un motor, por el suyo.
    static func nombre(_ entrada: EntradaMapa) -> String {
        switch entrada.origen {
        case "carpetas": PresentacionEvento.motorPresentado(entrada.titulo) ?? entrada.titulo
        case "huerfanos": EscalaTipoLimpieza.etiqueta(entrada.titulo)
        default: NombreModelo.visible(entrada.titulo).nombre
        }
    }
}

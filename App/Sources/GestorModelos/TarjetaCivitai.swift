//
//  TarjetaCivitai.swift — tarjeta de la rejilla de Civitai
//
//  Portada 4:3 recta con la miniatura (width=450) y, al pasar el puntero, solo las flechas y el contador n/N de muestras. Debajo, siempre visibles: nombre, qué hace,
//  creador · descargas · «me gusta» y lo que ocupa, si cabe y «Descargar» o, si no cabe, «Ver ficha». El alto es fijo (líneas reservadas) para que todas las filas midan lo
//  mismo.
//

import GestorModelosCore
import SwiftUI

struct TarjetaCivitai: View {
    let item: ItemCatalogo
    let elegida: Bool
    /// Retraso de la aparición escalonada; `nil` aparece sin animar.
    let retrasoEntrada: Double?
    var hoverInicial = false
    /// Solo capturas: reproduce el vídeo sin puntero (`--video=<índice>`).
    var videoInicial = false
    @FocusState.Binding var focoResultado: String?
    let abrir: () -> Void
    /// Intérprete de atajos de galería; `nil` usa solo los atajos internos.
    var interpretes: AtajosGaleria? = nil

    @Environment(AlmacenApp.self) private var app: AlmacenApp?
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento
    @State private var preferencias = PreferenciasCivitai.compartidas
    @State private var encima = false
    @State private var reintento = ReintentoDeImagen()
    @State private var pulsada = false
    @State private var muestra = 0
    /// Solo las tarjetas que se escalonan empiezan ocultas: el resto se ve desde el primer fotograma.
    @State private var animada: String?
    private var visible: Bool { retrasoEntrada == nil || animada == item.id }
    private var enfocada: Bool { focoResultado == item.id }

    private var muestras: [MuestraGaleria] { item.muestras(adultos: preferencias.contenidoAdultos) }
    private var actual: MuestraGaleria? { muestras.isEmpty ? nil : muestras[min(muestra, muestras.count - 1)] }
    private var mostrarHover: Bool { encima || hoverInicial || enfocada }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            portada
            ReglaBrida()
            pieTarjeta
        }
        // La portada llega al borde: la tarjeta entera toma la forma del estilo.
        .clipShape(Estilo.forma(.panel))
        .cajaBrida(borde: elegida ? Estilo.texto : (mostrarHover ? Estilo.lineaFuerte : nil), foto: true)
        .overlay {
            AnilloFocoBrida(visible: enfocada, inset: -Estilo.vueloMarca, forma: .pieza(.panel))
        }
        .scaleEffect(pulsada && !reducirMovimiento ? MovimientoBrida.escalaPulsacion : 1)
        .opacity(visible ? 1 : 0)
        .offset(y: visible || reducirMovimiento ? 0 : 8)
        .contentShape(Rectangle())
        .onHover { dentro in
            withAnimation(reducirMovimiento ? nil : MovimientoBrida.muelle(.rapido)) { encima = dentro }
        }
        .onTapGesture { abrir() }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in if !pulsada { withAnimation(MovimientoBrida.muelle(.rapido)) { pulsada = true } } }
                .onEnded { _ in withAnimation(MovimientoBrida.muelle(.estandar)) { pulsada = false } }
        )
        .focusable()
        .focused($focoResultado, equals: item.id)
        .focusEffectDisabled()
        // El teclado no anima: cambia la muestra al instante.
        .teclasTarjeta(interpretes: interpretes, abrir: abrir, mover: { mover($0, animar: false) })
        .alCambiarDeDato(item.id, poner: { _ in aparecer() }, quitar: { _ in muestra = 0 })
        .accessibilityElement(children: .contain)
        .accessibilityLabel(etiquetaAccesible)
        .accessibilityAddTraits(elegida ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { abrir() }
        .accessibilityAction(named: TextosZona02c.t("civitai.muestra-siguiente")) { _ = mover(1, animar: false) }
        .accessibilityAction(named: TextosZona02c.t("civitai.muestra-anterior")) { _ = mover(-1, animar: false) }
        .accessibilityActions {
            if let app, item.instaladoItem != true, item.encaje?.seDecideEnLaFicha != true {
                Button(TextosZona02a.t("ejecucion.descargar")) { app.descargar(item, de: .civitai) }
            }
            if let accion = reintento.accion {
                Button(TextosZona02d.t("cargador.reintentar-la-carga-de-la-imagen"), action: accion)
            }
        }
        // Arrastrar la tarjeta fuera de la app entrega su enlace.
        .enlaceDeTarjeta(item, proveedor: .civitai)
    }

    // MARK: - Portada

    private var portada: some View {
        Color.clear
            .aspectRatio(4 / 3, contentMode: .fit)
            .overlay {
                EnDosTiempos {
                    if let actual, actual.esVideo {
                        // Solo con el puntero encima se reproduce; al salir se suelta.
                        VideoMuestraCivitai(muestra: actual, relleno: .fill, encima: encima, pedido: videoInicial,
                                            descripcion: TextosZona02c.t("civitai.video-muestra", item.nombre ?? item.id))
                            .id(actual.id)
                    } else {
                        // Miniatura del CDN a 450.
                        // El difuminado se aplica solo al píxel mostrado.
                        MuestraPosiblementeAdulto(muestra: actual, relleno: .fill,
                                                  descripcion: TextosZona02c.t("civitai.muestra-de", item.nombre ?? item.id),
                                                  soloMiniatura: true,
                                                  maxBytes: PoliticaImagenes.maxBytesMiniatura)
                    }
                }
                .environment(\.reintentoDeImagen, reintento)
                .scaleEffect(mostrarHover && !reducirMovimiento ? 1.03 : 1)
            }
            .clipped()
            .overlay(alignment: .bottom) {
                if muestras.isEmpty {
                    Text(TextosZona02c.t("civitai.sin-muestra"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .padding(.bottom, Estilo.espacioTarjeta)
                }
            }
            .overlay(alignment: .topLeading) { insignias }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: Estilo.espacioControl) {
                    contador
                    FavoritosBoton(proveedor: .civitai, modeloId: item.id, titulo: item.nombre ?? item.id,
                                   modalidad: item.modalidad, sobreImagen: true)
                }
                .padding(Estilo.espacioControl)
            }
            .overlay { if mostrarHover && muestras.count > 1 { flechas.transition(.opacity) } }
    }

    private var insignias: some View {
        FlujoBrida(espacio: Estilo.espacioMicro) {
            if let tipo = item.tipo, !tipo.isEmpty { InsigniaImagen(InsigniasCivitai.etiquetaTipo(tipo)) }
            if let base = item.versionActual?.baseModel ?? item.baseModels.first { InsigniaImagen(base) }
            if item.instaladoItem == true {
                InsigniaEstadoImagen(TextosZona02c.t("civitai.insignia.instalado"), color: Estilo.estadoActivo)
            }
            if InsigniasCivitai.tieneActualizacion(item) {
                InsigniaEstadoImagen(TextosZona02c.t("civitai.insignia.actualizacion"), color: Estilo.estadoTrabajando)
            }
            if InsigniasCivitai.tieneAccesoAnticipado(item) {
                InsigniaEstadoImagen(TextosZona02c.t("civitai.insignia.acceso-anticipado"), color: Estilo.estadoTrabajando)
            }
        }
        .padding(Estilo.espacioControl)
        // Centradas con el corazón, que mide 28.
        .padding(.top, 4)
        // El corazón está siempre en la esquina, como en la Galería; con el contador n/N, las insignias dejan sitio a los dos.
        .padding(.trailing, mostrarHover && muestras.count > 1 ? 92 : 36)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var contador: some View {
        if mostrarHover, muestras.count > 1 {
            InsigniaImagen("\(min(muestra, muestras.count - 1) + 1)/\(muestras.count)", mayusculas: false)
                .monospacedDigit()
                .accessibilityHidden(true)
        }
    }

    /// Línea fija bajo el tipo: avatar y creador, descargas y «me gusta».
    /// Reserva su alto aunque falte algún dato, para que las filas midan igual.
    private var lineaComunidad: some View {
        HStack(spacing: Estilo.espacioControl) {
            if let creador = item.creador?.nombre {
                HStack(spacing: 6) {
                    ImagenCivitai(url: PoliticaImagenes.url(item.creador?.avatar), icono: .creador,
                                  descripcion: TextosZona02c.t("civitai.avatar-de", creador), compacta: true,
                                  seccion: "civitai")
                        .frame(width: 16, height: 16)
                    Text(creador).lineLimit(1).truncationMode(.tail)
                }
                .layoutPriority(1)
            } else {
                Text(TextosZona02c.t("civitai.creador-sin-dato")).lineLimit(1).foregroundStyle(Estilo.textoSecundario)
            }
            Spacer(minLength: 0)
            if let descargas = item.estadisticas?.descargas ?? item.descargas {
                dato(.contadorDescargas, FormatoNumeros.compactoCivitai(descargas))
            }
            if let gustos = item.estadisticas?.meGusta {
                dato(.meGusta, FormatoNumeros.compactoCivitai(gustos))
            }
        }
        .font(Estilo.mono(11))
        .foregroundStyle(Estilo.textoEnfasis)
        .frame(height: Estilo.conLetra(18))
    }

    private func dato(_ icono: IconoBrida, _ valor: String) -> some View {
        HStack(spacing: 4) {
            IconoPixel(icono).foregroundStyle(Estilo.textoSecundario)
            Text(valor).monospacedDigit()
        }
        .fixedSize()
    }

    private var flechas: some View {
        HStack {
            flecha(.muestraAnterior, TextosZona02c.t("civitai.muestra-anterior"), -1)
            Spacer(minLength: 0)
            flecha(.muestraSiguiente, TextosZona02c.t("civitai.muestra-siguiente"), 1)
        }
        .padding(.horizontal, Estilo.espacioControl)
    }

    private func flecha(_ icono: IconoBrida, _ titulo: String, _ paso: Int) -> some View {
        Button {
            _ = mover(paso, animar: true)
        } label: {
            IconoPixel(icono)
                .foregroundStyle(Estilo.texto)
                .controlSobreImagen()
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .accessibilityLabel(titulo)
        .tooltipBrida(titulo)
    }

    // MARK: - Pie

    private var pieTarjeta: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(item.nombre ?? item.id)
                .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                .lineLimit(2, reservesSpace: true)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .tooltipBrida(item.nombre ?? item.id)
            // La modalidad va aquí, sobre fondo neutro, y no sobre la foto donde los chips la tapaban.
            InsigniaModalidad(clave: item.modalidad)
            // El tipo y el modelo base ya van sobre la imagen; aquí, qué se consigue con él. El hueco es siempre de
            // dos líneas con su interlineado, que `reservesSpace` no cuenta: así todas las tarjetas miden igual.
            Text(verbatim: "\n").font(Estilo.descripcion).hidden()
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .topLeading) {
                    Text(paraQue).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).lineLimit(2)
                }
            lineaComunidad
            HStack(spacing: Estilo.espacioControl) {
                EnDosTiempos { EncajeVista(encaje: item.encaje, alineacion: .leading) }
                Spacer(minLength: 0)
                EnDosTiempos { DescargarOVerFicha(proveedor: .civitai, item: item, abrir: abrir) }
            }
            .frame(minHeight: Estilo.conLetra(32))
        }
        .margenCaja(Estilo.espacioGrupo)
    }

    private var lineaTipo: String {
        let partes = [item.tipo, item.versionActual?.baseModel ?? item.baseModels.first]
            .compactMap { $0 }.filter { !$0.isEmpty }
        return partes.isEmpty ? TextosZona02c.t("civitai.tipo-sin-dato") : partes.joined(separator: " · ")
    }

    private var paraQue: String { ParaQueSirve.frase(item, proveedor: .civitai) }

    private var etiquetaAccesible: String {
        var partes = [item.nombre ?? item.id, lineaTipo, paraQue, PresentacionEncaje.etiqueta(item.encaje)]
        if let creador = item.creador?.nombre { partes.append(TextosZona02c.t("civitai.de-creador", creador)) }
        if let descargas = item.estadisticas?.descargas ?? item.descargas {
            partes.append(FormatoNumeros.plural(descargas, TextosZona02c.t("civitai.descarga-uno"), TextosZona02c.t("civitai.descarga-varias")))
        }
        if let gustos = item.estadisticas?.meGusta {
            partes.append(FormatoNumeros.plural(gustos, TextosZona02c.t("civitai.me-gusta-uno"), TextosZona02c.t("civitai.me-gusta-varias")))
        }
        if item.instaladoItem == true { partes.append(TextosZona02c.t("civitai.instalado")) }
        if InsigniasCivitai.tieneActualizacion(item) { partes.append(TextosZona02c.t("civitai.actualizacion-disponible")) }
        if InsigniasCivitai.tieneAccesoAnticipado(item) { partes.append(TextosZona02c.t("civitai.acceso-anticipado")) }
        if muestras.count > 1 { partes.append(TextosZona02c.t("civitai.muestra-n-de-m", "\(min(muestra, muestras.count - 1) + 1)", "\(muestras.count)")) }
        return partes.joined(separator: ", ")
    }

    // MARK: - Acciones

    private func mover(_ paso: Int, animar: Bool) -> KeyPress.Result {
        guard muestras.count > 1 else { return .ignored }
        let siguiente = (muestra + paso + muestras.count) % muestras.count
        withAnimation(animar && !reducirMovimiento ? MovimientoBrida.muelle(.estandar) : nil) { muestra = siguiente }
        return .handled
    }

    private func aparecer() {
        // Sin retraso ya se ve: apuntarlo volvería a dibujar la tarjeta entera cada vez que cambia de dato.
        guard retrasoEntrada != nil, animada != item.id else { return }
        if let retrasoEntrada, !reducirMovimiento {
            withAnimation(MovimientoBrida.muelle(.entrada).delay(retrasoEntrada)) { animada = item.id }
        } else {
            animada = item.id
        }
    }
}

/// Insignia de estado sobre la imagen: superficie opaca y borde de 1 pt,
/// igual que CHECKPOINT o LORA. El punto y el texto llevan el color de estado
/// para que se lea también sobre miniaturas claras.
struct InsigniaEstadoImagen: View {
    let texto: String
    var color: Color = Estilo.estadoActivo

    init(_ texto: String, color: Color = Estilo.estadoActivo) {
        self.texto = texto
        self.color = color
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(Estilo.rotuloEtiqueta(texto))
                .font(Estilo.etiqueta)
                .tracking(Estilo.seguimientoEtiqueta)
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 20)
        .background(Estilo.superficieOpaca, in: Estilo.forma(.insignia))
        .overlay { Estilo.forma(.insignia).strokeBorder(Estilo.lineaFuerte, lineWidth: 1) }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// Insignia sobre la imagen: superficie opaca, borde de 1 pt y mono 10 en mayúsculas.
/// `icono` antepone el icono del catálogo cuando la insignia es una acción
/// (plegar o desplegar etiquetas) y el texto queda como contador.
struct InsigniaImagen: View {
    let texto: String
    var mayusculas = true
    var icono: IconoBrida?

    init(_ texto: String, mayusculas: Bool = true, icono: IconoBrida? = nil) {
        self.texto = texto
        self.mayusculas = mayusculas
        self.icono = icono
    }

    var body: some View {
        HStack(spacing: 4) {
            if let icono {
                IconoPixel(icono)
            }
            if !texto.isEmpty {
                Text(mayusculas ? Estilo.rotuloEtiqueta(texto) : texto)
                    .font(Estilo.etiqueta)
                    .tracking(mayusculas ? Estilo.seguimientoEtiqueta : 0)
            }
        }
        .foregroundStyle(Estilo.texto)
        .lineLimit(1)
        .padding(.horizontal, 6)
        .frame(minHeight: 20)
        .background(Estilo.superficieOpaca, in: Estilo.forma(.insignia))
        .overlay { Estilo.forma(.insignia).strokeBorder(Estilo.lineaFuerte, lineWidth: 1) }
        .fixedSize()
    }
}

extension FormatoNumeros {
    /// 2378913 → «2,4 M»; 53036 → «53 K»; por debajo de mil, el entero.
    static func compactoCivitai(_ valor: Int) -> String {
        switch valor {
        case 1_000_000...:
            return decimal(Double(valor) / 1_000_000, fraccion: 0...1) + " M"
        case 10_000...:
            return entero(Int((Double(valor) / 1000).rounded())) + " K"
        case 1000...:
            return decimal(Double(valor) / 1000, fraccion: 0...1) + " K"
        default:
            return entero(valor)
        }
    }
}

/// Teclas de la tarjeta. Cada tecla es el atajo vigente de su comando en el
/// registro, así que una reasignación actúa sin reiniciar. El foco en campos de
/// texto no se intercepta: la acción la decide el intérprete.
private struct TeclasTarjeta: ViewModifier {
    @Environment(PreferenciasApp.self) private var preferencias
    let interpretes: AtajosGaleria?
    let abrir: () -> Void
    let mover: (Int) -> KeyPress.Result

    /// Comandos de galería con tecla, en el orden del catálogo.
    private static let comandos = [
        "galeria.abrir", "galeria.ver", "galeria.anterior", "galeria.siguiente",
        "galeria.cancelar", "galeria.copiar", "galeria.planificar", "galeria.filtrar",
    ]

    func body(content: Content) -> some View {
        content.onKeyPress(phases: .down) { pulsacion in
            let atajos = preferencias.atajos
            guard let comando = Self.comandos.first(where: {
                atajos.combinacion(de: $0)?.coincide(con: pulsacion) == true
            }) else { return .ignored }
            return accion(de: comando)
        }
    }

    private func accion(de comando: String) -> KeyPress.Result {
        switch comando {
        case "galeria.anterior": return mover(-1)
        case "galeria.siguiente": return mover(1)
        case "galeria.abrir":
            if let interpretes, interpretes.atajo(.abrirFicha) { return .handled }
            abrir()
            return .handled
        case "galeria.ver":
            if let interpretes, interpretes.atajo(.verMuestra) { return .handled }
            abrir()
            return .handled
        case "galeria.copiar": return consumir(.copiar)
        case "galeria.planificar": return consumir(.planificar)
        case "galeria.filtrar": return consumir(.filtrar)
        case "galeria.cancelar": return consumir(.cancelar)
        default: return .ignored
        }
    }

    private func consumir(_ intencion: IntencionAtajoGaleria) -> KeyPress.Result {
        guard let interpretes, interpretes.atajo(intencion) else { return .ignored }
        return .handled
    }
}

extension View {
    func teclasTarjeta(interpretes: AtajosGaleria?, abrir: @escaping () -> Void,
                       mover: @escaping (Int) -> KeyPress.Result) -> some View {
        modifier(TeclasTarjeta(interpretes: interpretes, abrir: abrir, mover: mover))
    }
}

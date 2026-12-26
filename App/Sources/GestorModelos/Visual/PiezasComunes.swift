//
//  PiezasComunes.swift — medidores, logos, estado y gráficos compartidos
//
//  Aquí vive la única implementación de cada medidor, logo y gráfico, con
//  los tokens del lenguaje OpenCode de Brida (DESIGN.md).
//

import AppKit
import Charts
import GestorModelosCore
import SwiftUI

// MARK: - Identidad del modelo

/// Logo del proveedor cuando existe; monograma Brida si no hay una marca utilizable.
///
/// El identificador (`Qwen/Qwen3.8-27B`, `hy4-flash`, `Qwen3.5-0.8b`) se resuelve
/// contra `LogoProveedor`, que conoce las organizaciones con logo oficial
/// empaquetado. Inventario, Inicio y la ficha usan este mismo icono, así que ninguna
/// lista cae al icono genérico donde hay un logo oficial.
struct IconoModelo: View {
    let id: String
    let tamano: CGFloat
    /// Nombre visible, por si el `id` es opaco y la marca solo está en el nombre.
    var nombre: String?

    init(id: String, tamano: CGFloat, nombre: String? = nil) {
        self.id = id
        self.tamano = tamano
        self.nombre = nombre
    }

    var body: some View {
        Group {
            if let resuelto = logoResuelto {
                Image(nsImage: resuelto.imagen)
                    .renderingMode(resuelto.imagen.isTemplate ? .template : .original)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundStyle(Estilo.texto)
                    .modifier(PlacaLogo(placa: resuelto.placa, margen: tamano * 0.10, suelto: tamano * 0.12))
                    .accessibilityHidden(true)
            } else if let glifo = glifoSinLogo {
                // Sin logo oficial publicado: glifo neutro de modalidad de
                // `IconoBrida`, nunca monograma ni avatar.
                IconoPixel(glifo, tamano: tamano >= 40 ? .grande : .normal)
                    .foregroundStyle(Estilo.textoSecundario)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Estilo.relleno, in: Estilo.forma(.panel))
                    .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                    .tooltipBrida(LogoProveedor.tooltipSinLogoOficial)
                    .accessibilityHidden(true)
            } else if let iniciales = NombreModelo.monograma(id: id, nombre: nombre) {
                // Sin logo empaquetado: monograma propio del fabricante o de la familia, nunca el
                // mismo icono genérico para modelos distintos.
                Text(iniciales)
                    .font(Estilo.mono(tamano * 0.34))
                    .foregroundStyle(Estilo.textoEnfasis)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                    .accessibilityHidden(true)
            } else {
                // Sin fabricante reconocible: icono genérico, sin el acento (reservado al foco).
                IconoPixel(.modeloGenerico, tamano: tamano >= 40 ? .grande : .normal)
                    .foregroundStyle(Estilo.textoSecundario)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: tamano, height: tamano)
    }

    private var glifoSinLogo: IconoBrida? {
        LogoProveedor.glifoSinLogoDeMarca(para: id)
            ?? nombre.flatMap { LogoProveedor.glifoSinLogoDeMarca(para: $0) }
    }

    /// Logo oficial empaquetado para el id, o para el nombre visible si el id no lo dice.
    private var logoResuelto: (imagen: NSImage, placa: EstiloPlacaLogo)? {
        if let archivo = LogoProveedor.archivo(para: id),
           let imagen = LogoProveedor.imagen(nombre: archivo) {
            return (imagen, LogoProveedor.placa(paraArchivo: archivo))
        }
        if let nombre,
           let archivo = LogoProveedor.archivo(para: nombre),
           let imagen = LogoProveedor.imagen(nombre: archivo) {
            return (imagen, LogoProveedor.placa(paraArchivo: archivo))
        }
        // `hy4-flash` es de Tencent por convención del catálogo, no por su id.
        if id.lowercased().contains("hy4"),
           let imagen = LogoProveedor.imagen(nombre: "tencent") {
            return (imagen, LogoProveedor.placa(paraArchivo: "tencent"))
        }
        return nil
    }
}

/// El fondo que necesita un logo para verse, con la forma de las cajas del estilo.
private struct PlacaLogo: ViewModifier {
    let placa: EstiloPlacaLogo
    /// Aire alrededor del logo con placa, y sin ella.
    let margen: CGFloat
    var suelto: CGFloat = 0
    @Environment(\.colorScheme) private var aspecto

    private var fondo: Color? {
        switch placa.visible(oscuro: aspecto == .dark) {
        case .ninguna, .claraEnOscuro, .oscuraEnClaro: nil
        case .oscura: Color(white: 0.13)
        case .neutra: Estilo.relleno
        case .clara: Color(white: 0.96)
        }
    }

    func body(content: Content) -> some View {
        // Un logo opaco ya es su propia placa: llega al borde y toma su esquina. Con aire alrededor se veía un cuadrado
        // de esquinas rectas dentro de otro redondo.
        content
            .padding(fondo == nil ? suelto : (placa == .neutra ? 0 : margen))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(Estilo.forma(.panel))
            .background {
                if let fondo { Estilo.forma(.panel).fill(fondo) }
            }
            .overlay {
                if fondo != nil { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
            }
    }
}

/// Logo oficial de un motor de inferencia: resuelve por `LogoProveedor.imagen(paraMotor:)` con
/// soporte de plantilla en claro y oscuro y placa coherente para PNG opacos.
struct IconoMotor: View {
    let id: String
    var tamano: CGFloat = 18

    var body: some View {
        Group {
            if let archivo = LogoProveedor.archivo(paraMotor: id),
               let imagen = LogoProveedor.imagen(nombre: archivo) {
                Image(nsImage: imagen)
                    .renderingMode(imagen.isTemplate ? .template : .original)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundStyle(Estilo.texto)
                    .modifier(PlacaLogo(placa: LogoProveedor.placa(paraArchivo: archivo), margen: tamano * 0.10))
                    .accessibilityHidden(true)
            } else if let glifo = LogoProveedor.glifoSinLogoDeMarca(paraMotor: id) {
                IconoPixel(glifo, tamano: tamano >= 32 ? .grande : .normal)
                    .foregroundStyle(Estilo.textoSecundario)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Estilo.relleno, in: Estilo.forma(.panel))
                    .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                    .tooltipBrida(LogoProveedor.tooltipSinLogoOficial)
                    .accessibilityHidden(true)
            } else {
                Text(String(id.prefix(2)).uppercased())
                    .font(Estilo.mono(tamano * 0.45))
                    .foregroundStyle(Estilo.textoSecundario)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                    .accessibilityHidden(true)
            }
        }
        .frame(width: tamano, height: tamano)
    }
}

// MARK: - Medidores

struct BarraCapacidad: View {
    let fraccion: Double
    let tinte: Color
    var altura: CGFloat = 7
    /// Cuando la barra no va acompañada de un texto que ya anuncia el porcentaje,
    /// pasar esta etiqueta expone el progreso a VoiceOver (etiqueta + valor en %).
    var etiquetaAccesible: String? = nil
    /// La anchura se interpola con el token estándar solo cuando llega un valor
    /// real nuevo; con Reducir movimiento el cambio es inmediato.
    @Environment(\.reducirMovimientoBrida) private var reducir

    private var acotada: Double { max(0, min(1, fraccion)) }

    /// Texto accesible que el modificador aplica a la barra; `nil` cuando la barra es decorativa.
    var accesibilidadResuelta: (etiqueta: String, valor: String)? {
        guard let etiquetaAccesible else { return nil }
        return TextosAccesibilidadBrida.progreso(etiqueta: etiquetaAccesible, fraccion: acotada)
    }

    var body: some View {
        let barra = GeometryReader { geo in
            ZStack(alignment: .leading) {
                Estilo.forma(.medidor).fill(tinte.opacity(0.16))
                Estilo.forma(.medidor).fill(tinte)
                    .frame(width: acotada * geo.size.width)
                    .animation(MovimientoBrida.movimiento(.estandar, reducir: reducir), value: acotada)
            }
        }
        .frame(height: altura)

        if let texto = accesibilidadResuelta {
            barra
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(texto.etiqueta)
                .accessibilityValue(texto.valor)
        } else {
            barra.accessibilityHidden(true)
        }
    }
}

// MARK: - Chips de datos reales

/// Estado del modelo: insignia solo cuando hay algo que señalar (Cargado,
/// Trabajando, Cargando, Error); «Parado» y «En marcha», el de un servicio, van
/// como texto, sin caja.
/// Cruza `activo` del inventario con el último trabajo de carga del backend.
struct ChipEstadoModelo: View {
    let fila: FilaModelo
    @Environment(AlmacenApp.self) private var almacen: AlmacenApp?

    private var estado: EstadoCargaModelo {
        if let almacen { return almacen.estadoDeCarga(fila.modelo) }
        return EstadoCargaModelo(activo: fila.modelo.activo, carga: nil)
    }

    private var etiqueta: String { TextosZona02c.etiquetaCarga(estado, servicio: fila.esServicioEnMarcha) }

    var body: some View {
        // Cargando, cargado y parado se funden en el mismo sitio; al terminar de cargar, el gesto del tema.
        ZStack(alignment: .leading) { contenido.transition(.opacity) }
            .cambioDeEstado(estado)
            .protagonista(al: estado, cuando: { $0 == .cargando && $1 == .cargado }, pieza: .insignia)
    }

    @ViewBuilder
    private var contenido: some View {
        switch estado {
        case .cargando: InsigniaBrida(etiqueta + "…", tono: .trabajando)
        case .cargado where fila.esServicioEnMarcha:
            HStack(spacing: Estilo.espacioMicro) {
                Circle().fill(Estilo.estadoActivo).frame(width: 6, height: 6).accessibilityHidden(true)
                Text(etiqueta).font(Estilo.mono(11)).foregroundStyle(Estilo.textoCuerpo)
            }
            .fixedSize()
            .tooltipBrida(EncendidoModelo.servicio)
        case .cargado: InsigniaBrida(etiqueta, tono: .activo)
        case .error:
            InsigniaBrida(etiqueta, tono: .error)
                .tooltipBrida(estado.motivoError ?? TextosZona02d.t("piezas.la-ultima-accion-no-se-completo"))
        case .parado:
            // Una pieza no se enciende: dice lo que es.
            Text(fila.ejecucion?.estado == .pieza ? PresentacionEjecucion.insignia(fila.ejecucion).texto : etiqueta)
                .font(Estilo.mono(11))
                .foregroundStyle(Estilo.textoSecundario)
                .fixedSize()
        }
    }
}

// MARK: - Gráficos

/// Memoria del sistema en UNA barra apilada: modelos, resto reservado y libre
/// (tramos disjuntos que suman la RAM).
/// Los segmentos de 0 GiB no se dibujan ni entran en la leyenda, de modo que
/// cada marca de color de la leyenda existe en la barra.
struct GraficoMemoria: View {
    let puntos: [PuntoMemoria]
    var altura: CGFloat = 112

    /// El volumen de datos tiene otra escala y se muestra en su propio medidor.
    static func segmentos(_ puntos: [PuntoMemoria]) -> [PuntoMemoria] {
        puntos.filter { $0.tipo != .disco && $0.gib > 0.05 }
    }

    static func color(_ tipo: TipoMemoria) -> Color {
        switch tipo {
        case .wiring: return Estilo.acento
        case .modelos: return Estilo.estadoActivo
        case .margen: return Estilo.iconoTerciario
        case .disco: return Estilo.lineaFuerte
        }
    }

    private var segmentos: [PuntoMemoria] { Self.segmentos(puntos) }
    private var total: Double { segmentos.map(\.gib).reduce(0, +) }
    private var sinModelos: Bool {
        (puntos.first { $0.tipo == .modelos }?.gib ?? 0) <= 0.05
    }

    var body: some View {
        if segmentos.isEmpty {
            Text(TextosZona02d.t("piezas.sin-lectura-de-memoria-en-esta"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        } else {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                Chart(segmentos) { punto in
                    BarMark(
                        x: .value("GB", punto.gib),
                        y: .value(TextosZona02d.t("comun.memoria"), TextosZona02d.t("comun.memoria")),
                        height: .fixed(24)
                    )
                    .foregroundStyle(Self.color(punto.tipo))
                    .accessibilityLabel(punto.etiqueta)
                    .accessibilityValue(FormatoNumeros.gib(punto.gib))
                }
                .chartXScale(domain: 0...max(total, 1))
                .chartYAxis(.hidden)
                .chartLegend(.hidden)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine().foregroundStyle(Estilo.linea)
                        AxisValueLabel().font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
                    }
                }
                .frame(height: 64)
                .accessibilityLabel(TextosZona02d.t("capacidad.memoria-del-sistema"))
                .accessibilityChartDescriptor(descriptorMemoria)

                FlujoBrida(espacio: Estilo.espacioGrupo) {
                    ForEach(segmentos) { punto in
                        HStack(spacing: 6) {
                            Rectangle().fill(Self.color(punto.tipo)).frame(width: 8, height: 8)
                                .accessibilityHidden(true)
                            Text("\(punto.etiqueta) \(FormatoNumeros.gib(punto.gib))")
                                .font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
                                .lineLimit(1)
                        }
                        .fixedSize()
                    }
                }
                if sinModelos {
                    Text(TextosZona02d.t("piezas.ningun-modelo-ocupa-memoria-ahora-mismo"))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
        }
    }

    private var resumenMemoria: String {
        TextosAccesibilidadBrida.resumenGraficoMemoria(
            segmentos.map { ($0.etiqueta, $0.gib) },
            sinModelos: sinModelos
        )
    }

    var descriptorMemoria: DescriptorGraficaBrida {
        DescriptorGraficaBrida(
            titulo: TextosZona02d.t("capacidad.memoria-del-sistema"),
            resumen: resumenMemoria,
            ejeX: TextosZona02d.t("piezas.categoria"),
            ejeY: TextosZona02d.t("comun.memoria"),
            unidadY: "GB",
            series: [
                SerieGraficaAccesible(
                    nombre: TextosZona02d.t("comun.memoria"),
                    continua: false,
                    puntos: segmentos.enumerated().map { indice, punto in
                        PuntoGraficaAccesible(
                            x: Double(indice + 1),
                            y: punto.gib,
                            etiqueta: TextosZona02d.t("voz.texto-2", "\(punto.etiqueta)", "\(FormatoNumeros.gib(punto.gib))"),
                            categoriaX: punto.etiqueta
                        )
                    }
                )
            ],
            categoriasX: segmentos.map(\.etiqueta)
        )
    }
}

/// Historial real de tok/s por motor, leído de pruebas.jsonl.
struct GraficoRendimiento: View {
    let puntos: [PuntoRendimiento]
    var altura: CGFloat = 150

    private var motores: [String] { Array(Set(puntos.map(\.motor))).sorted() }
    private var maximo: PuntoRendimiento? { puntos.max(by: { $0.tokS < $1.tokS }) }
    private var ultimo: PuntoRendimiento? { puntos.last }
    /// Si el máximo es la última medición, se muestra una sola cifra.
    private var coinciden: Bool { maximo?.tokS == ultimo?.tokS && maximo?.motor == ultimo?.motor }

    var body: some View {
        if puntos.isEmpty {
            Text(TextosZona02d.t("piezas.sin-pruebas-locales-registradas-apareceran-aqui"))
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoSecundario)
                .frame(maxWidth: .infinity, minHeight: altura, alignment: .topLeading)
        } else {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                HStack(spacing: Estilo.espacioSeccion) {
                    if coinciden {
                        resumen(TextosZona02d.t("piezas.maximo-y-ultimo"), maximo)
                    } else {
                        resumen(TextosZona02d.t("piezas.maximo"), maximo)
                        resumen(TextosZona02d.t("piezas.ultimo"), ultimo)
                    }
                    Spacer(minLength: 0)
                }
                // Una barra por medición (x = id): dos pruebas de la misma hora
                // ya no se apilan con una costura. Base en cero y eje con rejilla.
                Chart(puntos) { punto in
                    BarMark(
                        x: .value(TextosZona02d.t("piezas.medicion"), punto.id),
                        y: .value("tok/s", punto.tokS),
                        width: .ratio(0.6)
                    )
                    .foregroundStyle(Estilo.acento)
                    .accessibilityLabel(TextosZona02d.t("piezas.texto", "\(PresentacionEvento.motorPresentado(punto.motor) ?? punto.motor)", "\(punto.modelo)", "\(punto.hora)"))
                    .accessibilityValue(FormatoNumeros.tokS(punto.tokS))
                }
                .chartYScale(domain: .automatic(includesZero: true))
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                        AxisGridLine().foregroundStyle(Estilo.linea)
                        AxisValueLabel().font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
                    }
                }
                .chartYAxisLabel(position: .leading, alignment: .center) {
                    Text("tok/s").font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
                }
                .chartLegend(.hidden)
                // Aire sobre el eje: ninguna etiqueta queda a menos de 8 pt del texto de arriba.
                .padding(.top, Estilo.espacioGrupo)
                .frame(minHeight: altura, maxHeight: altura * 1.6)
                .accessibilityLabel(TextosZona02d.t("piezas.historial-de-rendimiento-por-motor"))
                .accessibilityChartDescriptor(descriptorRendimiento)
            }
        }
    }

    private var resumenRendimiento: String {
        TextosAccesibilidadBrida.resumenGraficoRendimiento(
            total: puntos.count,
            maximo: maximo.map { ($0.tokS, PresentacionEvento.motorPresentado($0.motor) ?? $0.motor, $0.hora) },
            ultimo: ultimo.map { ($0.tokS, PresentacionEvento.motorPresentado($0.motor) ?? $0.motor, $0.hora) }
        )
    }

    var descriptorRendimiento: DescriptorGraficaBrida {
        let categorias = puntos.enumerated().map { indice, punto in
            let motor = PresentacionEvento.motorPresentado(punto.motor) ?? punto.motor
            return TextosZona02d.t("piezas.texto-2", "\(indice + 1)", "\(motor)", "\(punto.hora)")
        }
        return DescriptorGraficaBrida(
            titulo: TextosZona02d.t("piezas.historial-de-rendimiento"),
            resumen: resumenRendimiento,
            ejeX: TextosZona02d.t("piezas.medicion"),
            ejeY: TextosZona02d.t("voz.velocidad"),
            unidadY: "tok/s",
            series: [
                SerieGraficaAccesible(
                    nombre: TextosZona02d.t("piezas.mediciones"),
                    continua: false,
                    puntos: puntos.enumerated().map { indice, punto in
                        let motor = PresentacionEvento.motorPresentado(punto.motor) ?? punto.motor
                        return PuntoGraficaAccesible(
                            x: Double(indice + 1),
                            y: punto.tokS,
                            etiqueta: TextosZona02d.t("piezas.texto-3", "\(motor)", "\(punto.modelo)", "\(punto.hora)", "\(FormatoNumeros.tokS(punto.tokS))"),
                            categoriaX: categorias[indice]
                        )
                    }
                )
            ],
            categoriasX: categorias
        )
    }

    private func resumen(_ titulo: String, _ punto: PuntoRendimiento?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            EtiquetaBrida(titulo)
            Text(punto.map { FormatoNumeros.tokS($0.tokS) } ?? TextosZona02d.t("comun.sin-dato"))
                .font(Estilo.mono(15))
                .foregroundStyle(Estilo.texto)
                .monospacedDigit()
                .lineLimit(1)
            Text(punto.map { "\(PresentacionEvento.motorPresentado($0.motor) ?? $0.motor) · \($0.hora)" } ?? " ")
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(punto.map { TextosZona02d.t("piezas.texto-4", "\(titulo)", "\(FormatoNumeros.tokS($0.tokS))", "\(PresentacionEvento.motorPresentado($0.motor) ?? $0.motor)", "\($0.hora)") } ?? TextosZona02d.t("piezas.sin-dato", "\(titulo)"))
    }
}

//
//  VistaDescargas+Tabla.swift — cola en tabla, filtros por estado y origen, y fila con progreso vivo
//
//  La fila lee su velocidad de su propio `ProgresoDescarga`: una muestra nueva
//  repinta esa fila y no la tabla. El resto de datos llega por igualdad
//  (`Equatable`), así que una relectura sin cambios no vuelve a construirla.
//  Las cifras van a la derecha, en dígitos tabulares; la cabecera comparte
//  especificación con las filas (`ColumnaTabla`).
//

import AppKit
import GestorModelosCore
import SwiftUI

/// La barra y el porcentaje de una fila: la barra ocupa lo que deje el número, para que no invada la columna Velocidad.
struct BarraProgresoFilaDescarga: View {
    let fraccion: Double
    let tinte: Color

    private var fraccionSegura: Double { fraccion.isFinite ? min(1, max(0, fraccion)) : 0 }
    /// Lo empezado se ve: un 1 % no puede parecer un 0 %.
    var fraccionALaVista: Double { fraccionSegura > 0 ? max(0.03, fraccionSegura) : 0 }

    private var porcentaje: String {
        TextosZona02c.t("descargas.porcentaje", "\(Int((fraccionSegura * 100).rounded(.down)))")
    }

    var body: some View {
        HStack(spacing: Estilo.espacioControl) {
            BarraCapacidad(fraccion: fraccionALaVista, tinte: tinte, altura: 6)
            Text(porcentaje)
                .cifraViva(porcentaje, numero: fraccionSegura)
                .font(Estilo.mono(11))
                .monospacedDigit()
                .foregroundStyle(Estilo.textoEnfasis)
                .fixedSize()
                .frame(minWidth: Estilo.escalado(38), alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TextosZona02c.t("descargas.progreso-accesible"))
        .accessibilityValue(porcentaje)
    }
}

/// Grupos de estado para el filtro de la cola. Cada uno reúne estados del backend.
enum GrupoEstadoDescarga: String, CaseIterable, Identifiable, Sendable {
    case enCurso, enEspera, pausadas, completadas, fallidas, canceladas

    var id: String { rawValue }

    var titulo: String {
        switch self {
        case .enCurso: return TextosZona02c.t("cola.en-curso")
        case .enEspera: return TextosZona02c.t("descargas.estado-en-espera")
        case .pausadas: return TextosZona02c.t("cola.en-pausa")
        case .completadas: return TextosZona02c.t("descargas.completadas")
        case .fallidas: return TextosZona02c.t("descargas.grupo-fallidas")
        case .canceladas: return TextosZona02c.t("descargas.grupo-canceladas")
        }
    }

    func incluye(_ estado: String) -> Bool {
        switch self {
        case .enCurso: return ["descargando", "verificando"].contains(estado)
        case .enEspera: return ["en cola", "espera", "preparando", "preparacion", "alta", "pendiente", "probando", "prueba"].contains(estado)
        case .pausadas: return estado == "pausada"
        case .completadas: return ["hecho", "completado"].contains(estado)
        case .fallidas: return ["fallo", "fallido"].contains(estado)
        case .canceladas: return ["cancelado", "cancelando"].contains(estado)
        }
    }
}

extension OrigenDescarga {
    var titulo: String {
        switch self {
        case .hf: return "Hugging Face"
        case .civitai: return "Civitai"
        }
    }
}

/// Columnas de la cola. En anchura estrecha, origen, velocidad y tiempo pasan a la celda del modelo.
nonisolated enum ColumnaDescarga: Hashable, Sendable {
    case modelo, origen, progreso, velocidad, restante, estado, fecha, acciones
}

/// La cola conserva sus datos como columnas a partir de 740 pt de contenido.
/// Por debajo, agrupa la transferencia dentro del modelo para evitar recortes.
enum ColumnasColaDescargas {
    /// El nombre del origen, en una línea con la letra del estilo; la tabla ya lo escala con el tamaño de texto.
    /// La cola más estrecha lo deja en dos.
    static var anchoOrigen: CGFloat {
        let letra = Estilo.nsFuente(.procedencia, tamano: .estandar)
        return OrigenDescarga.allCases.map { ($0.titulo as NSString).size(withAttributes: [.font: letra]).width.rounded(.up) + 2 }
            .max() ?? 0
    }
    static let anchoOrigenMinimo: CGFloat = 56
    static var anchoMinimoCompacto: CGFloat {
        GeometriaTablaBrida.anchoMinimo(
            [.flexible(minimo: 88), .fijo(anchoOrigenMinimo), .fijo(112), .fijo(70), .fijo(64), .fijo(112), .fijo(anchoAcciones)],
            espacio: Estilo.espacioGrupo)
    }
    static var anchoMinimoCompleto: CGFloat {
        GeometriaTablaBrida.anchoMinimo(
            [.flexible(minimo: 200), .fijo(anchoOrigen), .fijo(200), .fijo(84), .fijo(84), .fijo(112), .fijo(anchoAcciones)],
            espacio: Estilo.espacioGrupo)
    }
    static let anchoPausa: CGFloat = 88
    static let anchoAccionSecundaria: CGFloat = 104
    /// «Ver detalle» y «Reintentar» caben enteros en los tres idiomas.
    static let anchoAccionTerminada: CGFloat = 120
    static let espacioAcciones: CGFloat = 8
    static let anchoAcciones: CGFloat = anchoPausa + espacioAcciones + anchoAccionSecundaria
    /// Terminadas: modelo, origen, estado, fecha y acción. Sin progreso ni velocidad.
    static var anchoMinimoTerminadas: CGFloat {
        GeometriaTablaBrida.anchoMinimo(
            [.flexible(minimo: 200), .fijo(anchoOrigen), .fijo(112), .fijo(110), .fijo(anchoAccionTerminada)],
            espacio: Estilo.espacioGrupo)
    }
    static var anchoMinimoTerminadasCompleto: CGFloat {
        GeometriaTablaBrida.anchoMinimo(
            [.flexible(minimo: 240), .fijo(anchoOrigen), .fijo(112), .fijo(120), .fijo(anchoAccionTerminada)],
            espacio: Estilo.espacioGrupo)
    }

    static func para(anchoDisponible: CGFloat) -> [ColumnaTabla<ColumnaDescarga>] {
        guard anchoDisponible >= anchoMinimoCompacto else {
            return [
                ColumnaTabla(.modelo, TextosZona02c.t("descargas.col-modelo"), ancho: .flexible(minimo: 200)),
                ColumnaTabla(.estado, TextosZona02c.t("descargas.col-estado"), ancho: .fijo(100)),
                ColumnaTabla(.acciones, TextosZona02c.t("descargas.col-acciones"), ancho: .fijo(anchoAcciones)),
            ]
        }

        if anchoDisponible < anchoMinimoCompleto {
            let origen = min(anchoOrigen, anchoOrigenMinimo + anchoDisponible - anchoMinimoCompacto)
            return [
                ColumnaTabla(.modelo, TextosZona02c.t("descargas.col-modelo"), ancho: .flexible(minimo: 88)),
                ColumnaTabla(.origen, TextosZona02c.t("descargas.col-origen"), ancho: .fijo(origen)),
                ColumnaTabla(.progreso, TextosZona02c.t("descargas.col-progreso"), ancho: .fijo(112)),
                ColumnaTabla(.velocidad, TextosZona02c.t("descargas.col-velocidad"), ancho: .fijo(70), alineacion: .fin),
                ColumnaTabla(.restante, TextosZona02c.t("descargas.col-restante"), ancho: .fijo(64), alineacion: .fin),
                ColumnaTabla(.estado, TextosZona02c.t("descargas.col-estado"), ancho: .fijo(112)),
                ColumnaTabla(.acciones, TextosZona02c.t("descargas.col-acciones"), ancho: .fijo(anchoAcciones)),
            ]
        }

        return [
            ColumnaTabla(.modelo, TextosZona02c.t("descargas.col-modelo"), ancho: .flexible(minimo: 200)),
            ColumnaTabla(.origen, TextosZona02c.t("descargas.col-origen"), ancho: .fijo(anchoOrigen)),
            ColumnaTabla(.progreso, TextosZona02c.t("descargas.col-progreso"), ancho: .fijo(200)),
            ColumnaTabla(.velocidad, TextosZona02c.t("descargas.col-velocidad"), ancho: .fijo(84), alineacion: .fin),
            ColumnaTabla(.restante, TextosZona02c.t("descargas.col-restante"), ancho: .fijo(84), alineacion: .fin),
            ColumnaTabla(.estado, TextosZona02c.t("descargas.col-estado"), ancho: .fijo(112)),
            ColumnaTabla(.acciones, TextosZona02c.t("descargas.col-acciones"), ancho: .fijo(anchoAcciones)),
        ]
    }

    /// Terminadas: no se pinta progreso, velocidad ni restante; sí la fecha.
    /// A 740 pt o menos, la fecha pasa bajo el nombre y quedan tres columnas.
    static func paraTerminadas(anchoDisponible: CGFloat) -> [ColumnaTabla<ColumnaDescarga>] {
        guard anchoDisponible >= anchoMinimoTerminadas else {
            return [
                ColumnaTabla(.modelo, TextosZona02c.t("descargas.col-modelo"), ancho: .flexible(minimo: 200)),
                ColumnaTabla(.estado, TextosZona02c.t("descargas.col-estado"), ancho: .fijo(100)),
                ColumnaTabla(.acciones, TextosZona02c.t("descargas.col-acciones"), ancho: .fijo(anchoAccionTerminada), alineacion: .fin),
            ]
        }

        if anchoDisponible < anchoMinimoTerminadasCompleto {
            return [
                ColumnaTabla(.modelo, TextosZona02c.t("descargas.col-modelo"), ancho: .flexible(minimo: 200)),
                ColumnaTabla(.origen, TextosZona02c.t("descargas.col-origen"), ancho: .fijo(anchoOrigen)),
                ColumnaTabla(.estado, TextosZona02c.t("descargas.col-estado"), ancho: .fijo(112)),
                ColumnaTabla(.fecha, TextosZona02c.t("descargas.col-fecha"), ancho: .fijo(110)),
                ColumnaTabla(.acciones, TextosZona02c.t("descargas.col-acciones"), ancho: .fijo(anchoAccionTerminada), alineacion: .fin),
            ]
        }

        return [
            ColumnaTabla(.modelo, TextosZona02c.t("descargas.col-modelo"), ancho: .flexible(minimo: 240)),
            ColumnaTabla(.origen, TextosZona02c.t("descargas.col-origen"), ancho: .fijo(anchoOrigen)),
            ColumnaTabla(.estado, TextosZona02c.t("descargas.col-estado"), ancho: .fijo(112)),
            ColumnaTabla(.fecha, TextosZona02c.t("descargas.col-fecha"), ancho: .fijo(120)),
            ColumnaTabla(.acciones, TextosZona02c.t("descargas.col-acciones"), ancho: .fijo(anchoAccionTerminada), alineacion: .fin),
        ]
    }
}

extension PresentacionDescargas {
    /// Tiempo restante a la velocidad actual; «Sin dato» si falta el total o la velocidad, y «–» si ya está completa.
    static func restante(_ descarga: Descarga, velocidad: Double?) -> String {
        guard !esCompletada(descarga.estado) else { return "–" }

        let totalDeArchivos = descarga.archivos.compactMap(\.bytesTotal).filter { $0 > 0 }.reduce(0, +)
        let total = descarga.bytesTotal.flatMap { $0 > 0 ? $0 : nil } ?? (totalDeArchivos > 0 ? totalDeArchivos : 0)
        let hechosDeArchivos = descarga.archivos.map(\.bytesHechos).reduce(0, +)
        let hechos = min(total, max(0, max(descarga.bytesHechos ?? 0, hechosDeArchivos)))
        // Si el contador llegó al total antes que el estado, tampoco queda
        // tiempo que estimar y no se requiere una muestra de velocidad.
        guard total > 0 else { return TextosZona02c.t("comun.sin-dato") }
        guard hechos < total else { return "–" }
        guard let velocidad, velocidad > 0, velocidad.isFinite else { return TextosZona02c.t("comun.sin-dato") }
        return tiempo(segundos: Double(total - hechos) / velocidad) ?? TextosZona02c.t("comun.sin-dato")
    }

    /// Un plazo en palabras; `nil` si no hay uno que se pueda decir.
    static func tiempo(segundos plazo: Double) -> String? {
        guard let segundos = Int(plazo: plazo) else { return nil }
        if segundos < 60 { return TextosZona02c.t("descargas.restante-segundos", "\(segundos)") }
        if segundos < 3600 { return TextosZona02c.t("descargas.restante-minutos", "\(segundos / 60)") }
        return TextosZona02c.t("descargas.restante-horas", "\(segundos / 3600)", "\((segundos % 3600) / 60)")
    }

    /// Porcentaje para el lector de pantalla, solo si hay total conocido.
    static func porcentaje(_ progreso: Progreso) -> String? {
        guard let fraccion = progreso.fraccion else { return nil }
        return TextosZona02c.t("descargas.porcentaje", "\(Int((fraccion * 100).rounded()))")
    }
}

struct FilaDescargaTabla: View, Equatable {
    let descarga: Descarga
    let columnas: [ColumnaTabla<ColumnaDescarga>]
    let compacta: Bool
    let seleccionada: Bool
    /// Progreso propio de la fila: solo esta fila se repinta con cada muestra.
    let progreso: ProgresoDescarga
    /// Nombre de la tabla de medición: la cola activa y las terminadas son tablas distintas.
    var tabla = "descargas"
    /// Lo que se pidió para esta fila aún no ha acabado: sus botones esperan.
    var ocupada = false
    let seleccionar: () -> Void
    let pausar: () -> Void
    let cancelar: () -> Void
    let reintentar: () -> Void
    /// Saca la fila de la lista. Solo en las que ya acabaron.
    var quitar: (() -> Void)?
    /// Escape y flechas de la fila enfocada.
    var volverFicha: () -> Void = {}
    var moverFoco: (DireccionNavegacionFilas) -> Bool = { _ in false }
    @Environment(\.focoFilasBrida) private var focoFilas
    /// Ya se abrió lo que resuelve la causa: queda reintentar.
    @State private var accionHecha = false

    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?

    /// Reinterpretación de una fila de `descargas` fallida cuya causa es
    /// accionable (licencia de Hugging Face o motor/formato). La app no toca los
    /// datos del backend: solo cambia lo que se muestra. `nil` si la app no
    /// puede reinterpretarla: la fila sigue «Fallida» con su motivo.
    private var recuperacion: AccionRecuperacion? {
        PresentacionDescargas.reinterpretarFallo(descarga)
    }

    private func irAMotores() {
        if let seccion = Seccion.todasPorId["motores"] { secciones?.seleccionar(seccion) }
    }

    static func == (izquierda: FilaDescargaTabla, derecha: FilaDescargaTabla) -> Bool {
        izquierda.descarga == derecha.descarga
            && izquierda.columnas == derecha.columnas
            && izquierda.compacta == derecha.compacta
            && izquierda.seleccionada == derecha.seleccionada
            && izquierda.tabla == derecha.tabla
            && izquierda.ocupada == derecha.ocupada
            && izquierda.progreso === derecha.progreso
    }

    private var datos: PresentacionDescargas.Progreso { PresentacionDescargas.progreso(descarga) }
    private var esFallo: Bool { datos.esFallo }
    private var reciente: Bool { PresentacionDescargas.esReciente(descarga) }
    private var terminada: Bool { PresentacionDescargas.esCompletada(descarga.estado) }
    private var puedeReintentar: Bool { esFallo || PresentacionDescargas.esCancelada(descarga.estado) }
    private var puedeCancelar: Bool { !terminada && !esFallo && !PresentacionDescargas.esCancelada(descarga.estado) }
    private var pausada: Bool { descarga.estado == "pausada" }
    /// Parada o en espera no tiene velocidad ni plazo: esas celdas van vacías, no «Sin dato».
    private var bajando: Bool { descarga.estado == "descargando" }
    private var estadoTono: InsigniaBrida.Tono {
        // Una fila reinterpretada no es un fallo terminal.
        if recuperacion != nil { return .aviso }
        if esFallo, !reciente { return .desconocido }
        // el mapa semántico vive en
        // PresentacionDescargas.tono; la pausa devuelve tono neutro, nunca el
        // verde de «Activo».
        return PresentacionDescargas.tono(descarga.estado)
    }

    private var origenTexto: String { descarga.origen?.titulo ?? TextosZona02c.t("comun.sin-dato") }
    /// Una terminada no muestra progreso, velocidad ni restante: solo su fecha.
    /// Sin sitio para su columna, el progreso va bajo el nombre; pausar y cancelar siguen en la fila.
    private var muestraProgreso: Bool { tabla != "descargas-terminadas" }
    private var muestraFecha: Bool { columnas.contains { $0.clave == .fecha } }

    /// Sin columna de fecha (tabla compacta), el contexto conserva la fecha y el
    /// archivo. Con fecha propia, solo el archivo, para no decir dos veces lo mismo.
    private var contenidoSecundario: String {
        if muestraFecha {
            return PresentacionDescargas.nombreArchivo(descarga) ?? origenLegible ?? descarga.id
        }
        return PresentacionDescargas.contexto(descarga)
    }

    /// La procedencia se lee sin el prefijo interno (`hf:`, `civitai:`).
    private var origenLegible: String? {
        guard let entrada = descarga.entrada, !entrada.isEmpty else { return nil }
        for prefijo in ["hf:", "civitai:"] where entrada.hasPrefix(prefijo) {
            return String(entrada.dropFirst(prefijo.count))
        }
        return entrada
    }

    var body: some View {
        // La fila es un botón (como en Inventario): una parada de Tab nativa,
        // con el foco, las flechas y Return/Escape de NavegacionTecladoFilas.
        Button(action: seleccionar) {
            FilaTablaBrida(tabla: tabla, columnas: columnas) { columna in
                if columna.clave == .acciones {
                    // Reserva el alto y la línea base del botón, que va encima y no dentro de otro botón.
                    Text(verbatim: " ").font(Estilo.fuente(.boton)).frame(minHeight: Estilo.altoControl)
                } else {
                    celda(columna.clave).medirContenidoTabla()
                }
            }
            .fondoDeFila(seleccionada, vuelo: .alrededor(Estilo.espacioControl, vertical: 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(FocoBotonFilaBrida(foco: focoFilas, fila: descarga.id,
                                     abrir: seleccionar,
                                     volver: volverFicha, mover: moverFoco))
        .overlay(alignment: Alignment(horizontal: .trailing, vertical: .firstTextBaseline)) { acciones }
        .menuContextualBrida(menuContextual)
        .accessibilityIdentifier("fila-descarga")
        .accessibilityLabel(etiquetaAccesible)
        .accessibilityAddTraits(seleccionada ? [.isSelected] : [])
        .accessibilityActions {
            Button(TextosZona02c.t("descargas.ver-detalle"), action: seleccionar)
            if !terminada && !puedeReintentar {
                Button(pausada ? TextosZona02c.t("descargas.reanudar-descarga") : TextosZona02c.t("descargas.pausar-descarga"), action: pausar)
            }
            if puedeReintentar {
                Button(TextosZona02c.t("descargas.reintentar-descarga"), action: reintentar)
            }
            if puedeCancelar {
                Button(TextosZona02c.t("descargas.cancelar-confirmar"), action: cancelar)
            }
        }
    }

    private var menuContextual: [AccionMenuBrida] {
        var acciones = [AccionMenuBrida(titulo: TextosZona02c.t("descargas.ver-detalle"), accion: seleccionar)]
        if let quitar { acciones.append(AccionMenuBrida(titulo: TextosZona02c.t("descargas.quitar"), accion: quitar)) }
        return acciones
    }

    @ViewBuilder
    private func celda(_ clave: ColumnaDescarga) -> some View {
        switch clave {
        case .modelo:
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(PresentacionDescargas.titulo(descarga))
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tooltipBrida(TextosZona02c.t("descargas.abrir-detalle-tooltip"))
                Text(contenidoSecundario)
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                if compacta, muestraProgreso {
                    bloqueProgreso
                }
                if esFallo || PresentacionDescargas.esCancelada(descarga.estado) {
                    Text(recuperacion?.mensaje ?? PresentacionDescargas.causa(descarga))
                        .font(Estilo.ayuda)
                        .foregroundStyle(recuperacion != nil ? Estilo.estadoTrabajando
                            : (esFallo && reciente ? Estilo.estadoError : Estilo.textoCuerpo))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .origen:
            Text(origenTexto)
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
        case .progreso:
            bloqueProgreso.padding(.trailing, Estilo.espacioControl)
        case .velocidad:
            Text(bajando ? PresentacionDescargas.velocidad(progreso.velocidad) : "")
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoCuerpo)
                .monospacedDigit()
        case .restante:
            Text(bajando ? PresentacionDescargas.restante(descarga, velocidad: progreso.velocidad) : "")
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoCuerpo)
                .monospacedDigit()
        case .estado:
            // Lo que ya pasó y no urge es un dato, no una incógnita: sin el icono de pregunta.
            if estadoTono == .desconocido {
                ConteoBrida(datos.etiqueta)
            } else {
                InsigniaBrida(recuperacion != nil ? PresentacionDescargas.etiquetaEsperandoAccion : datos.etiqueta, tono: estadoTono)
                    // La fila pasa de «En curso» a «Terminadas»: el registro común sabe que estaba a medias.
                    .overlay {
                        ConfetiInstalacion(clave: descarga.id,
                                             verificado: EstadoDescarga.instalacionVerificada(descarga))
                    }
            }
        case .fecha:
            Text(FormatoNumeros.fecha(texto: descarga.actualizado ?? descarga.creado))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoCuerpo)
                .lineLimit(2)
                .monospacedDigit()
        case .acciones:
            acciones
        }
    }

    /// La cola activa lleva pausa y acción secundaria; las terminadas solo la
    /// acción secundaria (reintentar o reanudar), sin reservar el hueco de pausa.
    @ViewBuilder
    private var acciones: some View {
        if muestraProgreso {
            HStack(spacing: ColumnasColaDescargas.espacioAcciones) {
                Group {
                    if !terminada, !esFallo, !PresentacionDescargas.esCancelada(descarga.estado) {
                        botonPausa
                    }
                }
                .frame(width: Estilo.escalado(ColumnasColaDescargas.anchoPausa), alignment: .leading)
                botonSecundario
                    .frame(width: Estilo.escalado(ColumnasColaDescargas.anchoAccionSecundaria), alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            accionesTerminada
                .frame(width: Estilo.escalado(ColumnasColaDescargas.anchoAccionTerminada), alignment: .trailing)
        }
    }

    /// Terminadas: lo que falló o se canceló se puede volver a pedir con un clic. El detalle se abre desde la fila.
    @ViewBuilder
    private var accionesTerminada: some View {
        if puedeReintentar {
            botonSecundario
        } else {
            Button(TextosZona02c.t("descargas.ver-detalle"), action: seleccionar)
                .buttonStyle(.bridaSecundario)
        }
    }

    @ViewBuilder
    private var botonSecundario: some View {
        if puedeCancelar {
            Button(TextosZona02c.t("comun.cancelar"), action: cancelar)
                .buttonStyle(EstiloBotonBrida(tipo: .secundario, mostrarFoco: false))
                .focusEffectDisabled()
                .tooltipBrida(TextosZona02c.t("descargas.cancelar-tooltip"))
                .accessibilityHint(TextosZona02c.t("descargas.cancelar-hint"))
                .disabled(ocupada)
        } else if !accionHecha, let recuperacion, let salida = salida(de: recuperacion) {
            // Primero lo que quita la causa; hecho eso, el mismo botón pasa a «Reintentar».
            Button(salida.titulo) {
                salida.accion()
                accionHecha = true
            }
            .buttonStyle(.bridaSecundario)
            .accessibilityHint(salida.pista)
        } else if puedeReintentar {
            Button(esFallo ? TextosZona02c.t("comun.reintentar") : TextosZona02c.t("descargas.reanudar"), action: reintentar)
                .buttonStyle(.bridaSecundario)
                .tooltipBrida(esFallo
                              ? TextosZona02c.t("descargas.reintentar-tooltip")
                              : TextosZona02c.t("descargas.reanudar-tooltip"))
                .disabled(ocupada)
        }
    }

    private func salida(de recuperacion: AccionRecuperacion) -> (titulo: String, pista: String, accion: () -> Void)? {
        if let url = recuperacion.urlHuggingFace {
            return (TextosZona02c.t("descargas.abrir-en-hf"), TextosZona02c.t("descargas.abrir-en-hf-hint"),
                    { NSWorkspace.shared.open(url) })
        }
        if case .sinMotor = recuperacion.accion {
            return (TextosZona02c.t("descargas.ver-motores"), TextosZona02c.t("descargas.ver-motores-hint"), irAMotores)
        }
        return nil
    }

    /// Pausar o reanudar. Si el backend no lo admite, el botón se desactiva y explica por qué.
    @ViewBuilder
    private var botonPausa: some View {
        let admite = descarga.pausable || pausada
        Button(pausada ? TextosZona02c.t("descargas.reanudar") : TextosZona02c.t("descargas.pausar"), action: pausar)
            .buttonStyle(EstiloBotonBrida(tipo: .secundario, mostrarFoco: false))
            .focusEffectDisabled()
            .disabled(!admite || ocupada)
            .tooltipBrida(admite
                          ? (pausada ? TextosZona02c.t("descargas.reanudar-tooltip-pausa")
                                     : TextosZona02c.t("descargas.pausar-tooltip-pausa"))
                          : (descarga.motivoPausa ?? TextosZona02c.t("descargas.no-se-puede-pausar")))
            .accessibilityHint(admite ? "" : (descarga.motivoPausa ?? TextosZona02c.t("descargas.no-se-puede-pausar")))
            .overlay(alignment: .bottomTrailing) {
                // Solo capturas: `--tooltip-forzado=pausar:<id>` dibuja el motivo de esa fila, como lo haría
                // el tooltip al pasar el puntero (que en una captura no puede estar). Anclado por la derecha
                // para no salirse de la ventana: el botón de pausa está junto al borde.
                if !admite, ArgumentosCaptura.valor("tooltip-forzado") == "pausar:\(descarga.id)" {
                    VistaTooltipBrida(texto: descarga.motivoPausa ?? TextosZona02c.t("descargas.no-se-puede-pausar"))
                        .offset(y: 30)
                        .allowsHitTesting(false)
                }
            }
    }

    /// Barra, bytes y velocidad. Sin total conocido no se dibuja barra: solo el texto.
    private var bloqueProgreso: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            if let fraccion = datos.fraccion {
                BarraProgresoFilaDescarga(
                    fraccion: fraccion,
                    tinte: esFallo ? Estilo.estadoError : pausada ? Estilo.iconoTerciario : Estilo.acento)
            }
            Text(datos.tamano)
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TextosZona02c.t("descargas.progreso-de-accesible", PresentacionDescargas.titulo(descarga)))
        .accessibilityValue(valorProgreso)
    }

    private var valorProgreso: String {
        var partes = [datos.etiqueta]
        // De una fallida no se dice cuánto llevaba: «Fallida, 100 %» parece lo contrario de lo que pasó.
        if !esFallo, let porcentaje = PresentacionDescargas.porcentaje(datos) { partes.append(porcentaje) }
        partes.append(datos.tamano)
        if let velocidad = progreso.velocidad, velocidad > 0 {
            partes.append(PresentacionDescargas.velocidad(velocidad))
        }
        return partes.joined(separator: ", ")
    }

    private var etiquetaAccesible: String {
        [PresentacionDescargas.titulo(descarga), origenTexto, valorProgreso]
            .joined(separator: ", ")
    }
}

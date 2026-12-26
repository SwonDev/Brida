//
//  VistaDescargas+Filas.swift — filas y detalle `descargas` de la cola
//
//  Estado y velocidad siempre con texto (nunca solo color). Lo que el servicio
//  no informa se omite o se dice «Sin dato»: no se estima ni se adivina por
//  extensión. Cola y planes son listas con reglas de 1 pt, sin cajas.
//

import AppKit
import GestorModelosCore
import SwiftUI

extension Descarga: Identifiable {}

enum PresentacionDescargas {
    /// Etiqueta del estado, siempre como participio o gerundio y la misma en todas las vistas.
    static func estado(_ valor: String) -> String {
        switch valor {
        case "en cola", "espera": return TextosZona02c.t("descargas.estado-en-espera")
        case "preparando", "preparacion": return TextosZona02c.t("descargas.estado-en-preparacion")
        case "descargando": return TextosZona02c.t("descargas.estado-descargando")
        case "pausada": return TextosZona02c.t("cola.en-pausa")
        case "verificando": return TextosZona02c.t("descargas.estado-verificando")
        case "probando", "prueba": return TextosZona02c.t("descargas.estado-en-prueba")
        case "alta", "pendiente": return TextosZona02c.t("descargas.estado-alta-pendiente")
        case "hecho", "completado": return TextosZona02c.t("descargas.estado-completada")
        case "fallo", "fallido": return TextosZona02c.t("descargas.estado-fallida")
        case "cancelado", "cancelando": return TextosZona02c.t("descargas.estado-cancelada")
        default: return valor.isEmpty ? TextosZona02c.t("comun.sin-dato") : valor
        }
    }

    /// Nombre que se muestra en la cola. El resumen del backend a veces es solo
    /// el id numérico del modelo de Civitai («16014»): entonces se usa el nombre
    /// del archivo guardado y, sin él, «Civitai · modelo 16014».
    static func titulo(_ descarga: Descarga) -> String {
        let resumen = descarga.resumen?.trimmingCharacters(in: .whitespaces) ?? ""
        let soloNumero = !resumen.isEmpty && resumen.allSatisfy(\.isNumber)
        if !resumen.isEmpty, !soloNumero { return NombreModelo.presentable(resumen) }
        if let ruta = descarga.archivoDestino, !ruta.isEmpty {
            let nombre = (ruta as NSString).lastPathComponent
            let sinExtension = (nombre as NSString).deletingPathExtension
            if !sinExtension.isEmpty { return sinExtension }
        }
        if soloNumero { return TextosZona02c.t("descargas.civitai-modelo", resumen) }
        return descarga.entrada ?? descarga.id
    }

    static func esCompletada(_ valor: String) -> Bool { ["hecho", "completado"].contains(valor) }
    static func esCancelada(_ valor: String) -> Bool { ["cancelado", "cancelando"].contains(valor) }
    static func esActiva(_ valor: String) -> Bool { ["descargando", "verificando"].contains(valor) }

    /// tono semántico único de la fila de la cola.
    /// La pausa es un estado retenido, no un éxito: tono neutro con su icono,
    /// nunca el verde de «Activo». Activa, pausa, éxito y fallo quedan diferenciados.
    static func tono(_ valor: String) -> InsigniaBrida.Tono {
        if esFallo(valor) { return .error }
        if esCancelada(valor) { return .desconocido }
        if esActiva(valor) { return .trabajando }
        if valor == "pausada" { return .pausa }
        // Lo que aún no ha empezado no lleva el visto verde de lo terminado.
        return esCompletada(valor) ? .activo : .desconocido
    }

    /// Mapa único de estado, barra y tamaño de una fila de la cola.
    /// `fraccion == nil` significa «sin barra»: nunca se dibuja una barra sin tamaño
    /// conocido, ni una barra a medias en una descarga completada.
    struct Progreso: Equatable {
        let etiqueta: String
        let fraccion: Double?
        let tamano: String
        let esFallo: Bool
    }

    static func progreso(_ descarga: Descarga, locale: Locale = IdiomaApp.localeActiva) -> Progreso {
        let porArchivos = descarga.archivos.compactMap(\.bytesTotal).reduce(0, +)
        let total: Int? = {
            if let t = descarga.bytesTotal, t > 0 { return t }
            return porArchivos > 0 ? porArchivos : nil
        }()
        let hechosArchivos = descarga.archivos.map(\.bytesHechos).reduce(0, +)
        let hechos = max(descarga.bytesHechos ?? 0, hechosArchivos)
        let etiqueta = estado(descarga.estado)
        let fallo = esFallo(descarga.estado)
        guard let total else {
            return Progreso(etiqueta: etiqueta, fraccion: nil, tamano: TextosZona02c.t("descargas.tamano-no-informado"), esFallo: fallo)
        }
        if esCompletada(descarga.estado) {
            return Progreso(etiqueta: etiqueta, fraccion: 1, tamano: FormatoNumeros.bytes(total, locale: locale), esFallo: false)
        }
        let fraccion = min(1, max(0, Double(hechos) / Double(total)))
        let conBarra = esActiva(descarga.estado)
            || ((fallo || descarga.estado == "pausada" || esCancelada(descarga.estado)) && hechos > 0)
        return Progreso(
            etiqueta: etiqueta,
            fraccion: conBarra ? fraccion : nil,
            tamano: (hechos > 0 && hechos < total) ? TextosZona02c.t("descargas.bytes-de", FormatoNumeros.bytes(min(hechos, total), locale: locale), FormatoNumeros.bytes(total, locale: locale), locale: locale)
                : FormatoNumeros.bytes(total, locale: locale),
            esFallo: fallo)
    }

    static func transferencia(_ valor: Transferencia?) -> String {
        guard let valor else { return TextosZona02c.t("comun.sin-dato") }
        switch valor {
        case .rangos: return TextosZona02c.t("descargas.por-rangos")
        case .xet: return "Xet"
        case .civitaiRange: return "Civitai"
        }
    }

    /// Una descarga terminada no tiene velocidad que mostrar: se dice «–», no
    /// «Sin dato», que queda reservado a un dato desconocido.
    static func velocidad(_ bytesPorSegundo: Double?, completada: Bool = false) -> String {
        if completada { return "–" }
        guard let v = bytesPorSegundo, v.isFinite, v > 0 else { return TextosZona02c.t("comun.sin-dato") }
        return TextosZona02c.t("descargas.velocidad", FormatoNumeros.bytes(Int64(v)))
    }

    static func hash(_ archivos: [ArchivoDescarga]) -> String {
        guard !archivos.isEmpty else { return TextosZona02c.t("comun.sin-dato") }
        let verificados = archivos.filter(\.sha256Verificado).count
        let esperados = archivos.filter { $0.sha256Esperado != nil }.count
        return TextosZona02c.t("descargas.verificados-de", "\(verificados)", "\(esperados)")
    }

    /// El backend declara la reanudación por rangos y el tamaño del tramo; solo
    /// entonces se afirma que comprueba tramos antes de continuar.
    static func reanudacionVerificada(_ archivo: ArchivoDescarga) -> Bool {
        guard archivo.reanudable, let trozo = archivo.trozoBytes, trozo > 0 else { return false }
        return archivo.transferencia == .rangos || archivo.transferencia == .civitaiRange
    }

    /// Por qué falló, en una frase. El servicio cuenta también lo que no va a hacer; entero se lee en el detalle.
    static func causa(_ descarga: Descarga) -> String {
        let mensaje = descarga.mensaje?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let primera = mensaje.split(whereSeparator: { ";；".contains($0) }).first.map(String.init),
              let inicial = primera.first else {
            return esFallo(descarga.estado) ? TextosZona02c.t("descargas.causa-sin-motivo") : TextosZona02c.t("descargas.cancelada-sin-motivo")
        }
        return inicial.uppercased() + primera.dropFirst() + (".!?…。".contains(primera.last ?? " ") ? "" : ".")
    }

    /// Lo que falló hoy pide atención; lo de hace días es historia y no se pinta en rojo.
    static func esReciente(_ descarga: Descarga, ahora: Date = Date()) -> Bool {
        guard let fecha = FormatoNumeros.parsearFecha(descarga.actualizado ?? descarga.creado) else { return true }
        return ahora.timeIntervalSince(fecha) < 86_400
    }

    /// «2 completadas · 1 fallida · 1 cancelada»: cada cosa por su nombre, sin contar las que no hay.
    static func recuentoTerminadas(_ terminadas: [Descarga]) -> String {
        let completadas = terminadas.count { esCompletada($0.estado) }
        let fallidas = terminadas.count { esFallo($0.estado) }
        let canceladas = terminadas.count { esCancelada($0.estado) }
        var partes: [String] = []
        if completadas > 0 {
            partes.append(FormatoNumeros.plural(completadas, TextosZona02c.t("descargas.cuenta-completada-uno"),
                                                TextosZona02c.t("descargas.cuenta-completada-otros")))
        }
        if fallidas > 0 {
            partes.append(FormatoNumeros.plural(fallidas, TextosZona02c.t("descargas.cuenta-fallida-uno"),
                                                TextosZona02c.t("descargas.cuenta-fallida-otros")))
        }
        if canceladas > 0 {
            partes.append(FormatoNumeros.plural(canceladas, TextosZona02c.t("descargas.cuenta-cancelada-uno"),
                                                TextosZona02c.t("descargas.cuenta-cancelada-otros")))
        }
        return partes.joined(separator: " · ")
    }

    /// Sin los intentos que fallaron de un modelo que ya está instalado o que después se descargó bien.
    static func sinFallosResueltos(_ terminadas: [Descarga], instalados: Set<String>) -> [Descarga] {
        let conseguidos = Set(terminadas.filter { esCompletada($0.estado) }.compactMap(\.repositorio))
            .union(instalados)
        let resueltos = Set(conseguidos.map { $0.lowercased() })
        return terminadas.filter { descarga in
            guard esFallo(descarga.estado), let repo = descarga.repositorio else { return true }
            return !resueltos.contains(repo.lowercased())
        }
    }

    /// Estados que se destacan con color; el resto va en texto atenuado.
    static func esFallo(_ valor: String) -> Bool { ["fallo", "fallido"].contains(valor) }

    /// Nombre de archivo de la descarga; `nil` si el backend no lo informó.
    static func nombreArchivo(_ descarga: Descarga) -> String? {
        let nombres = descarga.archivos
            .compactMap { $0.nombre?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if let primero = nombres.first { return (primero as NSString).lastPathComponent }
        if let ruta = descarga.archivoDestino?.trimmingCharacters(in: .whitespaces), !ruta.isEmpty {
            return (ruta as NSString).lastPathComponent
        }
        return nil
    }

    /// Fecha y archivo que distinguen dos descargas con el mismo título. Si no se sabe el archivo, no se dice nada:
    /// el título ya nombra el modelo.
    static func contexto(_ descarga: Descarga) -> String {
        var partes: [String] = []
        let fecha = descarga.creado ?? descarga.actualizado
        if let fecha, !fecha.isEmpty {
            partes.append(TextosZona02c.t("descargas.iniciada-el", FormatoNumeros.fecha(texto: fecha)))
        }
        if let nombre = nombreArchivo(descarga) { partes.append(nombre) }
        return partes.joined(separator: " · ")
    }
}

/// Bloque de la pantalla: etiqueta mono y contenido, sin caja propia.
struct SeccionDescargas<Contenido: View>: View {
    let titulo: String
    let detalle: String?
    let contenido: Contenido

    init(titulo: String, detalle: String? = nil, @ViewBuilder contenido: () -> Contenido) {
        self.titulo = titulo
        self.detalle = detalle
        self.contenido = contenido()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                EtiquetaBrida(titulo)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Estilo.espacioControl)
                if let detalle {
                    ConteoBrida(detalle)
                }
            }
            contenido
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(detalle.map { TextosZona02c.t("descargas.seccion-accesible", titulo, $0) } ?? titulo)
    }
}

struct FilaDescarga: View {
    let descarga: Descarga
    let velocidad: Double?
    let seleccionada: Bool
    @FocusState.Binding var focoTrabajo: String?
    let seleccionar: () -> Void
    let reintentar: () -> Void

    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?

    /// Reinterpretación de una fila de `descargas` fallida cuya causa es accionable
    /// (licencia de Hugging Face o motor/formato). La app no toca los datos del
    /// backend: solo cambia lo que se muestra. `nil` si la app no puede
    /// reinterpretarla: la fila sigue «Fallida» con su motivo y el Asistente.
    private var recuperacion: AccionRecuperacion? {
        PresentacionDescargas.reinterpretarFallo(descarga)
    }

    private func irAMotores() {
        if let seccion = Seccion.todasPorId["motores"] { secciones?.seleccionar(seccion) }
    }

    private var datos: PresentacionDescargas.Progreso { PresentacionDescargas.progreso(descarga) }
    private var necesitaAccion: Bool { datos.esFallo || PresentacionDescargas.esCancelada(descarga.estado) }

    private var estadoTono: InsigniaBrida.Tono {
        // Una fila reinterpretada no es un fallo terminal.
        if recuperacion != nil { return .aviso }
        return PresentacionDescargas.tono(descarga.estado)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Button(action: seleccionar) {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                        Text(PresentacionDescargas.titulo(descarga))
                            .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: Estilo.espacioGrupo)
                        if estadoTono == .desconocido {
                            ConteoBrida(datos.etiqueta)
                        } else {
                            InsigniaBrida(recuperacion != nil ? PresentacionDescargas.etiquetaEsperandoAccion : datos.etiqueta, tono: estadoTono)
                        }
                        IconoPixel(.desplegableCerrado)
                            .foregroundStyle(Estilo.textoSecundario)
                            .accessibilityHidden(true)
                    }
                    if let fraccion = datos.fraccion {
                        BarraProgreso(fraccion: fraccion,
                                        tinte: datos.esFallo ? Estilo.estadoError : Estilo.acento)
                            .overlay {
                                ConfetiInstalacion(clave: descarga.id,
                                                     verificado: EstadoDescarga.instalacionVerificada(descarga))
                            }
                    }
                    Text(linea)
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .buttonStyle(.plain)
            .focused($focoTrabajo, equals: descarga.id)
            .tooltipBrida(TextosZona02c.t("descargas.abrir-detalle-tooltip"))
            .accessibilityHint(TextosZona02c.t("descargas.abrir-detalle-hint"))
            if necesitaAccion {
                HStack(alignment: .top, spacing: Estilo.espacioControl) {
                    IconoPixel(recuperacion == nil && datos.esFallo ? .error : .informacion)
                        .foregroundStyle(recuperacion != nil ? Estilo.estadoTrabajando
                            : (datos.esFallo ? Estilo.estadoError : Estilo.textoSecundario))
                        .accessibilityHidden(true)
                    Text(recuperacion?.mensaje ?? PresentacionDescargas.causa(descarga))
                        .font(Estilo.ayuda)
                        .foregroundStyle(recuperacion != nil ? Estilo.estadoTrabajando
                            : (datos.esFallo ? Estilo.estadoError : Estilo.textoCuerpo))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Estilo.espacioControl)
                    // Una fila reinterpretada ofrece la salida que resuelve su
                    // causa.
                    if let recuperacion {
                        if let url = recuperacion.urlHuggingFace {
                            Button(TextosZona02c.t("descargas.abrir-en-hf")) { NSWorkspace.shared.open(url) }
                                .buttonStyle(.bridaSecundario)
                                .fixedSize()
                                .accessibilityHint(TextosZona02c.t("descargas.abrir-en-hf-hint"))
                        }
                        if case .sinMotor = recuperacion.accion {
                            Button(TextosZona02c.t("descargas.ver-motores")) { irAMotores() }
                                .buttonStyle(.bridaSecundario)
                                .fixedSize()
                                .accessibilityHint(TextosZona02c.t("descargas.ver-motores-hint"))
                        }
                    }
                    Button(datos.esFallo ? TextosZona02c.t("comun.reintentar") : TextosZona02c.t("descargas.reanudar"), action: reintentar)
                        .buttonStyle(.bridaSecundario)
                        .fixedSize()
                        .tooltipBrida(datos.esFallo
                                      ? TextosZona02c.t("descargas.reintentar-tooltip")
                                      : TextosZona02c.t("descargas.reanudar-tooltip"))
                }
                .accessibilityElement(children: .contain)
            }
        }
        .padding(.horizontal, Estilo.espacioControl)
        .fondoDeFila(seleccionada, vuelo: .alrededor(0, vertical: 8))
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(seleccionada ? [.isSelected] : [])
    }

    private var linea: String {
        var partes: [String] = []
        let contexto = PresentacionDescargas.contexto(descarga)
        if !contexto.isEmpty { partes.append(contexto) }
        partes.append(datos.tamano)
        if let velocidad, velocidad > 0 { partes.append(PresentacionDescargas.velocidad(velocidad)) }
        if descarga.archivos.contains(where: { $0.sha256Esperado != nil }) {
            partes.append(TextosZona02c.t("descargas.linea-integridad", PresentacionDescargas.hash(descarga.archivos)))
        }
        if descarga.archivos.contains(where: PresentacionDescargas.reanudacionVerificada) {
            partes.append(TextosZona02c.t("descargas.reanuda-tramos"))
        }
        return partes.joined(separator: " · ")
    }
}

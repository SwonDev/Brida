//
//  VistaActividad+Eventos.swift — avisos y registro redactados con procedencia
//
//  El registro es una línea temporal: hora en mono (columna fija de 120 pt),
//  evento y origen atenuado. Solo el aviso y el error llevan insignia.
//

import GestorModelosCore
import SwiftUI

extension EventoActividad: Identifiable {}

/// Retira de un texto del servicio lo que solo entiende quien mantiene el
/// gestor: etiquetas entre corchetes, números de incidencia, hashes de
/// commit y rutas con el nombre de usuario. No cambia ningún dato: solo la
/// presentación.
enum TextoLegible {
    /// Los mismos textos se piden en cada dibujo, y limpiar uno son diez expresiones regulares.
    private static var limpios: [String: String] = [:]
    private static var idiomaDeLimpios = ""

    static func limpiar(_ texto: String) -> String {
        let idioma = IdiomaApp.localeActiva.identifier
        if idiomaDeLimpios != idioma || limpios.count > 4_000 {
            limpios.removeAll()
            idiomaDeLimpios = idioma
        }
        if let limpio = limpios[texto] { return limpio }
        let limpio = aplicarReglas(texto)
        limpios[texto] = limpio
        return limpio
    }

    private static func aplicarReglas(_ texto: String) -> String {
        var resultado = FormatoNumeros.fechasLegibles(en: NombreModelo.sinEtiquetas(texto))
        let separadorDecimal = IdiomaApp.localeActiva.decimalSeparator ?? "."
        let reglas: [(String, String)] = [
            (#"\s*\[[A-Za-z0-9_\-\. ]+\]"#, ""),
            (#"\s*\(?#\d+\)?"#, ""),
            (#",?\s*commit [0-9a-f]{6,40}"#, ""),
            (#"\bmodels--([A-Za-z0-9._]+(?:-[A-Za-z0-9._]+)*)--([A-Za-z0-9._-]+)"#, "$1/$2"),
            (#"\b(rama|c)-?[0-9a-f]{7}\b"#, TextosZona02c.t("evento.desarrollo")),
            (#"\bwired\b"#, TextosZona02c.t("evento.reservada")),
            (#"(\d)\.(\d+)(?= ([GM]i?B|tok/s|s)\b)"#, "$1\(separadorDecimal)$2"),
            (#"\(\s*[,;·]*\s*\)"#, ""),
            (#",\s*\)"#, ")"),
            (#"\s{2,}"#, " "),
        ]
        for (patron, reemplazo) in reglas {
            resultado = resultado.replacingOccurrences(of: patron, with: reemplazo, options: .regularExpression)
        }
        return resultado.abreviandoCarpetaPersonal.trimmingCharacters(in: CharacterSet(charactersIn: " ·;,").union(.whitespaces))
    }
}

extension String {
    /// Sustituye la carpeta personal por «~»: las rutas se leen sin el usuario.
    var abreviandoCarpetaPersonal: String {
        replacingOccurrences(of: #"/Users/[^/\s]+"#, with: "~", options: .regularExpression)
    }

    /// La carpeta donde está un modelo, sin lo que añade por dentro la caché de Hugging Face: «~/IA/hf/hub».
    var carpetaDelModelo: String {
        let carpeta = range(of: "/models--").map { String(self[..<$0.lowerBound]) }
            ?? ((self as NSString).pathExtension.isEmpty ? self : (self as NSString).deletingLastPathComponent)
        return carpeta.abreviandoCarpetaPersonal
    }
}

struct FilaAvisoVigilante: View {
    let aviso: AvisoVigilante
    var nombres: [String: String] = [:]

    var body: some View {
        let segmentos = PresentacionEvento.segmentosAviso(aviso.texto, nombres: nombres)
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            PresentacionEvento.composicion(segmentos)
                .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
            Text(procedencia)
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .tooltipBrida(aviso.fuente)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    static func fecha(_ epoch: TimeInterval) -> String {
        FormatoNumeros.fecha(Date(timeIntervalSince1970: epoch))
    }

    /// «Error · Vigilante · fecha»: la severidad del aviso se conserva sin
    /// inventar nada más.
    private var procedencia: String {
        let severidad = aviso.severidad == .error ? TextosZona02c.t("comun.error")
            : (aviso.severidad == .aviso ? TextosZona02c.t("evento.aviso") : nil)
        return [severidad, TextosZona02c.t("evento.vigilante"), Self.fecha(aviso.desde)]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

struct FilaMemoriaVigilante: View {
    let datos: DatosVigilante

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            FilaClaveValor(TextosZona02c.t("evento.memoria"), datos.presion.map { TextosZona02c.t("evento.presion", "\($0)") } ?? "—", anchoClave: 88)
            FilaClaveValor(TextosZona02c.t("evento.swap"), swap, anchoClave: 88)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var swap: String {
        guard let usado = datos.swapUsadoGib else { return "—" }
        return TextosZona02c.t("evento.swap-de", FormatoNumeros.gib(usado), datos.swapTotalGib.map(FormatoNumeros.gib) ?? "—")
    }
}

/// Varias entradas consecutivas con el mismo titular se muestran como una con «× N».
struct GrupoEvento: Identifiable {
    let evento: EventoActividad
    let veces: Int
    var id: String { evento.id }
}

enum PresentacionEvento {
    /// Titular del evento en lenguaje de usuario. Con el identificador del evento los
    /// de motor llevan el motor delante: «mtplx al día», nunca «al día» sin contexto.
    static func resumen(_ resumen: String, tipo: String, id: String = "") -> String {
        if tipo == "motor" { return motor(resumen, motor: nombreMotor(id)) }
        guard tipo == "procesos_sueltos" else { return resumen }
        let palabras = resumen.split(whereSeparator: \.isWhitespace)
        guard palabras.count >= 4,
              let cantidad = Int(palabras[0]),
              palabras[1] == "procesos", palabras[2] == "sueltos",
              palabras[3] == "registrados" else { return resumen }
        let resto = palabras.dropFirst(4).joined(separator: " ")
        let texto = cantidad == 1
            ? TextosZona02c.t("evento.proceso-suelto", String(cantidad))
            : TextosZona02c.t("evento.procesos-sueltos", String(cantidad))
        return resto.isEmpty ? texto : texto + " " + resto
    }

    /// Lo que se lee de un suceso: la frase del servicio o, si no la trae, su resumen con los nombres de verdad.
    static func relato(_ evento: EventoActividad, nombres: [String: String]) -> Text {
        if let frase = evento.frase { return Text(verbatim: frase) }
        let texto = resumen(evento.resumen, tipo: evento.tipo, id: evento.id)
        return composicion(segmentosDetalleActividad(texto, nombres: nombres))
    }

    static func nombreMotor(_ id: String) -> String? {
        guard id.hasPrefix("motor-") else { return nil }
        let nombre = String(id.dropFirst("motor-".count))
        guard !nombre.isEmpty else { return nil }
        return PlanEstudio.nombreMotor(nombre)
    }

    // MARK: Formateador único de nombres
    //
    // Toda superficie que muestra un motor, un modelo o un objeto del historial pasa por
    // estas funciones: motor con `PlanEstudio.nombreMotor` (que delega en
    // `NombreModelo.motorPresentable`), modelo con su nombre del catálogo o, si no existe,
    // con `NombreVisible` (sin extensión ni insignias de formato, nunca el id crudo).

    /// Nombre de presentación de un motor («llamacpp» → «llama.cpp», «comfyui» → «ComfyUI»).
    /// Nil si no hay motor o viene vacío.
    static func motorPresentado(_ id: String?) -> String? {
        guard let limpio = id?.trimmingCharacters(in: .whitespacesAndNewlines), !limpio.isEmpty else { return nil }
        return PlanEstudio.nombreMotor(limpio)
    }

    /// Nombre de un modelo del backend. Si el nombre falta o es el propio id («hy4-flash»),
    /// se deriva el nombre visible; un nombre real se conserva tal cual.
    /// Pasa siempre por el humanizador (`NombreModelo.visible`): el catálogo y el id dan el mismo
    /// nombre, y Inicio, Perfiles y las demás vistas muestran idéntico «Hy-MT3 30B-A3B».
    static func nombreDeModelo(nombre: String?, id: String) -> String {
        guard let nombre = nombre?.trimmingCharacters(in: .whitespacesAndNewlines), !nombre.isEmpty else {
            return NombreModelo.visible(id).nombre
        }
        return NombreModelo.visible(nombre).nombre
    }

    /// Nombre de un modelo: el del catálogo si lo tiene; si no, el visible derivado del id.
    static func modeloPresentado(_ id: String, nombres: [String: String]) -> String {
        if let nombre = nombres[id], !nombre.isEmpty { return nombre }
        return NombreModelo.visible(id).nombre
    }

    /// Nombre visible de un identificador o archivo de modelo, sin sufijo de hash de
    /// commit («-7fe6b76») y con su formato en `insignias`. Lo usa Inventario, que muestra
    /// el formato aparte y el id completo en el tooltip.
    static func nombreInventario(_ bruto: String) -> NombreVisible {
        let sinHash = bruto.replacingOccurrences(
            of: #"[-_ ](?=[0-9a-f]*[0-9])[0-9a-f]{7,40}$"#, with: "", options: .regularExpression)
        return NombreModelo.visible(sinHash.isEmpty ? bruto : sinHash)
    }

    /// Objeto del historial ya presentado: el nombre y, aparte, sus insignias de formato
    /// («safetensors», «GGUF», «FP8»): nunca una palabra de formato suelta en el nombre.
    struct ObjetoPresentado: Equatable, Sendable {
        let nombre: String
        let formatos: [String]
    }

    /// Línea «Objeto» del historial. Instalación de motor («llamacpp b12777») → motor
    /// presentado + resto; generación → modelo presentado; archivo de pesos
    /// («pesos.safetensors») → nombre visible con sus insignias de formato; el resto, tal cual.
    static func objetoHistorial(_ entrada: EntradaHistorialOperaciones, nombres: [String: String]) -> ObjetoPresentado? {
        guard let objeto = entrada.objeto?.trimmingCharacters(in: .whitespacesAndNewlines), !objeto.isEmpty else {
            return nil
        }
        switch entrada.tipo {
        case "instalacion_motor":
            let partes = objeto.split(separator: " ", maxSplits: 1).map(String.init)
            let motor = motorPresentado(partes[0]) ?? partes[0]
            return ObjetoPresentado(nombre: partes.count > 1 ? "\(motor) \(partes[1])" : motor, formatos: [])
        case "generacion":
            return ObjetoPresentado(nombre: modeloPresentado(objeto, nombres: nombres), formatos: [])
        default:
            let minusculas = objeto.lowercased()
            guard NombreModelo.extensiones.contains(where: minusculas.hasSuffix) else {
                return ObjetoPresentado(nombre: objeto, formatos: [])
            }
            let visible = NombreModelo.visible(objeto)
            return ObjetoPresentado(nombre: visible.nombre, formatos: visible.insignias)
        }
    }

    /// Procedencia del registro: «Tipo · fuente». El tipo se omite si repite el titular
    /// («Descarga» bajo «Descarga»).
    static func procedencia(tipo: String, titulo: String, fuente: String) -> String {
        let etiqueta = HistorialPresentacion.etiquetaTipo(tipo)
        return [etiqueta == titulo ? nil : etiqueta, fuente]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Detalle de una instalación de motor que solo repite el motor y la versión que ya
    /// muestra la línea «Objeto» («llamacpp instalado en la versión b12777»).
    static func detalleRedundante(_ entrada: EntradaHistorialOperaciones) -> Bool {
        guard entrada.tipo == "instalacion_motor",
              let detalle = entrada.detalle?.lowercased(),
              let objeto = entrada.objeto?.lowercased() else { return false }
        let partes = objeto.split(separator: " ").map(String.init)
        guard partes.count == 2 else { return false }
        return detalle.contains(partes[0]) && detalle.contains(partes[1])
    }

    /// Texto de detalle de una generación sin campos estructurados: el primer segmento es el
    /// motor; los demás, de una sola palabra, son modelos («flux» → «Flux»). El resto, tal cual.
    static func detalleGeneracionTexto(_ texto: String, nombres: [String: String]) -> String {
        let segmentos = texto.components(separatedBy: ", ")
        return segmentos.enumerated().map { indice, segmento -> String in
            let limpio = segmento.trimmingCharacters(in: .whitespaces)
            if indice == 0 { return motorPresentado(limpio) ?? limpio }
            guard !limpio.isEmpty, !limpio.contains(" "), limpio.first?.isNumber == false else { return limpio }
            return modeloPresentado(limpio, nombres: nombres)
        }.joined(separator: ", ")
    }

    /// Un hash completo (40 a 64 hexadecimales) se abrevia a sus 8 primeros caracteres.
    /// El texto completo debe ir en el tooltip.
    static func abreviarHashes(_ texto: String) -> String {
        texto.replacingOccurrences(of: #"\b([0-9a-f]{8})[0-9a-f]{32,56}\b"#, with: "$1…", options: .regularExpression)
    }

    /// Presentación de la generación con sus campos estructurados: motor con su nombre de
    /// presentación, modelo con `modeloPresentado`, duración y número de salidas. Devuelve
    /// nil si falta el objeto estructurado o no hay ningún campo: la vista cae al texto de
    /// `detalle`. Sin «· Completado»: el resultado ya va en su insignia.
    static func detalleGeneracion(_ entrada: EntradaHistorialOperaciones,
                                  nombresModelos: [String: String]) -> String? {
        guard entrada.tipo == "generacion", let estructurado = entrada.detalleEstructurado else { return nil }
        var partes: [String] = []
        if let motor = estructurado.motor?.trimmingCharacters(in: .whitespacesAndNewlines), !motor.isEmpty {
            partes.append(motorPresentado(motor) ?? motor)
        }
        if let modelo = estructurado.modelo?.trimmingCharacters(in: .whitespacesAndNewlines), !modelo.isEmpty {
            partes.append(modeloPresentado(modelo, nombres: nombresModelos))
        }
        if let duracion = estructurado.duracionS {
            partes.append(FormatoNumeros.segundos(duracion))
        }
        if let salidas = estructurado.salidas {
            partes.append(FormatoNumeros.plural(salidas, TextosZona02c.t("evento.salida"), TextosZona02c.t("evento.salidas")))
        }
        if let estado = estructurado.estado?.trimmingCharacters(in: .whitespacesAndNewlines),
           !estado.isEmpty, estado.lowercased() != "completado" {
            partes.append(HistorialPresentacion.etiquetaResultado(estado))
        }
        guard !partes.isEmpty else { return nil }
        return partes.joined(separator: " · ")
    }

    /// «bloqueado: …» pierde el resto huérfano (número de incidencia ya retirado) y se
    /// explica; lo que va entre paréntesis es la causa y se conserva.
    static func bloqueo(_ texto: String) -> String {
        let causa = texto.range(of: #"[(（]([^()（）]+)[)）]\s*$"#, options: .regularExpression)
            .map { String(texto[$0]).dropFirst().dropLast().trimmingCharacters(in: .whitespaces) }
        let base = TextosZona02c.t("evento.bloqueado-fabricante")
        return causa.map { TextosZona02c.t("evento.bloqueo-con-causa", base, $0) } ?? base
    }

    /// El backend abre el detalle con el identificador del motor («comfyui, wan22…»):
    /// se presenta con su nombre (ComfyUI). Solo cambia el primer segmento si es un motor conocido.
    static func nombrandoMotorInicial(_ texto: String) -> String {
        // Solo un identificador de la tabla se presenta; un texto libre (con espacios o
        // archivos) pasa intacto: `motorPresentable` humaniza lo desconocido.
        guard let coma = texto.range(of: ", ") else {
            let clave = texto.lowercased()
            return NombreModelo.motoresConocidos[clave] == nil ? texto : PlanEstudio.nombreMotor(clave)
        }
        let primero = String(texto[..<coma.lowerBound])
        let resto = String(texto[coma.lowerBound...])
        guard NombreModelo.motoresConocidos[primero.lowercased()] != nil else { return texto }
        return PlanEstudio.nombreMotor(primero.lowercased()) + resto
    }

    static func motor(_ texto: String, motor: String?, frases: FrasesServicio = .compartidas) -> String {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        let cuerpo = PlanEstudio.textoConNombresMotor(frases.empieza(limpio, por: "bloqueado") ? bloqueo(limpio) : limpio)
        guard let motor, !cuerpo.lowercased().contains(motor.lowercased()) else {
            return cuerpo.prefix(1).uppercased() + cuerpo.dropFirst()
        }
        return "\(motorPresentado(motor) ?? motor) \(cuerpo)"
    }

    /// Un segmento del detalle de Actividad: texto normal o nombre de archivo de pesos. Los
    /// archivos sin nombre presentable se muestran como dato preciso, con su rótulo «Archivo:».
    enum SegmentoDetalle: Equatable, Sendable {
        case texto(String)
        case archivo(String)
    }

    /// Texto plano de los segmentos (accesibilidad, pruebas y copia del detalle).
    static func textoPlano(_ segmentos: [SegmentoDetalle]) -> String {
        segmentos.map { segmento -> String in
            switch segmento {
            case let .texto(texto): return texto
            case let .archivo(archivo): return TextosZona02c.t("evento.archivo", archivo)
            }
        }.joined()
    }

    /// Texto con estilo: el archivo va precedido de «Archivo:» y en mono secundario.
    static func composicion(_ segmentos: [SegmentoDetalle]) -> Text {
        segmentos.reduce(Text("")) { acumulado, segmento in
            switch segmento {
            case let .texto(texto):
                return acumulado + Text(texto)
            case let .archivo(archivo):
                return acumulado + Text(TextosZona02c.t("evento.archivo-prefijo"))
                    + Text(archivo).font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
            }
        }
    }

    /// Texto de los avisos del vigilante (sin motor asociado): mismos nombres que el detalle.
    static func segmentosAviso(_ texto: String, nombres: [String: String],
                               frases: FrasesServicio = .compartidas) -> [SegmentoDetalle] {
        let limpio = TextoLegible.limpiar(texto)
        let cuerpo = frases.empieza(limpio, por: "bloqueado")
            ? motor(limpio, motor: nil, frases: frases) : PlanEstudio.textoConNombresMotor(limpio)
        return segmentosArchivo(nombrandoModelos(cuerpo, nombres: nombres), nombres: nombres)
    }

    static func agrupar(_ eventos: [EventoActividad]) -> [GrupoEvento] {
        var grupos: [GrupoEvento] = []
        for evento in eventos {
            let titular = resumen(evento.resumen, tipo: evento.tipo, id: evento.id)
            if let ultimo = grupos.last,
               resumen(ultimo.evento.resumen, tipo: ultimo.evento.tipo, id: ultimo.evento.id) == titular,
               ultimo.evento.detalleRedactado == evento.detalleRedactado {
                grupos[grupos.count - 1] = GrupoEvento(evento: ultimo.evento, veces: ultimo.veces + 1)
            } else {
                grupos.append(GrupoEvento(evento: evento, veces: 1))
            }
        }
        return grupos
    }

    /// Detalle de un evento de Actividad tal como se muestra: texto limpio, motor inicial y
    /// demás motores con su nombre de presentación, modelos del inventario por su nombre y
    /// archivos de pesos con el nombre de su modelo si el catálogo lo tiene.
    static func detalleActividad(_ bruto: String, nombres: [String: String]) -> String {
        textoPlano(segmentosDetalleActividad(bruto, nombres: nombres))
    }

    static func segmentosDetalleActividad(_ bruto: String, nombres: [String: String]) -> [SegmentoDetalle] {
        let motores = PlanEstudio.textoConNombresMotor(nombrandoMotorInicial(TextoLegible.limpiar(bruto)))
        return segmentosArchivo(nombrandoModelos(motores, nombres: nombres), nombres: nombres)
    }

    /// Sustituye el id de un modelo («inkling-2-mini») por su nombre visible
    /// («Inkling 2 Mini») cuando el detalle lo menciona como palabra completa. Un id con
    /// organización («org/inkling-2-mini») también se reconoce por su último segmento.
    static func nombrandoModelos(_ texto: String, nombres: [String: String]) -> String {
        // Cada nombre es una expresión que hay que compilar: solo las de los modelos que el texto menciona.
        var alias = nombres.filter { $0.key.count >= 3 && $0.key != $0.value && texto.contains($0.key) }
        for (id, nombre) in nombres where id.contains("/") {
            if let ultimo = id.split(separator: "/").last.map(String.init), ultimo.count >= 3, alias[ultimo] == nil, texto.contains(ultimo) {
                alias[ultimo] = nombre
            }
        }
        return alias.sorted { $0.key.count != $1.key.count ? $0.key.count > $1.key.count : $0.key < $1.key }
            .reduce(texto) { resultado, par in
                let patron = "(?<![\\w.-])" + NSRegularExpression.escapedPattern(for: par.key) + "(?![\\w.-])"
                return resultado.replacingOccurrences(
                    of: patron, with: NSRegularExpression.escapedTemplate(for: par.value), options: .regularExpression)
            }
    }

    private static let archivoDePesos: NSRegularExpression? = {
        let extensiones = NombreModelo.extensiones.map { NSRegularExpression.escapedPattern(for: String($0.dropFirst())) }
        return try? NSRegularExpression(
            pattern: "(?<![\\w.-])([\\w.-]+?)\\.(" + extensiones.joined(separator: "|") + ")(?![\\w.-])",
            options: [.caseInsensitive])
    }()

    /// Archivo de pesos («minimax_h3_….safetensors») con el nombre de su modelo cuando el
    /// catálogo tiene un modelo con ese mismo nombre de archivo (sin distinguir `_` y `-`).
    /// Si no hay coincidencia, el nombre de archivo queda como dato preciso (`.archivo`).
    static func segmentosArchivo(_ texto: String, nombres: [String: String]) -> [SegmentoDetalle] {
        func clave(_ nombre: String) -> String {
            nombre.lowercased().replacingOccurrences(of: "_", with: "-")
        }
        let original = texto as NSString
        let archivos = archivoDePesos?.matches(in: texto, range: NSRange(location: 0, length: original.length)) ?? []
        guard !archivos.isEmpty else { return [.texto(texto)] }
        var porArchivo: [String: String] = [:]
        for (id, nombre) in nombres where id.count >= 3 {
            let ultimo = id.split(separator: "/").last.map(String.init) ?? id
            porArchivo[clave(ultimo)] = porArchivo[clave(ultimo)] ?? nombre
        }
        var segmentos: [SegmentoDetalle] = []
        var desde = 0
        for coincidencia in archivos {
            let rango = coincidencia.range
            if rango.location > desde {
                segmentos.append(.texto(original.substring(with: NSRange(location: desde, length: rango.location - desde))))
            }
            let archivo = original.substring(with: rango)
            let tronco = original.substring(with: coincidencia.range(at: 1))
            if let nombre = porArchivo[clave(tronco)] {
                segmentos.append(.texto(nombre))
            } else {
                segmentos.append(.archivo(archivo))
            }
            desde = rango.location + rango.length
        }
        if desde < original.length {
            segmentos.append(.texto(original.substring(from: desde)))
        }
        return segmentos
    }

    static func tipo(_ tipo: String) -> String {
        tipo.replacingOccurrences(of: "_", with: " ")
    }
}

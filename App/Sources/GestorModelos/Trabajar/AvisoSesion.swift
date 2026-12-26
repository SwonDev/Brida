//
//  AvisoSesion.swift — lo que la franja dice de una sesión y lo que ofrece hacer
//

import GestorModelosCore
import SwiftUI

enum AccionSesion: Hashable {
    case contestar, interrumpir, seguir, reintentar, encender, elegirModelo, verCarpeta, terminar
    /// Enciende el de la sesión, que apaga antes a estos, por su nombre.
    case hacerSitio([String])

    var titulo: String {
        switch self {
        case .contestar: TextosZona02c.t("trabajar.accion.contestar")
        case .interrumpir: TextosZona02c.t("trabajar.accion.interrumpir")
        case .seguir: TextosZona02c.t("trabajar.accion.seguir")
        case .reintentar: TextosZona02d.t("piezas.reintentar")
        case .encender: TextosZona02c.t("trabajar.accion.encender")
        case .elegirModelo: TextosZona02c.t("trabajar.modelo.otro")
        case .verCarpeta: TextosZona02c.t("trabajar.accion.ver-carpeta")
        case .terminar: TextosZona02c.t("trabajar.accion.terminar")
        // Un nombre largo se llevaría el sitio de la frase, que ya lo dice.
        case let .hacerSitio(nombres):
            nombres.count == 1 && nombres[0].count > NombreCorto.enBoton
                ? TextosZona02c.t("trabajar.accion.apagarlo") : HacerSitio.seguir(apagando: nombres)
        }
    }

    var pista: String? {
        switch self {
        case .interrumpir: TextosZona02c.t("trabajar.accion.interrumpir.pista")
        case .terminar: TextosZona02c.t("trabajar.accion.terminar.pista")
        default: nil
        }
    }
}

/// Los nombres largos se cortan por el centro: lo que distingue a una carpeta o a un modelo suele ir al principio y al final.
enum NombreCorto {
    static let enBoton = 18
    static let enFrase = 26

    static func de(_ nombre: String, letras: Int = enFrase) -> String {
        guard nombre.count > letras else { return nombre }
        let final = letras / 2
        return "\(nombre.prefix(letras - final - 1))…\(nombre.suffix(final))"
    }
}

/// OMP pide permiso en inglés y con el nombre de su herramienta: «Allow tool: write Path: indice.md · Content: …».
enum PermisoPedido {
    /// Las etiquetas con que OMP encabeza cada parte de lo que va a aprobarse.
    private static let etiquetas: [(ingles: String, clave: String)] = [
        ("Path", "trabajar.permiso.etiqueta.path"), ("File", "trabajar.permiso.etiqueta.file"),
        ("Content", "trabajar.permiso.etiqueta.content"), ("Command", "trabajar.permiso.etiqueta.command"),
        ("Reason", "trabajar.permiso.etiqueta.reason"), ("Origin", "trabajar.permiso.etiqueta.origin"),
        ("Arguments", "trabajar.permiso.etiqueta.arguments"), ("Code", "trabajar.permiso.etiqueta.code"),
    ]

    /// El nombre de la herramienta como lo dice Brida; si no está en el catálogo, tal cual.
    static func herramienta(_ nombre: String) -> String {
        let clave = "trabajar.herramienta." + nombre.lowercased()
        let dicho = TextosZona02c.t(clave)
        return dicho == clave ? nombre : dicho
    }

    /// En el idioma de la app. Se traduce cómo empieza y la etiqueta que abre el detalle; lo demás va entero, porque es lo que la
    /// persona va a aprobar: un archivo puede llamarse «a.md · Content: b», y recortarlo por ahí enseñaría otro nombre.
    static func legible(_ frase: String) -> String {
        guard let partes = frase.wholeMatch(of: /Allow tool: (\S+)(?: (.+))?/) else { return frase }
        let cruda = String(partes.1), detalle = String(partes.2 ?? "")
        if ["write", "edit"].contains(cruda), let archivo = detalle.wholeMatch(of: /(?:Path|File): (.+)/) {
            let texto = String(archivo.1)
            // Solo «write» manda siempre el contenido. En otra, o con dos, puede ser parte del nombre: se enseña tal cual.
            if cruda == "write", texto.components(separatedBy: " · Content:").count == 2, let corte = texto.range(of: " · Content:") {
                let ruta = (String(texto[..<corte.lowerBound]) as NSString).abbreviatingWithTildeInPath
                let contenido = String(texto[corte.upperBound...]).trimmingCharacters(in: .whitespaces)
                return TextosZona02c.t("trabajar.permiso.cambiar.con-contenido", ruta, contenido)
            }
            return TextosZona02c.t("trabajar.permiso.cambiar", (texto as NSString).abbreviatingWithTildeInPath)
        }
        if cruda == "bash", let orden = detalle.wholeMatch(of: /Command: (.+)/) {
            return TextosZona02c.t("trabajar.permiso.ejecutar", String(orden.1))
        }
        let nombre = herramienta(cruda)
        let claro = detalleLegible(detalle)
        return claro.isEmpty ? TextosZona02c.t("trabajar.permiso.usar", nombre)
            : TextosZona02c.t("trabajar.permiso.usar-con", nombre, claro)
    }

    /// Solo la etiqueta del principio: más adelante, una igual puede ser parte de un nombre o de lo que se va a escribir.
    private static func detalleLegible(_ detalle: String) -> String {
        for (ingles, clave) in etiquetas where detalle.hasPrefix(ingles + ":") {
            return TextosZona02c.t(clave, detalle.dropFirst(ingles.count + 1).trimmingCharacters(in: .whitespaces))
        }
        return detalle
    }
}

extension String {
    /// Las frases de una sesión nombran a OMP, que se escribe igual en los tres idiomas. Con otro programa, dicen el suyo.
    func nombrando(_ programa: ProgramaTrabajo) -> String {
        programa == .omp ? self : replacingOccurrences(of: ProgramaTrabajo.omp.nombre, with: programa.nombre)
    }
}

struct AvisoSesion: Equatable {
    enum Tono { case neutro, enCurso, espera, bien, error }

    let titulo: String
    let detalle: String
    var tono = Tono.neutro
    /// Una sola: el modelo se cambia y la pestaña se cierra arriba.
    var accion: AccionSesion?
    /// Sin ella no se sigue.
    var destacada = false
    /// Cuando cambia, VoiceOver lo dice. Entre herramienta y herramienta lee y piensa un momento: decirlo cada vez no dejaría oír más.
    private(set) var loQueSeDice: String

    init(_ titulo: String, _ detalle: String, tono: Tono = .neutro, principal: AccionSesion? = nil, otra: AccionSesion? = nil) {
        self.titulo = titulo
        self.detalle = detalle
        loQueSeDice = titulo
        self.tono = tono
        accion = principal ?? otra
        destacada = principal != nil
    }

    /// `pendiente`: el modelo al que cambiará en cuanto acabe. `seAbrio`: el programa llegó a abrirse esta vez. `sePuedeSeguir`:
    /// hay una conversación y ningún programa con ella. `sinContacto`: el programa puede seguir vivo, pero Brida no llega a él.
    /// `soloTerminarlo`: ni llegará, así que lo único que queda es acabar con él.
    /// `programa`: el que se ha abierto, que las frases nombran.
    init(_ situacion: SituacionSesion, modelo: String, programa: ProgramaTrabajo = .omp, pendiente: String? = nil, seAbrio: Bool = true, sePuedeSeguir: Bool = true,
         sinContacto: Bool = false, soloTerminarlo: Bool = false, ahora: Date = Date()) {
        let modelo = NombreCorto.de(modelo)
        func t(_ clave: String, _ argumentos: String...) -> String {
            let completa = "trabajar.estado." + clave
            return (argumentos.isEmpty ? TextosZona02c.t(completa) : TextosZona02c.t(completa, argumentos[0])).nombrando(programa)
        }
        func lleva(_ desde: Date?) -> String? {
            desde.map { t("lleva", FormatoNumeros.segundos(max(0, ahora.timeIntervalSince($0).rounded(.down)))) }
        }
        /// Lo que se sepa, en una línea. Nil si no se sabe nada.
        func datos(_ partes: String?...) -> String? {
            let linea = partes.compactMap(\.self).joined(separator: " · ")
            return linea.isEmpty ? nil : linea.prefix(1).uppercased() + linea.dropFirst()
        }
        let seguira = pendiente.map { t("trabajando.pendiente", NombreCorto.de($0)) }
        switch situacion {
        case .abriendo:
            self.init(t("abriendo"), t("abriendo.detalle"), tono: .enCurso)
        case .cerrando:
            self.init(t("cerrando"), t("cerrando.detalle"), tono: .enCurso)
        case let .espera(motivo, mensaje):
            self.init(t(motivo.rawValue), mensaje.map { motivo == .permiso ? PermisoPedido.legible($0) : $0 } ?? t("\(motivo.rawValue).detalle"),
                      tono: .espera, principal: .contestar)
        case let .esperaEnBrida(que):
            self.init(t("permiso"), t("permiso-en-brida", que), tono: .espera)
        case let .cargandoModelo(carga, trabaja):
            self.init(t("cargando", modelo), datos(carga.paso, carga.progreso, lleva(carga.desde)) ?? t("cargando.detalle"), tono: .enCurso,
                      otra: trabaja ? .interrumpir : nil)
        case let .esperandoTurno(avance):
            self.init(t("turno"), datos(t("turno.detalle"), lleva(avance.desde), seguira) ?? "", tono: .enCurso, otra: .interrumpir)
        case let .leyendo(avance):
            self.init(t("leyendo"), datos(lleva(avance.desde), avance.tokens.map { t("leyendo.cuanto", FormatoNumeros.entero($0)) },
                                          avance.porcentaje.map { t("leyendo.parte", FormatoNumeros.entero($0)) }, seguira) ?? t("leyendo.detalle"),
                      tono: .enCurso, otra: .interrumpir)
            loQueSeDice = t("trabajando")
        case let .pensando(avance):
            self.init(t("pensando"), datos(t("pensando.detalle"), lleva(avance.desde), seguira) ?? "", tono: .enCurso, otra: .interrumpir)
            loQueSeDice = t("trabajando")
        case let .sinSitio(apaga, motivo, parada):
            self.init(t("sin-sitio", modelo), apaga.isEmpty ? motivo ?? "" : HacerSitio.queSePierde(apaga.map { NombreCorto.de($0) }), tono: parada ? .espera : .neutro,
                      principal: apaga.isEmpty ? .elegirModelo : .hacerSitio(apaga))
        case let .modeloFallo(motivo):
            self.init(t("modelo-fallo", modelo), motivo, tono: .error, principal: .encender)
        case .faltaModelo:
            self.init(t("falta-modelo", modelo), t("falta-modelo.detalle"), tono: .espera, principal: .elegirModelo)
        case let .trabajando(mensaje):
            self.init(t("trabajando"), seguira ?? mensaje ?? t("trabajando.detalle"),
                      tono: .enCurso, otra: .interrumpir)
        case let .terminado(mensaje):
            self.init(t("terminado"), mensaje ?? t("terminado.detalle"), tono: .bien, otra: .verCarpeta)
        case let .error(mensaje):
            self.init(t("error"), mensaje ?? t("error.detalle"), tono: .error)
        case let .libre(encendido):
            self.init(t("libre"), encendido ? t("libre.detalle") : t("libre.apagado", modelo))
        case .abierta:
            self.init(t("abierta"), t("abierta.detalle"))
        case .cerrada:
            self.init(t("cerrada"), t("cerrada.detalle"), principal: .seguir)
        case let .fallo(motivo):
            self.init(t(sinContacto ? "sin-contacto" : seAbrio ? "fallo" : "fallo.abrir"), motivo, tono: .error,
                      principal: soloTerminarlo ? .terminar : sePuedeSeguir ? .seguir : .reintentar)
        }
    }

    /// El mismo aviso cuando su botón se ha pulsado y no ha salido.
    func conFallo(_ motivo: String) -> AvisoSesion {
        AvisoSesion(titulo, motivo, tono: .error, principal: accion)
    }

    /// Lo que se anuncia a quien no ve la franja: si espera algo de la persona, también qué.
    var hablado: String { tono == .espera ? "\(titulo). \(detalle)" : titulo }

    var icono: IconoBrida? {
        switch tono {
        case .neutro: nil
        case .enCurso: .enCurso
        case .espera: .aviso
        case .bien: .aplicado
        case .error: .error
        }
    }

    var color: Color {
        switch tono {
        case .neutro: Estilo.texto
        case .enCurso, .espera: Estilo.estadoTrabajando
        case .bien: Estilo.estadoActivo
        case .error: Estilo.estadoError
        }
    }
}

/// El estado de la sesión y su botón, siempre al pie y siempre igual de alta. Si apareciera y desapareciera, el terminal
/// cambiaría de tamaño justo cuando el programa pregunta y se volvería a dibujar entero.
struct FranjaSesion: View {
    let aviso: AvisoSesion
    let modelos: ModelosTrabajar
    let modelo: String
    let conTeclado: Bool
    let hacer: (AccionSesion) -> Void
    let elegirModelo: (String) -> Void

    static var alto: CGFloat { Estilo.escalado(96) }

    /// El teclado ya está en el terminal: el botón no haría nada y lo que falta es saber con qué teclas.
    private var yaContesta: Bool { conTeclado && aviso.accion == .contestar }

    var body: some View {
        HStack(alignment: .center, spacing: Estilo.espacioTarjeta) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                if let icono = aviso.icono {
                    IconoPixel(icono).foregroundStyle(aviso.color).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(aviso.titulo).font(Estilo.mono(13)).foregroundStyle(aviso.color).lineLimit(1).truncationMode(.middle)
                    // Por el centro: lo que hace una orden larga suele estar al final.
                    Text(aviso.detalle).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).lineLimit(3).truncationMode(.middle)
                        .tooltipBrida(aviso.detalle)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if conTeclado {
                VStack(alignment: .trailing, spacing: 2) {
                    if yaContesta { Text(TextosZona02c.t("trabajar.terminal.contestar")).foregroundStyle(Estilo.textoEnfasis) }
                    if yaContesta || !aviso.destacada { Text(TextosZona02c.t("trabajar.terminal.salir")) }
                }
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize()
            }
            if let accion = aviso.accion, !yaContesta { boton(accion).buttonStyle(aviso.destacada ? .bridaPrimario : .bridaSecundario) }
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .frame(maxWidth: .infinity, minHeight: Self.alto, maxHeight: Self.alto)
        .background(aviso.tono == .espera ? Estilo.rellenoHover : Estilo.superficie)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trabajar.franja")
    }

    @ViewBuilder
    private func boton(_ accion: AccionSesion) -> some View {
        if accion == .elegirModelo {
            MenuAccionesBrida(accion.titulo, acciones: modelos.filter { $0.id != modelo }.map { otro in
                AccionMenuBrida(titulo: otro.nombre) { elegirModelo(otro.id) }
            }, alinearMenuDerecha: true)
            .disabled(modelos.allSatisfy { $0.id == modelo })
            .fixedSize()
        } else {
            Button(accion.titulo) { hacer(accion) }.fixedSize().tooltipBrida(accion.pista)
        }
    }
}

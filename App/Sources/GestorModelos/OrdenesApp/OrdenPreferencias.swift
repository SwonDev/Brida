//
//  OrdenPreferencias.swift — ver y cambiar las preferencias de Ajustes sin abrir la ventana
//
//  Solo las que se deshacen con otro cambio. Los permisos, la privacidad y las credenciales salen con el sitio
//  donde los cambia la persona, y nada más. Los valores por omisión los pone siempre la propia app al leer.
//

import Foundation
import GestorModelosCore

/// Las preferencias guardadas tal como las entiende la app.
struct PreferenciasGuardadas {
    let app: PreferenciasApp
    let civitai: PreferenciasCivitai
    let contenido: PreferenciasContenido
    let idioma: IdiomaApp

    init(_ defaults: UserDefaults) {
        app = PreferenciasApp(defaults: defaults)
        civitai = PreferenciasCivitai(defaults: defaults)
        contenido = PreferenciasContenido(defaults: defaults)
        idioma = IdiomaApp(almacen: PreferenciasIdiomaUsuario(defaults: defaults))
    }
}

struct PreferenciaOrden {
    let id: String
    let clave: String
    let nombre: String
    let efecto: String
    let valores: [String]
    let leer: (PreferenciasGuardadas) -> String
    let escribir: (String, UserDefaults) -> Void

    static func opcion<Valor: RawRepresentable & CaseIterable>(
        _ id: String, _ clave: String, _ nombre: String, _ efecto: String, valores: [Valor] = Array(Valor.allCases),
        _ leer: @escaping (PreferenciasGuardadas) -> Valor
    ) -> PreferenciaOrden where Valor.RawValue == String {
        PreferenciaOrden(id: id, clave: clave, nombre: nombre, efecto: efecto, valores: valores.map(\.rawValue),
                         leer: { leer($0).rawValue }, escribir: { valor, defaults in defaults.set(valor, forKey: clave) })
    }

    static func interruptor(
        _ id: String, _ clave: String, _ nombre: String, _ efecto: String,
        _ leer: @escaping (PreferenciasGuardadas) -> Bool
    ) -> PreferenciaOrden {
        PreferenciaOrden(id: id, clave: clave, nombre: nombre, efecto: efecto, valores: ["si", "no"],
                         leer: { leer($0) ? "si" : "no" },
                         escribir: { valor, defaults in defaults.set(valor == "si", forKey: clave) })
    }

    static func aviso(_ tipo: TipoAvisoBrida) -> PreferenciaOrden {
        let nombre = tipo.rawValue.reduce(into: "") { $0 += $1.isUppercase ? "_" + $1.lowercased() : String($1) }
        let id = nombre.hasPrefix("aviso_") ? nombre : "aviso_" + nombre
        return PreferenciaOrden(
            id: id, clave: PreferenciasAvisosBrida.claveTiposDesactivados, nombre: tipo.etiqueta, efecto: tipo.detalle,
            valores: ["si", "no"], leer: { $0.app.avisosActivos(para: tipo) ? "si" : "no" },
            escribir: { valor, defaults in PreferenciasAvisosBrida.fijar(valor == "si", tipo: tipo, defaults: defaults) })
    }

    /// Una pieza del estilo: sus valores, y «estilo» para volver a la que trae el tema.
    static func pieza<P: RawRepresentable & CaseIterable>(
        _ id: String, _ clave: String, _ nombre: String, _ leer: @escaping (AspectoBrida.Piezas) -> P?
    ) -> PreferenciaOrden where P.RawValue == String {
        PreferenciaOrden(id: id, clave: clave, nombre: TextosEstilos.t(nombre), efecto: TextosEstilos.t("orden.pieza"),
                         valores: [delEstilo] + P.allCases.map(\.rawValue),
                         leer: { leer($0.app.piezas)?.rawValue ?? delEstilo },
                         escribir: { valor, defaults in
                             if valor == delEstilo { defaults.removeObject(forKey: clave) } else { defaults.set(valor, forKey: clave) }
                         })
    }
    private static let delEstilo = "estilo"

    /// El tema. «coral» y los demás acentos eligen «Brida» con ese color.
    private static var estilo: PreferenciaOrden {
        PreferenciaOrden(
            id: "estilo", clave: PreferenciasAspecto.claveTema, nombre: TextosEstilos.t("galeria.titulo"),
            efecto: TextosEstilos.t("orden.estilo"), valores: BaseEstilo.allCases.map(\.rawValue),
            leer: { $0.app.aspecto.base.rawValue },
            escribir: { valor, defaults in
                guard let base = BaseEstilo(rawValue: valor) else { return }
                defaults.set(base.tema.rawValue, forKey: PreferenciasAspecto.claveTema)
                if let acento = base.acento {
                    defaults.set(acento.rawValue, forKey: PreferenciasAspecto.claveAcento)
                } else {
                    defaults.removeObject(forKey: PreferenciasAspecto.claveAcento)
                }
            })
    }

    /// El icono del Dock: a juego con el estilo, o uno fijo.
    private static var iconoDock: PreferenciaOrden {
        PreferenciaOrden(
            id: "icono_dock", clave: PreferenciasApp.claveIcono, nombre: TextosZona02c.t("tema.icono-titulo"),
            efecto: TextosZona02a.t("orden-app.icono-efecto"), valores: [delEstilo] + BaseEstilo.allCases.map(\.rawValue),
            leer: { $0.app.iconoConEstilo ? delEstilo : $0.app.iconoDock.rawValue },
            escribir: { valor, defaults in
                defaults.set(valor == delEstilo, forKey: PreferenciasApp.claveIconoConEstilo)
                defaults.removeObject(forKey: PreferenciasApp.claveIconoColeccion)
                if valor != delEstilo { defaults.set(valor, forKey: PreferenciasApp.claveIcono) }
            })
    }

    /// El cristal, de diez en diez: es lo que se distingue a la vista.
    private static var cristal: PreferenciaOrden {
        PreferenciaOrden(
            id: "estilo_cristal", clave: PreferenciasAspecto.claveCristal, nombre: TextosEstilos.t("piezas.cristal"),
            efecto: TextosEstilos.t("orden.cristal"),
            valores: [delEstilo] + stride(from: 0, through: 100, by: 10).map(String.init),
            leer: { $0.app.piezas.cristal.map { String(Int(($0 * 10).rounded()) * 10) } ?? delEstilo },
            escribir: { valor, defaults in
                if let cantidad = Double(valor) {
                    defaults.set(cantidad / 100, forKey: PreferenciasAspecto.claveCristal)
                } else {
                    defaults.removeObject(forKey: PreferenciasAspecto.claveCristal)
                }
            })
    }

    static var todas: [PreferenciaOrden] {
        [
            opcion("tamano_texto", "tamanoTexto", TextosZona02c.t("ajustes.texto-titulo"),
                   TextosZona02c.t("ajustes.texto-detalle")) { $0.app.tamanoTexto },
            opcion("idioma", IdiomaApp.clavePreferencia, TextosZona02a.t("orden-app.idioma"),
                   TextosZona02a.t("orden-app.idioma-efecto")) { $0.idioma.seleccion },
            opcion("fondo", "fondoModo", TextosZona02d.t("fondo.modo-del-fondo"),
                   TextosZona02d.t("fondo.el-fondo-se-mueve-solo-mientras")) { $0.app.fondo },
            estilo,
            cristal,
            pieza("estilo_iconos", PreferenciasAspecto.claveIconos, "piezas.iconos") { $0.iconos },
            pieza("estilo_titulos", PreferenciasAspecto.claveTitulo, "piezas.titulos") { $0.titulo },
            pieza("estilo_letra", PreferenciasAspecto.claveLetra, "piezas.letra") { $0.letra },
            pieza("estilo_fondo", PreferenciasAspecto.claveDibujo, "piezas.fondo") { $0.dibujo },
            pieza("estilo_densidad", PreferenciasAspecto.claveDensidad, "piezas.densidad") { $0.densidad },
            pieza("estilo_movimiento", PreferenciasAspecto.claveMovimiento, "piezas.movimiento") { $0.movimiento },
            opcion("terminal", PreferenciasApp.claveTerminal, TextosZona02c.t("terminal.titulo"),
                   TextosZona02c.t("terminal.detalle"), valores: TerminalElegido.disponibles) { $0.app.terminal },
            interruptor("chat_con_herramientas", PreferenciasApp.claveChatConHerramientas, HarnessChat.titulo(.omp),
                        TextosZona02a.t("ajustes.chat.detalle")) { $0.app.chatConHerramientas },
            iconoDock,
            opcion("movimiento", AjusteMovimiento.clavePreferencia, TextosZona02d.t("movimiento.titulo"),
                   TextosZona02a.t("orden-app.movimiento-efecto")) { $0.app.movimiento },
            interruptor("mira", "miraNavegacion", TextosZona02d.t("fondo.mira"),
                        TextosZona02d.t("fondo.mira-que-sigue-al-puntero-en")) { $0.app.miraNavegacion },
            interruptor("sonidos", SonidosBrida.clavePreferencia, TextosZona02a.t("sonidos.titulo"),
                        TextosZona02a.t("sonidos.descripcion")) { $0.app.sonidosInterfaz },
            interruptor("guardar_siempre", "guardarSiempreGeneraciones", TextosZona02c.t("generaciones.guardar-siempre"),
                        TextosZona02c.t("generaciones.aviso-guardar")) { $0.app.guardarSiempreGeneraciones },
            interruptor("contenido_adultos", PreferenciasCivitai.claveAdultos, TextosZona02c.t("tema.contenido-adultos"),
                        TextosZona02c.t("tema.contenido-con-adultos")) { $0.civitai.contenidoAdultos },
            interruptor("difuminar_adultos", PreferenciasContenido.claveDifuminado, TextosZona02c.t("tema.difuminar"),
                        TextosZona02c.t("tema.difuminar-si")) { $0.contenido.difuminar },
        ] + TipoAvisoBrida.disponibles.map(aviso)
    }
}

/// Lo que el Asistente enseña pero no cambia como las demás: lo decide la persona, en su sitio o al aprobarlo.
struct PreferenciaDeLaPersona {
    let id: String
    let nombre: String
    let donde: String
    var leer: ((PreferenciasGuardadas) -> Bool)?

    /// Detiene el chat, también el que lo pide: se activa con su propia orden y ninguna lo quita.
    static var modoSeguro: PreferenciaDeLaPersona {
        PreferenciaDeLaPersona(id: "modo_seguro", nombre: TextosZona02c.t("modo-seguro.titulo"),
                               donde: TextosZona02a.t("orden-app.donde.modo-seguro")) { $0.app.modoSeguro }
    }

    static var todas: [PreferenciaDeLaPersona] {
        [
            modoSeguro,
            PreferenciaDeLaPersona(id: "avisos", nombre: TextosZona02c.t("notificaciones.avisos-brida"),
                                   donde: TextosZona02a.t("orden-app.donde.avisos")) { $0.app.avisosActivados },
            PreferenciaDeLaPersona(id: "spotlight", nombre: TextosZona02a.t("zona02a.ajustesspotlightvistaswift.002"),
                                   donde: TextosZona02a.t("orden-app.donde.spotlight")) { $0.app.indexarChatsSpotlight },
            PreferenciaDeLaPersona(id: "cuentas", nombre: TextosZona02c.t("ajustes.cuentas-titulo"),
                                   donde: TextosZona02a.t("orden-app.donde.cuentas")),
            PreferenciaDeLaPersona(id: "control_mac", nombre: TextosZona02c.t("control-mac.titulo"),
                                   donde: TextosZona02a.t("orden-app.donde.control-mac")),
            PreferenciaDeLaPersona(id: "atajos", nombre: TextosZona02c.t("ajustes.atajos-hoja"),
                                   donde: TextosZona02a.t("orden-app.donde.atajos")),
        ]
    }
}

enum OrdenPreferencias {
    struct Pedido: Decodable {
        let preferencia: String
        let valor: String
    }

    struct Fila: Encodable {
        let id: String
        let nombre: String
        let valor: String?
        let valores: String?
        let efecto: String?
        /// Presente en lo que solo cambia la persona.
        let dondeSeCambia: String?
    }

    struct Cambio: Encodable {
        let id: String
        let nombre: String
        let antes: String
        let ahora: String
        let efecto: String
    }

    static func ver(_ defaults: UserDefaults) -> [String: [Fila]] {
        let guardadas = PreferenciasGuardadas(defaults)
        return ["preferencias": PreferenciaOrden.todas.map {
            Fila(id: $0.id, nombre: $0.nombre, valor: $0.leer(guardadas), valores: $0.valores.joined(separator: ", "),
                 efecto: $0.efecto, dondeSeCambia: nil)
        } + PreferenciaDeLaPersona.todas.map { ajuste in
            Fila(id: ajuste.id, nombre: ajuste.nombre, valor: ajuste.leer.map { $0(guardadas) ? "si" : "no" },
                 valores: nil, efecto: nil, dondeSeCambia: ajuste.donde)
        }]
    }

    static func cambiar(_ pedido: Pedido, _ contexto: ContextoOrdenApp) throws -> Cambio {
        if let ajuste = PreferenciaDeLaPersona.todas.first(where: { $0.id == pedido.preferencia }) {
            throw ErrorOrdenApp(mensaje: ajuste.donde)
        }
        guard let preferencia = PreferenciaOrden.todas.first(where: { $0.id == pedido.preferencia }) else {
            throw ErrorOrdenApp(mensaje: TextosZona02a.t("orden-app.preferencia-desconocida", pedido.preferencia))
        }
        guard preferencia.valores.contains(pedido.valor) else {
            throw ErrorOrdenApp(mensaje: TextosZona02a.t("orden-app.valor", preferencia.nombre,
                                                         preferencia.valores.joined(separator: ", ")))
        }
        let leer = { preferencia.leer(PreferenciasGuardadas(contexto.guardadas?() ?? contexto.defaults)) }
        let antes = leer()
        preferencia.escribir(pedido.valor, contexto.defaults)
        // El proceso acaba enseguida: sin esto el cambio podría perderse o llegar después del aviso.
        contexto.defaults.synchronize()
        let ahora = leer()
        guard ahora == pedido.valor else { throw ErrorOrdenApp(mensaje: TextosZona02a.t("orden-app.sin-guardar")) }
        contexto.avisar()
        return Cambio(id: preferencia.id, nombre: preferencia.nombre, antes: antes, ahora: ahora, efecto: preferencia.efecto)
    }

    static func activarModoSeguro(_ contexto: ContextoOrdenApp) throws -> Cambio {
        let ajuste = PreferenciaDeLaPersona.modoSeguro
        let activo = { PreferenciasGuardadas(contexto.guardadas?() ?? contexto.defaults).app.modoSeguro }
        let antes = activo()
        contexto.defaults.set(true, forKey: ModoSeguro.clavePreferencia)
        contexto.defaults.synchronize()
        guard activo() else { throw ErrorOrdenApp(mensaje: TextosZona02a.t("orden-app.sin-guardar")) }
        contexto.avisar()
        return Cambio(id: ajuste.id, nombre: ajuste.nombre, antes: antes ? "si" : "no", ahora: "si", efecto: ajuste.donde)
    }
}

/// El aviso entre la orden y la Brida abierta. No lleva valores: la app los vuelve a leer de sus preferencias.
enum AvisoPreferencias {
    static let nombre = Notification.Name("app.brida.preferencias-cambiadas")

    private static var emisor: String { Bundle.main.bundleIdentifier ?? "brida" }

    static func publicar() {
        DistributedNotificationCenter.default().postNotificationName(
            nombre, object: emisor, userInfo: nil, deliverImmediately: true)
    }

    static var recibidos: NotificationCenter.Publisher {
        DistributedNotificationCenter.default().publisher(for: nombre, object: emisor as NSString)
    }
}

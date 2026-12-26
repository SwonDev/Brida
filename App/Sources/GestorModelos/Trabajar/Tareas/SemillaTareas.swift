#if !BRIDA_SIN_CAPTURAS
//
//  SemillaTareas.swift — tareas de mentira en cada estado, para ver sus pantallas sin abrir ningún programa
//
//  No ejecuta nada ni sale en la app publicada. Contesta con la misma forma que el programa de verdad.
//

import Foundation
import GestorModelosCore
import SwiftUI

/// Una tarea por escribir. Lo que no se dice queda como en una recién creada.
nonisolated struct TareaDeMuestra: Sendable {
    var id = UUID()
    var titulo = "Arregla el carrito en el móvil"
    var carpeta = "/casa/Proyectos/tienda-web"
    var modelo = "qwen4-35b"
    var copia: String? = "0e56414a0a0a"
    /// Lo de su fase, tal como llega.
    var fase = #""fase":"trabajando""#
    var frase: String?
    var tras: [UUID] = []
    var desde = 1_798_241_950
    /// Archivos, líneas que pone y que quita.
    var cambios: (Int, Int, Int)?
    var gasto: (segundos: Int, peticiones: Int, tokens: Int, gib: Double)?
    /// Lo demás, por su nombre.
    var mas: [String: String] = [:]

    var json: String {
        func texto(_ valor: String?) -> String { valor.map(Self.escrito) ?? "null" }
        func ids(_ lista: [UUID]) -> String { "[" + lista.map { "\"\($0.uuidString.lowercased())\"" }.joined(separator: ",") + "]" }
        var campos = [
            "id": texto(id.uuidString.lowercased()), "titulo": texto(titulo), "carpeta": texto(carpeta), "modelo": texto(modelo), "copia": texto(copia),
            "arbol": copia == nil ? "null" : texto("/casa/brida/copias/\(copia ?? "")"), "tras": ids(tras), "creada": String(desde - 60), "desde": String(desde),
            "frase": texto(frase), "terminado": "null", "preguntas": "[]", "repaso": "null", "con_repaso": "true", "repasa": "null", "nuevo_desde": "null",
            "sigue_sola": "false", "parte_de": "null", "la_esperan": "[]", "llevada_con": "null", "quieta_desde": "null", "minutos": "null", "tokens": "null",
            "limites": "[]", "turno": "null", "pasos": "null",
            "cambios": cambios.map { #"{"archivos":\#($0.0),"mas":\#($0.1),"menos":\#($0.2)}"# } ?? "null",
            "gasto": gasto.map {
                #"{"segundos":\#($0.segundos),"peticiones":\#($0.peticiones),"tokens":\#($0.tokens),"memoria_gib":\#($0.gib),"#
                    + #""hoy":{"segundos":\#($0.segundos),"peticiones":\#($0.peticiones),"tokens":\#($0.tokens)}}"#
            } ?? "null",
        ]
        campos.merge(mas) { _, nuevo in nuevo }
        return "{" + campos.sorted { $0.key < $1.key }.map { "\"\($0.key)\":\($0.value)" }.joined(separator: ",") + "," + fase + "}"
    }

    /// Entre comillas, como va en JSON.
    static func escrito(_ texto: String) -> String {
        do { return String(decoding: try JSONEncoder().encode(texto), as: UTF8.self) } catch { return "\"\"" }
    }

    var tarea: TareaBrida { get throws { try JSONDecoder().decode(TareaBrida.self, from: Data(json.utf8)) } }

    static let lista = #""fase":"lista","confirmada":false"#
    static func enEspera(_ motivo: String) -> String { #""fase":"en_espera","motivo":{"codigo":"\#(motivo)"}"# }
    static func teEspera(_ que: String) -> String { #""fase":"te_espera","que":{"codigo":"\#(que)"}"# }
    static func parada(_ causa: String) -> String { #""fase":"parada","causa":{"codigo":"\#(causa)"}"# }
    static let terminado = #"{"resumen":"He puesto el botón de pagar dentro de la pantalla y el envío se suma una sola vez.","falta":null}"#

    /// Los pasos que ha dado, con la forma en que los cuenta Brida. El de `mal` no salió bien.
    static func pasos(_ lista: [(String, String)], hayMas: Bool = false, mal: Int? = nil) -> String {
        let hechos = lista.enumerated().map { n, paso in
            #"{"clase":"\#(paso.0)","detalle":\#(escrito(paso.1)),"mal":\#(n == mal ? "true" : "false")}"#
        }.joined(separator: ",")
        return #"{"cuenta":true,"hay_mas":\#(hayMas ? "true" : "false"),"lista":[\#(hechos)]}"#
    }

    /// Ya no cambia sola.
    var acabada: Bool { fase.contains(#""fase":"en_carpeta""#) || fase.contains(#""fase":"descartada""#) }

    static func repaso(pruebas: String = "pasan", bien: Int? = 31, total: Int? = 31, pegas: [(archivo: String, linea: Int, que: String, grave: Bool)] = []) -> String {
        let lista = pegas.map { #"{"archivo":"\#($0.archivo)","linea":\#($0.linea),"que":"\#($0.que)","gravedad":"\#($0.grave ? "grave" : "leve")"}"# }.joined(separator: ",")
        return #"{"guardado":4,"vueltas":0,"tope":2,"pruebas":{"estado":"\#(pruebas)","orden":"vitest run","de":"proyecto","cambiada":false,"bien":"#
            + "\(bien.map(String.init) ?? "null"),\"total\":\(total.map(String.init) ?? "null")"
            + #","salida":null,"frase":null},"lectura":{"estado":"hecha","modelo":"mistral-5-nano","mismo":false,"resumen":"Hace lo que se pidió.","frase":null,"pegas":[\#(lista)]}}"#
    }
}

/// Un programa de mentira: guarda las tareas que se le pongan y apunta lo que se le pide.
nonisolated final class ProgramaDeMuestra: EjecutorAgentes, @unchecked Sendable {
    private let cerrojo = NSLock()
    private var tareas: [TareaDeMuestra]
    /// Las últimas que se han quitado de la lista.
    private var quitadas: [UUID] = []
    private var fuera: Set<UUID> = []
    private var pedidas: [OrdenAgentes] = []
    private var respuestas: [@Sendable (OrdenAgentes) -> String?] = []

    init(_ tareas: [TareaDeMuestra] = []) { self.tareas = tareas }

    func poner(_ nuevas: [TareaDeMuestra]) { cerrojo.withLock { tareas = nuevas } }
    /// Contesta así a lo que reconozca; con nil, sigue probando.
    func contestar(_ respuesta: @escaping @Sendable (OrdenAgentes) -> String?) { cerrojo.withLock { respuestas.append(respuesta) } }
    var ordenes: [OrdenAgentes] { cerrojo.withLock { pedidas } }
    var deTareas: [OrdenTareas] { ordenes.compactMap { if case .tareas(let orden) = $0 { orden } else { nil } } }

    static func bien(_ datos: String) -> String { #"{"version_contrato":1,"estado":"ok","error":null"# + (datos.isEmpty ? "" : ",") + datos + "}" }
    static func mal(_ codigo: String, _ mensaje: String) -> String {
        #"{"version_contrato":1,"estado":"error","error":{"codigo":"\#(codigo)","mensaje":"\#(mensaje)"}}"#
    }

    func ejecutar(_ orden: OrdenAgentes) async throws -> Data {
        cerrojo.withLock {
            pedidas.append(orden)
            for respuesta in respuestas.reversed() { if let dicho = respuesta(orden) { return Data(dicho.utf8) } }
            return Data(deSerie(orden).utf8)
        }
    }

    private func deSerie(_ orden: OrdenAgentes) -> String {
        let vista = tareas.filter { !fuera.contains($0.id) }
        let ultimas = tareas.filter { quitadas.contains($0.id) }.map { #"{"id":"\#($0.id.uuidString)","titulo":\#(TareaDeMuestra.escrito($0.titulo))}"# }
        let lista = "\"tareas\":[" + vista.map(\.json).joined(separator: ",") + "],\"quitadas\":[" + ultimas.joined(separator: ",") + "]"
        func una(_ id: UUID) -> String { tareas.first { $0.id == id }.map { "\"tarea\":\($0.json),\"acciones\":[]" } ?? "\"acciones\":[]" }
        switch orden {
        case .tareas(.ver), .tareas(.mover): return Self.bien(lista)
        case .tareas(.conciliar): return Self.bien(lista + ",\"acciones\":[],\"gasta_mas\":null")
        case .tareas(.quitar(let ids, _)):
            guard ids.allSatisfy({ id in tareas.contains { $0.id == id && $0.acabada } }) else { return Self.mal("ahora_no", "Ahora no se puede.") }
            (quitadas, fuera) = (ids, fuera.union(ids))
            return Self.bien("\"resultado\":\"quitadas\"")
        case .tareas(.devolver(let ids)):
            (quitadas, fuera) = ([], fuera.subtracting(ids))
            return Self.bien("\"resultado\":\"devueltas\"")
        case .tareas(.verUna(let id)), .tareas(.gesto(_, let id)), .tareas(.tras(let id, _, _)), .tareas(.arreglos(let id, _, _)), .tareas(.contestar(let id, _, _)),
             .tareas(.volver(let id, _)), .tareas(.descartar(let id, _)): return Self.bien(una(id))
        case .tareas(.llevar(let id, _)): return Self.bien(una(id) + ",\"resultado\":\"llevada\",\"archivos\":[],\"saltados\":[]")
        case .tareas(.crear):
            guard let primera = vista.first else { return Self.bien("\"acciones\":[]") }
            return Self.bien(una(primera.id))
        case .tareas(.prever): return Self.bien("\"empieza\":true,\"frase\":null")
        case .tareas(.caben): return Self.bien(#""modelos":[{"modelo":"qwen4-35b","trabajan":2,"mas":1,"frase":null}],"programas":[]"#)
        case .copia(.ficha(let id)): return Self.bien("\"copia\":" + Self.copia(id))
        case .copia(.comprobar): return Self.bien(#""copias":[]"#)
        case .cuentas(.ver): return Self.bien(cuentas)
        case .cuentas(.permitir), .cuentas(.retirar): return Self.bien(#""permitido":true"#)
        case .cuentas(.senales): return Self.bien(#""sesiones":{}"#)
        case .tareas(.repartir): return Self.bien(plan)
        case .tareas(.crearVarias): return Self.bien(#""creadas":[]"#)
        case .internet: return Self.bien(#""preguntas":[],"tarea":{"permitidos":[],"negados":[]},"proyecto":{"permitidos":[],"negados":[]}"#)
        case .probarLlevar: return Self.bien(#""resultado":"lista","como":"confirmado","motivo":null,"archivos":[]"#)
        case .verCopia, .verCarpeta: return Self.bien(#""con_git":true,"archivos":[],"mas":0,"menos":0,"foto":"f0""#)
        default: return Self.bien("")
        }
    }

    /// Los programas con cuenta que hay. De serie, ninguno: es lo que ve quien no los tiene.
    private var cuentas: String { cuentasDichas ?? #""programas":[]"# }
    private var plan: String { planDicho ?? #""tareas":[]"# }
    private nonisolated(unsafe) var cuentasDichas: String?
    private nonisolated(unsafe) var planDicho: String?

    func poner(cuentas: String, plan: String? = nil) { cerrojo.withLock { (cuentasDichas, planDicho) = (cuentas, plan ?? planDicho) } }

    static func cuenta(_ programa: String, instalado: Bool = true, sesion: Bool = true, permitido: Bool = false) -> String {
        #"{"programa":"\#(programa)","nombre":"x","instalado":\#(instalado),"version":"1.0","sesion":\#(sesion),"permitido_desde":\#(permitido ? "1" : "null"),"parada_en":null}"#
    }

    static func copia(_ id: String) -> String {
        let guardados = [("inicio", 0), ("reposo", 420), ("terminado", 720)].enumerated().map { n, uno in
            #"{"n":\#(n),"foto":"g\#(n)","cuando":\#(1_798_241_000 + uno.1),"motivo":"\#(uno.0)","titulo":null,"sin_guardar":[]}"#
        }.joined(separator: ",")
        return #"{"id":"\#(id)","titulo":"Arregla el carrito","estado":"activa","carpeta":"/casa/Proyectos/tienda-web","rama":"main","arbol":"/casa/brida/copias/\#(id)","creada":1798241000,"guardados":[\#(guardados)],"en_uso":false}"#
    }
}

/// Trabajar con tareas de mentira y sin abrir ningún programa.
@MainActor
struct SemillaTareas {
    let programa: ProgramaDeMuestra
    let motor = MotorDeMuestra()
    let trabajar: AlmacenTrabajar
    let tareas: AlmacenTareas
    let avisos: Avisos
    let carpeta: URL

    final class Avisos {
        var dichos: [AvisoDeTrabajo] = []
    }

    /// Como en la app: uno solo por copia, aunque se mire en dos ventanas.
    private final class Registros {
        private var abiertos: [String: RegistroComentarios] = [:]

        func de(_ clave: String, en carpeta: URL) -> RegistroComentarios {
            if let abierto = abiertos[clave] { return abierto }
            let nuevo = RegistroComentarios(clave: clave, directorio: carpeta, deshacer: PilaDeshacer())
            abiertos[clave] = nuevo
            return nuevo
        }
    }

    static let modelos: ModelosTrabajar = [ModeloTrabajar(id: "qwen4-35b", nombre: "Qwen4 35B", carga: .cargado), ModeloTrabajar(id: "mistral-5-nano", nombre: "Mistral 5 Nano", carga: .cargado)]

    init(_ muestras: [TareaDeMuestra] = [], hogar: URL = URL(filePath: "/casa", directoryHint: .isDirectory), defaults: UserDefaults) {
        carpeta = FileManager.default.temporaryDirectory.appending(path: "tareas-\(UUID().uuidString)", directoryHint: .isDirectory)
        let programa = ProgramaDeMuestra(muestras), avisos = Avisos(), carpeta = carpeta, registros = Registros()
        self.programa = programa
        self.avisos = avisos
        trabajar = AlmacenTrabajar(
            motor: motor, defaults: defaults,
            carpetas: CarpetasTrabajar(hogar: hogar, existe: { _ in true }, acceso: { _ in .completo }, seAbre: { _ in true }),
            preparar: { datos, encargo in
                datos.esDeTarea ? .tarea(datos, brida: URL(filePath: "/brida"))
                    : datos.deCuenta ? .deCuenta(datos, encargo: encargo, brida: URL(filePath: "/brida"))
                    : .omp(datos, encargo: encargo, ejecutable: URL(filePath: "/omp"), ajustes: URL(filePath: "/omp.yml"))
            })
        let cliente = AgentesCliente(ejecutor: programa)
        tareas = AlmacenTareas(cliente: cliente, trabajar: trabajar, cadaCuanto: .seconds(3_600), fichas: FichasTareas(
            cliente: cliente, comentarios: { registros.de($0, en: carpeta) }, defaults: defaults))
        trabajar.tareas = tareas
        trabajar.avisar = { avisos.dichos.append($0) }
    }

    var ventana: VentanaTrabajar { trabajar.principal }

    func panel(acciones: AccionesTrabajar = AccionesTrabajar()) -> PanelTrabajar {
        PanelTrabajar(almacen: trabajar, ventana: ventana, modelos: Self.modelos, preferido: "qwen4-35b", programa: .listo(aviso: nil),
                      memoria: MemoriaDeModelos(usada: 70.8, caben: 96.9), acciones: acciones)
    }

    func esperar(_ que: String, _ condicion: () -> Bool) async throws {
        // Vueltas y no segundos: con el Mac cargado cada una puede tardar mucho.
        for _ in 0..<4_000 {
            if condicion() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw NoLlega(que: que)
    }

    struct NoLlega: Error { let que: String }

    func limpiar() {
        guard FileManager.default.fileExists(atPath: carpeta.path) else { return }
        do { try FileManager.default.removeItem(at: carpeta) } catch {}
    }
}

// MARK: - Escenas

extension SemillaTareas {
    enum Escena: String, CaseIterable {
        case conjunto, muchas, vacio, cadena, internet, pregunta, trabajando, lista, listaPegas, espera, carpeta, choca, parada, cambios, nueva, ocupada, pasos, sinPasos, terminadas, ningunaQueda
        /// Con la cuenta de la persona: elegir quién, dentro y fuera de una copia, y lo que le pasa a una tarea suya.
        case cuentaNueva, cuentaEnCarpeta, cuentaPermiso, cuentaCupo, cuentaEmpezar, reparto
    }

    static func di(_ es: String, _ en: String, _ zh: String) -> String {
        switch IdiomaApp.codigoCatalogo(for: IdiomaApp.localeActiva) {
        case "en": en
        case "zh-Hans": zh
        default: es
        }
    }

    /// Los cambios de una de ellas, con las líneas de verdad.
    private static func cambios() -> String {
        func linea(_ tipo: String, _ antes: Int?, _ ahora: Int?, _ texto: String) -> String {
            let escrito = TareaDeMuestra.escrito(texto)
            return #"{"tipo":"\#(tipo)","antes":\#(antes.map(String.init) ?? "null"),"despues":\#(ahora.map(String.init) ?? "null"),"texto":\#(escrito)}"#
        }
        func archivo(_ ruta: String, _ mas: Int, _ menos: Int, avisos: String = "", _ lineas: [String]) -> String {
            #"{"ruta":"\#(ruta)","antes":null,"tipo":"cambiado","clase":"texto","mas":\#(mas),"menos":\#(menos),"avisos":[\#(avisos)],"huella":"\#(ruta)","recortado":false,"trozos":[{"dentro_de":"","lineas":[\#(lineas.joined(separator: ","))]}]}"#
        }
        let idioma = [
            linea("igual", 12, 12, "export function textos(idioma: Idioma) {"), linea("menos", 13, nil, "  return es;"),
            linea("mas", nil, 13, "  const elegido = catalogo[idioma];"), linea("mas", nil, 14, "  if (!elegido) return catalogo.en;"), linea("mas", nil, 15, "  return elegido;"),
            linea("igual", 14, 16, "}"), linea("igual", 15, 17, ""), linea("igual", 16, 18, "export function precio(valor: number, idioma: Idioma) {"),
            linea("menos", 17, nil, "  return valor.toFixed(2) + \" €\";"), linea("mas", nil, 19, "  return new Intl.NumberFormat(idioma, {"), linea("mas", nil, 20, "    style: \"currency\","),
            linea("mas", nil, 21, "    currency: \"EUR\","), linea("mas", nil, 22, "  }).format(valor);"), linea("igual", 18, 23, "}"),
        ]
        let archivos = [
            archivo("src/textos/idioma.ts", 7, 2, idioma), archivo("src/textos/en.json", 1, 0, [linea("mas", nil, 1, "{ \"pagar\": \"Pay\" }")]),
            archivo("src/carrito.tsx", 1, 1, [linea("menos", 88, nil, "<button>Vaciar</button>"), linea("mas", nil, 88, "<button>Vaciar carrito</button>")]),
            archivo("package.json", 1, 0, avisos: #"{"codigo":"al_instalar","linea":14}"#, [linea("mas", nil, 14, "    \"postinstall\": \"node preparar.js\",")]),
        ]
        return ProgramaDeMuestra.bien(#""con_git":true,"archivos":[\#(archivos.joined(separator: ","))],"mas":10,"menos":3,"sin_mirar":false,"foto":"f0""#)
    }

    /// Un encargo creíble en cada estado. Los títulos los escribe la persona, así que van en el idioma de la muestra.
    private static func muestras() -> [TareaDeMuestra] {
        let ahora = Int(Date.now.timeIntervalSince1970)
        let correo = UUID()
        let carrito = TareaDeMuestra(titulo: di("Arreglar el carrito en el móvil", "Fix the cart on phones", "修复手机上的购物车"), fase: TareaDeMuestra.teEspera("internet"),
                                     desde: ahora - 20, cambios: (2, 84, 12), gasto: (720, 38, 41_200, 0.6), mas: [
                                         "la_esperan": "[\"\(correo.uuidString)\"]",
                                         "pasos": TareaDeMuestra.pasos([("lee", "src/carrito.tsx"), ("cambia", "src/carrito.tsx"), ("ejecuta", "pnpm test"),
                                                                        ("pregunta", di("¿Instalar zod?", "Install zod?", "安装 zod？"))]),
                                     ])
        let traducir = TareaDeMuestra(titulo: di("Traducir la web al inglés", "Translate the site into Spanish", "把网站翻译成英文"), copia: "1a2b3c4d5e6f", fase: TareaDeMuestra.lista,
                                      desde: ahora - 340, cambios: (4, 10, 3), gasto: (1_560, 61, 88_400, 0), mas: [
                                          "pasos": TareaDeMuestra.pasos([("lee", "src/textos/idioma.ts"), ("cambia", "src/textos/idioma.ts"), ("cambia", "src/textos/en.json"),
                                                                        ("cambia", "src/carrito.tsx"), ("ejecuta", "pnpm test")]),
                                          "terminado": #"{"resumen":"\#(di("La web está en inglés y en español, y se cambia arriba a la derecha. Los precios salen con el formato de cada idioma.", "The site is now in English and Spanish, and you switch at the top right. Prices use each language’s format.", "网站现在有英文和西班牙文，可在右上角切换。价格按各语言的格式显示。"))","falta":"\#(di("Las fotos con texto dentro siguen en español.", "Photos with text in them are still in English.", "带文字的图片仍是西班牙文。"))"}"#,
                                          "repaso": TareaDeMuestra.repaso(pegas: [("src/carrito.tsx", 88, di("«Vaciar carrito» sigue en español", "“Empty cart” is still in English", "“清空购物车”仍是西班牙文"), false)]),
                                      ])
        let buscador = TareaDeMuestra(titulo: di("Buscador con filtros", "Search with filters", "带筛选的搜索"), copia: "2a2b3c4d5e6f", desde: ahora - 600, cambios: (3, 126, 3),
                                      gasto: (600, 22, 19_000, 1.4), mas: ["pasos": TareaDeMuestra.pasos([
                                          ("lee", "src/catalogo.ts"), ("cambia", "src/filtros.ts"), ("cambia", "src/paginas/buscar.tsx"), ("ejecuta", "pnpm test")])])
        let pago = TareaDeMuestra(titulo: di("Pruebas del pago", "Payment tests", "支付测试"), modelo: "mistral-5-nano", copia: "3a2b3c4d5e6f", fase: #""fase":"repasando","paso":{"codigo":"probando"}"#,
                                  frase: di("Se están pasando las pruebas.", "The tests are running.", "正在运行测试。"), desde: ahora - 60, cambios: (1, 58, 0), gasto: (900, 30, 24_100, 2.1),
                                  mas: ["pasos": TareaDeMuestra.pasos([("lee", "src/pago.ts"), ("cambia", "src/pago.ts"), ("ejecuta", "pnpm test")])])
        let aviso = TareaDeMuestra(id: correo, titulo: di("Aviso por correo al comprar", "Email when someone buys", "购买时发送邮件"), copia: nil, fase: TareaDeMuestra.enEspera("tras"),
                                   frase: di("Empieza cuando «Arreglar el carrito en el móvil» esté en tu carpeta.", "It starts once “Fix the cart on phones” is in your folder.", "当“修复手机上的购物车”进入你的文件夹后开始。"),
                                   tras: [carrito.id], desde: ahora - 700, mas: ["turno": "0"])
        let portada = TareaDeMuestra(titulo: di("Textos de la portada", "Home page copy", "首页文案"), modelo: "muse-glimmer", copia: nil, fase: TareaDeMuestra.enEspera("otro_modelo"),
                                     frase: di("Hay algo en marcha con Qwen4 35B, y no pueden estar encendidos los dos. Empieza cuando acabe.",
                                               "Something is running with Qwen4 35B, and both models can't be on at once. It starts when that finishes.", "Qwen4 35B 正在工作，两个模型不能同时开启。等它完成后开始。"),
                                     desde: ahora - 710, mas: ["turno": "1"])
        let hecha = TareaDeMuestra(titulo: di("Pie de página nuevo", "New footer", "新的页脚"), copia: "4a2b3c4d5e6f", fase: #""fase":"en_carpeta""#, desde: ahora - 7_200, cambios: (2, 31, 18),
                                     mas: ["pasos": TareaDeMuestra.pasos([("lee", "src/pie.tsx"), ("cambia", "src/pie.tsx"), ("ejecuta", "pnpm test")])])
        return [carrito, traducir, buscador, pago, aviso, portada, hecha]
    }

    static func montar(_ escena: Escena, defaults: UserDefaults) async throws -> SemillaTareas {
        var todas = muestras()
        let (carrito, traducir, buscador, aviso, hecha) = (todas[0], todas[1], todas[2], todas[4], todas[6])
        switch escena {
        case .vacio, .ocupada: todas = []
        case .muchas:
            todas = (0..<30).map { n in
                var otra = todas[n % todas.count]
                otra.id = UUID()
                if n % 3 == 0 { otra.titulo += di(" y además revisar todos los formularios de contacto, reservas y devoluciones de la tienda", " and also check every contact, booking and returns form in the shop", "，并检查商店中所有的联系、预订和退货表单") }
                return otra
            }
        case .pregunta:
            todas[0].fase = TareaDeMuestra.teEspera("pregunta")
            todas[0].mas["preguntas"] = #"[{"id":1,"texto":"\#(di("El envío a Canarias sale con el precio de la península. ¿Qué hago?", "Island shipping uses the mainland price. What should I do?", "岛屿配送使用了大陆的价格。该怎么处理？"))","opciones":["\#(di("Poner el de Canarias", "Use the island price", "使用岛屿价格"))","\#(di("Dejarlo como está", "Leave it as is", "保持不变"))"]}]"#
        case .listaPegas:
            todas[1].mas["repaso"] = TareaDeMuestra.repaso(pruebas: "fallan", bien: 28, total: 31, pegas: [("src/pago.ts", 41, di("Cobra dos veces si se pulsa rápido", "It charges twice on a quick double click", "快速点击时会重复扣款"), true)])
        case .carpeta: todas[1].fase = #""fase":"en_carpeta""#
        case .parada:
            todas[2].fase = TareaDeMuestra.parada("programa")
            todas[2].frase = di("Su programa se ha cerrado solo dos veces.", "Its program has closed by itself twice.", "其程序已两次自行关闭。")
        case .cadena: todas[0].fase = #""fase":"trabajando""#
        case .cuentaPermiso, .cuentaCupo, .cuentaEmpezar:
            let (codigo, programa) = escena == .cuentaPermiso ? ("permiso", "claude") : escena == .cuentaCupo ? ("cupo", "codex") : ("empezar", "claude")
            todas[2].modelo = ""
            todas[2].fase = TareaDeMuestra.teEspera(codigo)
            todas[2].mas = ["programa": "\"\(programa)\"", "mensajes": #"[{"tarea":"\#(carrito.titulo)","suyo":false,"texto":"\#(di("El precio ya viene con el envío sumado.", "The price now includes shipping.", "价格现已包含运费。"))"}]"#]
            todas[2].mas["dice"] = codigo == "permiso" ? "\"curl -sS https://example.invalid/filtros\"" : codigo == "cupo" ? "\"You’ve hit your usage limit. Try again at 6:05 PM.\"" : nil
            todas[2].frase = codigo == "empezar" ? di("Claude Code trabaja con tu cuenta: empieza cuando se lo digas tú.", "Claude Code works with your account: it starts when you say so.", "Claude Code 使用你的账户工作：由你决定何时开始。") : nil
            // Claude Code no dice cuántos lleva.
            if programa == "claude" { todas[2].gasto?.tokens = 0 }
            if codigo == "empezar" { (todas[2].copia, todas[2].cambios, todas[2].gasto) = (nil, nil, nil) }
        case .pasos:
            todas[2].mas["pasos"] = TareaDeMuestra.pasos([
                ("lee", "src/catalogo.ts"), ("lee", "src/paginas/buscar.tsx"), ("cambia", "src/filtros.ts"), ("ejecuta", "pnpm test"),
                ("lee", "src/filtros.ts"), ("cambia", "src/filtros.ts"), ("ejecuta", "pnpm test"), ("pregunta", di("¿Reparto los resultados en páginas?", "Should I split the results into pages?", "要把结果分页显示吗？")),
            ], hayMas: true, mal: 3)
        case .sinPasos: todas[2].mas["pasos"] = #"{"cuenta":false,"lista":[],"hay_mas":false}"#
        case .terminadas, .ningunaQueda:
            todas[1].fase = #""fase":"en_carpeta""#
            todas[2].fase = #""fase":"descartada""#
            if escena == .ningunaQueda { todas = [todas[1], todas[2], todas[6]] }
        default: break
        }
        let con = SemillaTareas(todas, defaults: defaults)
        let fijas = todas, cambiado = cambios(), pedido = di("En el móvil el botón de pagar se sale de la pantalla y a veces suma dos veces el envío. Arréglalo.", "On phones the pay button goes off screen and shipping is sometimes added twice. Fix it.", "在手机上付款按钮会超出屏幕，运费有时会重复计算。请修复。")
        con.programa.contestar { orden in
            switch orden {
            case .internet: ProgramaDeMuestra.bien(#""preguntas":[{"destino":"registry.npmjs.org","estado":"esperando","desde":1,"vence":\#(Int(Date.now.timeIntervalSince1970) + 40)}],"tarea":{"permitidos":["fonts.gstatic.com"],"negados":[]},"proyecto":{"permitidos":[],"negados":[]}"#)
            case .tareas(.verUna(let id)):
                fijas.first { $0.id == id }.map { una in
                    var con = una
                    if una.id == carrito.id { con.mas["encargo"] = "\"" + pedido + "\"" }
                    return ProgramaDeMuestra.bien("\"tarea\":" + con.json)
                }
            case .verCopia(_, _, .conLineas), .verCopia(_, _, .archivos): cambiado
            case .copia(.comprobar):
                ProgramaDeMuestra.bien("\"copias\":[" + fijas.filter { $0.fase == TareaDeMuestra.lista }.compactMap(\.copia).map {
                    #"{"id":"\#($0)","resultado":"\#(escena == .choca ? "choca" : "lista")","como":"confirmado","motivo":null,"archivos":[]}"#
                }.joined(separator: ",") + "]")
            case .probarLlevar where escena == .choca: ProgramaDeMuestra.bien(#""resultado":"choca","como":null,"motivo":null,"archivos":["src/textos/idioma.ts"]"#)
            case .tareas(.llevar) where escena == .choca: ProgramaDeMuestra.bien(#""resultado":"choca","archivos":["src/textos/idioma.ts"]"#)
            default: nil
            }
        }
        if escena.conCuentas {
            con.programa.poner(cuentas: "\"programas\":[" + ProgramaDeMuestra.cuenta("claude", permitido: escena == .cuentaCupo) + "," + ProgramaDeMuestra.cuenta("codex", sesion: escena != .cuentaEnCarpeta, permitido: true) + "]",
                               plan: planDeMuestra())
            await con.tareas.cuentas.mirar()
        }
        await con.tareas.conciliar()
        if escena == .conjunto || escena == .internet {
            // Contestar a otro sitio deja leído lo que pregunta.
            if let tarea = con.tareas.tarea(carrito.id) { await con.tareas.fichas.contestar(tarea, a: "x.org", permitir: false, todoElProyecto: false) }
        }
        func abrir(_ muestra: TareaDeMuestra, cambios: Bool = false) async throws -> TareaBrida {
            guard let tarea = con.tareas.tarea(muestra.id) else { throw NoLlega(que: "la tarea") }
            await con.tareas.fichas.leerCopia(de: tarea)
            await con.tareas.fichas.leerEncargo(de: tarea)
            if cambios { await con.tareas.fichas.revision(de: tarea, en: con.ventana.id)?.cargar() }
            con.ventana.mirar(tarea: tarea.id, cambios: cambios)
            return tarea
        }
        switch escena {
        case .conjunto, .muchas, .vacio, .cadena: con.ventana.mirarTareas()
        case .terminadas, .ningunaQueda:
            _ = try await con.tareas.quitar(escena == .terminadas ? [hecha.id] : todas.map(\.id))
            con.ventana.conjunto.acabadasAbiertas = true
            con.ventana.mirarTareas()
        case .pasos, .sinPasos: _ = try await abrir(todas[2])
        case .internet, .trabajando:
            let muestra = escena == .internet ? carrito : buscador, guion = GuionDeTarea()
            con.motor.lineas = guion.lineas
            if let datos = try await con.tareas.datosDeTarea(muestra.id) { con.trabajar.abrirTarea(datos) }
            try await con.esperar("se abre") { con.trabajar.sesion(muestra.id)?.vida == .abierto }
            con.motor.superficies.last?.contar.yield(.estado(programa: "omp", situacion: .trabajando, frase: di("Escribiendo filtros.ts", "Writing filters.ts", "正在写 filters.ts")))
            try await con.esperar("trabaja") { con.trabajar.frase(deTarea: muestra.id) != nil }
            _ = try await abrir(muestra)
        case .pregunta: _ = try await abrir(carrito)
        case .lista, .listaPegas, .carpeta: _ = try await abrir(traducir)
        case .espera: _ = try await abrir(aviso)
        case .parada: _ = try await abrir(buscador)
        case .cambios: _ = try await abrir(traducir, cambios: true)
        case .choca:
            let tarea = try await abrir(traducir, cambios: true)
            await con.tareas.llevar(tarea, foto: "f0")
        case .nueva:
            con.ventana.nueva()
            con.ventana.borrador.elegir(carpeta: URL(filePath: "/casa/Proyectos/tienda-web", directoryHint: .isDirectory))
            con.ventana.borrador.encargo = di("Cuando alguien compre, mándale un correo con lo que ha pedido.", "When someone buys, email them what they ordered.", "有人购买时，发邮件告诉对方订购的内容。")
            con.ventana.borrador.tarea.tras = [carrito.id]
            con.ventana.borrador.tarea.sigueSola = true
        case .cuentaPermiso, .cuentaCupo, .cuentaEmpezar: _ = try await abrir(todas[2])
        case .cuentaNueva, .cuentaEnCarpeta, .reparto:
            con.ventana.nueva()
            con.ventana.borrador.elegir(carpeta: URL(filePath: "/casa/Proyectos/\(escena == .cuentaEnCarpeta ? "recetas-web" : "tienda-web")", directoryHint: .isDirectory))
            con.ventana.borrador.encargo = di("Haz un buscador con filtros y tradúcelo al inglés.", "Build a search with filters and translate it into Spanish.", "制作一个带筛选的搜索，并翻译成英文。")
            con.ventana.borrador.programa = escena == .reparto ? nil : .claude
        case .ocupada:
            con.motor.lineas = GuionDeTarea().lineas
            con.ventana.borrador.elegir(carpeta: URL(filePath: "/casa/Proyectos/recetas-web", directoryHint: .isDirectory))
            await con.trabajar.empezar(modelo: "qwen4-35b")
            con.motor.superficies.last?.contar.yield(.estado(programa: "omp", situacion: .trabajando, frase: nil))
            try await con.esperar("trabaja") { con.trabajar.sesiones.first?.ocupacion == .trabaja }
            con.ventana.nueva()
            con.ventana.borrador.elegir(carpeta: URL(filePath: "/casa/Proyectos/recetas-web", directoryHint: .isDirectory))
            con.ventana.borrador.encargo = di("Ponle un buscador por ingrediente", "Add a search by ingredient", "添加按食材搜索")
        }
        return con
    }

    /// Lo que propondría un modelo para el encargo de la muestra.
    static func planDeMuestra() -> String {
        func parte(_ titulo: String, _ encargo: String, _ tras: [Int], _ archivos: String) -> String {
            #"{"titulo":\#(TareaDeMuestra.escrito(titulo)),"encargo":\#(TareaDeMuestra.escrito(encargo)),"tras":\#(tras),"archivos":[\#(archivos)]}"#
        }
        return "\"tareas\":[" + [
            parte(di("Filtros en los datos", "Filters in the data", "数据筛选"), di("Añade a src/datos.ts una función que filtre por precio, marca y talla.", "Add a function to src/datos.ts that filters by price, brand and size.", "在 src/datos.ts 中添加按价格、品牌和尺码筛选的函数。"), [], #""src/datos.ts""#),
            parte(di("Pantalla del buscador", "Search screen", "搜索界面"), di("Haz la pantalla con un cuadro y tres filtros, usando la función nueva.", "Build the screen with a box and three filters, using the new function.", "使用新函数制作包含一个输入框和三个筛选项的界面。"), [0], #""src/buscador.tsx","src/textos/es.json""#),
            parte(di("Textos en inglés", "Spanish copy", "英文文案"), di("Traduce los textos del buscador en src/textos.", "Translate the search copy in src/textos.", "翻译 src/textos 中的搜索文案。"), [0], #""src/textos/en.json","src/textos/es.json""#),
        ].joined(separator: ",") + "]"
    }

    struct GuionDeTarea {
        var lineas: [TerminalDeMuestra.Linea] {
            [[("> ", 6), (SemillaTareas.di("En el móvil el botón de pagar se sale de la pantalla. Arréglalo.", "On phones the pay button goes off screen. Fix it.", "在手机上付款按钮会超出屏幕。请修复。"), nil)], [],
             [(SemillaTareas.di("El botón mide 420 px fijos y el envío se suma en dos sitios.", "The button is a fixed 420 px and shipping is added in two places.", "按钮宽度固定为 420 px，运费在两处被累加。"), nil)], [],
             [("✓ ", 2), (SemillaTareas.di("Cambiar ", "Edit    ", "修改    "), 8), ("carrito.tsx", nil), ("  +31", 2), (" −9", 1)], [("✓ ", 2), (SemillaTareas.di("Cambiar ", "Edit    ", "修改    "), 8), ("total.ts", nil), ("  +53", 2), (" −3", 1)], [],
             [("$ ", 3), ("pnpm add zod", nil)]]
        }
    }
}

extension SemillaTareas.Escena {
    /// En esas, la persona tiene los dos programas en su Mac.
    var conCuentas: Bool { [.cuentaNueva, .cuentaEnCarpeta, .cuentaPermiso, .cuentaCupo, .cuentaEmpezar, .reparto].contains(self) }
}

/// Trabajar con una de las escenas, dentro de la app: `--trabajar-captura=<escena>`.
struct VistaCapturaTareas: View {
    let escena: SemillaTareas.Escena
    @State private var semilla: SemillaTareas?

    var body: some View {
        Group {
            if let semilla { semilla.panel() } else { Color.clear }
        }
        .task {
            guard semilla == nil else { return }
            do { semilla = try await SemillaTareas.montar(escena, defaults: DefaultsDePrueba.nuevo()) } catch { assertionFailure("La escena no se ha podido montar: \(error)") }
        }
    }
}
#endif

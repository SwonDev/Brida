#if !BRIDA_SIN_CAPTURAS
//
//  SemillaTrabajar.swift — un terminal de muestra y cada estado de Trabajar, para verlos sin abrir ningún programa
//
//  No ejecuta nada ni sale en la app publicada. Un motor de verdad solo tiene que cumplir los mismos dos protocolos.
//

import AppKit
import GestorModelosCore
import MotorTerminal

/// Un texto fijo con los colores de Brida, que se puede seleccionar y recibe el teclado.
@MainActor
final class TerminalDeMuestra: SuperficieTerminal {
    /// Cada trozo, con su color: 0 a 15, o nil para el del texto.
    typealias Linea = [(texto: String, color: Int?)]

    let vista: NSView
    let eventos: AsyncStream<EventoTerminal>
    let contar: AsyncStream<EventoTerminal>.Continuation
    private(set) var interrupciones = 0
    private(set) var cerrado = false
    private(set) var buscado = ""
    private let texto = TextoDeMuestra()
    private let lineas: [Linea]
    private let muda: () -> Bool

    /// `muda`: si, al cerrarlo, su programa no contesta.
    init(_ lineas: [Linea], muda: @escaping () -> Bool = { false }) {
        self.muda = muda
        (eventos, contar) = AsyncStream.makeStream()
        self.lineas = lineas
        vista = texto
        texto.isEditable = false
        texto.isVerticallyResizable = false
        texto.textContainerInset = NSSize(width: 0, height: 4)
        texto.textContainer?.lineFragmentPadding = 0
        texto.alCambiarAspecto = { [weak self] in self?.vestir() }
        vestir()
    }

    func vestir() {
        let aspecto = AspectoMotor.brida(texto.effectiveAppearance)
        func color(_ tono: AspectoMotor.Tono) -> NSColor { Paleta.nsColor(tono.valor) }
        let letra = Estilo.letras.fuente(Estilo.letraDeCodigo, puntos: 13 * Estilo.escalaLetra)
        let parrafo = NSMutableParagraphStyle()
        parrafo.lineHeightMultiple = 1.15
        let todo = NSMutableAttributedString()
        for linea in lineas {
            for trozo in linea + [("\n", nil)] {
                todo.append(NSAttributedString(string: trozo.texto, attributes: [
                    .font: letra, .paragraphStyle: parrafo,
                    .foregroundColor: color(trozo.color.map { aspecto.ansi[$0] } ?? aspecto.colores.texto)]))
            }
        }
        texto.textStorage?.setAttributedString(todo)
        texto.backgroundColor = color(aspecto.colores.superficie)
        texto.selectedTextAttributes = [.backgroundColor: color(aspecto.colores.seleccion)]
    }

    func enfocar() { texto.window?.makeFirstResponder(texto) }
    func interrumpir() { interrupciones += 1 }
    func buscar(_ texto: String, paso: Int) -> HalladosTerminal {
        buscado = texto
        return .ninguno
    }
    func cerrar() async throws {
        cerrado = true
        contar.finish()
        if muda() { throw ProgramaSigueVivo() }
    }
}

private final class TextoDeMuestra: NSTextView {
    var alCambiarAspecto: () -> Void = {}

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        alCambiarAspecto()
    }
}

@MainActor
final class MotorDeMuestra: MotorTerminal {
    var sobreviveAlSalir = false
    var lineas: [TerminalDeMuestra.Linea] = []
    var fallo: (any Error)?
    /// Sus programas no contestan: no se pueden cerrar.
    var muda = false
    /// Tardan en acabar.
    var lenta = false
    /// Los que siguieron trabajando desde la última vez.
    var siguen: [SesionViva] = []
    private(set) var ordenes: [OrdenTerminal] = []
    private(set) var superficies: [TerminalDeMuestra] = []

    func vivas() async -> [SesionViva] { siguen }

    func enganchar(_ sesion: UUID) async throws -> any SuperficieTerminal {
        if let fallo { throw fallo }
        let superficie = TerminalDeMuestra(lineas) { [weak self] in self?.muda ?? false }
        superficies.append(superficie)
        return superficie
    }

    func terminar(_ sesion: UUID, aLaFuerza: Bool) async throws {
        if lenta { try await Task.sleep(for: .seconds(3600)) }
        if muda, !aLaFuerza { throw ProgramaSigueVivo() }
        siguen.removeAll { $0.id == sesion }
    }

    func abrir(_ orden: OrdenTerminal) async throws -> any SuperficieTerminal {
        ordenes.append(orden)
        if let fallo { throw fallo }
        let superficie = TerminalDeMuestra(lineas) { [weak self] in self?.muda ?? false }
        superficies.append(superficie)
        return superficie
    }
}

/// Cada estado que puede verse, con datos inventados.
@MainActor
struct SemillaTrabajar {
    enum Escenario: String, CaseIterable {
        case vacio, sinPreguntar, seguirCon, sinOmp, instalando, instalarFalla, sinModelo
        case abriendo, cargando, turno, leyendo, pensando, trabajando, permiso, terminado, fallo, noAbre, sinSitio, varias, otraVentana
        case mirando, sinPoderMirar, soloLeer, sinPermiso, llega, iguales, sinPreguntarDentro
        case noContesta, cerrando, permisoDeBrida, permisoDeBridaLargo, permisoSinFirma
        case largasPermiso, largasSinSitio, largasPestanas, largasInicio, largasSeguir
    }

    let almacen: AlmacenTrabajar
    let motor = MotorDeMuestra()
    private(set) var modelos: ModelosTrabajar
    let programa: PasoPrincipal

    private static let carpetaLarga = "Documents/Reforma de la casa de la playa (presupuestos, planos y facturas) versión definitiva 2026"

    static let grande = "qwen4-35b", mediano = "mistral-5-nano"

    init(_ escenario: Escenario, hogar: URL, defaults: UserDefaults) async {
        var grande = ModeloTrabajar(id: Self.grande, nombre: "Qwen4 35B", carga: .cargado)
        var mediano = ModeloTrabajar(id: Self.mediano, nombre: "Mistral 5 Nano")
        if escenario.rawValue.hasPrefix("largas") {
            grande = ModeloTrabajar(id: Self.grande, nombre: "Qwen4 Coder 235B A22B Instruct UD Q4_K_XL MTP", carga: .cargado)
            mediano = ModeloTrabajar(id: Self.mediano, nombre: "Mistral 5 Nano 24B Reasoning GGUF Q6_K_P")
        }
        switch escenario {
        case .cargando:
            grande.carga = .cargando
            grande.paso = PalabrasServicio.texto("comprobando que responde")
            grande.cargaDesde = Date().addingTimeInterval(-9)
            grande.progreso = ProgresoTrabajo(hechos: 2, total: 3, unidad: nil).texto
        case .sinSitio, .largasSinSitio:
            grande.carga = .parado
            grande.encendido = EncendidoModelo(puedeCargar: true, apaga: [mediano.nombre])
        default: break
        }
        modelos = switch escenario {
        case .sinModelo: []
        case .mirando: ModelosTrabajar([], lectura: .mirando)
        case .sinPoderMirar: ModelosTrabajar([], lectura: .fallo("El servicio de Brida no responde."))
        default: [grande, mediano]
        }
        programa = switch escenario {
        case .sinOmp: .falta(362_722_368, conTern: false)
        case .instalando: .instalando(pieza: PiezaBase.omp, bajados: 151_000_000, total: 362_722_368)
        case .instalarFalla: .error("No se pudo descargar OMP. Comprueba la conexión y vuelve a intentarlo.")
        default: .listo(aviso: nil)
        }
        let motor = motor
        almacen = AlmacenTrabajar(
            motor: motor, defaults: defaults, carpetas: CarpetasTrabajar(
                hogar: hogar, existe: { _ in true },
                acceso: { _ in escenario == .soloLeer ? .soloLeer : escenario == .sinPermiso ? .ninguno : .completo }, seAbre: { _ in true }),
            preparar: { datos, encargo in
                if escenario == .abriendo { try await Task.sleep(for: .seconds(3600)) }
                return .omp(datos, encargo: encargo, ejecutable: URL(filePath: "/omp"), ajustes: URL(filePath: "/omp.yml"))
            })
        await montar(escenario)
        let hace7 = Date().addingTimeInterval(-7)
        let avance: AvancePeticion? = switch escenario {
        case .turno: AvancePeticion(punto: .turno, desde: hace7)
        case .leyendo: AvancePeticion(punto: .leyendo, desde: hace7, tokens: 36_800, porcentaje: 31)
        case .pensando: AvancePeticion(punto: .contestando, desde: hace7)
        default: nil
        }
        if let avance, let sesion = almacen.sesiones.last { modelos.avances[sesion.id] = avance }
    }

    private var borrador: BorradorTrabajar { almacen.principal.borrador }

    private func montar(_ escenario: Escenario) async {
        let guion = GuionDeMuestra()
        switch escenario {
        case .vacio, .sinOmp, .instalando, .instalarFalla, .sinModelo, .mirando, .sinPoderMirar: break
        case .soloLeer, .sinPermiso: borrador.elegir(carpeta: carpeta("Documents/recetas-web"))
        case .largasInicio: borrador.elegir(carpeta: carpeta(Self.carpetaLarga))
        case .sinPreguntar: borrador.pregunta = false
        case .seguirCon, .largasSeguir:
            for carpeta in ["Documents/recetas-web", escenario == .seguirCon ? "Documents/facturas" : Self.carpetaLarga] {
                if let sesion = await abrir(carpeta, []) { await almacen.cerrar(sesion.id) }
            }
        case .abriendo:
            borrador.elegir(carpeta: carpeta("Documents/recetas-web"))
            Task { [almacen] in await almacen.empezar(modelo: Self.grande) }
            await hasta { !almacen.sesiones.isEmpty }
        case .cargando, .turno, .leyendo, .pensando: await abrir("Documents/recetas-web", guion.encargo, .trabajando)
        case .trabajando: await abrir("Documents/recetas-web", guion.trabajando, .trabajando, guion.leyendo)
        case .permiso: await abrir("Documents/recetas-web", guion.permiso, .esperaPermiso, "mv *.md recetas/")
        case .terminado: await abrir("Documents/recetas-web", guion.terminado, .terminado)
        case .sinSitio: await abrir("Documents/recetas-web", guion.terminado, .libre)
        case .largasSinSitio: await abrir(Self.carpetaLarga, guion.terminado, .libre)
        case .largasPermiso:
            await abrir(Self.carpetaLarga, guion.permiso, .esperaPermiso,
                        "cd ~/Documents/reforma && find . -name '*.pdf' -newer ultima-copia -exec cp {} ~/Copia/reforma/2026/facturas/ \\; && rm -rf ./temporales ./borradores")
        case .largasPestanas:
            for numero in 1...7 { await abrir(numero % 3 == 0 ? Self.carpetaLarga : "Documents/proyecto-\(numero)", guion.trabajando, .trabajando) }
        case .iguales:
            for _ in 1...3 { await abrir("Brida/Programas", guion.terminado, .terminado) }
            if let sesion = almacen.sesiones.last { almacen.llamar(sesion.id, "Web de recetas") }
        case .sinPreguntarDentro:
            borrador.elegir(carpeta: carpeta("Documents/recetas-web"))
            motor.lineas = guion.trabajando
            borrador.pregunta = false
            await almacen.empezar(modelo: Self.grande)
            await contar(.trabajando, guion.leyendo)
        case .llega:
            await abrir("Documents/recetas-web", guion.trabajando, .trabajando, guion.leyendo)
            almacen.principal.nueva()
            borrador.encargo = guion.escrito
            almacen.recibir(PeticionTrabajar(modelo: Self.mediano, carpeta: carpeta("Documents/facturas"), encargo: guion.pedido), origen: .fuera)
        case .noContesta:
            await abrir("Documents/recetas-web", guion.trabajando, .trabajando, guion.leyendo)
            motor.muda = true
            if let sesion = almacen.sesiones.last { await almacen.cerrar(sesion.id) }
        case .cerrando:
            // Una que siguió viva y a la que no se puede volver: al cerrarla solo queda pedirle que acabe.
            await abrir("Documents/recetas-web", guion.trabajando, .trabajando, guion.leyendo)
            guard let sesion = almacen.sesiones.last else { return }
            motor.superficies.last?.contar.yield(.cortado(""))
            await hasta { sesion.porEnganchar }
            motor.lenta = true
            Task { [almacen] in await almacen.cerrar(sesion.id) }
            await hasta { sesion.vida == .cerrando }
            almacen.principal.mirar(sesion.id)
        case .permisoDeBrida, .permisoDeBridaLargo, .permisoSinFirma:
            await abrir("Documents/recetas-web", guion.trabajando, .trabajando, guion.leyendo)
            guard let sesion = almacen.sesiones.last else { return }
            // Como en una carpeta que trae los suyos: la nota y la tarjeta tienen que caber a la vez.
            sesion.simular(ajustesAparte: true)
            let confirmacion = escenario == .permisoDeBrida ? guion.permisoDeBrida : guion.permisoDeBridaLargo
            Task { [almacen] in
                await almacen.pedirPermiso(a: sesion.id, confirmacion) { _ in
                    throw ErrorDecisionAsistente.firmaNoGenerada(TextosZona02a.t("zona02a.asistenteconfirmadoraccionasiste.005"))
                }
            }
            await hasta { !sesion.permisos.isEmpty }
            if escenario == .permisoSinFirma { await sesion.permisos.first?.decidir(true) }
        case .fallo:
            await abrir("Documents/recetas-web", guion.trabajando)
            motor.superficies.last?.contar.yield(.cerrado(137))
            await hasta { almacen.sesiones[0].vida != .abierto }
        case .noAbre:
            motor.fallo = AperturaPrograma.Fallo.sinPreparar(TextosZona02c.t("trabajar.fallo.sin-arrancar"))
            borrador.elegir(carpeta: carpeta("Documents/recetas-web"))
            borrador.encargo = guion.pedidoLargo
            await almacen.empezar(modelo: Self.grande)
        case .varias:
            await abrir("Documents/facturas", guion.permiso, .esperaPermiso, "mv *.md recetas/")
            await abrir("Documents/fotos-viaje", guion.terminado)
            await abrir("Documents/recetas-web", guion.trabajando, .trabajando, guion.leyendo)
            // La segunda acaba cuando nadie la mira.
            motor.superficies[1].contar.yield(.estado(programa: "omp", situacion: .terminado, frase: nil))
            await hasta { almacen.sesiones[1].sinVer }
        case .otraVentana:
            await abrir("Documents/recetas-web", guion.trabajando, .trabajando, guion.leyendo)
            almacen.sesiones[0].ensenar(en: PantallaTrabajar(vista: UUID(), ventana: UUID(), nombre: "Trabajar 2"))
        }
    }

    /// Con plazo, para no quedarse colgada: si no llega, sigue y lo nota quien compruebe el resultado.
    private func hasta(_ cumple: () -> Bool) async {
        let limite = ContinuousClock.now + .seconds(10)
        while !cumple(), ContinuousClock.now < limite { await Task.yield() }
    }

    private func carpeta(_ relativa: String) -> URL { almacen.carpetas.hogar.appending(path: relativa, directoryHint: .isDirectory) }

    @discardableResult
    private func abrir(_ relativa: String, _ lineas: [TerminalDeMuestra.Linea], _ senal: SenalPrograma? = nil,
                       _ frase: String? = nil) async -> SesionTrabajar? {
        motor.lineas = lineas
        almacen.principal.nueva()
        borrador.elegir(carpeta: carpeta(relativa))
        let sesion = await almacen.empezar(modelo: Self.grande)
        if let senal { await contar(senal, frase) }
        return sesion
    }

    /// El último terminal cuenta algo, y se espera a que su sesión lo sepa.
    private func contar(_ senal: SenalPrograma, _ frase: String?) async {
        guard let sesion = almacen.sesiones.last, let superficie = motor.superficies.last else { return }
        superficie.contar.yield(.estado(programa: "omp", situacion: senal, frase: frase))
        await hasta { sesion.programa == EstadoPrograma(senal, frase: frase) }
    }
}

/// Lo que se lee en el terminal de muestra, en el idioma de Brida.
private struct GuionDeMuestra {
    private let idioma = IdiomaApp.codigoCatalogo(for: IdiomaApp.localeActiva)

    private func di(_ es: String, _ en: String, _ zh: String) -> String { idioma == "en" ? en : idioma == "zh-Hans" ? zh : es }

    var leyendo: String { di("Escribiendo index.html", "Writing index.html", "正在写 index.html") }

    var escrito: String { di("Ordena las fotos del viaje por días", "Sort the trip photos by day", "按日期整理旅行照片") }
    var pedido: String { di("Suma las facturas de este mes", "Add up this month’s invoices", "把这个月的发票加起来") }

    var pedidoLargo: String {
        di("Hazme una página web con las recetas de esta carpeta.\nQue se pueda buscar por ingrediente y que cada una tenga su foto.",
           "Make me a web page with the recipes in this folder.\nI want to search by ingredient, and each one should have its photo.",
           "用这个文件夹里的食谱给我做一个网页。\n要能按食材搜索，每份食谱都要配上照片。")
    }

    var encargo: [TerminalDeMuestra.Linea] {
        [[("> ", 6), (di("Hazme una página web con las recetas de esta carpeta", "Make me a web page with the recipes in this folder",
                         "用这个文件夹里的食谱给我做一个网页"), nil)], []]
    }

    var trabajando: [TerminalDeMuestra.Linea] {
        encargo + [
            [(di("Hay 12 recetas. Hago una portada con todas y una página para cada una.",
                 "There are 12 recipes. I’ll make a home page with all of them and a page for each one.",
                 "共有 12 份食谱。我会做一个包含全部食谱的首页，并为每份食谱做一个页面。"), nil)], [],
            [("✓ ", 2), (di("Leer  ", "Read  ", "读取  "), 8), ("12 × .md", nil)],
            [("✓ ", 2), (di("Crear ", "Create", "创建  "), 8), (" estilo.css", nil), ("  +48", 2)],
            [("· ", 3), (di("Crear ", "Create", "创建  "), 8), (" index.html", nil)],
        ]
    }

    var permiso: [TerminalDeMuestra.Linea] {
        encargo + [
            [(di("Para ordenarlo, paso las recetas a su propia carpeta.", "To keep things tidy, I’ll move the recipes to their own folder.",
                 "为了整洁，我会把食谱移到单独的文件夹。"), nil)], [],
            [("$ ", 3), ("mkdir recetas && mv *.md recetas/", nil)], [],
            [(di("¿Lo ejecuto?", "Run it?", "要运行吗？"), nil)],
            [("› ", 6), (di("Sí, esta vez", "Yes, this once", "是，仅此一次"), 6)],
            [("  " + di("No", "No", "否"), 8)],
        ]
    }

    var permisoDeBrida: ConfirmacionPendienteAsistente {
        confirmacion(ConfirmadorAccionAsistente.detallado(di("Encender un modelo", "Start a model", "启动模型"), argumentos: #"{"modelo":"mistral-5-nano"}"#))
    }

    var permisoDeBridaLargo: ConfirmacionPendienteAsistente {
        let archivos = (1...14).map { "~/Documents/recetas-web/copia/\(di("receta", "recipe", "食谱"))-\($0).md" }.joined(separator: "\n")
        return confirmacion(de: "modelo_borrar", sobre: di("Modelo «recetas-web»", "Model «recetas-web»", "模型«recetas-web»"),
                            di("Esto se borra y no se puede recuperar:", "This will be deleted and can’t be recovered:", "以下内容将被删除且无法恢复：") + "\n" + archivos)
    }

    private func confirmacion(de herramienta: String = "modelo_cargar", sobre objetivo: String? = nil, _ impacto: String) -> ConfirmacionPendienteAsistente {
        ConfirmacionPendienteAsistente(id: "muestra-de-una-peticion", impacto: impacto, nivel: "accion", objetivo: objetivo, herramienta: herramienta,
                                       expiraMs: Int64((Date.now.timeIntervalSince1970 + 3600) * 1000))
    }

    var terminado: [TerminalDeMuestra.Linea] {
        encargo + [
            [("✓ ", 2), ("index.html", nil), ("  +64", 2)], [("✓ ", 2), ("estilo.css", nil), ("  +48", 2)],
            [("✓ ", 2), ("recetas/*.html", nil), ("  +310", 2)], [],
            [(di("Listo: abre index.html para verla. Las recetas originales siguen igual.",
                 "Done: open index.html to see it. The original recipes haven’t changed.",
                 "完成：打开 index.html 即可查看。原来的食谱没有改动。"), nil)], [],
            [("> ", 6)],
        ]
    }
}
#endif

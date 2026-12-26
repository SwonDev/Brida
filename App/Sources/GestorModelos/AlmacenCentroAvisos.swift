//
//  AlmacenCentroAvisos.swift — el centro de avisos de Brida
//
//  Una sola lista con las dos fuentes vivas: los avisos del vigilante (con su
//  severidad y su acción, igual que el panel) y lo que Brida ya publicó como
//  aviso de trabajo. No relee cada almacén ni duplica lógica de backend: el
//  vigilante se lee del fichero permitido y las acciones van por las órdenes
//  tipadas.
//
//  Los avisos recuperables se autorreparan. Cada aviso del vigilante tiene una
//  clase (ReparacionAutomaticaAvisos.swift): el autoreparable se reintenta solo
//  con plazo y deja un aviso informativo «reparado»; el informeReparado (la
//  reversión que ya aplicó el backend) se muestra como resultado; el
//  requiereUsuario conserva su acción y su motivo.
//

import Foundation
import GestorModelosCore
import Observation

enum FaseCentroAvisos: Sendable, Equatable {
    case inicial
    case cargando
    case listo
    case vacio
    case error(String)
}

enum FiltroCentroAvisos: String, CaseIterable, Sendable {
    case todos
    case atencion
    case trabajos
    case descartados

    var titulo: String {
        switch self {
        case .todos: return TextosZona02a.t("zona02a.almacencentroavisosswift.001")
        case .atencion: return TextosZona02a.t("zona02a.almacencentroavisosswift.002")
        case .trabajos: return TextosZona02a.t("zona02a.almacencentroavisosswift.012")
        case .descartados: return TextosZona02a.t("zona02a.almacencentroavisosswift.013")
        }
    }
}

struct FilaCentroAviso: Identifiable, Equatable, Sendable {
    enum Fuente: Equatable, Sendable {
        case vigilante(AvisoVigilante)
        case brida(EntradaCentroAviso)
        /// El resultado de una reparación automática: información, no una
        /// tarea.
        case reparado(AvisoReparadoAutomatico)
    }

    let fuente: Fuente
    /// El aviso autoreparable agotó su ventana de reparación automática: la
    /// tarea vuelve a la persona con su acción y su motivo.
    var reparacionAgotada: Bool = false

    var id: String {
        switch fuente {
        case .vigilante(let aviso): return "vigilante:\(aviso.id)"
        case .brida(let entrada): return entrada.id
        case .reparado(let aviso): return aviso.id
        }
    }

    var severidad: SeveridadEvento {
        switch fuente {
        case .vigilante(let aviso):
            // La reversión que ya aplicó el backend es un resultado, no una
            // tarea: informativo, sin insignia de error ni botones.
            return ClaseAvisoVigilante.clasificar(aviso) == .informeReparado
                ? .info : aviso.severidad
        case .brida(let entrada):
            switch entrada.tipo {
            case .descargaFallida: return .error
            case .avisoVigilante: return .aviso
            default: return .info
            }
        case .reparado: return .info
        }
    }

    var fecha: TimeInterval {
        switch fuente {
        case .vigilante(let aviso): return aviso.desde
        case .brida(let entrada): return entrada.fecha
        case .reparado(let aviso): return aviso.fecha
        }
    }

    var titulo: String {
        switch fuente {
        case .vigilante(let aviso):
            return aviso.severidad == .error ? TextosZona02a.t("zona02a.almacencentroavisosswift.003") : TextosZona02a.t("zona02a.almacencentroavisosswift.011")
        case .brida(let entrada): return entrada.titulo
        case .reparado: return TextosZona02a.t("zona02a.almacencentroavisosswift.004")
        }
    }

    /// El mensaje del aviso, con sus fechas en la hora y el formato de la persona.
    var texto: String { FormatoNumeros.fechasLegibles(en: textoOriginal) }

    private var textoOriginal: String {
        switch fuente {
        case .vigilante(let aviso): return aviso.texto
        case .brida(let entrada): return entrada.cuerpo
        case .reparado(let aviso): return TextosZona02a.t("zona02a.almacencentroavisosswift.005", String(describing: (aviso.texto)))
        }
    }

    var descartada: Bool {
        switch fuente {
        case .vigilante: return false
        case .brida(let entrada): return entrada.descartada
        case .reparado(let aviso): return aviso.descartada
        }
    }

    var esVigilante: Bool {
        if case .vigilante = fuente { return true }
        return false
    }

    var tipoBrida: TipoAvisoBrida? {
        if case .brida(let entrada) = fuente { return entrada.tipo }
        return nil
    }

    /// El id lógico del trabajo, sin el prefijo del hilo: es el que entiende la
    /// cola de descargas y el que viaja en la acción de la notificación.
    var idTrabajo: String {
        guard let tipo = tipoBrida else { return id }
        let prefijo = NotificacionesBridaMapa.hilo(tipo: tipo) + "."
        return id.hasPrefix(prefijo) ? String(id.dropFirst(prefijo.count)) : id
    }

    var avisoVigilante: AvisoVigilante? {
        if case .vigilante(let aviso) = fuente { return aviso }
        return nil
    }

    /// La clase del aviso del vigilante; `nil` para el resto.
    var clase: ClaseAvisoVigilante? {
        if case .vigilante(let aviso) = fuente { return ClaseAvisoVigilante.clasificar(aviso) }
        return nil
    }

    /// El backend ya revirtió o cambió solo: la fila es el resultado.
    var esInformeReparado: Bool { clase == .informeReparado }

    /// Brida lo está reparando solo (dentro del plazo): no es una tarea.
    var reparacionEnCurso: Bool { clase == .autoreparable && !reparacionAgotada }

    var esReparado: Bool {
        if case .reparado = fuente { return true }
        return false
    }

    /// El caso agotado se reintenta; el chat se recarga (vocabulario).
    var reintentable: Bool {
        if case .vigilante(let aviso) = fuente { return aviso.casoReintento != nil }
        return tipoBrida == .descargaFallida
    }

    var recargable: Bool {
        if case .vigilante(let aviso) = fuente { return aviso.chatRecarga != nil }
        return false
    }

    /// El aviso de rutas muertas propone «Reparar».
    var reparable: Bool {
        if case .vigilante(let aviso) = fuente { return aviso.repararRutas }
        return false
    }

    /// Una generación terminada ofrece «Repetir»: carga la receta sin ejecutar.
    var repetible: Bool {
        tipoBrida == .generacionTerminada
    }

    /// Se puede descartar lo publicado por Brida, el resultado de una reparación
    /// y, del vigilante, solo el caso agotado (el mismo botón que el panel); un
    /// aviso vivo no se oculta.
    var descartable: Bool {
        switch fuente {
        case .vigilante(let aviso): return aviso.casoReintento != nil
        case .brida(let entrada): return !entrada.descartada
        case .reparado(let aviso): return !aviso.descartada
        }
    }

    var enlace: String? {
        switch fuente {
        case .vigilante(let aviso):
            let destino = DestinoAviso(clave: aviso.id, accion: aviso.accion)
            // Ya se está en la lista de avisos: volver a abrirla no enseña nada.
            return destino == .avisos ? "brida://seccion/actividad" : destino.enlace?.absoluteString
        case .brida(let entrada): return NotificacionesBridaMapa.enlace(tipo: entrada.tipo, accion: .abrir, id: idTrabajo)
        case .reparado: return nil
        }
    }

    /// El id de instancia que publica el productor (`arreglar:<id>`) o el que
    /// corresponde a una descarga fallida. El backend sigue siendo la autoridad.
    var instanciaReparacion: String? {
        switch fuente {
        case .vigilante(let aviso):
            guard let accion = aviso.accion, accion.hasPrefix("arreglar:") else { return nil }
            return String(accion.dropFirst("arreglar:".count))
        case .brida(let entrada):
            return entrada.tipo == .descargaFallida
                ? IdentificadorInstanciaAsistente.descarga(id: idTrabajo)
                : nil
        case .reparado: return nil
        }
    }

    var codigoReparacion: String? {
        if case .brida(let entrada) = fuente, entrada.tipo == .descargaFallida {
            return "descarga_fallida"
        }
        return nil
    }
}

@Observable
@MainActor
final class AlmacenCentroAvisos {
    private let lector: any LectorArchivosLocales
    private let registro: RegistroCentroAvisos
    private let cliente: BackendCliente
    private let retirarAviso: @MainActor (String) -> Void
    /// La reparación automática y sus dos registros.
    private let intentos: RegistroIntentosReparacion
    private let reparados: RegistroReparadosAvisos
    private let politica: PoliticaReparacionAutomatica
    private let ahora: @Sendable () -> TimeInterval
    /// Hay una acción del centro en vuelo: un segundo clic no lanza otra orden.
    private(set) var accionEnCurso = false

    private(set) var vigilante: DatosVigilante?
    private var entradasCaptura: [EntradaCentroAviso]?
    private var reparadosCaptura: [AvisoReparadoAutomatico]?
    /// Una semilla de captura no se pisa con la recarga real de la hoja: el
    /// escenario vacío debe quedar vacío y el demo, idéntico en cada captura.
    private var enCaptura = false
    private(set) var fase: FaseCentroAvisos = .inicial
    private(set) var errorAccion: String?
    var filtro: FiltroCentroAvisos = .todos

    init(lector: any LectorArchivosLocales = LectorArchivosLocalesSistema(),
         registro: RegistroCentroAvisos = RegistroCentroAvisos(),
         cliente: BackendCliente = BackendCliente(),
         retirarAviso: @escaping @MainActor (String) -> Void = { identificador in
             guard AvisosSistemaBrida.disponible else { return }
             NotificacionesBrida.compartidas.retirar(identificador: identificador)
         },
         intentos: RegistroIntentosReparacion = RegistroIntentosReparacion(),
         reparados: RegistroReparadosAvisos = RegistroReparadosAvisos(),
         politica: PoliticaReparacionAutomatica = PoliticaReparacionAutomatica(),
         ahora: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSince1970 }) {
        self.lector = lector
        self.registro = registro
        self.cliente = cliente
        self.retirarAviso = retirarAviso
        self.intentos = intentos
        self.reparados = reparados
        self.politica = politica
        self.ahora = ahora
    }

    /// Todas las filas, sin filtrar: la vista decide qué bloque muestra.
    var filas: [FilaCentroAviso] {
        var resultado: [FilaCentroAviso] = []
        if let vigilante {
            let ahora = self.ahora()
            resultado += vigilante.avisosDetallados.map { aviso in
                // Sin capturas y sin leer el registro real: el plazo solo se
                // calcula contra el estado vivo.
                let agotada = !enCaptura
                    && ClaseAvisoVigilante.clasificar(aviso) == .autoreparable
                    && !intentos.puedeReintentar(id: aviso.id, ahora: ahora, politica: politica)
                return FilaCentroAviso(fuente: .vigilante(aviso), reparacionAgotada: agotada)
            }
            resultado += vigilante.historialAvisos.prefix(10).map {
                FilaCentroAviso(fuente: .vigilante($0))
            }
        }
        resultado += (entradasCaptura ?? registro.entradas()).map { FilaCentroAviso(fuente: .brida($0)) }
        let reparadosVisibles = enCaptura ? (reparadosCaptura ?? []) : reparados.entradas()
        resultado += reparadosVisibles.map { FilaCentroAviso(fuente: .reparado($0)) }
        return resultado.sorted { izquierda, derecha in
            let rangoIzquierda = Self.rango(izquierda.severidad)
            let rangoDerecha = Self.rango(derecha.severidad)
            if rangoIzquierda != rangoDerecha { return rangoIzquierda < rangoDerecha }
            return izquierda.fecha == derecha.fecha
                ? izquierda.id < derecha.id
                : izquierda.fecha > derecha.fecha
        }
    }

    /// Lo descartado no reaparece en «Todos»: descartar oculta de verdad.
    var visibles: [FilaCentroAviso] {
        filas.filter { !$0.descartada }
    }

    var filasFiltradas: [FilaCentroAviso] {
        switch filtro {
        case .todos: return visibles
        case .atencion: return visibles.filter { $0.severidad != .info && !$0.reparacionEnCurso }
        case .trabajos: return visibles.filter { $0.tipoBrida != nil }
        case .descartados: return filas.filter(\.descartada)
        }
    }

    /// Cuenta del distintivo: avisos vivos que piden atención y trabajos sin
    /// descartar. Lo que Brida ya está reparando solo no es pendiente de nadie.
    var pendientes: Int {
        visibles.filter { $0.severidad != .info && !$0.reparacionEnCurso }.count
    }

    func cargar() async {
        guard !enCaptura else { return }
        if fase == .inicial { fase = .cargando }
        errorAccion = nil
        do {
            vigilante = try lector.vigilante()
            actualizarFase()
        } catch ErrorLocal.ausente {
            vigilante = nil
            actualizarFase()
        } catch {
            vigilante = nil
            fase = .error(TextosZona02a.t("zona02a.almacencentroavisosswift.006"))
        }
    }

    /// Los avisos recuperables se autorreparan. Recorre los avisos
    /// autoreparables que siguen dentro del plazo y ejecuta su acción sin pedir
    /// nada a la persona; al terminar recarga el vigilante y deja el resultado
    /// como aviso informativo «reparado». Lo agotado vuelve a la persona con su
    /// acción y su motivo.
    ///
    /// Un rechazo funcional del backend (`correcto: false` sin error lanzado)
    /// cuenta como fallo: se muestra el mensaje de error previsto y una acción
    /// fallida nunca convierte la desaparición del aviso en «reparado».
    func repararAutomaticamente() async {
        guard !enCaptura, !accionEnCurso, let estado = vigilante else { return }
        accionEnCurso = true
        defer { accionEnCurso = false }
        let ahora = self.ahora()
        var lanzados: [AvisoVigilante] = []
        // Solo los avisos cuya acción se ejecutó correctamente: el «reparado»
        // exige una acción exitosa, no una desaparición ajena al intento.
        var ejecutadosCorrectamente: [AvisoVigilante] = []
        var falloBackend = false
        for aviso in estado.avisosDetallados {
            guard ClaseAvisoVigilante.clasificar(aviso) == .autoreparable,
                  let accion = aviso.accion,
                  intentos.puedeReintentar(id: aviso.id, ahora: ahora, politica: politica) else { continue }
            do {
                let resultado = try await cliente.ejecutarAccionVigilante(accion)
                if resultado?.correcto == true {
                    ejecutadosCorrectamente.append(aviso)
                } else {
                    falloBackend = true
                }
            } catch {
                falloBackend = true
            }
            intentos.registrarIntento(id: aviso.id, ahora: ahora, politica: politica)
            lanzados.append(aviso)
        }
        guard !lanzados.isEmpty else { return }
        // cargar() limpia errorAccion, así que el error se asigna después.
        await cargar()
        if falloBackend {
            errorAccion = TextosZona02a.t("zona02a.almacencentroavisosswift.007")
        }
        let vivos = Set(self.vigilante?.avisosDetallados.map(\.id) ?? [])
        for aviso in ejecutadosCorrectamente where !vivos.contains(aviso.id) {
            reparados.registrar(AvisoReparadoAutomatico(
                id: "reparado:\(aviso.id):\(Int(ahora))", texto: aviso.texto, fecha: ahora))
        }
    }

    func descartar(_ fila: FilaCentroAviso) async {
        guard !accionEnCurso else { return }
        accionEnCurso = true
        defer { accionEnCurso = false }
        errorAccion = nil
        switch fila.fuente {
        case .brida(let entrada):
            registro.descartar(id: entrada.id)
            retirarAviso(entrada.id)
            actualizarFase()
        case .reparado(let aviso):
            if enCaptura {
                marcarReparadoCaptura(id: aviso.id, descartada: true)
            } else {
                reparados.descartar(id: aviso.id)
            }
            actualizarFase()
        case .vigilante(let aviso):
            guard let caso = aviso.casoReintento else { return }
            do {
                let resultado = try await cliente.descartarAviso(caso: caso)
                guard resultado.correcto else {
                    // El aviso pudo resolverse mientras tanto: la lista se pone al día antes de contarlo.
                    await cargar()
                    errorAccion = TextosZona02a.t("zona02a.almacencentroavisosswift.008")
                    return
                }
                // Descartado por la persona: una causa nueva del mismo caso
                // vuelve a tener ventana de reparación automática.
                intentos.olvidar(id: aviso.id)
                await cargar()
            } catch {
                errorAccion = TextosZona02a.t("zona02a.almacencentroavisosswift.008")
            }
        }
    }

    /// Descarta todo lo descartable, también los casos agotados del vigilante
    /// (con su orden de backend). Antes solo ocultaba trabajos y el botón podía
    /// no hacer nada con un único caso del vigilante.
    func descartarTodas() async {
        guard !accionEnCurso else { return }
        accionEnCurso = true
        defer { accionEnCurso = false }
        errorAccion = nil
        var huboFallo = false
        for fila in filas where fila.descartable {
            switch fila.fuente {
            case .brida(let entrada):
                registro.descartar(id: entrada.id)
                retirarAviso(entrada.id)
            case .reparado(let aviso):
                if !enCaptura { reparados.descartar(id: aviso.id) }
            case .vigilante(let aviso):
                guard let caso = aviso.casoReintento else { continue }
                do {
                    let resultado = try await cliente.descartarAviso(caso: caso)
                    if resultado.correcto {
                        intentos.olvidar(id: aviso.id)
                    } else {
                        huboFallo = true
                    }
                } catch {
                    huboFallo = true
                }
            }
        }
        if entradasCaptura != nil {
            for indice in entradasCaptura!.indices {
                entradasCaptura![indice].descartada = true
            }
        }
        if reparadosCaptura != nil {
            for indice in reparadosCaptura!.indices {
                reparadosCaptura![indice].descartada = true
            }
        }
        if enCaptura {
            actualizarFase()
        } else {
            await cargar()
        }
        if huboFallo {
            errorAccion = TextosZona02a.t("zona02a.almacencentroavisosswift.009")
        }
    }

    /// Ejecuta la orden tipada de un aviso del vigilante («Reparar»,
    /// «Reintentar» o «Recargar», según la acción del aviso). El reintento de
    /// una descarga lo completa la escena, que conoce la cola.
    func reintentar(_ fila: FilaCentroAviso) async {
        guard !accionEnCurso else { return }
        accionEnCurso = true
        defer { accionEnCurso = false }
        errorAccion = nil
        guard let aviso = fila.avisoVigilante, let accion = aviso.accion else { return }
        do {
            let resultado = try await cliente.ejecutarAccionVigilante(accion)
            guard resultado?.correcto == true else {
                await cargar()
                errorAccion = TextosZona02a.t("zona02a.almacencentroavisosswift.010")
                return
            }
            await cargar()
            // Si el reintento manual resolvió el aviso, se reinicia la ventana
            // automática: una causa nueva del mismo caso vuelve a tener plazo.
            if let vigilante,
               !vigilante.avisosDetallados.contains(where: { $0.id == aviso.id }) {
                intentos.olvidar(id: aviso.id)
            } else if accion.hasPrefix("recargar:") {
                // La orden termina bien aunque el chat siga sin responder: el aviso que queda lo dice.
                errorAccion = TextosZona02a.t("zona02a.almacencentroavisosswift.010")
            }
        } catch {
            errorAccion = TextosZona02a.t("zona02a.almacencentroavisosswift.010")
        }
    }

    /// Despacha una acción de una fila a la escena (Abrir, Repetir y reintentos
    /// de trabajos). El origen permite no activar la app cuando ya está abierta.
    func solicitar(_ accion: AccionAvisoBrida, en fila: FilaCentroAviso) {
        let pendiente = AccionAvisoPendiente(
            tipo: fila.tipoBrida ?? .avisoVigilante,
            id: fila.idTrabajo,
            accion: accion,
            accionVigilante: fila.avisoVigilante?.accion,
            enlace: fila.enlace,
            origen: .centro
        )
        BuzonAccionesAvisos.compartido.encolar(pendiente)
        NotificationCenter.default.post(name: .bridaAccionAviso, object: pendiente)
    }

    /// Solo capturas: sustituye las filas por un escenario fijo, sin escribir
    /// en las preferencias reales del usuario. La recarga de la hoja no lo pisa.
    func aplicarCaptura(vigilante: DatosVigilante?, entradas: [EntradaCentroAviso],
                        reparados: [AvisoReparadoAutomatico]? = nil) {
        enCaptura = true
        self.vigilante = vigilante
        entradasCaptura = entradas
        reparadosCaptura = reparados ?? []
        actualizarFase()
    }

    private func marcarReparadoCaptura(id: String, descartada: Bool) {
        guard reparadosCaptura != nil,
              let indice = reparadosCaptura?.firstIndex(where: { $0.id == id }) else { return }
        reparadosCaptura?[indice].descartada = descartada
    }

    private func actualizarFase() {
        // Con una fila descartada el centro tiene datos, aunque «Todos» no la
        // muestre; el estado vacío es solo para una lista sin ninguna fila.
        fase = filas.isEmpty ? .vacio : .listo
    }

    private static func rango(_ severidad: SeveridadEvento) -> Int {
        switch severidad {
        case .error: return 0
        case .aviso: return 1
        case .info: return 2
        }
    }
}

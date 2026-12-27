//
//  NotificacionesBridaCentro.swift — avisos locales accionables
//
//  El permiso se pide SOLO desde el interruptor de Ajustes: crear el centro y
//  registrar categorías no muestra ningún diálogo. Los avisos son locales, se
//  agrupan por tipo y sustituyen al anterior del mismo trabajo (sin duplicados
//  por transición). Cada publicación queda también en el centro de la app; el
//  sistema respeta el interruptor general y los de cada tipo.
//
//  Las acciones nunca improvisan: «Abrir» navega por el enrutador de siempre,
//  «Reintentar», «Recargar», «Repetir», «Pausar», «Reanudar» y «Descartar» usan
//  las órdenes tipadas que ya existen. Si la app se abre desde una notificación,
//  la acción espera en el buzón hasta que la escena está lista y se consume una
//  sola vez.
//

import Foundation
import GestorModelosCore
import UserNotifications

/// El centro de notificaciones solo existe en la app real y en sus bundles de
/// captura; un proceso de pruebas no lo crea ni toca el permiso del sistema.
enum AvisosSistemaBrida {
    static var disponible: Bool { !AlmacenBrida.esProcesoDePruebas() }
}

extension Notification.Name {
    /// `object` es una `AccionAvisoPendiente` ya validada por el contrato.
    static let bridaAccionAviso = Notification.Name("brida.notificacion.accion")
}

enum EstadoPermisoAvisos: Equatable {
    case comprobando
    case permitido
    case sinDecidir
    case denegado
    case desconocido

    static func desde(_ estado: UNAuthorizationStatus) -> Self {
        switch estado {
        case .authorized, .provisional, .ephemeral: .permitido
        case .notDetermined: .sinDecidir
        case .denied: .denegado
        @unknown default: .desconocido
        }
    }
}

/// De dónde llegó la acción. El centro ya tiene la app abierta; una notificación
/// puede llegar con la ventana cerrada y no debe activarla para trabajar.
enum OrigenAccionAviso: Sendable, Equatable {
    case notificacion
    case centro
}

/// Acción elegida en una notificación o en el centro, ya validada.
struct AccionAvisoPendiente: Sendable, Equatable {
    let tipo: TipoAvisoBrida
    let id: String
    let accion: AccionAvisoBrida
    /// Acción del productor (`reintentar:<caso>` o `recargar:<chat>`).
    let accionVigilante: String?
    let enlace: String?
    let origen: OrigenAccionAviso

    nonisolated init(tipo: TipoAvisoBrida, id: String, accion: AccionAvisoBrida,
                     accionVigilante: String? = nil, enlace: String? = nil,
                     origen: OrigenAccionAviso = .notificacion) {
        self.tipo = tipo
        self.id = id
        self.accion = accion
        self.accionVigilante = accionVigilante
        self.enlace = enlace
        self.origen = origen
    }
}

/// Buzón de acciones para el arranque en frío: el delegate puede llegar antes
/// de que exista la escena, así que la acción espera aquí hasta que la app la
/// recoja. Vive solo en memoria y se vacía al consumirla. Una misma acción no
/// se encola dos veces; el consumidor la retira antes de ejecutarla.
@MainActor
final class BuzonAccionesAvisos {
    static let compartido = BuzonAccionesAvisos()
    private var pendientes: [AccionAvisoPendiente] = []

    func encolar(_ accion: AccionAvisoPendiente) {
        guard !pendientes.contains(accion) else { return }
        pendientes.append(accion)
        if pendientes.count > 32 { pendientes.removeFirst(pendientes.count - 32) }
    }

    /// Retira la acción si sigue pendiente. Devuelve `true` solo la primera vez:
    /// así la escena y el arranque no ejecutan dos veces la misma orden.
    func consumir(_ accion: AccionAvisoPendiente) -> Bool {
        guard let indice = pendientes.firstIndex(of: accion) else { return false }
        pendientes.remove(at: indice)
        return true
    }

    var cantidad: Int { pendientes.count }

    func vaciar() -> [AccionAvisoPendiente] {
        defer { pendientes.removeAll() }
        return pendientes
    }
}

/// Convierte la respuesta del delegate en una acción validada y la encola. Se
/// puede probar sin construir un `UNNotificationResponse`.
enum ReceptorAccionesAvisos {
    nonisolated static func accion(identificador: String,
                                   userInfo: [AnyHashable: Any]) -> AccionAvisoPendiente? {
        guard let tipoTexto = userInfo[NotificacionesBridaMapa.claveTipo] as? String,
              let tipo = TipoAvisoBrida(rawValue: tipoTexto),
              let id = userInfo[NotificacionesBridaMapa.claveId] as? String else { return nil }

        let accion: AccionAvisoBrida
        if identificador == UNNotificationDefaultActionIdentifier {
            accion = .abrir
        } else if let elegida = AccionAvisoBrida(rawValue: identificador) {
            accion = elegida
        } else {
            return nil
        }

        return AccionAvisoPendiente(
            tipo: tipo, id: id, accion: accion,
            accionVigilante: userInfo[NotificacionesBridaMapa.claveAccionVigilante] as? String,
            enlace: NotificacionesBridaMapa.enlace(tipo: tipo, accion: accion, id: id),
            origen: .notificacion)
    }

    @MainActor
    static func recibir(_ pendiente: AccionAvisoPendiente,
                        buzon: BuzonAccionesAvisos = .compartido) {
        buzon.encolar(pendiente)
        NotificationCenter.default.post(name: .bridaAccionAviso, object: pendiente)
    }
}

@MainActor
final class NotificacionesBrida: NSObject, UNUserNotificationCenterDelegate {
    static let compartidas = NotificacionesBrida()

    private let centro: UNUserNotificationCenter
    private let registro: RegistroAvisosBrida
    private let registroCentro: RegistroCentroAvisos
    private var autorizada = false
    /// Último estado publicado por descarga y descargas con aviso vivo. Evita
    /// republicar el mismo aviso en cada relectura de la cola.
    private var ultimoEstadoDescarga: [String: String] = [:]
    private var descargasEnCurso: Set<String> = []
    /// La tarea de la que habla el último aviso de tareas, si es de una sola.
    private var avisada: String?

    init(centro: UNUserNotificationCenter = .current(),
         registro: RegistroAvisosBrida = RegistroAvisosBrida(),
         registroCentro: RegistroCentroAvisos = RegistroCentroAvisos()) {
        self.centro = centro
        self.registro = registro
        self.registroCentro = registroCentro
        super.init()
        centro.delegate = self
        registrarCategorias()
    }

    /// Se llama únicamente cuando la persona activa los avisos en Ajustes.
    func pedirPermiso() async -> Bool {
        do {
            autorizada = try await centro.requestAuthorization(options: [.alert, .sound])
        } catch {
            autorizada = false
        }
        UserDefaults.standard.set(autorizada, forKey: Self.clavePermiso)
        return autorizada
    }

    /// Consulta el estado de macOS sin presentar el diálogo de autorización.
    func leerEstadoPermiso() async -> EstadoPermisoAvisos {
        let ajustes = await centro.notificationSettings()
        return EstadoPermisoAvisos.desde(ajustes.authorizationStatus)
    }

    /// El permiso concedido se recuerda en nuestra propia preferencia, para no
    /// volver a preguntar al sistema al relanzar.
    private static let clavePermiso = "avisos.permisoConcedido"

    private func autorizacionConcedida() -> Bool {
        UserDefaults.standard.bool(forKey: Self.clavePermiso)
    }

    func desactivar() {
        autorizada = false
        ultimoEstadoDescarga.removeAll()
        descargasEnCurso.removeAll()
        centro.removeAllPendingNotificationRequests()
        centro.removeAllDeliveredNotifications()
    }

    // MARK: Publicación

    /// Publica un aviso de trabajo solo la primera vez que llega a ese estado.
    /// La entrada del centro se guarda siempre; el sistema respeta preferencias.
    func avisar(tipo: TipoAvisoBrida, id: String) async {
        let texto = NotificacionesBridaMapa.texto(tipo: tipo)
        let identificador = NotificacionesBridaMapa.identificador(tipo: tipo, id: id)
        // La descarga que termina sustituye a su fallo anterior: una sola
        // entrada por trabajo y el estado más reciente.
        if tipo == .descargaTerminada {
            let fallo = NotificacionesBridaMapa.identificador(tipo: .descargaFallida, id: id)
            registroCentro.olvidar(tipo: .descargaFallida, id: id)
            retirar(identificador: fallo)
            retirarDescargaEnCurso(id: id)
        }
        await publicar(tipo: tipo, id: id, titulo: texto.titulo, cuerpo: texto.cuerpo,
                       identificador: identificador, idCentro: id,
                       accionVigilante: nil, variante: .normal, registrarCentro: true)
    }

    /// Lo de una sesión de Trabajar. Puede volver a pasar en la misma, así que cada vez empieza de cero, y se retira cuando ya no vale.
    func avisar(_ aviso: AvisoDeTrabajo) async {
        switch aviso {
        case let .espera(id): await avisar(.trabajoEspera, deSesion: id)
        case let .termina(id): await avisar(.trabajoTerminado, deSesion: id)
        case let .yaNo(id): await avisar(nil, deSesion: id)
        case let .tareas(cuales): await avisar(cuales)
        }
    }

    private func avisar(_ tipo: TipoAvisoBrida?, deSesion sesion: UUID) async {
        let id = sesion.uuidString.lowercased()
        olvidarTrabajo(id)
        if let tipo { await avisar(tipo: tipo, id: id) }
    }

    private func olvidarTrabajo(_ id: String) {
        for anterior in [TipoAvisoBrida.trabajoEspera, .trabajoTerminado] {
            registro.olvidar(tipo: anterior, id: id)
            registroCentro.olvidar(tipo: anterior, id: id)
            retirar(tipo: anterior, id: id)
        }
    }

    /// El de las tareas es uno para todas: el nuevo sustituye al de antes.
    private func avisar(_ tareas: AvisoTareas?) async {
        olvidarTrabajo(EnlaceTrabajar.tareas)
        if let avisada { olvidarTrabajo(avisada) }
        avisada = tareas?.una?.uuidString.lowercased()
        guard let tareas else { return }
        let id = avisada ?? EnlaceTrabajar.tareas, tipo = tareas.clase == .lista ? TipoAvisoBrida.trabajoTerminado : .trabajoEspera
        let texto = PresentacionTareas.aviso(tareas)
        await publicar(tipo: tipo, id: id, titulo: texto.titulo, cuerpo: texto.cuerpo,
                       identificador: NotificacionesBridaMapa.identificador(tipo: tipo, id: id), idCentro: id,
                       accionVigilante: nil, variante: .normal, registrarCentro: true)
    }

    /// Un solo aviso agrupado para las actualizaciones disponibles; se retira
    /// y se olvida cuando deja de haber ninguna, para avisar de nuevo más tarde.
    func actualizacionesDisponibles(_ ids: [String]) async {
        let unicos = Array(Set(ids)).sorted()
        let identificador = NotificacionesBridaMapa.identificadorResumen(tipo: .actualizacionDisponible)
        guard !unicos.isEmpty else {
            registro.olvidarTodos(tipo: .actualizacionDisponible)
            registroCentro.olvidar(tipo: .actualizacionDisponible, id: "resumen")
            centro.removeDeliveredNotifications(withIdentifiers: [identificador])
            return
        }
        let texto = NotificacionesBridaMapa.texto(tipo: .actualizacionDisponible, cantidad: unicos.count)
        await publicar(tipo: .actualizacionDisponible, id: "resumen-\(NotificacionesBridaMapa.huella(unicos))",
                       titulo: texto.titulo, cuerpo: texto.cuerpo, identificador: identificador,
                       idCentro: "resumen", accionVigilante: nil, variante: .normal,
                       registrarCentro: true)
    }

    /// Lo encontrado para la persona en X → Descubrir, en un solo aviso: el nuevo sustituye al de antes.
    func novedadesX(_ ids: [String]) async {
        let texto = NotificacionesBridaMapa.texto(tipo: .novedadesX, cantidad: ids.count)
        await publicar(tipo: .novedadesX, id: "resumen-\(NotificacionesBridaMapa.huella(ids))", titulo: texto.titulo, cuerpo: texto.cuerpo,
                       identificador: NotificacionesBridaMapa.identificadorResumen(tipo: .novedadesX), idCentro: "resumen",
                       accionVigilante: nil, variante: .normal, registrarCentro: true)
    }

    /// Los marcadores de X esperan a la persona, o ya no: entonces se retira para poder avisar otra vez.
    func atencionX(_ hace: Bool) async {
        if hace { return await avisar(tipo: .atencionX, id: "marcadores") }
        registro.olvidar(tipo: .atencionX, id: "marcadores")
        registroCentro.olvidar(tipo: .atencionX, id: "marcadores")
        retirar(tipo: .atencionX, id: "marcadores")
    }

    /// Avisos activos del vigilante: un resumen por conjunto, con la misma
    /// severidad y la misma acción que el panel. Un solo caso agotado ofrece
    /// Reintentar/Descartar; un solo chat ofrece Recargar (sin Descartar); un
    /// resumen con varios avisos solo abre Actividad. Sin avisos, se olvida
    /// para que una causa nueva vuelva a avisar.
    func sincronizarVigilante(_ datos: DatosVigilante?) async {
        guard let datos else { return }
        let activos = datos.avisosDetallados.filter { $0.severidad != .info }
        let identificador = NotificacionesBridaMapa.identificadorResumen(tipo: .avisoVigilante)
        guard !activos.isEmpty else {
            registro.olvidarTodos(tipo: .avisoVigilante)
            centro.removeDeliveredNotifications(withIdentifiers: [identificador])
            return
        }
        let texto = NotificacionesBridaMapa.texto(tipo: .avisoVigilante, cantidad: activos.count)
        let unico = activos.count == 1 ? activos[0] : nil
        let variante: VarianteAvisoBrida
        if unico?.casoReintento != nil {
            variante = .vigilanteCaso
        } else if unico?.chatRecarga != nil {
            variante = .vigilanteChat
        } else if unico?.repararRutas == true {
            variante = .vigilanteRutas
        } else {
            variante = .normal
        }
        let accionVigilante = (variante == .vigilanteCaso || variante == .vigilanteChat
                               || variante == .vigilanteRutas)
            ? unico?.accion : nil
        await publicar(tipo: .avisoVigilante,
                       id: "resumen-\(NotificacionesBridaMapa.huella(activos.map(\.id)))",
                       titulo: texto.titulo, cuerpo: texto.cuerpo, identificador: identificador,
                       idCentro: nil, accionVigilante: accionVigilante,
                       variante: variante, registrarCentro: false)
    }

    /// Mantiene un único aviso vivo por descarga: Pausar mientras avanza y
    /// Reanudar cuando queda en pausa. Los estados terminales lo retiran.
    func sincronizarDescargasEnCurso(_ estados: [String: String]) async {
        guard AvisosSistemaBrida.disponible else { return }
        let vigentes = Set(estados.keys)
        for id in descargasEnCurso.subtracting(vigentes) {
            retirarDescargaEnCurso(id: id)
        }
        for (id, estado) in estados.sorted(by: { $0.key < $1.key }) {
            await actualizarDescargaEnCurso(id: id, estado: estado)
        }
    }

    func retirarDescargaEnCurso(id: String) {
        ultimoEstadoDescarga[id] = nil
        descargasEnCurso.remove(id)
        centro.removeDeliveredNotifications(
            withIdentifiers: [NotificacionesBridaMapa.identificador(tipo: .descargaEnCurso, id: id)])
    }

    private func actualizarDescargaEnCurso(id: String, estado: String) async {
        let pausada = estado == "pausada"
        guard estado == "descargando" || pausada else { return }
        guard ultimoEstadoDescarga[id] != estado else { return }
        guard PreferenciasAvisosBrida.activo(.descargaEnCurso) else {
            retirarDescargaEnCurso(id: id)
            return
        }
        if !autorizada { autorizada = autorizacionConcedida() }
        guard autorizada else { return }

        let texto = NotificacionesBridaMapa.textoDescargaEnCurso(pausada: pausada)
        let variante: VarianteAvisoBrida = pausada ? .descargaPausada : .descargaActiva
        let identificador = NotificacionesBridaMapa.identificador(tipo: .descargaEnCurso, id: id)
        let contenido = UNMutableNotificationContent()
        contenido.title = texto.titulo
        contenido.body = texto.cuerpo
        contenido.categoryIdentifier = NotificacionesBridaMapa.categoria(
            para: .descargaEnCurso, variante: variante)
        contenido.threadIdentifier = NotificacionesBridaMapa.hilo(tipo: .descargaEnCurso)
        contenido.userInfo = [
            NotificacionesBridaMapa.claveTipo: TipoAvisoBrida.descargaEnCurso.rawValue,
            NotificacionesBridaMapa.claveId: id,
        ]
        centro.removeDeliveredNotifications(withIdentifiers: [identificador])
        let peticion = UNNotificationRequest(identifier: identificador, content: contenido, trigger: nil)
        do {
            try await centro.add(peticion)
            ultimoEstadoDescarga[id] = estado
            descargasEnCurso.insert(id)
        } catch {
            ultimoEstadoDescarga[id] = nil
        }
    }

    /// Publica un aviso de trabajo y deja su entrada en el centro. El centro se
    /// escribe aunque el sistema esté apagado: es la lista de la app.
    private func publicar(tipo: TipoAvisoBrida, id: String, titulo: String, cuerpo: String,
                          identificador: String, idCentro: String?, accionVigilante: String?,
                          variante: VarianteAvisoBrida, registrarCentro: Bool) async {
        guard AvisosSistemaBrida.disponible else { return }
        if registrarCentro {
            registroCentro.registrar(tipo: tipo, id: idCentro ?? id, titulo: titulo,
                                     cuerpo: cuerpo, fecha: Date().timeIntervalSince1970)
        }
        guard PreferenciasAvisosBrida.activo(tipo) else { return }
        if !autorizada { autorizada = autorizacionConcedida() }
        guard autorizada else { return }
        guard registro.registrar(tipo: tipo, id: id) else { return }

        let contenido = UNMutableNotificationContent()
        contenido.title = titulo
        contenido.body = cuerpo
        contenido.categoryIdentifier = NotificacionesBridaMapa.categoria(
            para: tipo, variante: variante)
        contenido.threadIdentifier = NotificacionesBridaMapa.hilo(tipo: tipo)
        var userInfo: [String: Any] = [
            NotificacionesBridaMapa.claveTipo: tipo.rawValue,
            NotificacionesBridaMapa.claveId: id,
        ]
        if let accionVigilante, !accionVigilante.isEmpty {
            userInfo[NotificacionesBridaMapa.claveAccionVigilante] = accionVigilante
        }
        contenido.userInfo = userInfo

        // El mismo asunto sustituye al anterior: nunca dos avisos del mismo trabajo.
        centro.removeDeliveredNotifications(withIdentifiers: [identificador])
        let peticion = UNNotificationRequest(identifier: identificador, content: contenido, trigger: nil)
        do {
            try await centro.add(peticion)
        } catch {
            registro.olvidar(tipo: tipo, id: id)
        }
    }

    /// Retira del sistema el aviso de un trabajo (al descartarlo en el centro).
    func retirar(tipo: TipoAvisoBrida, id: String) {
        retirar(identificador: NotificacionesBridaMapa.identificador(tipo: tipo, id: id))
    }

    func retirar(identificador: String) {
        centro.removeDeliveredNotifications(withIdentifiers: [identificador])
    }

    private func registrarCategorias() {
        var categorias: Set<UNNotificationCategory> = []
        for combinacion in NotificacionesBridaMapa.combinaciones {
            let acciones = NotificacionesBridaMapa.acciones(
                para: combinacion.tipo, variante: combinacion.variante)
                .map { UNNotificationAction(identifier: $0.rawValue, title: $0.titulo, options: []) }
            categorias.insert(UNNotificationCategory(
                identifier: NotificacionesBridaMapa.categoria(
                    para: combinacion.tipo, variante: combinacion.variante),
                actions: acciones, intentIdentifiers: [], options: []))
        }
        centro.setNotificationCategories(categorias)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    /// Cuerpo del delegado, separado para poder probarlo sin un
    /// `UNNotificationResponse` real. Es el mismo camino que usa macOS.
    @MainActor
    static func recibirAccion(identificador: String, userInfo: [AnyHashable: Any],
                              buzon: BuzonAccionesAvisos = .compartido) {
        guard let pendiente = ReceptorAccionesAvisos.accion(
            identificador: identificador, userInfo: userInfo) else { return }
        registrar(pendiente, buzon: buzon)
    }

    @MainActor
    private static func registrar(_ pendiente: AccionAvisoPendiente,
                                  buzon: BuzonAccionesAvisos = .compartido) {
        ReceptorAccionesAvisos.recibir(pendiente, buzon: buzon)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        // `userInfo` no cruza el aislamiento: solo el pendiente ya validado y Sendable.
        guard let pendiente = ReceptorAccionesAvisos.accion(
            identificador: response.actionIdentifier, userInfo: userInfo) else { return }
        await Self.registrar(pendiente)
    }
}

//
//  BarraVM.swift — estado observable del panel y refresco por eventos
//
//  Una pasada cada 15 s y otra al cambiar un archivo del gestor. La pasada es
//  local (sin procesos): puertos, libproc y JSON. Las acciones puntuales sí
//  lanzan `modelos-control`, solo cuando la persona pulsa.
//

import Foundation
import GestorModelosCore
import Observation

public enum SubpanelBarra: String, Sendable, Equatable, CaseIterable {
    case principal
    case anadir
    case mantenimiento
    case utilidades
}

public struct ConfirmacionBarra: Identifiable, Sendable {
    public let id = UUID()
    public let accion: AccionBarra
    public let titulo: String
    public let texto: String
    public let boton: String
}

/// La confirmación de reiniciar un servidor cuando cortaría peticiones en vuelo.
public struct ConfirmacionReinicioBarra: Identifiable, Sendable {
    public let id = UUID()
    public let instancia: String
    public let nombre: String
    public let peticiones: Int
    public let huella: String
}

@MainActor
@Observable
public final class BarraVM {
    public private(set) var estado: EstadoBarra = .cargando
    public private(set) var cargando = false
    // El panel mide lo que su contenido: lo que lo cambia entero avisa, sin depender de quién lo cambie.
    public var mensaje: MensajeBarra? { didSet { alCambiarPanel?() } }
    public private(set) var accionEnCurso: String?
    /// Motivo visible cuando otra acción está en marcha y el resto de botones quedan apagados.
    public var motivoAccionEnCurso: String? {
        accionEnCurso.map { TextosZona02e.t("barra.accion.ya-en-curso", $0) }
    }

    /// Por qué el modelo de un servidor no se puede cargar ni descargar ahora; `nil` si se puede.
    public func motivoParaNoTocarModelo(de servidor: ServidorBarra) -> String? {
        motivoAccionEnCurso ?? (servidor.modelo == nil ? TextosZona02e.t("barra.motores.sin-modelo", servidor.nombre) : nil)
    }

    public var subpanel: SubpanelBarra = .principal { didSet { alCambiarPanel?() } }
    public var confirmacion: ConfirmacionBarra? { didSet { alCambiarPanel?() } }
    public var confirmacionReinicio: ConfirmacionReinicioBarra? { didSet { alCambiarPanel?() } }
    public private(set) var nombreAlmacenamiento: NombreAlmacenamiento = NombreAlmacenamiento.actual
    /// Indicador de memoria resuelto una vez por pasada: el icono, la franja y la
    /// sección leen este valor, así que nunca se contradicen entre sí.
    public private(set) var indicador: IndicadorMemoriaBarra = IndicadorMemoriaBarra.resolver(instantanea: nil)
    /// Estado global en una frase y su color, compartido por el icono y la cabecera.
    public private(set) var estadoGlobal: EstadoGlobalBarra = EstadoGlobalBarra.resolver(
        estado: .cargando, instantanea: nil, obsoleta: false, indicador: nil)
    /// La memoria de los modelos durante la última hora.
    public private(set) var historialMemoria = HistorialMemoriaBarra()
    /// Los programas que más memoria gastan aparte de los modelos; `nil` hasta que se abre el panel.
    public private(set) var programas: [ProgramaMemoriaBarra]?
    /// Lo que se ofrece en «Añadir modelos»; se lee al entrar.
    public private(set) var recomendaciones: LecturaRecomendacionesBarra = .leyendo
    private var motores: LecturaMotoresBarra = .leyendo
    /// Lo que contestó el servicio y de cuándo es, para no volver a preguntar lo mismo.
    private var catalogoMotores: (motores: [MotorCatalogo], medidas: RespuestaMedidas?, para: PreguntaMotores)?
    private var preguntandoMotores = false
    private struct PreguntaMotores: Equatable { let tocados: Date?, idioma: String }
    private let copiar: @MainActor (String) -> Bool
    private var panelAbierto = false
    private let leerProgramas: @Sendable (Set<Int32>) -> [ProgramaMemoriaBarra]
    private let almacenHistorial: (any AlmacenHistorialMemoria)?
    private var observadorS120 = ObservadorNovedades()
    /// Secciones que la persona abrió; las demás están plegadas.
    private var seccionesExplicitas: [String: Bool] = [:]
    private let preferencias: any AlmacenPreferenciasBarra
    private let wiredDirecto: @Sendable () -> Double?

    public var alCambiarEstado: (() -> Void)?
    public var alCambiarPanel: (() -> Void)?

    private let lector: any LectorBarraProtocolo
    private let ejecutor: any EjecutorBarraProtocolo
    private let sistema: any SistemaBarra
    /// Conecta los harnesses recién instalados. Solo lo lleva la barra instalada: una copia de pruebas no
    /// escribe en la configuración de nadie.
    private let conector: ConectorHarnesses?
    private var tareaRefresco: Task<Void, Never>?
    private var tareaMensaje: Task<Void, Never>?
    private var vigilante: VigilanteArchivos?
    private var otraPasada = false
    private var ultimaDepuracion: Date?
    /// Margen entre depuraciones: un aviso con causa viva no debe lanzar una orden en cada pasada.
    private static let intervaloDepuracion: TimeInterval = 300

    public init(lector: any LectorBarraProtocolo = LectorBarra(),
                ejecutor: any EjecutorBarraProtocolo = EjecutorBarra(),
                sistema: any SistemaBarra,
                preferencias: any AlmacenPreferenciasBarra = PreferenciasArchivoBarra(url: RutasBarra().preferencias),
                conector: ConectorHarnesses? = nil,
                historial: (any AlmacenHistorialMemoria)? = nil,
                wiredDirecto: @escaping @Sendable () -> Double? = { ProcesosSistemaBarra().wiredGib },
                leerProgramas: @escaping @Sendable (Set<Int32>) -> [ProgramaMemoriaBarra] = { ProcesosSistemaBarra().programas(sin: $0) },
                copiar: (@MainActor (String) -> Bool)? = nil) {
        self.copiar = copiar ?? { SalidaPortapapelesSistema().copiar($0) }
        self.leerProgramas = leerProgramas
        self.conector = conector
        self.lector = lector
        self.ejecutor = ejecutor
        self.sistema = sistema
        self.preferencias = preferencias
        self.wiredDirecto = wiredDirecto
        almacenHistorial = historial
        historialMemoria = historial?.leer() ?? HistorialMemoriaBarra()
        seccionesExplicitas = preferencias.leerSecciones()
        resolverIndicadores()
    }

    public var instantanea: InstantaneaBarra? {
        switch estado {
        case let .viva(i): return i
        case let .obsoleta(i, _): return i
        case .cargando, .error: return nil
        }
    }

    public var estaObsoleta: Bool {
        if case .obsoleta = estado { return true }
        return false
    }

    public var motivoError: String? {
        switch estado {
        case let .error(motivo): return motivo
        case let .obsoleta(_, motivo): return motivo
        default: return nil
        }
    }

    public func arrancar() {
        guard tareaRefresco == nil else { return }
        tareaRefresco = Task { [weak self] in
            await self?.refrescar()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { break }
                await self?.refrescar()
            }
        }
        vigilante = VigilanteArchivos(RutasBarra().queVigilar) { [weak self] in
            Task { @MainActor in await self?.refrescar() }
        }
        vigilante?.arrancar()
    }

    public func apagar() {
        tareaRefresco?.cancel()
        tareaRefresco = nil
        tareaMensaje?.cancel()
        vigilante?.apagar()
        vigilante = nil
    }

    public func refrescar() async {
        // Un cambio que llega a mitad de una pasada quizá no lo vio: se da otra al acabar.
        if cargando { return otraPasada = true }
        repeat {
            otraPasada = false
            await darPasada()
        } while otraPasada
    }

    private func darPasada() async {
        cargando = true
        // La notificación de cambio de la app no cruza procesos: solo se relee si el archivo cambió.
        let nombreActual = NombreAlmacenamiento.revalidar()
        if nombreActual != nombreAlmacenamiento {
            nombreAlmacenamiento = nombreActual
        }
        let resultado = await lector.leer()
        let harnesses = await revisarHarnesses()
        cargando = false
        switch resultado {
        case let .viva(instantanea):
            estado = .viva(instantanea.con {
                $0.avisos += harnesses.avisos.map(AvisoBarra.init)
                $0.motores = motores
            })
            // Solo los motores de `motores-descubrir` anuncian; los avisos del vigilante no
            // entran aquí.
            if let candidatos = instantanea.candidatosS120 {
                let nuevos = observadorS120.observar(candidatos)
                if !nuevos.isEmpty {
                    mostrar(nuevos.count == 1
                            ? TextosZona02e.t("barra.aviso.motores-nuevos.uno")
                            : TextosZona02e.t("barra.aviso.motores-nuevos.varios", nuevos.count),
                            tono: .informacion)
                }
            }
        case let .obsoleta(instantanea, motivo):
            estado = .obsoleta(instantanea, motivo: motivo)
        case let .error(motivo):
            if let anterior = instantanea {
                estado = .obsoleta(anterior, motivo: motivo)
            } else {
                estado = .error(motivo)
            }
        case .cargando:
            break
        }
        if let primero = harnesses.conectados.first {
            let nombres = harnesses.conectados.map(\.harness)
                .formatted(.list(type: .and).locale(IdiomaApp.localeActiva))
            mostrar(TextosBrida.texto("harness.barra.conectado",
                                      respaldo: "Listo para usar con %@: %@. Se deshace en Programas.",
                                      argumentos: [primero.modelo, nombres]), tono: .informacion)
        }
        resolverIndicadores()
        anotarMemoria()
        alCambiarEstado?()
        await actualizarProgramas()
        await actualizarMotores()
        await depurarAvisos()
    }

    /// Los motores y lo que han dado aquí, como los cuenta el servicio. Con el panel cerrado no se pregunta nada.
    private func actualizarMotores() async {
        guard panelAbierto, !preguntandoMotores, let instantanea else { return }
        let pregunta = PreguntaMotores(tocados: instantanea.motoresTocados, idioma: IdiomaApp.codigoActivoEnProceso)
        if catalogoMotores?.para != pregunta {
            preguntandoMotores = true
            async let medidas = try? ejecutor.medidas()
            let leidos = try? await ejecutor.motores()
            catalogoMotores = leidos.map { ($0, nil, pregunta) }
            // Sin respuesta no se enseña lo de antes: podría ser de otra versión o estar en otro idioma.
            motores = leidos.map { .lista(ResumenMotor.ordenados($0.map(ResumenMotor.init))) } ?? .fallo
            sustituir { $0.motores = motores }
            alCambiarPanel?()
            catalogoMotores?.medidas = await medidas
            preguntandoMotores = false
        }
        await actualizarRecomendaciones()
    }

    private func actualizarRecomendaciones() async {
        guard subpanel == .anadir else { return }
        let memoria = (instantanea?.modelosCargados ?? []).reduce(into: [String: Double]()) { $0[$1.id] = $1.ramGib }
        let leidas = await lector.recomendaciones(medidas: catalogoMotores?.medidas, memoria: memoria)
        guard leidas != recomendaciones else { return }
        recomendaciones = leidas
        alCambiarPanel?()
    }

    private func sustituir(_ cambio: (inout InstantaneaBarra) -> Void) {
        switch estado {
        case let .viva(instantanea): estado = .viva(instantanea.con(cambio))
        case let .obsoleta(instantanea, motivo): estado = .obsoleta(instantanea.con(cambio), motivo: motivo)
        case .cargando, .error: break
        }
    }

    public var puedeCopiarDiagnostico: Bool { catalogoMotores != nil }

    /// Lo técnico de los motores, para quien tenga que pedir ayuda.
    public func copiarDiagnostico() {
        guard let catalogoMotores else { return }
        let hecho = copiar(DiagnosticoMotoresBarra.texto(catalogoMotores.motores))
        mostrar(TextosZona02e.t(hecho ? "barra.diagnostico.copiado" : "barra.diagnostico.sin-copiar"), tono: hecho ? .informacion : .error)
    }

    /// Con el panel cerrado no se lee nada: es la única lectura que recorre todos los procesos y solo sirve si alguien mira.
    private func actualizarProgramas() async {
        guard panelAbierto, let contados = instantanea?.pidsDeModelos else { return }
        let leidos = await Task.detached(priority: .userInitiated) { [leerProgramas] in leerProgramas(contados) }.value
        guard panelAbierto, leidos != programas else { return }
        programas = leidos
        alCambiarPanel?()
    }

    /// Sin modelos cargados la memoria es cero, que también es un dato; sin lectura no se anota nada.
    private func anotarMemoria() {
        guard case .viva = estado, let gib = indicador.origen == .sinModelos ? 0 : indicador.lecturaGib else { return }
        if historialMemoria.anotar(gib, ahora: Date()) { almacenHistorial?.guardar(historialMemoria) }
    }

    /// Lo que se lee al abrir el panel; `nil` sin ninguna lectura.
    public var vistazo: VistazoBarra? {
        instantanea.map { VistazoBarra(instantanea: $0, indicador: indicador, global: estadoGlobal) }
    }

    private func revisarHarnesses() async -> RevisionHarnesses {
        guard let conector else { return RevisionHarnesses() }
        return await Task.detached(priority: .utility) { conector.revisar() }.value
    }

    public func abrirHarnesses() {
        guard let url = EnlaceGeneracionBrida.enlaceConectarHarnesses else { return }
        abrirEnlace(url)
    }

    public func descartarAvisoHarness(_ clave: String) async {
        guard let conector else { return }
        do {
            try await Task.detached(priority: .userInitiated) { try conector.descartar(clave) }.value
        } catch {
            mostrar(Self.texto(error), tono: .error)
        }
        await refrescar()
    }

    /// Brida retira sola los avisos cuya causa ya no existe: nadie tiene que descartarlos. Va en silencio;
    /// si falla, los avisos siguen a la vista y se reintenta en otra pasada.
    private func depurarAvisos() async {
        guard case let .viva(instantanea) = estado, instantanea.avisos.contains(where: { $0.claveHarness == nil }) else { return }
        let ahora = Date()
        if let ultimaDepuracion, ahora.timeIntervalSince(ultimaDepuracion) < Self.intervaloDepuracion { return }
        ultimaDepuracion = ahora
        guard let resultado = try? await ejecutor.ejecutar(.avisosDepurar), resultado.correcto,
              let raiz = try? JSONSerialization.jsonObject(with: Data(resultado.salida.utf8)) as? [String: Any],
              let retirados = raiz["retirados"] as? [Any], !retirados.isEmpty else { return }
        await refrescar()
    }

    public func refrescarAhora() {
        if !preguntandoMotores { catalogoMotores = nil }
        Task { await refrescar() }
    }

    public func alAbrirPanel() {
        panelAbierto = true
        if instantanea == nil || estaObsoleta {
            refrescarAhora()
        } else {
            Task {
                await actualizarProgramas()
                await actualizarMotores()
            }
        }
    }

    public func alCerrarPanel() { panelAbierto = false }

    // MARK: Secciones plegables

    /// «memoria» se abre desde la línea del Mac; las demás, dentro de «Más».
    public nonisolated static let secciones: [String] = ["memoria", "mas", "motores", "almacenamiento", "novedades", "actividadReciente"]

    /// Al abrir se lee la memoria y lo que hay que resolver; el resto espera plegado hasta que se pulsa.
    public func estaAbierta(_ clave: String) -> Bool { seccionesExplicitas[clave] == true }

    /// Con la tecla Opción, como en las listas del Finder, abre o cierra todas.
    public func alternarSeccion(_ clave: String, todas: Bool = false) {
        let abrir = !estaAbierta(clave)
        for seccion in todas ? Self.secciones : [clave] { seccionesExplicitas[seccion] = abrir }
        preferencias.guardarSecciones(seccionesExplicitas)
        alCambiarPanel?()
    }

    /// Fija el estado de una sección sin alternar; lo usan las capturas y las
    /// pruebas para dejar un panel determinista (`--desplegar=`/`--plegar=`).
    public func establecerSeccion(_ clave: String, abierta: Bool) {
        seccionesExplicitas[clave] = abierta
        preferencias.guardarSecciones(seccionesExplicitas)
        alCambiarPanel?()
    }

    /// Resuelve el indicador de memoria y el estado global una vez por pasada. El
    /// icono, la franja y las secciones leen estos dos valores, así que nunca se
    /// contradicen entre sí ni con la instantánea.
    private func resolverIndicadores() {
        let obsoleta = estaObsoleta
        let directa = instantanea == nil || obsoleta ? wiredDirecto() : nil
        indicador = IndicadorMemoriaBarra.resolver(instantanea: instantanea, estadoObsoleto: obsoleta,
                                                   lecturaDirectaGib: directa)
        estadoGlobal = EstadoGlobalBarra.resolver(estado: estado, instantanea: instantanea,
                                                  obsoleta: obsoleta, indicador: indicador)
    }

    public func irA(_ destino: SubpanelBarra) {
        subpanel = destino
        if destino == .anadir { Task { await actualizarRecomendaciones() } }
    }

    public func volverAlPrincipal() {
        subpanel = .principal
    }

    // MARK: Acciones

    public func abrirBrida() {
        ejecutarSistema { try sistema.abrirBrida() }
    }

    /// Abre el Asistente de Brida en su sección, con el mismo enlace que la lista
    /// blanca permite desde la barra.
    public func abrirAsistente() {
        guard let url = EnlaceGeneracionBrida.enlaceAsistente else { return }
        abrirEnlace(url)
    }

    /// Los arreglos del Autopiloto se ven y se aplican en el diagnóstico del Asistente.
    public func abrirDiagnostico() {
        guard let url = EnlaceGeneracionBrida.enlaceDiagnostico else { return }
        abrirEnlace(url)
    }

    /// Lleva a lo que resuelve el aviso o, si se puede arreglar en el sitio, lo arregla.
    public func resolver(_ aviso: AvisoBarra) {
        guard let enlace = aviso.destino.enlace else { return solicitar(.repararRutas) }
        abrirEnlace(enlace)
    }

    /// Lo que ofrece el menú de un modelo para trabajar con él: hacerlo en Brida, abrirlo en OMP o, si falta, ir a Programas a
    /// instalarlo.
    func opcionOMP(_ modelo: ModeloBarra) -> (titulo: String, pulsar: () -> Void) {
        if sistema.trabajaEnBrida {
            return (TextosZona02e.t("barra.modelo.trabajar", modelo.nombre), { self.trabajarEnBrida(modelo) })
        }
        return sistema.ompInstalado
            ? (TextosZona02e.t("barra.modelo.omp", modelo.nombre), { self.trabajarEnOMP(modelo) })
            : (TextosZona02e.t("barra.modelo.omp-instalar", modelo.nombre), { self.abrirHarnesses() })
    }

    private func trabajarEnBrida(_ modelo: ModeloBarra) {
        Task { [weak self] in
            guard let self else { return }
            do { try await sistema.trabajarEnBrida(modelo: modelo.id) } catch { mostrar(Self.texto(error), tono: .error) }
        }
    }

    /// Lo mismo que «Abrir» en Programas: Brida pone en marcha lo que OMP necesita y lo abre con ese modelo.
    private func trabajarEnOMP(_ modelo: ModeloBarra) {
        guard !avisarSiHayAccionEnCurso() else { return }
        let preparar = AccionBarra.prepararOMP(nombre: modelo.nombre)
        accionEnCurso = preparar.titulo
        alCambiarPanel?()
        Task { [weak self] in
            guard let self else { return }
            do {
                let respuesta = try await ejecutor.ejecutar(preparar)
                // Si no se ha podido preparar, el motivo llega dentro de la respuesta.
                let preparado = try JSONDecoder().decode(RespuestaInstalarPieza.self, from: Data(respuesta.salida.utf8))
                mostrar(try await sistema.abrirOMP(modelo: modelo.id, preparado: preparado).texto("OMP"), tono: .informacion)
            } catch {
                mostrar(Self.texto(error), tono: .error)
            }
            accionEnCurso = nil
            alCambiarPanel?()
        }
    }

    public func abrirFichaMotor(_ motor: String) {
        guard let url = EnlaceGeneracionBrida.url(motor: motor) else { return }
        abrirEnlace(url)
    }

    public func abrirEnlace(_ url: URL) {
        ejecutarSistema { try sistema.abrirURL(url) }
    }

    public func abrirEnHuggingFace(repo: String) {
        guard let url = URL(string: "https://huggingface.co/\(repo)") else { return }
        abrirEnlace(url)
    }

    /// Acción con confirmación previa si el efecto es destructivo. Con otra en marcha no se pregunta
    /// nada: la respuesta no serviría.
    public func solicitar(_ accion: AccionBarra) {
        guard !avisarSiHayAccionEnCurso() else { return }
        if let texto = accion.confirmacion {
            confirmacion = ConfirmacionBarra(
                accion: accion, titulo: accion.titulo,
                texto: texto, boton: confirmarBoton(accion)
            )
            return
        }
        switch accion {
        case let .cargarModelo(id): cargar(id, accion)
        case let .descargarModelo(id): quitar(id, accion)
        default: lanzar(accion)
        }
    }

    /// Quitar de la memoria un modelo que alguien usa le corta la respuesta o se lo cierra: antes se pregunta. Lo dice el
    /// servicio al pulsar, porque lo que enseña el panel puede tener ya unos segundos.
    /// `negado`: lo que ya se aceptó y el servicio no quiso hacer, con su motivo.
    private func quitar(_ id: String, _ accion: AccionBarra, negado: (aceptado: [CorteModelo], motivo: String)? = nil) {
        // Ocupada desde el primer clic: un segundo clic mientras se mira lo quitaría dos veces.
        accionEnCurso = accion.titulo
        Task { [weak self] in
            guard let self else { return }
            do {
                let preparada = try await self.ejecutor.prepararQuitar(id)
                self.accionEnCurso = nil
                // Nada nuevo que preguntar: volver a intentarlo sería insistir sin fin.
                if let negado, negado.aceptado == preparada.permiso.interrumpir {
                    self.mostrar(negado.motivo, tono: .error)
                    self.alCambiarPanel?()
                    return
                }
                let quitar = AccionBarra.quitarModelo(id, preparada.permiso)
                guard !preparada.permiso.interrumpir.isEmpty else { return self.lanzar(quitar) }
                let nombre = self.instantanea?.modelos.first { $0.id == id }?.nombre ?? NombreModelo.presentable(id)
                self.confirmacion = ConfirmacionBarra(
                    accion: quitar, titulo: TextosZona02e.t("barra.accion.descargar", nombre), texto: preparada.pregunta,
                    boton: TextosZona02e.t("barra.accion.boton-quitar-contestando"))
            } catch {
                self.accionEnCurso = nil
                self.mostrar(Self.texto(error), tono: .error)
                self.alCambiarPanel?()
            }
        }
    }

    /// Cargar un modelo puede apagar otro: antes de hacerlo se dice cuál y qué se pierde.
    private func cargar(_ id: String, _ accion: AccionBarra) {
        guard accionEnCurso == nil else { return lanzar(accion) }
        Task { [weak self] in
            guard let self else { return }
            let apaga = await self.ejecutor.loQueSeApaga(alCargar: id)
            guard !apaga.isEmpty else { return self.lanzar(accion) }
            let nombres = apaga.map(\.nombre)
            self.confirmacion = ConfirmacionBarra(
                accion: .cargarApagando(id, apaga), titulo: accion.titulo, texto: HacerSitio.queSePierde(nombres),
                boton: HacerSitio.cargar(apagando: nombres))
        }
    }

    public func confirmar(_ confirmacion: ConfirmacionBarra) {
        self.confirmacion = nil
        lanzar(confirmacion.accion)
    }

    public func cancelarConfirmacion() {
        confirmacion = nil
    }

    // MARK: Reinicio de servidores (reinicio seguro)

    /// Reinicia un servidor de harness en un clic. Si hay peticiones en vuelo, pide
    /// confirmación antes y muestra cuántas se cortarían.
    public func solicitarReinicio(_ servidor: ServidorBarra) {
        guard !servidor.propio else { return }
        guard accionEnCurso == nil, confirmacionReinicio == nil else {
            mostrar(TextosZona02e.t("barra.accion.ya-hay-en-curso"), tono: .informacion)
            return
        }
        // Ocupada desde el primer clic: un segundo clic mientras se prepara reiniciaría dos veces.
        ocupar(conReinicioDe: servidor.nombre)
        Task { [weak self] in
            guard let self else { return }
            do {
                let preparacion = try await self.ejecutor.prepararReinicioServidor(instancia: servidor.clave)
                if preparacion.peticionesEnVuelo > 0 {
                    self.accionEnCurso = nil
                    self.confirmacionReinicio = ConfirmacionReinicioBarra(
                        instancia: servidor.clave, nombre: preparacion.nombre,
                        peticiones: preparacion.peticionesEnVuelo, huella: preparacion.huella)
                } else {
                    await self.ejecutarReinicio(instancia: servidor.clave, nombre: preparacion.nombre,
                                                huella: preparacion.huella, forzar: false)
                }
            } catch {
                self.accionEnCurso = nil
                self.mostrar(BarraVM.texto(error), tono: .error)
                self.alCambiarPanel?()
            }
        }
    }

    public func confirmarReinicio() {
        guard let confirmacion = confirmacionReinicio else { return }
        confirmacionReinicio = nil
        ocupar(conReinicioDe: confirmacion.nombre)
        Task { [weak self] in
            guard let self else { return }
            await self.ejecutarReinicio(instancia: confirmacion.instancia, nombre: confirmacion.nombre,
                                        huella: confirmacion.huella, forzar: true)
        }
    }

    public func cancelarConfirmacionReinicio() {
        confirmacionReinicio = nil
    }

    private func ocupar(conReinicioDe nombre: String) {
        accionEnCurso = TextosZona02e.t("barra.accion.reiniciar", nombre)
        alCambiarPanel?()
    }

    private func ejecutarReinicio(instancia: String, nombre: String, huella: String, forzar: Bool) async {
        do {
            let resultado = try await ejecutor.confirmarReinicioServidor(instancia: instancia, huella: huella,
                                                                        forzar: forzar)
            let mensaje = Self.mensajeDeReinicio(resultado, nombre: nombre)
            mostrar(mensaje.texto, tono: mensaje.correcto ? .informacion : .error)
        } catch {
            mostrar(Self.texto(error), tono: .error)
        }
        accionEnCurso = nil
        alCambiarPanel?()
        await refrescar()
    }

    /// El contrato de confirmación responde JSON: `estado` ok, o error con su motivo.
    private static func mensajeDeReinicio(_ resultado: ResultadoBarra,
                                          nombre: String) -> (texto: String, correcto: Bool) {
        if let datos = resultado.salida.data(using: .utf8),
           let raiz = (try? JSONSerialization.jsonObject(with: datos)) as? [String: Any],
           let estado = raiz["estado"] as? String {
            if estado == "ok" { return (TextosZona02e.t("barra.accion.reinicio-ok", nombre), true) }
            if let fallo = raiz["error"] as? [String: Any], let motivo = fallo["mensaje"] as? String {
                return (motivo, false)
            }
        }
        return (resultado.mensaje, resultado.correcto)
    }

    private func confirmarBoton(_ accion: AccionBarra) -> String {
        switch accion {
        case .liberarTodo: return TextosZona02e.t("barra.accion.boton-liberar")
        case .cancelarDescarga: return TextosZona02e.t("barra.accion.boton-cancelar-descarga")
        case .desvincularCuenta: return TextosZona02e.t("barra.cuenta.desvincular")
        default: return TextosZona02e.t("barra.accion.boton-continuar")
        }
    }

    private func avisarSiHayAccionEnCurso() -> Bool {
        guard let motivo = motivoAccionEnCurso else { return false }
        mostrar(motivo, tono: .informacion)
        return true
    }

    private func lanzar(_ accion: AccionBarra) {
        guard !avisarSiHayAccionEnCurso() else { return }
        guard accion.argumentos != nil else {
            mostrar(TextosZona02e.t("barra.accion.forma-invalida"), tono: .error)
            return
        }
        accionEnCurso = accion.titulo
        alCambiarPanel?()
        Task { [weak self] in
            guard let self else { return }
            do {
                let resultado = try await ejecutor.ejecutar(accion)
                let (texto, correcto) = accion.mensaje(de: resultado) ?? (resultado.mensaje, resultado.correcto)
                if case let .quitarModelo(id, permiso) = accion, accion.empezoAUsarse(resultado) {
                    return quitar(id, .descargarModelo(id), negado: (permiso.interrumpir, texto))
                }
                mostrar(texto, tono: correcto ? .informacion : .error)
            } catch {
                mostrar(Self.texto(error), tono: .error)
            }
            accionEnCurso = nil
            alCambiarPanel?()
            await refrescar()
        }
    }

    private func ejecutarSistema(_ bloque: () throws -> Void) {
        do {
            try bloque()
        } catch {
            mostrar(Self.texto(error), tono: .error)
        }
    }

    public func mostrar(_ texto: String, tono: MensajeBarra.Tono) {
        tareaMensaje?.cancel()
        let mensaje = MensajeBarra(texto: texto, tono: tono)
        self.mensaje = mensaje
        tareaMensaje = Task { [weak self] in
            try? await Task.sleep(for: .seconds(9))
            guard !Task.isCancelled, self?.mensaje?.id == mensaje.id else { return }
            self?.mensaje = nil
        }
    }

    public func cerrarMensaje() {
        tareaMensaje?.cancel()
        mensaje = nil
    }

    public func cerrarPanel() {
        sistema.cerrarPanel()
    }

    public static func texto(_ error: Error) -> String {
        if let error = error as? LocalizedError, let descripcion = error.errorDescription {
            return descripcion
        }
        if let error = error as? ErrorEjecutorBarra {
            switch error {
            case .binarioNoDisponible: return TextosZona02e.t("barra.accion.binario-no-disponible")
            case .accionInvalida: return TextosZona02e.t("barra.accion.forma-invalida")
            case .tiempoAgotado: return TextosZona02e.t("barra.accion.tiempo-agotado")
            case .salidaExcesiva: return TextosZona02e.t("barra.accion.salida-excesiva")
            case .noArranco: return TextosZona02e.t("barra.accion.no-arranco")
            }
        }
        return TextosZona02e.t("barra.accion.no-completada")
    }
}

/// Las vistas se prueban con dobles: no necesitan el actor real.
public protocol LectorBarraProtocolo: Sendable {
    func leer() async -> EstadoBarra
    func recomendaciones(medidas: RespuestaMedidas?, memoria: [String: Double]) async -> LecturaRecomendacionesBarra
}

public extension LectorBarraProtocolo {
    func recomendaciones(medidas: RespuestaMedidas?, memoria: [String: Double]) async -> LecturaRecomendacionesBarra { .sinCalcular }
}

extension LectorBarra: LectorBarraProtocolo {}

public protocol EjecutorBarraProtocolo: Sendable {
    func ejecutar(_ accion: AccionBarra) async throws -> ResultadoBarra
    func prepararReinicioServidor(instancia: String) async throws -> ResultadoPreparacionReinicioBarra
    func confirmarReinicioServidor(instancia: String, huella: String, forzar: Bool) async throws -> ResultadoBarra
    func loQueSeApaga(alCargar id: String) async -> [LoQueSeApagaBarra]
    func prepararQuitar(_ id: String) async throws -> PreparacionQuitarBarra
    func motores() async throws -> [MotorCatalogo]
    func medidas() async throws -> RespuestaMedidas
}

public extension EjecutorBarraProtocolo {
    func motores() async throws -> [MotorCatalogo] { throw ErrorEjecutorBarra.binarioNoDisponible }
    func medidas() async throws -> RespuestaMedidas { throw ErrorEjecutorBarra.binarioNoDisponible }
}

/// Un modelo que se apaga para hacer sitio a otro.
public struct LoQueSeApagaBarra: Sendable, Equatable, Hashable {
    public let id: String
    public var nombre: String { NombreModelo.presentable(id) }

    public init(id: String) { self.id = id }
}

extension EjecutorBarra: EjecutorBarraProtocolo {}

public extension BarraVM {
    /// Solo para las capturas del modo de evidencia: fija un estado sin tocar
    /// el backend. La app normal nunca llama a este método.
    func inyectarEstadoParaCaptura(_ nuevo: EstadoBarra) {
        estado = nuevo
        resolverIndicadores()
        alCambiarEstado?()
    }
}

//
//  AlmacenRecomendados.swift — caché y trabajo del refresco
//
//  Estado propio de la pantalla Recomendados. No toca `AlmacenApp`: la lectura
//  de caché es acotada a `recomendaciones.json` y el refresco lanza la orden
//  `trabajo` existente (`trabajo iniciar` / `trabajo estado` / `trabajo
//  cancelar`) sin abrir otra app ni tocar red directa. Sin sondeo: el trabajo
//  solo se observa mientras está activo y acotado; al volver a la ventana nada
//  cambia.
//

import Foundation
import GestorModelosCore
import Observation

/// Lector aislado de capturas: la ruta la valida el contenedor de la ranura y
/// solo se admite el fichero fijo `recomendaciones.json` dentro de ese árbol.
struct LectorRecomendacionesEnAlmacen: LectorRecomendaciones {
    let directorio: URL

    func caché() throws -> CacheRecomendaciones {
        let raiz = directorio.resolvingSymlinksInPath().standardizedFileURL
        let destino = raiz.appendingPathComponent("recomendaciones.json")
            .resolvingSymlinksInPath().standardizedFileURL
        guard destino.path.hasPrefix(raiz.path + "/") else {
            throw ErrorLocal.rutaDenegada("recomendaciones.json")
        }
        guard FileManager.default.fileExists(atPath: destino.path) else {
            throw ErrorLocal.ausente("recomendaciones.json")
        }
        let datos: Data
        do { datos = try Data(contentsOf: destino) } catch {
            throw ErrorLocal.archivoNoLegible("recomendaciones.json")
        }
        do { return try JSONDecoder().decode(CacheRecomendaciones.self, from: datos) } catch {
            throw ErrorLocal.formatoInvalido("recomendaciones.json")
        }
    }
}

/// Lectura de las señales que el backend compone desde cachés locales. Nunca
/// usa `--refrescar`: el runner deniega esa forma.
public protocol LectorSenalesRecomendaciones: Sendable {
    func leer() async throws -> CacheRecomendaciones
}

/// Implementación real: una sola lectura local por carga de la pantalla.
public struct LectorSenalesBackend: LectorSenalesRecomendaciones {
    private let cliente: BackendCliente

    public init(cliente: BackendCliente = BackendCliente()) { self.cliente = cliente }

    public func leer() async throws -> CacheRecomendaciones {
        try await cliente.recomendaciones()
    }
}

/// Trabajo de refresco: estado, progreso y coste tal como lo informa el backend.
public struct TrabajoRefresco: Sendable, Equatable {
    public let jobId: String
    public var estado: String
    public var progreso: ProgresoTrabajo?
    public var red: RedDeclarada?
    public var leeLlavero: Bool
    public var cancelable: Bool
    public var error: String?

    public init(jobId: String, estado: String, progreso: ProgresoTrabajo? = nil,
                red: RedDeclarada? = nil, leeLlavero: Bool = false,
                cancelable: Bool = false, error: String? = nil) {
        self.jobId = jobId
        self.estado = estado
        self.progreso = progreso
        self.red = red
        self.leeLlavero = leeLlavero
        self.cancelable = cancelable
        self.error = error
    }

    public var esTerminal: Bool { esEstadoTerminal(estado) }
}

/// Fase del plan de `planificar`: solo lectura de la vista previa, nunca
/// ejecuta.
public enum FasePlan: Sendable, Equatable {
    case inactivo
    case cargando
    case listo
    case error(String)
}

/// Cuánto se sabe de lo instalado en este Mac.
enum EstadoInstaladosRecomendados: Equatable {
    case sinLeer
    case leyendo
    case listo
    case noDisponible
}

/// Lecturas locales con las que se sabe qué hay instalado. La app las conecta a
/// su inventario real y al catálogo de recursos del backend; las pruebas, a dobles.
struct FuentesInstaladosRecomendados {
    /// Filas del inventario, o nil si no se pudieron leer.
    var inventario: @MainActor () async -> [FilaModelo]?
    /// Recursos locales con su procedencia, o nil si no se pudieron leer.
    var recursos: @MainActor () async -> [RecursoGenerar]?
}

@Observable
@MainActor
final class AlmacenRecomendados {
    /// Lector de caché inyectable para pruebas; nunca se lee fuera de la allowlist.
    let lector: any LectorRecomendaciones
    /// Lectura local de señales (sin red). `nil` en pruebas que no las
    /// necesitan: la vista real la inyecta explícitamente.
    let lectorSenales: (any LectorSenalesRecomendaciones)?
    /// Ejecutor inyectable para pruebas; nunca invoca `modelos-control` real.
    let ejecutor: any EjecutorBackend
    /// Reloj inyectable para probar obsolescencia sin esperas.
    let ahora: @Sendable () -> Date

    /// Estado de la caché. Las cifras salen del caché tal cual.
    var cache = EstadoSeccionDatos<CacheRecomendaciones>()
    /// La ficha distingue la fase inicial de una lectura local que está activa.
    private(set) var cacheEnCarga = false
    /// Una lectura solicitada mientras otra espera señales fuerza una relectura.
    private(set) var recargaCachePendiente = false
    private var esperasRecargaCache: [CheckedContinuation<Void, Never>] = []
    /// Descubrimiento local disponible incluso antes del primer caché de candidatos.
    var catalogoMotores: [FichaCatalogoMotor] = []
    var catalogoVersion: Int?
    var radarLoras: RadarLoRAsRecomendacion?
    /// `true` si la lectura local encontró señales para algún candidato.
    var senalesDisponibles = false
    /// Causa del último fallo de la lectura local; nil si la última lectura fue correcta.
    var errorSenales: String?
    /// Trabajo en curso o terminado; nil si nunca se inició.
    var trabajo: TrabajoRefresco?
    /// Guardia contra doble lanzamiento.
    private var lanzando = false
    /// Tarea de observación acotada del trabajo; se cancela al salir la vista.
    private(set) var observador: Task<Void, Never>?
    @ObservationIgnored let presencia = PresenciaDeVista()
    /// Espera entre lecturas del trabajo; las pruebas la acortan.
    @ObservationIgnored var intervaloObservacion: Duration = .seconds(2)
    /// Motivo del último fallo del trabajo (lanzamiento/estado/cancelación).
    var errorRefresco: String?
    /// Estado del plan de `planificar`.
    var planEstado: FasePlan = .inactivo
    @ObservationIgnored private var entradaPlan: EntradaPlanCatalogo?
    var plan: RespuestaPlan?
    var planCandidato: CandidatoRecomendacion?
    var planTitulo: String?
    var planModalidadClave: String?

    // MARK: - Razón, orden, uso y ocultos

    /// De dónde sale lo instalado: el inventario real de la app y los recursos
    /// locales del backend. Sin fuentes (almacenes auxiliares y pruebas), solo
    /// cuentan las descargas completadas durante esta sesión.
    let fuentesInstalados: FuentesInstaladosRecomendados?
    /// Qué se recuerda entre arranques (uso y ocultos); persiste en `recomendados.json`.
    private let archivoLocal: ArchivoLocalRecomendados
    private(set) var datosLocales: DatosLocalesRecomendados
    /// Repos instalados que declara el inventario (claves en minúsculas).
    private(set) var instaladosInventario: Set<String> = []
    private var medidas: [String: [MedidaMotorLocal]] = [:]
    /// Los modelos instalados, para recomendar entre ellos el que mejor ha ido aquí.
    private var filasInstaladas: [FilaModelo] = []
    /// Repos cuya descarga terminó en esta sesión, antes de la próxima lectura del inventario.
    private var instaladosPorDescarga: Set<String> = []
    /// Cuánto se sabe de lo instalado: la lista lo dice si no se pudo leer.
    private(set) var estadoInstalados: EstadoInstaladosRecomendados = .sinLeer
    /// Aviso visible si el uso guardado no se pudo leer o escribir.
    private(set) var avisoPersistencia: String?

    /// Contexto local: inventario instalado y uso registrado.
    var contexto: ContextoRecomendados { deducido().contexto }

    /// Lo que se deduce de la lista, del uso y de lo instalado. Cada fila y cada tecla de la pantalla lo piden varias
    /// veces, así que se rehace solo cuando cambia algo de lo que depende.
    private struct Deducido {
        let candidatos: [CandidatoRecomendacion]
        let inventario: Set<String>
        let descargas: Set<String>
        let datos: DatosLocalesRecomendados
        let medidas: [String: [MedidaMotorLocal]]
        let contexto: ContextoRecomendados
        let visibles: [CandidatoRecomendacion]
        var ordenados: [OrdenRecomendados: [CandidatoRecomendacion]] = [:]
        var otras: [String: [CandidatoRecomendacion]] = [:]
    }
    @ObservationIgnored private var ultimoDeducido: Deducido?

    private func deducido() -> Deducido {
        let candidatos = cache.valor?.candidatos ?? []
        let descargas = instaladosPorDescarga
        if let previo = ultimoDeducido, previo.candidatos == candidatos, previo.inventario == instaladosInventario,
           previo.descargas == descargas, previo.datos == datosLocales, previo.medidas == medidas {
            return previo
        }
        let contexto = ContextoRecomendados(
            instalados: instaladosInventario.union(descargas),
            usoPorModelo: datosLocales.usoPorModelo,
            usoPorModalidad: datosLocales.usoPorModalidad, medidas: medidas)
        let nuevo = Deducido(
            candidatos: candidatos, inventario: instaladosInventario, descargas: descargas, datos: datosLocales,
            medidas: medidas, contexto: contexto,
            visibles: RazonYOrdenRecomendados.visibles(candidatos, contexto: contexto, ocultos: ocultos))
        ultimoDeducido = nuevo
        return nuevo
    }

    /// Orden de la lista de candidatos.
    var orden: OrdenRecomendados = .conveniencia
    /// Ocultos con su motivo (los más recientes primero).
    var ocultosRegistrados: [OcultoRecomendado] { datosLocales.ocultos }
    var ocultos: Set<String> { datosLocales.clavesOcultas }
    /// Aviso visible si «No me interesa» no pudo guardarse (límite de ocultos).
    private(set) var avisoOcultos: String?

    /// Candidatos visibles (no instalados, no ocultos) ordenados por el criterio activo.
    var candidatosOrdenados: [CandidatoRecomendacion] {
        let deducido = deducido()
        if let hechos = deducido.ordenados[orden] { return hechos }
        let ordenados = RazonYOrdenRecomendados.ordenar(deducido.visibles, por: orden, contexto: deducido.contexto)
        ultimoDeducido?.ordenados[orden] = ordenados
        return ordenados
    }

    /// El que Brida elegiría para este Mac entre los que aún no están instalados.
    var recomendado: CandidatoRecomendacion? {
        RazonYOrdenRecomendados.recomendado(entre: deducido().visibles)
    }

    /// Las otras precisiones de un modelo recomendado, para quien quiera otra.
    func otrasVersiones(de candidato: CandidatoRecomendacion) -> [CandidatoRecomendacion] {
        let deducido = deducido()
        if let hechas = deducido.otras[candidato.repo] { return hechas }
        let otras = RazonYOrdenRecomendados.otrasVersiones(de: candidato, entre: deducido.candidatos)
        ultimoDeducido?.otras[candidato.repo] = otras
        return otras
    }

    /// Razón de un candidato dado el contexto.
    func razon(para candidato: CandidatoRecomendacion) -> RazonRecomendacion {
        RazonYOrdenRecomendados.razon(candidato: candidato, contexto: contexto)
    }

    /// Lee el inventario real y los recursos locales y deduce qué candidatos ya
    /// están instalados. Si el inventario no se puede leer, lo dice y conserva
    /// lo que ya sabía: no deja que un modelo instalado reaparezca en silencio.
    func sincronizarInstalados() async {
        guard let fuentesInstalados else { return }
        estadoInstalados = .leyendo
        guard let filas = await fuentesInstalados.inventario() else {
            estadoInstalados = .noDisponible
            return
        }
        let recursos = await fuentesInstalados.recursos() ?? []
        var repoPorId: [String: String] = [:]
        var repos = Set<String>()
        for recurso in recursos {
            guard let repo = IdentidadModeloRecomendados.repo(de: recurso) else { continue }
            repoPorId[recurso.id] = repo
            repos.insert(IdentidadModeloRecomendados.clave(repo))
        }
        for fila in filas {
            // Sin repo anotado, el nombre basta para no recomendar lo que ya está aquí.
            repos.insert(IdentidadModeloRecomendados.clave(
                repoPorId[fila.id] ?? IdentidadModeloRecomendados.repo(deId: fila.id) ?? fila.modelo.nombre))
            // El modelo del que salen él y sus otras copias: así se reconoce una versión que se llama de otra forma.
            repos.formUnion(([fila.origen] + fila.copias.map(\.origen)).compactMap { $0.map(IdentidadModeloRecomendados.clave) })
        }
        instaladosInventario = repos
        filasInstaladas = filas
        medidas = ContextoRecomendados.medidas(de: filas)
        estadoInstalados = .listo
    }

    /// El instalado más rápido de los que sirven para ese uso, con su velocidad medida en este Mac.
    func masRapido(para perfil: String) -> (fila: FilaModelo, tokS: Double)? {
        let sirven: Set<ModalidadBrida> = perfil == "vision" ? [.multimodal] : [.texto, .codigo, .multimodal]
        return filasInstaladas.compactMap { fila -> (fila: FilaModelo, tokS: Double)? in
            guard fila.modalidades.compactMap({ ModalidadBrida.desdeClave($0) }).contains(where: sirven.contains)
                    || perfil == "vision" && fila.modelo.vision,
                  let tokS = fila.resumen.usoReal?.tokS ?? fila.resumen.tokS else { return nil }
            return (fila, tokS)
        }.max { $0.tokS < $1.tokS }
    }

    /// Marca un modelo como instalado: se retira de la lista y reordena el resto.
    func instalarModelo(repo: String) {
        instaladosPorDescarga.insert(IdentidadModeloRecomendados.clave(repo))
    }

    /// Punto único del cableado: el uso de una modalidad y, si el modelo tiene una
    /// identidad fiable de Hugging Face, también el del modelo. Un id sin ella
    /// (un servicio local, un checkpoint de Civitai) solo cuenta para la modalidad.
    func registrarUso(repo: String?, modalidad: String) {
        var datos = datosLocales
        datos.registrarUsoModalidad(modalidad)
        if let repo, let fiable = IdentidadModeloRecomendados.repo(deId: repo) {
            datos.registrarUsoModelo(fiable)
        }
        guardar(datos)
    }

    /// Registra el uso de una modalidad: la lista re-ordena y re-raza.
    func registrarUsoModalidad(_ clave: String) {
        var datos = datosLocales
        datos.registrarUsoModalidad(clave)
        guardar(datos)
    }

    /// Registra el uso de un modelo concreto (solo con repo de Hugging Face fiable).
    func registrarUsoModelo(repo: String) {
        guard let fiable = IdentidadModeloRecomendados.repo(deId: repo) else { return }
        var datos = datosLocales
        datos.registrarUsoModelo(fiable)
        guardar(datos)
    }

    /// Oculta un modelo con motivo; la lista se actualiza al instante.
    func ocultarModelo(repo: String, motivo: String) {
        var datos = datosLocales
        switch datos.ocultar(repo: repo, motivo: motivo) {
        case .oculto:
            avisoOcultos = nil
            guardar(datos)
        case .limiteAlcanzado:
            avisoOcultos = TextosZona02a.t("zona02a.almacenrecomendadosswift.007", String(describing: (DatosLocalesRecomendados.limiteOcultos)))
        }
    }

    /// Devuelve un modelo a la lista.
    func desocultarModelo(repo: String) {
        var datos = datosLocales
        guard datos.desocultar(repo: repo) else { return }
        avisoOcultos = nil
        guardar(datos)
    }

    /// Aplica el criterio de orden elegido.
    func aplicarOrden(_ nuevo: OrdenRecomendados) {
        orden = nuevo
    }

    /// El cambio se aplica en pantalla aunque el disco falle, pero el fallo se dice.
    private func guardar(_ datos: DatosLocalesRecomendados) {
        datosLocales = datos
        do {
            try archivoLocal.guardar(datos)
            avisoPersistencia = nil
        } catch {
            avisoPersistencia = TextosZona02a.t("zona02a.almacenrecomendadosswift.008")
        }
    }

    init(lector: any LectorRecomendaciones = LectorRecomendacionesSistema(),
         lectorSenales: (any LectorSenalesRecomendaciones)? = nil,
         ejecutor: any EjecutorBackend = BackendProcessRunner(),
         ahora: @escaping @Sendable () -> Date = Date.init,
         directorioLocal: URL? = nil,
         fuentesInstalados: FuentesInstaladosRecomendados? = nil) {
        self.lector = lector
        self.lectorSenales = lectorSenales
        self.ejecutor = ejecutor
        self.ahora = ahora
        self.fuentesInstalados = fuentesInstalados
        self.archivoLocal = ArchivoLocalRecomendados(directorio: directorioLocal)
        let lectura = archivoLocal.leer()
        self.datosLocales = lectura.datos
        self.avisoPersistencia = lectura.aviso
    }

    /// El servicio renueva la lista por su cuenta: mientras la pantalla está a la vista, se relee cuando cambia. Durante
    /// un refresco pedido aquí ya la relee su seguimiento.
    func seguirCache(estado: URL = RaizEstadoBrida.delProceso) async {
        let vigilante = VigilanteArchivos(
            [estado], soloSiCambian: [estado.appendingPathComponent("recomendaciones.json")]
        ) { [weak self] in
            Task { @MainActor in
                guard let self, self.trabajo?.esTerminal != false else { return }
                await self.cargarCache()
            }
        }
        vigilante.arrancar()
        defer { vigilante.apagar() }
        // Hasta que la sección se cierre: al cancelar, la espera lanza y se apaga el vigilante.
        do { while true { try await Task.sleep(for: .seconds(3600)) } } catch {}
    }

    /// Lee la caché local; no toca la red. Error → fase error; lista vacía → vacío.
    func cargarCache() async {
        if cacheEnCarga {
            recargaCachePendiente = true
            await withCheckedContinuation { (continuacion: CheckedContinuation<Void, Never>) in
                esperasRecargaCache.append(continuacion)
            }
            return
        }
        cacheEnCarga = true
        repeat {
            recargaCachePendiente = false
            await cargarCacheUnaVez()
        } while recargaCachePendiente
        cacheEnCarga = false
        let esperas = esperasRecargaCache
        esperasRecargaCache.removeAll()
        esperas.forEach { $0.resume() }
    }

    private func cargarCacheUnaVez() async {
        // Con algo ya leído a la vista, también «no hay lista», se cambia por lo nuevo sin pasar por el indicador.
        if ![.listo, .obsoleto, .vacio].contains(cache.fase) {
            cache.fase = .cargando
            cache.marca = nil
        }
        cache.detalle = nil
        var faseFinal: FaseSeccion = .vacio
        do {
            let valor = try lector.caché()
            let fecha = valor.fechaParsed
            guard let fecha else {
                faseFinal = .error(TextosZona02a.t("zona02a.almacenrecomendadosswift.009"))
                cache.detalle = TextosZona02a.t("zona02a.almacenrecomendadosswift.010")
                cache.valor = nil
                await cargarSenales()
                cache.fase = faseFinal
                return
            }
            let marca = MarcaFrescura(capturado: fecha, fuente: TextosZona02a.t("zona02a.almacenrecomendadosswift.011"),
                                      tipo: .archivoGuardado)
            cache.valor = valor
            cache.marca = marca
MedicionArranque.registrar("datos-listos", seccion: "recomendados", origen: "archivo")
            faseFinal = valor.candidatos.isEmpty
                ? .vacio
                : (marca.esObsoleta(ahora: ahora()) ? .obsoleto : .listo)
        } catch let local as ErrorLocal {
            // La primera vez no hay caché; se dice «vacío» y la vista ofrece refrescar.
            if case .ausente = local {
                cache.valor = nil
                faseFinal = .vacio
            } else {
                faseFinal = .error(Self.texto(local))
                cache.valor = nil
            }
            cache.detalle = String(describing: local)
        } catch {
            faseFinal = .error(Self.texto(error))
            cache.valor = nil
            cache.detalle = String(describing: error)
        }
        // La pantalla no publica todavía las modalidades del caché antiguo:
        // la lectura de señales y el radar termina antes del primer estado útil.
        await cargarSenales()
        cache.fase = faseFinal
    }

    /// Enriquece los candidatos con las señales que el backend deriva de sus
    /// cachés locales. No recalcula pesos, no toca la red y no sustituye las
    /// cifras guardadas: adjunta señales y los campos bloque 6. El catálogo y
    /// el radar se cargan aunque todavía no haya candidatos recomendados. Si la
    /// lectura falla o no trae señales, la vista lo dice explícitamente.
    func cargarSenales() async {
        guard let lectorSenales else {
            senalesDisponibles = false
            return
        }
        do {
            let completo = try await lectorSenales.leer()
            errorSenales = nil
            if var valor = cache.valor {
                let porRepo = Dictionary(
                    completo.candidatos.map { ($0.repo, $0) },
                    uniquingKeysWith: { primero, _ in primero }
                )
                var candidatos = valor.candidatos
                var conSenales = false
                for indice in candidatos.indices {
                    guard let enriquecido = porRepo[candidatos[indice].repo] else { continue }
                    if let senales = enriquecido.senales, !senales.isEmpty {
                        candidatos[indice].senales = senales
                        conSenales = true
                    }
                    if let a32K = enriquecido.a32K { candidatos[indice].a32K = a32K }
                    if let porQue = enriquecido.porQue { candidatos[indice].porQue = porQue }
                    if let evaluaciones = enriquecido.evaluaciones {
                        candidatos[indice].evaluaciones = evaluaciones
                    }
                }
                valor.candidatos = candidatos
                if valor.frescura == nil { valor.frescura = completo.frescura }
                if valor.pesosRegla == nil { valor.pesosRegla = completo.pesosRegla }
                valor.catalogoMotores = completo.catalogoMotores ?? valor.catalogoMotores
                valor.radarLoras = completo.radarLoras ?? valor.radarLoras
                cache.valor = valor
                senalesDisponibles = conSenales
            }
            catalogoMotores = completo.catalogoMotores ?? cache.valor?.catalogoMotores ?? []
            catalogoVersion = completo.catalogoVersion ?? cache.valor?.catalogoVersion
            radarLoras = completo.radarLoras ?? cache.valor?.radarLoras
        } catch {
            senalesDisponibles = false
            errorSenales = String(describing: error)
        }
    }

    /// Sustituye el catálogo solo cuando la respuesta lo trae. Una lectura de X fallida o un backend
    /// anterior (campo ausente) dejan el catálogo que ya estaba, nunca lo vacían.
    func fusionarCatalogo(version: Int?, fichas: [FichaCatalogoMotor]?) {
        guard let fichas else { return }
        catalogoMotores = fichas
        catalogoVersion = version ?? catalogoVersion
    }

    /// Lanza el trabajo (refrescar recomendaciones).
    func iniciarRefresco() async {
        guard !lanzando else { return }
        lanzando = true
        errorRefresco = nil
        defer { lanzando = false }
        guard let stdin = Self.stdinRefresco() else {
            errorRefresco = TextosZona02a.t("recomendados.refresco.cuerpo")
            return
        }
        do {
            let respuesta = try await ejecutor.ejecutar(.trabajoIniciar, jsonStdin: stdin)
            try respuesta.comprobarSalida()
            let final = try JSONDecoder().decode(RespuestaTrabajo.self, from: respuesta.datos)
            if case let .fallo(_, mensaje) = final.error, !mensaje.isEmpty {
                errorRefresco = mensaje
                trabajo = nil
                return
            }
            guard let jobId = final.jobId, !jobId.isEmpty else {
                errorRefresco = TextosZona02a.t("recomendados.refresco.sin-id")
                trabajo = nil
                return
            }
            trabajo = TrabajoRefresco(
                jobId: jobId, estado: final.estado.rawValue,
                progreso: final.progreso, red: final.red,
                leeLlavero: final.leeLlavero ?? false,
                cancelable: final.cancelable ?? false
            )
            iniciarObservador()
        } catch {
            errorRefresco = Self.texto(error)
        }
    }

    /// Consulta puntual del trabajo en curso. No sondea en reposo.
    func consultarTrabajo() async {
        guard let trabajo else { return }
        detenerObservadorSiTermina(trabajo)
        do {
            let respuesta = try await ejecutor.ejecutar(.trabajoEstado(trabajo.jobId), jsonStdin: nil)
            if !respuesta.esUnTrabajoAcabadoMal { try respuesta.comprobarSalida() }
            let final = try JSONDecoder().decode(RespuestaTrabajo.self, from: respuesta.datos)
            // Mientras se consultaba, otra acción (cancelar) cambió el trabajo: esta
            // lectura es anterior y no debe devolverlo a «en curso».
            guard self.trabajo == trabajo else { return }
            self.trabajo = TrabajoRefresco(
                jobId: trabajo.jobId, estado: final.estado.rawValue,
                progreso: final.progreso, red: final.red,
                leeLlavero: final.leeLlavero ?? trabajo.leeLlavero,
                cancelable: final.cancelable ?? trabajo.cancelable,
                error: Self.mensajeError(final.error)
            )
            if self.trabajo?.esTerminal == true {
                observador = nil   // acaba solo: cancelarlo cortaría la lectura que viene ahora, que es suya
                if self.trabajo?.estado == "completado" {
                    // `trabajo` refrescó la caché: la vista vuelve a leerla.
                    await cargarCache()
                }
            }
        } catch {
            // Se ha dejado de mirar: la búsqueda sigue y no ha fallado nada.
            guard !Task.isCancelled else { return }
            errorRefresco = Self.texto(error)
        }
    }

    /// Solicita cancelación segura del trabajo (siempre bajo demanda).
    func cancelarTrabajo() async {
        guard let trabajo else { return }
        errorRefresco = nil
        do {
            let respuesta = try await ejecutor.ejecutar(.trabajoCancelar(trabajo.jobId), jsonStdin: nil)
            if !respuesta.esUnTrabajoAcabadoMal { try respuesta.comprobarSalida() }
            let final = try JSONDecoder().decode(RespuestaTrabajo.self, from: respuesta.datos)
            self.trabajo = TrabajoRefresco(
                jobId: trabajo.jobId, estado: final.estado.rawValue,
                progreso: final.progreso, red: final.red,
                leeLlavero: final.leeLlavero ?? trabajo.leeLlavero,
                cancelable: final.cancelable ?? trabajo.cancelable,
                error: Self.mensajeError(final.error)
            )
            if self.trabajo?.esTerminal == true { detenerObservador() }
        } catch {
            errorRefresco = Self.texto(error)
        }
    }

    @ObservationIgnored private var turnoPlan = 0

    /// Prepara el plan de `planificar` (solo lectura) del candidato: no se descarga
    /// ni se ejecuta.
    func abrirPlan(_ candidato: CandidatoRecomendacion) async {
        planEstado = .cargando
        planCandidato = candidato
        planTitulo = candidato.repo
        planModalidadClave = ModalidadesDeclaradas.primera(ModalidadesDeclaradas.claves(candidato: candidato))
        await planificar(.hf(repo: candidato.repo, revision: nil, archivo: candidato.archivoElegido))
    }

    /// Prepara el plan desde una ficha HF/Civitai tipada. No ejecuta descargas.
    func abrirPlan(_ entrada: EntradaPlanCatalogo, titulo: String, modalidadClave: String?) async {
        planEstado = .cargando
        planCandidato = nil
        planTitulo = titulo
        planModalidadClave = modalidadClave
        await planificar(entrada)
    }

    /// Solo se enseña el último plan pedido: uno que llega con la hoja cerrada no la reabre, ni sale bajo otro título.
    private func planificar(_ entrada: EntradaPlanCatalogo) async {
        entradaPlan = entrada
        turnoPlan += 1
        let turno = turnoPlan
        plan = nil
        do {
            let nuevo = try await ClienteCatalogo(ejecutor: ejecutor).planificar(entrada)
            guard turno == turnoPlan else { return }
            plan = nuevo
            planEstado = .listo
        } catch {
            guard turno == turnoPlan else { return }
            planEstado = .error(Self.texto(error))
        }
    }

    /// Pide otra vez el mismo plan, sin cerrar la hoja.
    func reintentarPlan() async {
        guard let entradaPlan else { return }
        planEstado = .cargando
        await planificar(entradaPlan)
    }

    /// Cierra el plan y descarta el candidato elegido.
    func cerrarPlan() {
        turnoPlan += 1
        planEstado = .inactivo
        plan = nil
        planCandidato = nil
        planTitulo = nil
        planModalidadClave = nil
    }

    /// Al volver, una búsqueda que seguía en marcha se vuelve a seguir: sin eso la lista se quedaría en la de antes.
    func alAparecer() {
        guard let trabajo, !trabajo.esTerminal else { return }
        iniciarObservador()
    }

    /// Detiene la observación del trabajo (al salir la vista).
    func detenerObservador() {
        observador?.cancel()
        observador = nil
    }

    // MARK: - Detalles privados

    private func iniciarObservador() {
        detenerObservador()
        observador = Task { [weak self] in
            guard let self else { return }
            for _ in 0..<40 {  // ~80 s, siempre acotado; nada de sondeo en reposo.
                do { try await Task.sleep(for: self.intervaloObservacion) } catch { return }
                guard let trabajo = self.trabajo, !trabajo.esTerminal else { return }
                await self.consultarTrabajo()
            }
        }
    }

    /// Devuelve el texto del motivo del caché o del error del trabajo.
    private static func texto(_ error: Error) -> String {
        if let backend = error as? ErrorBackend, case let .fallo(_, mensaje) = backend {
            return ErrorLegible.legible(mensaje, respaldo: TextosZona02a.t("zona02a.almacenrecomendadosswift.001"))
        }
        if let runner = error as? RunnerError {
            switch runner {
            case .tiempoAgotado: return TextosZona02a.t("zona02a.almacenrecomendadosswift.002")
            case .cancelado: return TextosZona02a.t("zona02a.almacenrecomendadosswift.003")
            case .contratoInvalido: return TextosZona02a.t("zona02a.almacenrecomendadosswift.004")
            case .codigoSalida(let codigo): return TextosZona02a.t("zona02a.almacenrecomendadosswift.005", String(describing: (codigo)))
            default: return TextosZona02a.t("zona02a.almacenrecomendadosswift.019")
            }
        }
        if let errorCatalogo = error as? ErrorCatalogo {
            switch errorCatalogo {
            case .cuenta(let mensaje), .limite(_, let mensaje), .noDisponible(let mensaje):
                return mensaje
            case .fallo(_, let mensaje): return mensaje
            case .datosInvalidos: return TextosZona02a.t("zona02a.almacenrecomendadosswift.014")
            }
        }
        if let local = error as? ErrorLocal {
            switch local {
            case .rutaDenegada: return TextosZona02a.t("zona02a.almacenrecomendadosswift.015")
            case .archivoNoLegible: return TextosZona02a.t("zona02a.almacenrecomendadosswift.016")
            case .formatoInvalido: return TextosZona02a.t("zona02a.almacenrecomendadosswift.017")
            case .ausente: return TextosZona02a.t("zona02a.almacenrecomendadosswift.018")
            }
        }
        return TextosZona02a.t("zona02a.almacenrecomendadosswift.006")
    }

    static func stdinRefresco() -> Data? {
        try? JSONSerialization.data(withJSONObject: [
            "version_contrato": 1,
            "tipo": TipoMantenimiento.refrescarRecomendaciones.rawValue,
            "incluir_radar_loras": true,
        ])
    }

    private static func mensajeError(_ error: ErrorContrato) -> String? {
        if case let .fallo(_, mensaje) = error { return mensaje }
        return nil
    }

    private func detenerObservadorSiTermina(_ trabajo: TrabajoRefresco) {
        if trabajo.esTerminal { detenerObservador() }
    }
}

/// Entradas del almacén compartido de Recomendados. En producción lee el caché
/// del sistema, las señales del backend y guarda en la raíz de datos de Brida.
struct OrigenRecomendados {
    var lector: (any LectorRecomendaciones)?
    var senales: (any LectorSenalesRecomendaciones)?
    var directorio: URL?

    static let produccion = OrigenRecomendados(lector: nil, senales: LectorSenalesBackend(), directorio: nil)
}

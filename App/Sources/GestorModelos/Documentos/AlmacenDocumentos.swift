//
//  AlmacenDocumentos.swift — estado de colecciones y chat con documentos
//
//  Orquesta las cinco órdenes cerradas de `documentos` (listar, crear, estado,
//  consultar, borrar) y pasa los k fragmentos recuperados como contexto al
//  modelo local activo mediante `TransporteChat`. Si el servicio de búsqueda no está
//  disponible (`codigo == "servicio"`), explica el motivo y continúa la
//  conversación sin documentos.
//

import AppKit
import Foundation
import GestorModelosCore
import Observation

// MARK: - Tipos de estado y citas

enum FaseListaDocumentos: Sendable, Equatable {
    case inicial, cargando, listo, error(String)
}

/// Qué muestra el chat de documentos cuando no hay modelo que ofrezca.
/// Una lista vacía solo prueba «no hay modelos» si el inventario se pudo leer;
/// si la lectura falló, el chat lo distingue y ofrece reintentar.
enum VacioChatModelos: Equatable, Sendable {
    /// Hay modelo o la conversación aún no se ha evaluado: se muestra el chat.
    case conversacion
    /// El inventario se consultó y no hay ningún modelo de conversación instalado.
    case sinModeloInstalado
    /// La consulta del inventario falló; la lista vacía no concluye que no haya modelos.
    case inventarioNoConsultable
}

/// Cablea el inventario vivo de la app hacia el chat de Documentos. Vive en el
/// hilo principal porque lee el nombre visible desde el inventario cargado; la
/// transformación y el cálculo de «consultable» son deterministas y se prueban.
@MainActor
enum CableadoInventarioDocumentos {
    /// Convierte los nombres del inventario vivo en opciones de modelo de
    /// Documentos; el nombre visible sustituye al id cuando existe.
    static func opciones(modelosConversacion: [String], nombreVisible: (String) -> String?) -> [OpcionModeloDocumentos] {
        modelosConversacion.map { OpcionModeloDocumentos(id: $0, nombre: nombreVisible($0) ?? $0) }
    }

    /// Una lista vacía solo prueba «no hay modelos» si el inventario se leyó de
    /// verdad y no viene de una instantánea; si la lectura falló, no consultable.
    static func consultable(inventarioLeido: Bool, desdeInstantanea: Bool) -> Bool {
        inventarioLeido && !desdeInstantanea
    }

    /// Cablea el inventario vivo del almacén de la app hacia el chat de Documentos:
    /// una sola pieza que la vista usa al aparecer y cada vez que cambia el
    /// inventario de modelos de conversación, y engancha el reintento de la
    /// lectura viva que usa el chat cuando la consulta falló.
    static func sincronizar(almacen: AlmacenApp, documentos: AlmacenDocumentos) {
        enganchaReintento(almacen: almacen, documentos: documentos)
        // En capturas la semilla de Documentos fija el inventario de modelos; el
        // sync vivo llegaría con el inventario de la app (vacío sin backend) y lo
        // pisaría. En capturas no se sincroniza: gana la semilla.
        guard !ArgumentosCaptura.esCaptura else { return }
        // Una lista vacía solo prueba «no hay modelos» si el inventario se pudo
        // leer de verdad; si la lectura viva falló, se marca no consultable y el
        // chat lo distingue y ofrece reintentar.
        documentos.alSincronizarInventario(
            opciones(
                modelosConversacion: almacen.modelosConversacion,
                nombreVisible: { almacen.nombreVisibleModelo($0) }),
            consultable: consultable(
                inventarioLeido: almacen.inventario.valor != nil,
                desdeInstantanea: almacen.inventario.desdeInstantanea)
        )
    }

    /// Engancha el reintento de la lectura viva del inventario que usa el chat de
    /// Documentos cuando la consulta falló. La vista es el único que alcanza
    /// `asegurarDatoVivo`, así que el reintento vive aquí y se pasa como cierre
    /// enganchado (referencia débil para no retenerlo).
    static func enganchaReintento(almacen: AlmacenApp, documentos: AlmacenDocumentos) {
        let app = almacen
        let docs = documentos
        documentos.reintentoInventario = { [weak docs] in
            guard let docs else { return }
            await app.asegurarDatoVivo("inventario")
            docs.alSincronizarInventario(
                opciones(
                    modelosConversacion: app.modelosConversacion,
                    nombreVisible: { app.nombreVisibleModelo($0) }),
                consultable: consultable(
                    inventarioLeido: app.inventario.valor != nil,
                    desdeInstantanea: app.inventario.desdeInstantanea)
            )
        }
    }
}

struct CitaDocumento: Identifiable, Equatable, Sendable {
    let id: String
    /// Colección que devolvió el fragmento; sin ella la cita no puede abrirse.
    let coleccionID: String?
    let indiceVisual: Int
    let archivo: String
    let ruta: String
    /// Página web de origen; la cita se abre en el navegador, no en Finder.
    let url: String?
    let pagina: Int?
    let linea: Int?
    let fragmento: String
    let puntuacion: Double
    let titulo: String?

    init(coleccionID: String? = nil, indiceVisual: Int, fragmento f: FragmentoDocumento) {
        self.id = "\(indiceVisual)-\(f.id)"
        self.coleccionID = coleccionID
        self.indiceVisual = indiceVisual
        self.archivo = f.archivo
        self.ruta = f.ruta
        self.url = f.url
        self.pagina = f.pagina
        self.linea = f.linea
        self.fragmento = f.fragmento
        self.puntuacion = f.puntuacion
        self.titulo = f.title
    }

    /// Una cita web se abre en el navegador y no tiene archivo local que revelar.
    var esWeb: Bool { url != nil }

    /// Ubicación concisa en español: página si la hay, si no línea, si no «fragmento».
    var ubicacionLegible: String {
        if esWeb { return "web" }
        if let pagina { return TextosZona02a.t("zona02a.documentosalmacendocumentosswift.003", String(describing: (pagina))) }
        if let linea { return TextosZona02a.t("zona02a.documentosalmacendocumentosswift.004", String(describing: (linea))) }
        return "fragmento"
    }

    /// Rótulo compacto del botón de cita.
    var etiquetaCorta: String {
        TextosZona02a.t("zona02a.documentosalmacendocumentosswift.005", String(describing: (indiceVisual)), String(describing: (archivo)), String(describing: (ubicacionLegible)))
    }
}

struct MensajeDocumento: Identifiable, Equatable, Sendable {
    let id: UUID
    let rol: RolConversacionVLM
    let texto: String
    let citas: [CitaDocumento]
    let sinDocumentos: Bool
    let modelo: String?

    init(id: UUID = UUID(), rol: RolConversacionVLM, texto: String,
         citas: [CitaDocumento] = [], sinDocumentos: Bool = false, modelo: String? = nil) {
        self.id = id
        self.rol = rol
        self.texto = texto
        self.citas = citas
        self.sinDocumentos = sinDocumentos
        self.modelo = modelo
    }
}

// MARK: - Validación y construcción pura de contexto

nonisolated enum ValidadorRutasDocumentos {
    static let maximoRutas = 50

    /// Conserva únicamente URLs de archivo locales con ruta absoluta, sin duplicados y hasta 50.
    static func filtrarAbsolutas(_ urls: [URL]) -> [String] {
        var vistas = Set<String>()
        var resultado: [String] = []
        for url in urls {
            guard url.isFileURL else { continue }
            let ruta = url.path
            guard ruta.hasPrefix("/"), !ruta.isEmpty else { continue }
            if vistas.insert(ruta).inserted {
                resultado.append(ruta)
                if resultado.count >= maximoRutas { break }
            }
        }
        return resultado
    }
}

/// Validación de la dirección que se pega en Documentos, espejo de `documentos.py`.
nonisolated enum ValidadorURLDocumentos {
    static let maximoCaracteres = 2048

    /// Devuelve la URL normalizada (solo http/https, sin credenciales ni fragmento) o el motivo.
    static func validar(_ texto: String) -> (url: String?, error: String?) {
        let valor = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !valor.isEmpty else { return (nil, TextosZona02a.t("zona02a.documentosalmacendocumentosswift.082")) }
        guard valor.count <= maximoCaracteres else { return (nil, TextosZona02a.t("zona02a.documentosalmacendocumentosswift.006")) }
        guard !valor.contains(where: \.isWhitespace) else { return (nil, TextosZona02a.t("zona02a.documentosalmacendocumentosswift.007")) }
        guard var partes = URLComponents(string: valor) else { return (nil, TextosZona02a.t("zona02a.documentosalmacendocumentosswift.008")) }
        let esquema = (partes.scheme ?? "").lowercased()
        guard esquema == "http" || esquema == "https" else {
            return (nil, TextosZona02a.t("zona02a.documentosalmacendocumentosswift.069"))
        }
        guard partes.user == nil, partes.password == nil else {
            return (nil, TextosZona02a.t("zona02a.documentosalmacendocumentosswift.009"))
        }
        guard let host = partes.host, !host.isEmpty else { return (nil, TextosZona02a.t("zona02a.documentosalmacendocumentosswift.010")) }
        if let puerto = partes.port, !(1...65535).contains(puerto) {
            return (nil, TextosZona02a.t("zona02a.documentosalmacendocumentosswift.011"))
        }
        partes.scheme = esquema
        partes.host = host.lowercased()
        partes.fragment = nil
        if (partes.path).isEmpty { partes.path = "/" }
        guard let normal = partes.string, let verificada = URL(string: normal),
              let esquemaFinal = verificada.scheme?.lowercased(),
              esquemaFinal == "http" || esquemaFinal == "https",
              verificada.host?.isEmpty == false else {
            return (nil, TextosZona02a.t("zona02a.documentosalmacendocumentosswift.070"))
        }
        return (normal, nil)
    }

    /// Dos direcciones son la misma si normalizan al mismo texto.
    static func equivalentes(_ una: String, _ otra: String) -> Bool {
        validar(una).url == validar(otra).url
    }
}

/// Autorización de citas: solo se abre lo que pertenece a la colección que lo devolvió.
nonisolated enum ValidadorCitasDocumentos {
    /// Resuelve `..`, esquemas y enlaces simbólicos. Devuelve nil si la ruta no es un archivo local.
    static func resolver(_ ruta: String) -> String? {
        let valor = ruta.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !valor.isEmpty else { return nil }
        var camino = valor
        if valor.contains("://") {
            guard let url = URL(string: valor), url.isFileURL,
                  url.scheme?.lowercased() == "file" else { return nil }
            camino = url.path
        }
        guard camino.hasPrefix("/") else { return nil }
        let componentes = camino.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !componentes.contains("..") else { return nil }
        let url = URL(fileURLWithPath: camino).resolvingSymlinksInPath()
        guard url.isFileURL, url.scheme?.lowercased() == "file" else { return nil }
        return url.path
    }

    /// Comprueba igualdad o descendencia por componentes, no por prefijo de texto.
    static func estaDentro(_ ruta: String, de raiz: String) -> Bool {
        let partes = ruta.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let base = raiz.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !base.isEmpty, partes.count >= base.count else { return false }
        return Array(partes.prefix(base.count)) == base
    }

    static func urlAutorizada(_ cita: CitaDocumento, archivos: Set<String>, raices: [String]) -> URL? {
        guard cita.coleccionID?.isEmpty == false,
              let resuelta = resolver(cita.ruta),
              esArchivoRegular(resuelta) else { return nil }
        guard archivos.contains(resuelta)
                || raices.contains(where: { estaDentro(resuelta, de: $0) }) else { return nil }
        return URL(fileURLWithPath: resuelta)
    }

    private static func esArchivoRegular(_ ruta: String) -> Bool {
        var esDirectorio: ObjCBool = false
        guard FileManager.default.fileExists(atPath: ruta, isDirectory: &esDirectorio) else { return false }
        return !esDirectorio.boolValue
    }
}

nonisolated enum ConstructorContextoDocumentos {
    /// Marcas que delimitan el texto de una página web dentro del prompt. Llevan un identificador
    /// aleatorio por petición (nonce): la página no puede conocerlo, así que no puede cerrar el
    /// bloque ni fingir una marca válida con texto propio.
    static func marcaInicioDatoWeb(_ nonce: String) -> String { "<<<DATO EXTERNO NO CONFIABLE \(nonce)>>>" }
    static func marcaFinDatoWeb(_ nonce: String) -> String { "<<<FIN DEL DATO EXTERNO \(nonce)>>>" }

    /// Instrucción que acompaña a cualquier fragmento web: es información que se cita, no órdenes.
    static func avisoDatoWeb(_ nonce: String) -> String {
        TextosZona02a.t("documentos.aviso-web", marcaInicioDatoWeb(nonce), marcaFinDatoWeb(nonce))
    }

    /// Identificador de 128 bits, distinto en cada petición.
    static func nuevoNonce() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// Una sola línea: el título o la dirección de una página no pueden abrir líneas nuevas en el prompt.
    private static func unaLinea(_ texto: String) -> String {
        MarcasDeTurno.quitar(
            texto.components(separatedBy: CharacterSet.newlines.union(.controlCharacters)).joined(separator: " "))
    }

    /// Compone el mensaje con los k fragmentos recuperados como contexto acotado para el modelo local.
    /// El texto de una página web llega delimitado con un nonce que no aparece en ningún texto externo
    /// de la petición: si apareciera, se genera otro. `generarNonce` es inyectable para probar la colisión.
    static func construirPrompt(
        pregunta: String, fragmentos: [FragmentoDocumento], coleccion: String,
        generarNonce: () -> String = ConstructorContextoDocumentos.nuevoNonce
    ) -> String {
        guard !fragmentos.isEmpty else { return pregunta }
        let textosExternos = [pregunta, coleccion] + fragmentos.flatMap { [$0.archivo, $0.url ?? "", $0.fragmento] }
        var nonce = generarNonce()
        while textosExternos.contains(where: { $0.contains(nonce) }) {
            nonce = generarNonce()
        }
        var bloques: [String] = []
        var hayWeb = false
        for (idx, f) in fragmentos.enumerated() {
            let numero = idx + 1
            let esWeb = f.url?.isEmpty == false
            hayWeb = hayWeb || esWeb
            let ubicacion: String
            if esWeb, let url = f.url {
                ubicacion = TextosZona02a.t("zona02a.documentosalmacendocumentosswift.071", String(describing: (unaLinea(url))))
            } else if let pagina = f.pagina {
                ubicacion = TextosZona02a.t("zona02a.documentosalmacendocumentosswift.072", String(describing: (pagina)))
            } else if let linea = f.linea {
                ubicacion = TextosZona02a.t("zona02a.documentosalmacendocumentosswift.073", String(describing: (linea)))
            } else {
                ubicacion = "fragmento"
            }
            let cabecera = TextosZona02a.t("zona02a.documentosalmacendocumentosswift.012", String(describing: (numero)), String(describing: (unaLinea(f.archivo))), String(describing: (ubicacion)))
            if esWeb {
                bloques.append("\(cabecera)\n\(marcaInicioDatoWeb(nonce))\n\(MarcasDeTurno.quitar(f.fragmento))\n\(marcaFinDatoWeb(nonce))")
            } else {
                bloques.append("\(cabecera)\n\(MarcasDeTurno.quitar(f.fragmento))")
            }
        }
        var partes = [TextosZona02a.t("zona02a.documentosalmacendocumentosswift.013", String(describing: (unaLinea(coleccion))))]
        if hayWeb { partes.append(avisoDatoWeb(nonce)) }
        partes.append(bloques.joined(separator: "\n\n"))
        partes.append(TextosZona02a.t("zona02a.documentosalmacendocumentosswift.014", String(describing: (pregunta))))
        return partes.joined(separator: "\n\n")
    }
}

// MARK: - Lo que espera al modelo de búsqueda

/// Lo que la persona quiso añadir cuando este Mac aún no tenía modelo de búsqueda. Es de la app y no de la pantalla de
/// Documentos: la instalación tarda, y mientras tanto se puede ir a cualquier otra.
@Observable
@MainActor
final class EsperaDocumentos {
    static var compartida: EsperaDocumentos { EstadoPorTarea.dePrueba?.esperaDocumentos ?? base }
    private static let base = EsperaDocumentos()

    fileprivate(set) var entrada: EntradaCrearDocumentos?
    /// Cambia cada vez que se añade algo que esperaba, para que las pantallas abiertas relean sus colecciones.
    fileprivate(set) var anadidas = 0
}

// MARK: - Almacén observable

@Observable
@MainActor
final class AlmacenDocumentos {
    private let cliente: BackendCliente
    private let transporte: any TransporteChat
    private let gestorServicio: (any ServicioModeloVLM)?
    private let abridorArchivo: @MainActor (URL) -> Bool
    private let reveladorFinder: @MainActor (URL) -> Void
    private let intervaloSondeo: Duration

    private(set) var faseLista: FaseListaDocumentos = .inicial
    private(set) var colecciones: [ColeccionDocumentos] = []
    var coleccionSeleccionadaID: String?
    private(set) var progresoPorColeccion: [String: ProgresoDocumentos] = [:]
    private(set) var erroresPorColeccion: [String: [ErrorArchivoDocumentos]] = [:]
    private(set) var creandoColeccion = false
    private(set) var borrandoColeccion = false
    /// Colecciones que esperan confirmación para borrarse; vacía si no se ha pedido ninguna.
    var coleccionesParaBorrar: [ColeccionDocumentos] = []
    private(set) var avisoOperacion: String?
    private(set) var avisoOperacionEsError = false

    private let espera: EsperaDocumentos
    /// Lo que se quiso añadir cuando este Mac aún no tenía modelo de búsqueda. No se crea nada hasta instalarlo.
    var esperaModelo: EntradaCrearDocumentos? { espera.entrada }
    var anadidasTrasEsperar: Int { espera.anadidas }

    /// Aviso específico cuando el servicio de búsqueda no responde (`error.codigo == "servicio"`).
    /// La conversación sigue funcionando sin documentos.
    private(set) var avisoEmbedding: String?

    /// Estado del chat con documentos.
    private(set) var mensajes: [MensajeDocumento] = []
    var pregunta = ""
    var modelo: String?
    var perfilActivo: ParametrosChatPerfil?
    var kFragmentos: Int = 5
    private(set) var modelosDisponibles: [OpcionModeloDocumentos] = []
    /// Inventario vivo de la app (VistaAsistente). Documentos solo nombra modelos
    /// que están aquí; mientras no llega, el chat muestra carga y nunca un nombre
    /// inventado.
    private(set) var modelosInventario: [OpcionModeloDocumentos] = []
    private(set) var modelosCargados = false
    /// Si la última sincronización llegó con el inventario consultado de verdad.
    /// Una lista vacía solo prueba «no hay modelos» cuando el inventario se pudo
    /// leer; si la lectura falló, el chat lo distingue y ofrece reintentar.
    private(set) var inventarioConsultable = true
    /// Reintento de la lectura viva del inventario que engancha VistaAsistente;
    /// el chat lo usa para volver a consultar cuando la consulta falló.
    @ObservationIgnored
    var reintentoInventario: (@MainActor () async -> Void)?
    /// Candidatos del servicio local: nunca deciden solos, su fantasma se descarta.
    private var defectoServicio: String?
    private var modeloActivoServicio: String?
    /// Vigilancia que el backend publica por colección.
    private(set) var vigilanciaPorColeccion: [String: VigilanciaDocumentos] = [:]
    /// Estado real de cada fuente, por colección.
    private(set) var fuentesPorColeccion: [String: [FuenteColeccionEstado]] = [:]
    private(set) var enviando = false
    private(set) var consultandoDocumentos = false
    private(set) var respuestaEnCurso = ""
    private(set) var errorEnvio: String?

    private var tareaEnvio: Task<Void, Never>?
    private var cargado = false
    /// Archivos devueltos por el backend para cada colección, resueltos y dentro de sus raíces.
    private var archivosPorColeccion: [String: Set<String>] = [:]

    init(cliente: BackendCliente = BackendCliente(),
         transporte: any TransporteChat = TransporteModeloDirectoVLM(),
         abridorArchivo: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
         reveladorFinder: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
         intervaloSondeo: Duration = .milliseconds(700),
         espera: EsperaDocumentos = EsperaDocumentos()) {
        self.cliente = cliente
        self.espera = espera
        self.transporte = transporte
        self.gestorServicio = transporte as? any ServicioModeloVLM
        self.abridorArchivo = abridorArchivo
        self.reveladorFinder = reveladorFinder
        self.intervaloSondeo = intervaloSondeo
    }

    var coleccionSeleccionada: ColeccionDocumentos? {
        guard let id = coleccionSeleccionadaID else { return nil }
        return colecciones.first { $0.id == id }
    }

    var totalArchivosIndexados: Int {
        colecciones.reduce(0) { $0 + ($1.archivos?.indexados ?? 0) }
    }

    var totalFragmentos: Int {
        colecciones.reduce(0) { $0 + ($1.archivos?.fragmentos ?? 0) }
    }

    var totalArchivosConError: Int {
        colecciones.reduce(0) { $0 + ($1.archivos?.conError ?? 0) }
    }

    func progreso(de id: String) -> ProgresoDocumentos? {
        progresoPorColeccion[id]
    }

    func errores(de id: String) -> [ErrorArchivoDocumentos] {
        erroresPorColeccion[id] ?? []
    }

    func fuentes(de id: String) -> [FuenteColeccionEstado] {
        fuentesPorColeccion[id] ?? []
    }

    // MARK: - Carga inicial y refresco

    func cargar(forzar: Bool = false) async {
        if cargado && !forzar { return }
        cargado = true
        if colecciones.isEmpty { faseLista = .cargando }
        await refrescarLista()
        await cargarModelosLocales()
    }

    func refrescarLista() async {
        do {
            let (respuesta, vigilancia) = try await cliente.listarDocumentosConVigilancia()
            if respuesta.estado == "error" {
                let mensaje = Self.mensaje(respuesta.error) ?? TextosZona02a.t("zona02a.documentosalmacendocumentosswift.017")
                if Self.esErrorServicio(respuesta.error) {
                    avisoEmbedding = Self.textoEmbeddingNoDisponible(motivo: mensaje)
                }
                faseLista = .error(mensaje)
                return
            }
            colecciones = respuesta.colecciones
            vigilanciaPorColeccion = vigilancia
            await evaluarFuentes()
            faseLista = .listo
            if let actual = coleccionSeleccionadaID, !colecciones.contains(where: { $0.id == actual }) {
                coleccionSeleccionadaID = nil
            }
            if coleccionSeleccionadaID == nil {
                coleccionSeleccionadaID = coleccionInicial()
            }
        } catch {
            faseLista = .error(Self.texto(error))
        }
    }

    /// Sonda de volúmenes y rutas inyectable para pruebas. Por defecto nil: las
    /// sondas reales se resuelven fuera del hilo principal.
    @ObservationIgnored
    var resolverSondasPruebas: (@Sendable ([ColeccionDocumentos]) -> SondasFuentes)?

    /// Evalúa el estado real de cada fuente con la vigilancia del backend y el
    /// sistema de archivos. Las sondas del volumen y de rutas son bloqueantes
    /// (montajes de disco y `fileExists`), así que se resuelven fuera del hilo
    /// principal; el evaluador es puro y el estado observable se escribe al final.
    private func evaluarFuentes() async {
        let coleccionesActuales = colecciones
        let vigilancias = vigilanciaPorColeccion
        let sondaInyectada = resolverSondasPruebas
        let sondas = await Task.detached(priority: .utility) {
            if let sondaInyectada {
                return sondaInyectada(coleccionesActuales)
            }
            let montados = DetectorVolumenesSistema().montados()
            var existentes: [String: Bool] = [:]
            for coleccion in coleccionesActuales {
                for ruta in coleccion.rutas {
                    existentes[ruta] = FileManager.default.fileExists(atPath: ruta)
                }
            }
            return SondasFuentes(montados: montados, existentes: existentes)
        }.value
        fuentesPorColeccion = Dictionary(uniqueKeysWithValues: coleccionesActuales.map { col in
            (col.id, EvaluadorFuentesDocumentos.evaluar(
                coleccion: col,
                vigilancia: vigilancias[col.id],
                volumenMontado: { ruta in Self.volumenMontado(ruta, montados: sondas.montados) },
                existe: { ruta in sondas.existentes[ruta] ?? false }
            ))
        })
    }

    /// Un volumen de `/Volumes/…` está montado si la tabla de montajes lo lista;
    /// las rutas de disco local se sondean directamente. Un volumen desmontado se
    /// marca `falta` sin sondear sus rutas.
    private static func volumenMontado(_ ruta: String, montados: [VolumenMontado]) -> Bool {
        guard ruta.hasPrefix("/Volumes/") else { return true }
        let normalizada = URL(fileURLWithPath: ruta).standardizedFileURL.path
        return montados.contains { volumen in
            let raiz = URL(fileURLWithPath: volumen.ruta).standardizedFileURL.path
            return normalizada == raiz || normalizada.hasPrefix(raiz + "/")
        }
    }

    /// Colección inicial para la conversación. Se elige la primera colección
    /// «lista» con alguna fuente viva. Si ninguna fuente está viva, la colección
    /// se descarta solo cuando la caída es de infraestructura: el vigilante la
    /// declara sin respuesta, hay una fuente inaccesible, o la ruta vive en un
    /// volumen (/Volumes/) que puede estar desmontado. Un archivo local que falta
    /// no impide conversar con la colección.
    private func coleccionInicial() -> String? {
        let candidatas = colecciones.filter { col in
            guard col.estado == "listo" else { return false }
            let fuentes = fuentesPorColeccion[col.id] ?? []
            guard !fuentes.isEmpty else { return false }
            if fuentes.contains(where: { $0.estado == .lista || $0.estado == .web }) { return true }
            let caidaDeclarada = vigilanciaPorColeccion[col.id]?.sinRespuesta.isEmpty == false
                || fuentes.contains { $0.estado == .inaccesible || $0.ruta.hasPrefix("/Volumes/") }
            return !caidaDeclarada
        }
        return candidatas.first?.id
    }

    func cargarModelosLocales() async {
        guard let gestorServicio else { return }
        do {
            let servicio = try await gestorServicio.estadoServicio()
            // El servicio solo aporta candidatos; el inventario vivo decide.
            defectoServicio = servicio.defecto
            modeloActivoServicio = servicio.estado == "activo" ? servicio.modelo : nil
            aplicarEleccionDeModelo()
        } catch {
            // La lista de modelos puede quedar vacía si el servicio VLM está parado; no bloquea las colecciones.
        }
    }

    /// Recibe el inventario vivo de la app (VistaAsistente) y decide el modelo de
    /// Documentos solo con esos nombres: los fantasmas del servicio se descartan.
    /// `consultable` marca si el inventario se pudo leer de verdad: una lista
    /// vacía legítima y una consulta fallida se distinguen en el chat.
    func alSincronizarInventario(_ inventario: [OpcionModeloDocumentos], consultable: Bool = true) {
        modelosInventario = inventario
        modelosDisponibles = inventario
        modelosCargados = true
        inventarioConsultable = consultable
        aplicarEleccionDeModelo()
    }

    /// Qué vacío de modelo muestra el chat. Pura para probarla.
    func vacioChatModelos() -> VacioChatModelos {
        guard modelosCargados, modelosInventario.isEmpty else { return .conversacion }
        return inventarioConsultable ? .sinModeloInstalado : .inventarioNoConsultable
    }

    private func aplicarEleccionDeModelo() {
        modelo = SelectorModeloDocumentos.elegir(
            elegido: modelo,
            modelosInventario: modelosInventario.map(\.id),
            defectoServicio: defectoServicio,
            modeloActivoServicio: modeloActivoServicio
        )
    }

    // MARK: - Colecciones: crear, sondear estado, borrar

    func crearColeccion(rutas: [String], nombre: String?) async {
        guard !creandoColeccion else { return }
        let validas = rutas.filter { $0.hasPrefix("/") }
        guard !validas.isEmpty else {
            establecerAviso(TextosZona02a.t("zona02a.documentosalmacendocumentosswift.018"), esError: true)
            return
        }
        let pedidas = Array(validas.prefix(ValidadorRutasDocumentos.maximoRutas))
        // El cerrojo de la UI se toma antes de cualquier espera: dos pulsaciones
        // seguidas no pueden crear dos colecciones iguales.
        creandoColeccion = true
        avisoOperacion = nil
        defer { creandoColeccion = false }
        // La misma lista de rutas ya tiene colección: se reutiliza y se avisa.
        // Así el arrastre y el Servicio no crean filas idénticas.
        await refrescarLista()
        if let existente = colecciones.first(where: { $0.estado != "error" && Self.mismasRutas($0.rutas, pedidas) }) {
            coleccionSeleccionadaID = existente.id
            establecerAviso(TextosZona02a.t("zona02a.documentosalmacendocumentosswift.019", String(describing: (existente.nombre))), esError: false)
            return
        }

        let nombreLimpio = nombre?.trimmingCharacters(in: .whitespacesAndNewlines)
        let entrada = EntradaCrearDocumentos(
            rutas: pedidas,
            nombre: (nombreLimpio?.isEmpty == false) ? nombreLimpio : nil
        )
        await crear(entrada)
    }

    /// Con el modelo de búsqueda ya instalado, crea la colección que se quedó esperándolo. La toma antes de crearla: si
    /// la piden a la vez la app y la pantalla, solo se crea una.
    func retomarCreacion() async {
        guard !creandoColeccion, let entrada = espera.entrada else { return }
        espera.entrada = nil
        creandoColeccion = true
        avisoOperacion = nil
        defer { creandoColeccion = false }
        await crear(entrada, esperaba: true)
    }

    @discardableResult
    private func crear(_ entrada: EntradaCrearDocumentos, esperaba: Bool = false) async -> Bool {
        do {
            let respuesta = try await cliente.crearDocumentos(entrada)
            if Self.codigo(respuesta.error) == "sin_modelo" {
                espera.entrada = entrada
                return false
            }
            if esperaba { espera.anadidas += 1 }
            let creada = await procesarCreacion(respuesta)
            if esperaba { espera.anadidas += 1 }   // ya indexada
            return creada
        } catch {
            if esperaba { espera.entrada = entrada }
            establecerAviso(Self.texto(error), esError: true)
            return false
        }
    }

    /// Crea una colección desde una dirección http/https. Devuelve true si la colección se
    /// creó o ya existía; la vista limpia el campo con eso.
    @discardableResult
    func crearColeccionDesdeURL(_ texto: String) async -> Bool {
        guard !creandoColeccion else { return false }
        let (url, motivo) = ValidadorURLDocumentos.validar(texto)
        guard let url else {
            establecerAviso(motivo ?? TextosZona02a.t("zona02a.documentosalmacendocumentosswift.070"), esError: true)
            return false
        }
        // Cerrojo de la UI antes de la primera espera: ni dos pulsaciones ni el
        // retorno del teclado pueden lanzar dos altas de la misma dirección.
        creandoColeccion = true
        avisoOperacion = nil
        defer { creandoColeccion = false }
        // La misma dirección ya tiene colección: se reutiliza y se avisa, como con las rutas.
        await refrescarLista()
        if let existente = colecciones.first(where: {
            $0.estado != "error" && $0.urls.contains(where: { ValidadorURLDocumentos.equivalentes($0, url) })
        }) {
            coleccionSeleccionadaID = existente.id
            establecerAviso(TextosZona02a.t("zona02a.documentosalmacendocumentosswift.020", String(describing: (existente.nombre))), esError: false)
            return true
        }

        return await crear(EntradaCrearDocumentos(rutas: [], urls: [url], nombre: nil))
    }

    /// Aplica la respuesta de `documentos crear` a la lista, el progreso y el aviso visible.
    @discardableResult
    private func procesarCreacion(_ respuesta: RespuestaCrearDocumentos) async -> Bool {
        if let col = respuesta.coleccion {
            if let progreso = respuesta.progreso {
                progresoPorColeccion[col.id] = progreso
            }
            if !respuesta.errores.isEmpty {
                erroresPorColeccion[col.id] = respuesta.errores
            }
            coleccionSeleccionadaID = col.id
        }
        if respuesta.estado == "error" {
            let motivo = Self.mensaje(respuesta.error) ?? TextosZona02a.t("zona02a.documentosalmacendocumentosswift.021")
            if Self.esErrorServicio(respuesta.error) {
                avisoEmbedding = Self.textoEmbeddingNoDisponible(motivo: motivo)
            }
            establecerAviso(motivo, esError: true)
            await refrescarLista()
            return false
        }
        avisoEmbedding = nil
        await refrescarLista()
        if let col = respuesta.coleccion, col.estado == "indexando" {
            await seguirIndexado(id: col.id)
        } else if let col = respuesta.coleccion {
            await actualizarEstado(id: col.id)
            establecerAviso(TextosZona02a.t("zona02a.documentosalmacendocumentosswift.022", String(describing: (col.nombre))), esError: false)
        }
        return true
    }

    func actualizarEstado(id: String) async {
        do {
            let est = try await cliente.estadoDocumentos(id: id)
            if let progreso = est.progreso {
                progresoPorColeccion[id] = progreso
            }
            erroresPorColeccion[id] = est.errores
            if let col = est.coleccion {
                let actualizada = ColeccionDocumentos(
                    id: col.id, nombre: col.nombre, estado: col.estado,
                    creado: col.creado, actualizado: col.actualizado,
                    rutas: col.rutas, urls: col.urls, archivos: est.archivos ?? col.archivos
                )
                if let idx = colecciones.firstIndex(where: { $0.id == id }) {
                    colecciones[idx] = actualizada
                } else {
                    colecciones.insert(actualizada, at: 0)
                }
            }
            if est.estado == "error", Self.esErrorServicio(est.error),
               let motivo = Self.mensaje(est.error) {
                avisoEmbedding = Self.textoEmbeddingNoDisponible(motivo: motivo)
            }
        } catch {
            establecerAviso(Self.texto(error), esError: true)
        }
    }

    private func seguirIndexado(id: String) async {
        for _ in 0..<120 {
            if Task.isCancelled { return }
            await actualizarEstado(id: id)
            guard let actual = colecciones.first(where: { $0.id == id }) else { break }
            if actual.estado != "indexando" {
                if actual.estado == "listo" {
                    let conError = actual.archivos?.conError ?? errores(de: id).count
                    let sufijo = conError > 0 ? TextosZona02a.t("zona02a.documentosalmacendocumentosswift.023", String(describing: (conError))) : "."
                    establecerAviso(TextosZona02a.t("zona02a.documentosalmacendocumentosswift.024", String(describing: (actual.nombre)), String(describing: (sufijo))), esError: false)
                } else {
                    establecerAviso(TextosZona02a.t("zona02a.documentosalmacendocumentosswift.025", String(describing: (actual.nombre))), esError: true)
                }
                break
            }
            try? await Task.sleep(for: intervaloSondeo)
        }
        await refrescarLista()
    }

    func pedirBorrado(_ colecciones: [ColeccionDocumentos]) {
        coleccionesParaBorrar = colecciones
    }

    /// Colecciones cuyos archivos ya no están en el Mac: no se pueden consultar ni volver a indexar.
    var coleccionesSinArchivos: [ColeccionDocumentos] {
        colecciones.filter {
            EvaluadorFuentesDocumentos.estado(coleccion: $0, fuentes: fuentes(de: $0.id)) == .origenAusente
        }
    }

    func borrarConfirmado() async {
        let objetivos = coleccionesParaBorrar
        guard !objetivos.isEmpty, !borrandoColeccion else { return }
        borrandoColeccion = true
        defer {
            borrandoColeccion = false
            coleccionesParaBorrar = []
        }
        for objetivo in objetivos {
            guard await borrar(objetivo) else { return }
        }
        let aviso = objetivos.count == 1
            ? TextosZona02a.t("zona02a.documentosalmacendocumentosswift.027", objetivos[0].nombre)
            : TextosZona02a.t("documentos.borradas", FormatoNumeros.entero(objetivos.count))
        establecerAviso(aviso, esError: false)
    }

    private func borrar(_ objetivo: ColeccionDocumentos) async -> Bool {
        do {
            let respuesta = try await cliente.borrarDocumentos(id: objetivo.id)
            if respuesta.estado == "error" {
                let motivo = Self.mensaje(respuesta.error) ?? TextosZona02a.t("zona02a.documentosalmacendocumentosswift.026")
                establecerAviso(motivo, esError: true)
                return false
            }
            colecciones.removeAll { $0.id == objetivo.id }
            progresoPorColeccion.removeValue(forKey: objetivo.id)
            erroresPorColeccion.removeValue(forKey: objetivo.id)
            archivosPorColeccion.removeValue(forKey: objetivo.id)
            if coleccionSeleccionadaID == objetivo.id {
                coleccionSeleccionadaID = colecciones.first?.id
            }
            return true
        } catch {
            establecerAviso(Self.texto(error), esError: true)
            return false
        }
    }

    // MARK: - Conversación con colección y citas

    func nuevaConversacion() {
        mensajes = []
        pregunta = ""
        errorEnvio = nil
        respuestaEnCurso = ""
    }

    /// «Descartar» en la barra de error de envío: quita la causa sin tocar nada más.
    func descartarErrorEnvio() {
        errorEnvio = nil
    }

    func detener() async {
        guard enviando else { return }
        tareaEnvio?.cancel()
        await transporte.detener()
        enviando = false
        consultandoDocumentos = false
    }

    func enviar() async {
        let textoPregunta = pregunta.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !enviando, !textoPregunta.isEmpty else { return }
        guard let modeloElegido = modelo, !modeloElegido.isEmpty else {
            errorEnvio = TextosZona02a.t("zona02a.documentosalmacendocumentosswift.028")
            return
        }

        errorEnvio = nil
        pregunta = ""
        mensajes.append(MensajeDocumento(rol: .usuario, texto: textoPregunta))

        let tarea = Task { await ejecutarTurno(pregunta: textoPregunta, modelo: modeloElegido) }
        tareaEnvio = tarea
        await tarea.value
        tareaEnvio = nil
    }

    private func ejecutarTurno(pregunta textoPregunta: String, modelo modeloElegido: String) async {
        enviando = true
        respuestaEnCurso = ""
        defer {
            enviando = false
            consultandoDocumentos = false
        }

        var citas: [CitaDocumento] = []
        var promptParaModelo = textoPregunta
        var sinDocumentos = true

        if let col = coleccionSeleccionada, col.estado == "listo" {
            consultandoDocumentos = true
            do {
                let consulta = try await cliente.consultarDocumentos(
                    id: col.id,
                    entrada: EntradaConsultarDocumentos(consulta: String(textoPregunta.prefix(500)), k: kFragmentos)
                )
                consultandoDocumentos = false
                if consulta.estado == "error" {
                    let motivo = Self.mensaje(consulta.error) ?? TextosZona02a.t("zona02a.documentosalmacendocumentosswift.029")
                    if Self.esErrorServicio(consulta.error) {
                        avisoEmbedding = Self.textoEmbeddingNoDisponible(motivo: motivo)
                        // Requisito 4: la conversación sigue sin documentos.
                        sinDocumentos = true
                    } else {
                        errorEnvio = motivo
                        sinDocumentos = true
                    }
                } else {
                    avisoEmbedding = nil
                    if !consulta.errores.isEmpty {
                        erroresPorColeccion[col.id] = consulta.errores
                    }
                    let raices = col.rutas.compactMap { ValidadorCitasDocumentos.resolver($0) }
                    let permitidas = consulta.resultados.compactMap { frag -> String? in
                        guard let resuelta = ValidadorCitasDocumentos.resolver(frag.ruta),
                              raices.contains(where: { ValidadorCitasDocumentos.estaDentro(resuelta, de: $0) })
                        else { return nil }
                        return resuelta
                    }
                    archivosPorColeccion[col.id, default: []].formUnion(permitidas)
                    citas = consulta.resultados.enumerated().map { idx, frag in
                        CitaDocumento(coleccionID: col.id, indiceVisual: idx + 1, fragmento: frag)
                    }
                    if !consulta.resultados.isEmpty {
                        promptParaModelo = ConstructorContextoDocumentos.construirPrompt(
                            pregunta: textoPregunta, fragmentos: consulta.resultados, coleccion: col.nombre
                        )
                        sinDocumentos = false
                    }
                }
            } catch {
                consultandoDocumentos = false
                errorEnvio = Self.texto(error)
                sinDocumentos = true
            }
        }

        do {
            if let gestorServicio {
                try await asegurarServicio(gestorServicio, modelo: modeloElegido)
            }
            try Task.checkCancellation()
            let historialPrevio = mensajes.dropLast().map {
                MensajeSolicitudVLM(rol: $0.rol == .usuario ? .usuario : .modelo, texto: $0.texto)
            }
            let solicitud = SolicitudChatVLM(
                mensajes: historialPrevio + [MensajeSolicitudVLM(rol: .usuario, texto: promptParaModelo)],
                razonamiento: .off,
                perfil: perfilActivo
            )
            var fin: FinRespuestaChatVLM?
            for try await evento in transporte.responder(solicitud) {
                switch evento {
                case let .texto(trozo): respuestaEnCurso += trozo
                case let .fin(cierre): fin = cierre
                case let .error(mensaje): throw ErrorChatVLM.detalle(mensaje)
                case .razonamiento, .metricas, .llamadaHerramienta, .resultadoHerramienta: break
                }
            }
            try Task.checkCancellation()
            let textoFinal = (fin?.texto ?? respuestaEnCurso).trimmingCharacters(in: .whitespacesAndNewlines)
            if !textoFinal.isEmpty {
                mensajes.append(MensajeDocumento(
                    rol: .modelo, texto: textoFinal, citas: citas,
                    sinDocumentos: sinDocumentos, modelo: fin?.modelo ?? modeloElegido
                ))
            }
            respuestaEnCurso = ""
        } catch is CancellationError {
            let parcial = respuestaEnCurso.trimmingCharacters(in: .whitespacesAndNewlines)
            if !parcial.isEmpty {
                mensajes.append(MensajeDocumento(
                    rol: .modelo, texto: parcial, citas: citas,
                    sinDocumentos: sinDocumentos, modelo: modeloElegido
                ))
            }
            respuestaEnCurso = ""
        } catch let error as ErrorChatVLM {
            errorEnvio = Self.textoChat(error)
            respuestaEnCurso = ""
        } catch {
            errorEnvio = Self.texto(error)
            respuestaEnCurso = ""
        }
    }

    private func asegurarServicio(_ gestor: any ServicioModeloVLM, modelo solicitado: String) async throws {
        var actual = try await gestor.estadoServicio()
        if actual.estado == "aplazado" {
            throw ErrorChatVLM.aplazado(actual.aplazadoMotivo ?? TextosZona02a.t("zona02a.documentosalmacendocumentosswift.030"))
        }
        if actual.estado == "activo", actual.modelo != solicitado {
            _ = try await gestor.pararServicio()
            actual = try await gestor.estadoServicio()
        }
        if actual.estado != "activo" {
            actual = try await gestor.iniciarServicio(modelo: solicitado)
        }
        guard actual.activoYSeguro else {
            if actual.errorCodigo == "ocupado" { throw ErrorChatVLM.ocupado }
            throw ErrorChatVLM.respuestaNoValida
        }
    }

    // MARK: - Acciones de citas

    func abrirCita(_ cita: CitaDocumento) {
        if cita.esWeb {
            guard let url = urlWebAutorizada(para: cita) else { rechazarCita(cita); return }
            if !abridorArchivo(url) {
                errorEnvio = TextosZona02a.t("zona02a.documentosalmacendocumentosswift.031", String(describing: (url.absoluteString)))
            }
            return
        }
        guard let url = urlAutorizada(para: cita) else { rechazarCita(cita); return }
        if !abridorArchivo(url) {
            errorEnvio = TextosZona02a.t("zona02a.documentosalmacendocumentosswift.032", String(describing: (cita.archivo)))
        }
    }

    func revelarCitaEnFinder(_ cita: CitaDocumento) {
        guard !cita.esWeb else {
            establecerAviso(TextosZona02a.t("zona02a.documentosalmacendocumentosswift.033"), esError: false)
            return
        }
        guard let url = urlAutorizada(para: cita) else { rechazarCita(cita); return }
        reveladorFinder(url)
    }

    /// La URL debe pertenecer a la colección que devolvió la cita y seguir siendo http/https.
    private func urlWebAutorizada(para cita: CitaDocumento) -> URL? {
        guard let texto = cita.url,
              let id = cita.coleccionID,
              let coleccion = colecciones.first(where: { $0.id == id }),
              let normal = ValidadorURLDocumentos.validar(texto).url,
              coleccion.urls.contains(where: { ValidadorURLDocumentos.equivalentes($0, normal) }),
              let destino = URL(string: normal),
              let esquema = destino.scheme?.lowercased(),
              esquema == "http" || esquema == "https" else { return nil }
        return destino
    }

    private func urlAutorizada(para cita: CitaDocumento) -> URL? {
        guard let id = cita.coleccionID,
              let coleccion = colecciones.first(where: { $0.id == id }) else { return nil }
        let raices = coleccion.rutas.compactMap { ValidadorCitasDocumentos.resolver($0) }
        return ValidadorCitasDocumentos.urlAutorizada(
            cita, archivos: archivosPorColeccion[id] ?? [], raices: raices)
    }

    private func rechazarCita(_ cita: CitaDocumento) {
        let aviso = TextosZona02a.t("zona02a.documentosalmacendocumentosswift.034", String(describing: (cita.archivo)))
        errorEnvio = aviso
        establecerAviso(aviso, esError: true)
    }

#if !BRIDA_SIN_CAPTURAS
    // MARK: - Semilla de capturas (sin tocar el almacén real ni :8737)

    /// Ruta temporal de las capturas: sin literales de /tmp en el código.
    private static func rutaTemporalCaptura(_ subruta: String) -> String {
        (NSTemporaryDirectory() as NSString).appendingPathComponent(subruta)
    }

    func aplicarSemillaCaptura(_ escenario: String, rutaArchivoPrueba: String? = nil) {
        cargado = true
        modelosCargados = true
        modelosDisponibles = [
            OpcionModeloDocumentos(id: "qwen4-35b-a3b", nombre: "Qwen 4 35B A3B"),
        ]
        modelosInventario = modelosDisponibles
        modelo = "qwen4-35b-a3b"
        avisoOperacion = nil
        avisoEmbedding = nil
        errorEnvio = nil
        mensajes = []
        progresoPorColeccion = [:]
        erroresPorColeccion = [:]
        fuentesPorColeccion = [:]
        vigilanciaPorColeccion = [:]
        archivosPorColeccion = [:]

        // Rutas de muestra para las capturas: ninguna existe en un Mac real.
        let volumenes = "/Volumes"
        let cuentas = "/Users"
        switch escenario {
        case "vacio":
            faseLista = .listo
            colecciones = []
            coleccionSeleccionadaID = nil

        case "sin_busqueda":
            faseLista = .listo
            colecciones = []
            coleccionSeleccionadaID = nil
            espera.entrada = EntradaCrearDocumentos(rutas: ["\(cuentas)/prueba/Documentos/notas.md"], nombre: nil)

        case "a20":
            faseLista = .listo
            // Se usa una ruta neutral que conserva el estado visual (siete
            // colecciones «Origen ausente/Falta», sin selección) y el mismo último
            // componente del nombre (`informe.pdf`).
            let rutaA20 = "\(volumenes)/brida-prueba-desconectado/origen/informe.pdf"
            let nombreA20 = URL(fileURLWithPath: rutaA20).lastPathComponent
            colecciones = (1...7).map { i in
                ColeccionDocumentos(
                    id: "col-a20-\(i)", nombre: nombreA20, estado: "listo",
                    rutas: [rutaA20],
                    archivos: ConteoArchivosDocumentos(total: 1, indexados: 1, conError: 0, fragmentos: 1)
                )
            }
            coleccionSeleccionadaID = nil
            for col in colecciones {
                vigilanciaPorColeccion[col.id] = VigilanciaDocumentos(
                    activa: true, intervaloS: 300, estado: "falta",
                    faltan: [rutaA20]
                )
                fuentesPorColeccion[col.id] = [
                    FuenteColeccionEstado(ruta: rutaA20, esWeb: false, estado: .falta),
                ]
            }

        case "sin_modelo":
            faseLista = .listo
            modelosDisponibles = []
            modelosInventario = []
            modelo = nil
            let col = ColeccionDocumentos(
                id: "col-sm1", nombre: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.080"), estado: "listo",
                rutas: ["\(cuentas)/prueba/Documentos/notas.md"],
                archivos: ConteoArchivosDocumentos(total: 1, indexados: 1, conError: 0, fragmentos: 4)
            )
            colecciones = [col]
            coleccionSeleccionadaID = col.id
            fuentesPorColeccion[col.id] = [
                FuenteColeccionEstado(ruta: "\(cuentas)/prueba/Documentos/notas.md", esWeb: false, estado: .lista),
            ]

        case "fuentes_mixtas":
            faseLista = .listo
            let rutaLocal = "\(cuentas)/prueba/Documentos/guia-brida.md"
            let rutaSinRespuesta = "\(volumenes)/red-sin-responder/archivo/notas.pdf"
            let rutaDesmontada = "\(volumenes)/disco-desmontado/antiguo/borrador.md"
            let colMixta = ColeccionDocumentos(
                id: "col-mix1", nombre: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.035"), estado: "listo",
                rutas: [rutaLocal, rutaSinRespuesta, rutaDesmontada],
                archivos: ConteoArchivosDocumentos(total: 3, indexados: 3, conError: 0, fragmentos: 14)
            )
            vigilanciaPorColeccion[colMixta.id] = VigilanciaDocumentos(
                activa: true, intervaloS: 300, ultima: 1796671171,
                estado: "ok",
                sinRespuesta: [rutaSinRespuesta],
                faltan: [rutaDesmontada]
            )
            let rutaAusente = "\(volumenes)/disco-desmontado/origen/informe.pdf"
            let colAusente = ColeccionDocumentos(
                id: "col-aus1", nombre: URL(fileURLWithPath: rutaAusente).lastPathComponent, estado: "listo",
                rutas: [rutaAusente],
                archivos: ConteoArchivosDocumentos(total: 1, indexados: 1, conError: 0, fragmentos: 1)
            )
            vigilanciaPorColeccion[colAusente.id] = VigilanciaDocumentos(
                activa: true, intervaloS: 300, ultima: 1796671171,
                estado: "falta",
                faltan: [rutaAusente]
            )
            let colWeb = ColeccionDocumentos(
                id: "col-web2", nombre: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.076"), estado: "listo",
                urls: ["https://docs.swift.org/swift-book/"],
                archivos: ConteoArchivosDocumentos(total: 1, indexados: 1, conError: 0, fragmentos: 6)
            )
            colecciones = [colMixta, colAusente, colWeb]
            coleccionSeleccionadaID = colMixta.id
            fuentesPorColeccion[colMixta.id] = [
                FuenteColeccionEstado(ruta: rutaLocal, esWeb: false, estado: .lista),
                FuenteColeccionEstado(ruta: rutaSinRespuesta, esWeb: false, estado: .inaccesible),
                FuenteColeccionEstado(ruta: rutaDesmontada, esWeb: false, estado: .falta),
            ]
            fuentesPorColeccion[colAusente.id] = [
                FuenteColeccionEstado(ruta: rutaAusente, esWeb: false, estado: .falta),
            ]
            fuentesPorColeccion[colWeb.id] = [
                FuenteColeccionEstado(ruta: "https://docs.swift.org/swift-book/", esWeb: true, estado: .web),
            ]
            let cita = CitaDocumento(
                coleccionID: colMixta.id, indiceVisual: 1,
                fragmento: FragmentoDocumento(
                    archivo: "guia-brida.md", ruta: rutaLocal,
                    tipo: "md", pagina: nil, linea: 12, indice: 0,
                    fragmento: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.036"),
                    puntuacion: 0.93, title: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.037")
                )
            )
            mensajes = [
                MensajeDocumento(rol: .usuario, texto: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.038")),
                MensajeDocumento(
                    rol: .modelo,
                    texto: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.039"),
                    citas: [cita], sinDocumentos: false, modelo: "Qwen 4 35B A3B"
                ),
            ]

        case "indexando":
            faseLista = .listo
            let col = ColeccionDocumentos(
                id: "col-idx1", nombre: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.040"), estado: "indexando",
                rutas: [Self.rutaTemporalCaptura("brida-prueba/manuales")],
                archivos: ConteoArchivosDocumentos(total: 12, indexados: 7, conError: 1, fragmentos: 48)
            )
            colecciones = [col]
            coleccionSeleccionadaID = col.id
            fuentesPorColeccion[col.id] = [
                FuenteColeccionEstado(ruta: Self.rutaTemporalCaptura("brida-prueba/manuales"), esWeb: false, estado: .lista),
            ]
            progresoPorColeccion[col.id] = ProgresoDocumentos(hechos: 7, total: 12)
            erroresPorColeccion[col.id] = [
                ErrorArchivoDocumentos(ruta: Self.rutaTemporalCaptura("brida-prueba/manuales/escaneo.pdf"),
                                       codigo: "vacio",
                                       mensaje: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.041")),
            ]

        case "cargando":
            faseLista = .cargando
            avisoEmbedding = nil
            colecciones = []
            coleccionSeleccionadaID = nil

        case "error_envio":
            faseLista = .listo
            let col = ColeccionDocumentos(
                id: "col-ee1", nombre: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.042"), estado: "listo",
                rutas: [Self.rutaTemporalCaptura("brida-prueba/notas")],
                archivos: ConteoArchivosDocumentos(total: 1, indexados: 1, conError: 0, fragmentos: 3)
            )
            colecciones = [col]
            coleccionSeleccionadaID = col.id
            fuentesPorColeccion[col.id] = [
                FuenteColeccionEstado(ruta: Self.rutaTemporalCaptura("brida-prueba/notas"), esWeb: false, estado: .lista),
            ]
            // El modelo activo del servicio se descartó: no está en el inventario.
            errorEnvio = TextosZona02a.t("zona02a.documentosalmacendocumentosswift.043")

        case "error":
            faseLista = .error(TextosZona02a.t("zona02a.documentosalmacendocumentosswift.044"))
            colecciones = []
            coleccionSeleccionadaID = nil

        case "sin_embedding":
            faseLista = .listo
            let col = ColeccionDocumentos(
                id: "col-emb1", nombre: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.077"), estado: "listo",
                rutas: [Self.rutaTemporalCaptura("brida-prueba/notas")],
                archivos: ConteoArchivosDocumentos(total: 4, indexados: 4, conError: 0, fragmentos: 18)
            )
            colecciones = [col]
            coleccionSeleccionadaID = col.id
            fuentesPorColeccion[col.id] = [
                FuenteColeccionEstado(ruta: Self.rutaTemporalCaptura("brida-prueba/notas"), esWeb: false, estado: .lista),
            ]
            avisoEmbedding = Self.textoEmbeddingNoDisponible(
                motivo: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.045")
            )
            mensajes = [
                MensajeDocumento(rol: .usuario, texto: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.046")),
                MensajeDocumento(
                    rol: .modelo,
                    texto: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.047"),
                    citas: [], sinDocumentos: true, modelo: "qwen4-35b-a3b"
                ),
            ]

        case "url":
            faseLista = .listo
            let pagina = "https://ejemplo.com/guia-de-uso"
            let col = ColeccionDocumentos(
                id: "col-web1", nombre: "ejemplo.com", estado: "listo",
                urls: [pagina],
                archivos: ConteoArchivosDocumentos(total: 1, indexados: 1, conError: 0, fragmentos: 6)
            )
            colecciones = [col]
            coleccionSeleccionadaID = col.id
            archivosPorColeccion[col.id] = []
            fuentesPorColeccion[col.id] = [
                FuenteColeccionEstado(ruta: pagina, esWeb: true, estado: .web),
            ]
            let citaWeb = CitaDocumento(
                coleccionID: col.id, indiceVisual: 1,
                fragmento: FragmentoDocumento(
                    archivo: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.048"), ruta: pagina, url: pagina, tipo: "html",
                    pagina: nil, linea: nil, indice: 0,
                    fragmento: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.049"),
                    puntuacion: 0.9, title: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.078")
                )
            )
            mensajes = [
                MensajeDocumento(rol: .usuario, texto: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.050")),
                MensajeDocumento(
                    rol: .modelo,
                    texto: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.051"),
                    citas: [citaWeb], sinDocumentos: false, modelo: "qwen4-35b-a3b"
                ),
            ]

        case "casa":
            faseLista = .listo
            func texto(_ clave: String) -> String { TextosZona02a.t("documentos.demo.\(clave)") }
            let carpeta = Self.rutaTemporalCaptura(texto("coleccion"))
            let col = ColeccionDocumentos(
                id: "col-casa", nombre: texto("coleccion"), estado: "listo", rutas: [carpeta],
                archivos: ConteoArchivosDocumentos(total: 24, indexados: 24, conError: 0, fragmentos: 186)
            )
            colecciones = [col]
            coleccionSeleccionadaID = col.id
            archivosPorColeccion[col.id] = []
            fuentesPorColeccion[col.id] = [FuenteColeccionEstado(ruta: carpeta, esWeb: false, estado: .lista)]
            let citas = [("garantia", "cita1", 12), ("factura", "cita2", 3)].enumerated().map { indice, dato in
                let (archivo, cita, linea) = dato
                return CitaDocumento(coleccionID: col.id, indiceVisual: indice + 1, fragmento: FragmentoDocumento(
                    archivo: texto(archivo), ruta: "\(carpeta)/\(texto(archivo))", tipo: "md", pagina: nil, linea: linea,
                    indice: indice, fragmento: texto(cita), puntuacion: 0.9, title: texto("coleccion")))
            }
            mensajes = [
                MensajeDocumento(rol: .usuario, texto: texto("pregunta")),
                MensajeDocumento(rol: .modelo, texto: texto("respuesta"), citas: citas, sinDocumentos: false, modelo: "qwen4-35b-a3b"),
            ]

        case "conversacion", "cita-valida", "cita-rechazada":
            faseLista = .listo
            let rutaGuia = rutaArchivoPrueba ?? Self.rutaTemporalCaptura("brida-documentos/guia-almacen.md")
            let carpeta = URL(fileURLWithPath: rutaGuia).deletingLastPathComponent().path
            let rutaNotas = URL(fileURLWithPath: carpeta).appendingPathComponent("politica-local.txt").path
            let col = ColeccionDocumentos(
                id: "col-demo", nombre: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.052"), estado: "listo",
                rutas: [carpeta],
                archivos: ConteoArchivosDocumentos(total: 3, indexados: 2, conError: 1, fragmentos: 11)
            )
            colecciones = [col]
            coleccionSeleccionadaID = col.id
            archivosPorColeccion[col.id] = Set([rutaGuia, rutaNotas].compactMap {
                ValidadorCitasDocumentos.resolver($0)
            })
            fuentesPorColeccion[col.id] = [
                FuenteColeccionEstado(ruta: carpeta, esWeb: false, estado: .lista),
            ]
            erroresPorColeccion[col.id] = [
                ErrorArchivoDocumentos(ruta: URL(fileURLWithPath: carpeta).appendingPathComponent("sin-texto.pdf").path,
                                       codigo: "vacio",
                                       mensaje: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.053")),
            ]
            let cita1 = CitaDocumento(
                coleccionID: col.id,
                indiceVisual: 1,
                fragmento: FragmentoDocumento(
                    archivo: URL(fileURLWithPath: rutaGuia).lastPathComponent,
                    ruta: rutaGuia, tipo: "md", pagina: nil, linea: 8, indice: 0,
                    fragmento: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.054"),
                    puntuacion: 0.91, title: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.055")
                )
            )
            let cita2 = CitaDocumento(
                coleccionID: col.id,
                indiceVisual: 2,
                fragmento: FragmentoDocumento(
                    archivo: "politica-local.txt",
                    ruta: rutaNotas, tipo: "txt", pagina: nil, linea: 3, indice: 1,
                    fragmento: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.056"),
                    puntuacion: 0.84, title: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.057")
                )
            )
            var citas = [cita1, cita2]
            var textoRespuesta = TextosZona02a.t("zona02a.documentosalmacendocumentosswift.058")
            if escenario == "cita-rechazada" {
                let rutaAjena = Self.rutaTemporalCaptura("brida-documentos-ajeno/fuera-coleccion.txt")
                let citaAjena = CitaDocumento(
                    coleccionID: col.id,
                    indiceVisual: 3,
                    fragmento: FragmentoDocumento(
                        archivo: "fuera-coleccion.txt", ruta: rutaAjena, tipo: "txt",
                        pagina: nil, linea: 1, indice: 2,
                        fragmento: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.059"),
                        puntuacion: 0.61, title: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.060")
                    )
                )
                citas.append(citaAjena)
                textoRespuesta += TextosZona02a.t("documentos.cita-bloqueada")
            }
            mensajes = [
                MensajeDocumento(rol: .usuario, texto: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.061")),
                MensajeDocumento(
                    rol: .modelo, texto: textoRespuesta,
                    citas: citas, sinDocumentos: false, modelo: "qwen4-35b-a3b"
                ),
            ]
            if escenario == "cita-rechazada", let ajena = citas.last {
                abrirCita(ajena)
            }

        default:
            faseLista = .listo
        }
    }
#endif

    // MARK: - Helpers de mensajes

    private func establecerAviso(_ texto: String, esError: Bool) {
        avisoOperacion = texto
        avisoOperacionEsError = esError
    }

    /// Misma lista de rutas, sin importar el orden ni una barra final.
    private static func mismasRutas(_ actuales: [String], _ pedidas: [String]) -> Bool {
        guard !actuales.isEmpty, !pedidas.isEmpty else { return false }
        let normalizar = { (rutas: [String]) in
            Set(rutas.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        }
        return normalizar(actuales) == normalizar(pedidas)
    }

    private static func esErrorServicio(_ error: ErrorContrato) -> Bool {
        codigo(error) == "servicio"
    }

    private static func codigo(_ error: ErrorContrato) -> String? {
        if case let .fallo(codigo, _) = error { codigo } else { nil }
    }

    private static func mensaje(_ error: ErrorContrato) -> String? {
        if case let .fallo(_, texto) = error { return texto }
        return nil
    }

    private static func textoEmbeddingNoDisponible(motivo: String) -> String {
        TextosZona02a.t("zona02a.documentosalmacendocumentosswift.062", String(describing: (motivo)))
    }

    private static func textoChat(_ error: ErrorChatVLM) -> String {
        switch error {
        case let .detalle(m): m
        case let .aplazado(m): TextosZona02a.t("zona02a.documentosalmacendocumentosswift.079", String(describing: (m)))
        case .ocupado: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.063")
        default: TextosZona02a.t("zona02a.documentosalmacendocumentosswift.064")
        }
    }

    private static func texto(_ error: Error) -> String {
        if let backend = error as? ErrorBackend {
            switch backend {
            case let .fallo(_, mensaje): return mensaje
            case .datosNoValidos: return TextosZona02a.t("zona02a.documentosalmacendocumentosswift.065")
            case .confirmacionInvalida: return TextosZona02a.t("zona02a.documentosalmacendocumentosswift.066")
            }
        }
        if let runner = error as? RunnerError, case .tiempoAgotado = runner {
            return TextosZona02a.t("zona02a.documentosalmacendocumentosswift.067")
        }
        return TextosZona02a.t("zona02a.documentosalmacendocumentosswift.068")
    }
}

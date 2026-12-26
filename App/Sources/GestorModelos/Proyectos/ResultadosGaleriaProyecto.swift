//
//  ResultadosGaleriaProyecto.swift — salidas de la Galería dentro de Proyectos
//
//  Lectura de solo lectura de las cinco modalidades, fuera del hilo principal
//  y con búsqueda diferida. Proyectos guarda solo referencias «<tipo>/<job>»:
//  abrir una salida o reutilizarla en el Estudio pide la ficha completa a la
//  Galería y nunca copia rutas, recetas ni archivos al proyecto.
//

import Foundation
import GestorModelosCore
import Observation

/// Una salida de la Galería que un proyecto puede enlazar, abrir o reutilizar.
/// La búsqueda usa `busqueda`, ya plegada a minúsculas y sin tildes.
nonisolated struct ResultadoGaleriaProyecto: Identifiable, Equatable, Sendable {
    let tipo: String
    let jobId: String
    let modeloId: String?
    let fecha: String?
    let fechaTexto: String?
    /// Nombre propio cuando la receta local no guarda modelo (voz, 3D).
    let nombreReceta: String?
    /// La imagen que la representa, si la tiene.
    let imagen: String?
    let busqueda: String

    var referencia: String { "\(tipo)/\(jobId)" }
    var id: String { referencia }

    init(tipo: String, jobId: String, modeloId: String?, fecha: String?, fechaTexto: String?,
         nombreReceta: String? = nil, imagen: String? = nil) {
        self.tipo = tipo
        self.jobId = jobId
        self.modeloId = modeloId
        self.fecha = fecha
        self.fechaTexto = fechaTexto
        self.nombreReceta = nombreReceta
        self.imagen = imagen
        self.busqueda = ResultadosGaleriaProyectos.normalizar(
            [tipo, jobId, modeloId ?? "", fecha ?? "", fechaTexto ?? "", nombreReceta ?? ""]
                .joined(separator: " "))
    }

}

/// Lectura y filtro puros: no tocan la interfaz ni el almacén de proyectos.
nonisolated enum ResultadosGaleriaProyectos {
    static func normalizar(_ texto: String) -> String {
        texto.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "es"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Todas las salidas completas de las cinco modalidades, de la más reciente
    /// a la más antigua. Una carpeta sin salida legible no entra. Nunca lanza:
    /// una raíz ausente devuelve una lista vacía y el almacén lo explica aparte.
    static func leer(raiz: URL = GaleriaGeneraciones.raiz) -> [ResultadoGaleriaProyecto] {
        var resultados: [ResultadoGaleriaProyecto] = []
        resultados += GaleriaGeneraciones.leer(raiz: raiz, modalidad: "imagen").map {
            ResultadoGaleriaProyecto(tipo: "imagen", jobId: $0.id,
                                     modeloId: $0.receta.modelo?.id,
                                     fecha: $0.receta.terminada,
                                     fechaTexto: $0.fechaTexto, imagen: $0.imagen.path)
        }
        resultados += GaleriaGeneraciones.leer(raiz: raiz, modalidad: "musica").map {
            ResultadoGaleriaProyecto(tipo: "musica", jobId: $0.id,
                                     modeloId: $0.receta.modelo?.id,
                                     fecha: $0.receta.terminada,
                                     fechaTexto: $0.fechaTexto)
        }
        resultados += GaleriaGeneracionesVideo.leer(raiz: raiz).map {
            ResultadoGaleriaProyecto(tipo: "video", jobId: $0.id,
                                     modeloId: $0.receta.modelo?.id,
                                     fecha: $0.receta.terminada,
                                     fechaTexto: $0.fechaTexto, imagen: $0.poster?.path)
        }
        resultados += GaleriaGeneracionesVoz.leer(raiz: raiz).map {
            ResultadoGaleriaProyecto(tipo: "voz", jobId: $0.id,
                                     modeloId: nil,
                                     fecha: $0.receta.terminada,
                                     fechaTexto: $0.fechaTexto,
                                     nombreReceta: $0.modoTexto)
        }
        resultados += GaleriaGeneraciones3D.leer(raiz: raiz).map {
            ResultadoGaleriaProyecto(tipo: "3d", jobId: $0.id,
                                     modeloId: nil,
                                     fecha: $0.receta.terminada,
                                     fechaTexto: $0.fechaTexto,
                                     nombreReceta: $0.receta.plantilla?.id)
        }
        return resultados.sorted { izquierda, derecha in
            let fechaIzquierda = izquierda.fecha ?? ""
            let fechaDerecha = derecha.fecha ?? ""
            if fechaIzquierda != fechaDerecha { return fechaIzquierda > fechaDerecha }
            return izquierda.referencia < derecha.referencia
        }
    }

    /// Filtro por palabras: cada término debe aparecer en la salida o en el
    /// nombre visible del modelo. Sin consulta devuelve la lista completa y no
    /// recorta el número de resultados.
    static func filtrar(_ resultados: [ResultadoGaleriaProyecto], consulta: String,
                        nombresCatalogo: [String: String] = [:]) -> [ResultadoGaleriaProyecto] {
        let terminos = normalizar(consulta).split(whereSeparator: \.isWhitespace)
        guard !terminos.isEmpty else { return resultados }
        return resultados.filter { resultado in
            var pajar = resultado.busqueda
            if let modelo = resultado.modeloId, let nombre = nombresCatalogo[modelo], !nombre.isEmpty {
                pajar += " " + normalizar(nombre)
            }
            return terminos.allSatisfy { pajar.contains($0) }
        }
    }

    /// Título humano de una salida; el tipo nunca sustituye al modelo.
    @MainActor
    static func titulo(_ resultado: ResultadoGaleriaProyecto, nombresCatalogo: [String: String]) -> String {
        if let legible = TextosGaleria.nombreLegible(
            modeloId: resultado.modeloId,
            nombreCatalogo: resultado.modeloId.flatMap { nombresCatalogo[$0] }) {
            return legible
        }
        if let propio = resultado.nombreReceta?.trimmingCharacters(in: .whitespacesAndNewlines),
           !propio.isEmpty {
            return propio
        }
        return TextosZona02b.texto("zona02b.proyectosresultadosgaleriaproyec.001", [String(describing: (TextosGaleria.subtituloTipo(resultado.tipo)))])
    }
}

/// Estado del panel de resultados: carga diferida, búsqueda con retardo corto
/// y ficha completa bajo demanda para «Abrir en Galería» y «Usar en Estudio».
@Observable
@MainActor
final class AlmacenResultadosProyecto {
    private let cliente: BackendCliente
    @ObservationIgnored @RutaDeBrida private var raiz: URL

    private(set) var resultados: [ResultadoGaleriaProyecto] = []
    private(set) var filtrados: [ResultadoGaleriaProyecto] = []
    /// Aún no se ha leído nunca. Una relectura conserva a la vista lo anterior.
    private(set) var cargando = true
    private(set) var errorTexto: String?
    /// Último fallo de una acción concreta (abrir o usar), para el aviso del proyecto.
    private(set) var errorAccion: String?
    var consulta = ""

    private var generacion = 0
    private var generacionFiltro = 0
    private var tareaFiltro: Task<Void, Never>?
    private var fichas: [String: ElementoGaleria] = [:]

    init(cliente: BackendCliente = BackendCliente(), raiz: URL = GaleriaGeneraciones.raiz) {
        self.cliente = cliente
        _raiz = RutaDeBrida(raiz)
    }

    /// Pinta el recuento sin haber leído todavía.
    var total: Int { resultados.count }
    var filtrando: Bool { !consulta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func cargar(nombresCatalogo: [String: String] = [:]) async {
        generacion += 1
        let actual = generacion
        // Una lectura nueva invalida cualquier filtro en vuelo y se aplica con
        // la consulta vigente, no con la que había al teclear.
        generacionFiltro += 1
        tareaFiltro?.cancel()
        tareaFiltro = nil
        errorTexto = nil
        let raiz = self.raiz
        let leidos = await Task.detached(priority: .userInitiated) {
            ResultadosGaleriaProyectos.leer(raiz: raiz)
        }.value
        guard actual == generacion else { return }
        resultados = leidos
        filtrados = ResultadosGaleriaProyectos.filtrar(leidos, consulta: consulta,
                                                       nombresCatalogo: nombresCatalogo)
        cargando = false
        if !FileManager.default.fileExists(atPath: raiz.path) {
            errorTexto = TextosZona02b.texto("zona02b.proyectosresultadosgaleriaproyec.002")
        }
    }

    /// La búsqueda se resuelve después de una pausa corta y fuera del hilo
    /// principal: teclear nunca recorre ni repinta toda la lista en cada tecla.
    func actualizarConsulta(_ nueva: String, nombresCatalogo: [String: String] = [:]) {
        consulta = nueva
        generacionFiltro += 1
        let actual = generacionFiltro
        tareaFiltro?.cancel()
        let base = resultados
        let texto = nueva
        if texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            filtrados = base
            return
        }
        tareaFiltro = Task { [weak self] in
            await self?.aplicarFiltro(texto, nombresCatalogo: nombresCatalogo,
                                      base: base, generacion: actual)
        }
    }

    /// Aplica la consulta y espera el resultado; la usan la interfaz y las
    /// pruebas para no depender de un plazo de espera.
    func aplicarConsultaAhora(_ nueva: String, nombresCatalogo: [String: String] = [:]) async {
        consulta = nueva
        generacionFiltro += 1
        let actual = generacionFiltro
        tareaFiltro?.cancel()
        let base = resultados
        if nueva.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            filtrados = base
            return
        }
        await aplicarFiltro(nueva, nombresCatalogo: nombresCatalogo,
                            base: base, generacion: actual)
    }

    private func aplicarFiltro(_ texto: String, nombresCatalogo: [String: String],
                               base: [ResultadoGaleriaProyecto], generacion actual: Int) async {
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        let salida = await Task.detached(priority: .userInitiated) {
            ResultadosGaleriaProyectos.filtrar(base, consulta: texto, nombresCatalogo: nombresCatalogo)
        }.value
        guard !Task.isCancelled,
              generacionFiltro == actual,
              consulta == texto else { return }
        filtrados = salida
    }

    func limpiarConsulta(nombresCatalogo: [String: String] = [:]) {
        actualizarConsulta("", nombresCatalogo: nombresCatalogo)
    }

    /// Ficha completa de una salida, con sus textos, para reutilizarla en el
    /// Estudio. La lista de Proyectos no guarda recetas: se piden aquí y se
    /// conservan solo mientras vive la sección.
    func elemento(jobId: String) async -> ElementoGaleria? {
        errorAccion = nil
        if let ficha = fichas[jobId] { return ficha }
        do {
            let respuesta = try await cliente.generacionesListar(
                ambito: "galeria", jobId: jobId, limite: 1, textos: true)
            guard let elemento = respuesta.elementos.first(where: { $0.jobId == jobId }) else {
                errorAccion = TextosZona02b.texto("zona02b.proyectosresultadosgaleriaproyec.003")
                return nil
            }
            fichas[jobId] = elemento
            return elemento
        } catch {
            errorAccion = TextosZona02b.texto("zona02b.proyectosresultadosgaleriaproyec.004")
            return nil
        }
    }
}

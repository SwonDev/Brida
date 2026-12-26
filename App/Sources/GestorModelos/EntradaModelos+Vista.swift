//
//  EntradaModelos+Vista.swift — enrutador de «soltar o pegar modelos»
//
//  Los eventos externos solo rellenan el asistente y esperan una acción
//  explícita. Arrastrar y pegar son gestos de la persona y pueden clasificar:
//    HF (enlace https)      → asistente existente (`asistir` → `planificar`)
//    Civitai (enlace https) → `planificar` directo (plan, sin `asistir`)
//    archivo o carpeta MLX → identificación `identificar`; no se copia ni se
//    mueve.
//
//  La consulta («¿está libre la app para el atajo?») vive aquí para que el
//  comando de «Pegar» y el monitor de ⌘V compartan el mismo criterio.
//

import AppKit
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

/// Atajo global no disponible cuando el foco está en un campo de texto o en el terminal: el
/// evento sigue siendo del control (mismo criterio que «Buscar en Brida»).
internal func consultaGlobalDisponible() -> Bool {
    guard let primera = NSApp.keyWindow?.firstResponder else { return true }
    return !(primera is any NSTextInputClient) && !(primera is NSTextField)
}

@MainActor
enum EntradaModelosEnrutador {
    enum Activador: Equatable { case eventoExterno, gestoUsuario }

    // MARK: - Lectura de los providers arrastrados

    /// Extrae los textos útiles de lo arrastrado. Orden: URL/archivo (ruta o
    /// enlace https), archivo prometido por la app (arrastre interno con UTI
    /// propio) y texto plano como último recurso.
    static func contenidosDesdeProviders(_ providers: [NSItemProvider],
                                         raiz: URL = raizArrastresTemporales) async -> [String] {
        var contenidos: [String] = []
        for provider in providers {
            if let url = await cargarURL(provider) {
                if url.isFileURL, url.host == nil {
                    contenidos.append(url.path)
                } else {
                    contenidos.append(url.absoluteString)
                }
                continue
            }
            // Un arrastre interno declara el archivo con su UTI (imagen, película,
            // audio, dato); no publica `public.file-url`, así que se pide en sitio
            // para no copiarlo a un temporal.
            if let url = await cargarArchivoEnSitio(provider, raiz: raiz) {
                contenidos.append(url.path)
                continue
            }
            if let texto = await cargarString(provider),
               !texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                contenidos.append(texto)
            }
        }
        return contenidos
    }

    /// Archivo que otro origen declara con su UTI (imagen, película, audio o
    /// dato). Se entrega el original cuando el sistema lo abre en sitio; si no,
    /// la copia que el sistema prepara se mueve a una carpeta propia, porque
    /// macOS la borra al volver del cierre. Una carpeta nunca se copia: se
    /// entrega tal cual si el sistema la abre en sitio y, si solo hay una copia
    /// temporal, se rechaza. Cada camino resume una sola vez.
    static func cargarArchivoEnSitio(_ provider: NSItemProvider,
                                     raiz: URL = raizArrastresTemporales) async -> URL? {
        for archivo in provider.registeredTypeIdentifiers {
            guard let tipo = UTType(archivo) else { continue }
            guard tipo.conforms(to: .image) || tipo.conforms(to: .movie)
                    || tipo.conforms(to: .audio) || tipo == .data || tipo == .item else { continue }
            // El manejador resuelve la copia antes de volver: el sistema borra
            // su archivo en cuanto el manejador retorna, no tras el salto al MainActor.
            let enSitio: URL? = await withCheckedContinuation { (cont: CheckedContinuation<URL?, Never>) in
                provider.loadInPlaceFileRepresentation(forTypeIdentifier: archivo) { url, abierto, _ in
                    cont.resume(returning: resolverEnSitio(url, abierto: abierto, raiz: raiz))
                }
            }
            if let enSitio { return enSitio }
            let copia: URL? = await withCheckedContinuation { (cont: CheckedContinuation<URL?, Never>) in
                provider.loadFileRepresentation(forTypeIdentifier: archivo) { url, _ in
                    // El archivo del cierre vive solo hasta que el cierre
                    // vuelve: se guarda antes de resumir. Un directorio no se
                    // copia: se clasifica antes de tocar el disco.
                    cont.resume(returning: url.flatMap { esArchivoRegular($0) ? guardarCopiaTemporal($0, raiz: raiz) : nil })
                }
            }
            if let copia {
                return copia
            }
        }
        return nil
    }

    /// Lo que el sistema entrega en sitio, resuelto dentro de su manejador: el
    /// original si lo abre, o una copia propia si no. Nil cuando no hay archivo
    /// vivo o la copia falla, y entonces el llamador pide la representación normal.
    nonisolated private static func resolverEnSitio(_ url: URL?, abierto: Bool, raiz: URL) -> URL? {
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return abierto ? url : guardarCopiaTemporal(url, raiz: raiz)
    }

    /// Raíz compartida por las instancias de esta versión. Va versionada
    /// («-v2») para que las instancias anteriores, que al arrancar borran
    /// «BridaArrastres» entera, nunca alcancen los arrastres de esta.
    nonisolated static var raizCompartidaArrastres: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("BridaArrastres-v2", isDirectory: true)
    }

    /// Raíz de la versión anterior, sin versionar. Solo se limpian sus
    /// carpetas de más de 24 h; nunca se borra entera.
    nonisolated static var raizAnteriorArrastres: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("BridaArrastres", isDirectory: true)
    }

    /// Carpeta de esta instancia: dentro de una sesión el archivo debe seguir
    /// disponible para el Estudio o la indexación, y ninguna otra instancia
    /// puede borrarlo.
    nonisolated static var raizArrastresTemporales: URL {
        raizCompartidaArrastres.appendingPathComponent(String(getpid()), isDirectory: true)
    }

    /// Antigüedad a partir de la cual una carpeta de arrastres se considera
    /// abandonada aunque su PID siga existiendo (reutilización de PID).
    nonisolated static let edadMaximaArrastres: TimeInterval = 24 * 60 * 60

    /// Al arrancar borra solo las subcarpetas huérfanas: las de un PID que ya
    /// no existe, y cualquiera con más de 24 h. Nunca toca la carpeta propia
    /// ni la de una instancia viva reciente.
    nonisolated static func limpiarArrastresHuerfanos(
        raiz: URL = raizCompartidaArrastres,
        propia: Int32 = getpid(),
        ahora: Date = Date(),
        procesoVivo: (Int32) -> Bool = procesoExiste
    ) {
        for carpeta in carpetasDe(raiz) {
            let pid = Int32(carpeta.lastPathComponent)
            if pid == propia { continue }
            let huerfana = pid.map { !procesoVivo($0) } ?? false
            if huerfana || edad(carpeta, ahora: ahora) > edadMaximaArrastres {
                try? FileManager.default.removeItem(at: carpeta)
            }
        }
    }

    /// Limpia la raíz de la versión anterior: solo las carpetas de más de 24 h.
    nonisolated static func limpiarRaizAnteriorArrastres(raiz: URL = raizAnteriorArrastres, ahora: Date = Date()) {
        for carpeta in carpetasDe(raiz) where edad(carpeta, ahora: ahora) > edadMaximaArrastres {
            try? FileManager.default.removeItem(at: carpeta)
        }
    }

    nonisolated private static func carpetasDe(_ raiz: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: raiz, includingPropertiesForKeys: [.contentModificationDateKey],
                                                      options: [.skipsHiddenFiles])) ?? []
    }

    nonisolated private static func edad(_ carpeta: URL, ahora: Date) -> TimeInterval {
        let modificada = (try? carpeta.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return ahora.timeIntervalSince(modificada ?? ahora)
    }

    /// `true` si el PID existe, aunque sea de otro usuario (EPERM).
    nonisolated static func procesoExiste(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// Mueve el archivo entregado por el sistema a una carpeta propia y única.
    /// Solo acepta archivos regulares y normaliza el nombre de destino.
    nonisolated private static func guardarCopiaTemporal(_ url: URL, raiz: URL) -> URL? {
        guard esArchivoRegular(url) else { return nil }
        let fm = FileManager.default
        let carpeta = raiz.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destino = carpeta.appendingPathComponent(nombreCopiaSeguro(url.lastPathComponent))
        do {
            try fm.createDirectory(at: carpeta, withIntermediateDirectories: true)
            try fm.moveItem(at: url, to: destino)
            return destino
        } catch {
            // Otro volumen: se copia en vez de mover.
            if (try? fm.copyItem(at: url, to: destino)) != nil { return destino }
            try? fm.removeItem(at: carpeta)
            return nil
        }
    }

    /// Nombre de la copia sin separadores ni componentes especiales. El destino
    /// ya vive en una carpeta UUID propia; esto evita cualquier ruta inesperada.
    nonisolated static func nombreCopiaSeguro(_ nombre: String) -> String {
        let limpio = nombre
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        guard !limpio.isEmpty, limpio != ".", limpio != ".." else { return "archivo" }
        return limpio
    }

    /// Un archivo regular; los directorios y los enlaces no se copian a la
    /// carpeta de arrastres.
    nonisolated static func esArchivoRegular(_ url: URL) -> Bool {
        guard let atributos = try? FileManager.default.attributesOfItem(atPath: url.path),
              let tipo = atributos[.type] as? FileAttributeType else { return false }
        return tipo == .typeRegular
    }

    /// Carga un objeto de un provider vía el puente de callbacks de Foundation.
    private static func cargarURL(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { (cont: CheckedContinuation<URL?, Never>) in
            _ = provider.loadObject(ofClass: URL.self) { obj, _ in cont.resume(returning: obj) }
        }
    }

    private static func cargarString(_ provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            _ = provider.loadObject(ofClass: String.self) { obj, _ in cont.resume(returning: obj) }
        }
    }

    // MARK: - Portapapeles

    /// Contenido útil del portapapeles: lo mismo que lo que se suelta, con
    /// el mismo clasificador. Nil si el portapapeles no trae texto ni ruta.
    static func contenidoPortapapeles() -> String? {
        let pb = NSPasteboard.general
        // Un archivo copiado en Finder trae su ruta en `fileURL`; se prefiere
        // a `string`, que solo trae el nombre y perdería el destino real.
        if let texto = pb.string(forType: .fileURL),
           !texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(string: texto)?.path ?? texto
        }
        if let texto = pb.string(forType: .string),
           !texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return texto
        }
        return nil
    }

    // MARK: - Enrutado

    /// Clasifica y enruta una sola entrada. Devuelve true si se aceptó.
    @discardableResult
    static func enrutar(
        _ texto: String, almacen: AlmacenApp, estado: EstadoSecciones,
        activador: Activador = .eventoExterno
    ) -> Bool {
        switch activador {
        case .eventoExterno:
            prepararEntradaExterna(texto, almacen: almacen, estado: estado)
            return true
        case .gestoUsuario:
            return enrutarContenidos([texto], almacen: almacen, estado: estado, activador: .gestoUsuario)
        }
    }

    /// Ruta secuencial: la primera entrada que se acepta manda; si ninguna se
    /// acepta, el rechazo de la primera se muestra en el asistente. Los eventos
    /// externos solo rellenan el asistente; el gesto debe declararse al llamar.
    @discardableResult
    static func enrutarContenidos(
        _ contenidos: [String], almacen: AlmacenApp, estado: EstadoSecciones,
        activador: Activador = .eventoExterno
    ) -> Bool {
        guard activador == .gestoUsuario else {
            guard let contenido = contenidos.first else { return false }
            prepararEntradaExterna(contenido, almacen: almacen, estado: estado)
            return true
        }
        var primerError: (texto: String, error: ErrorEntradaModelos)?
        for contenido in contenidos {
            switch EntradaModelos.analizar(contenido) {
            case .success(let destino):
                presentar(destino, texto: contenido, almacen: almacen, estado: estado)
                return true
            case .failure(let error):
                if primerError == nil { primerError = (contenido, error) }
            }
        }
        if let primerError {
            rechazar(primerError.error, texto: primerError.texto, almacen: almacen, estado: estado)
        }
        return false
    }

    /// Confirma un enlace recibido por evento solamente después del clic o de
    /// Retorno en el compositor. Devuelve true si consumió una entrada pendiente.
    @discardableResult
    static func consumirEntradaPendiente(almacen: AlmacenApp, estado: EstadoSecciones) -> Bool {
        guard almacen.asistente.entradaExternaPendiente else { return false }
        let texto = almacen.asistente.entrada
        almacen.asistente.entradaExternaPendiente = false
        _ = enrutarContenidos([texto], almacen: almacen, estado: estado, activador: .gestoUsuario)
        return true
    }

    private static func prepararEntradaExterna(_ texto: String, almacen: AlmacenApp, estado: EstadoSecciones) {
        almacen.limpiarEstadoAutopiloto()
        almacen.asistente.entrada = texto
        almacen.asistente.entradaExternaPendiente = true
        almacen.asistente.respuesta = nil
        almacen.asistente.plan = nil
        almacen.asistente.guardia = nil
        almacen.asistente.mensaje = nil
        almacen.asistente.fase = .inactivo
        estado.abrirAsistente(.ficha)
    }

    // MARK: - Acciones concretas

    /// Muestra la sección Asistente con el texto de entrada y, según el
    /// destino, dispara el flujo correcto.
    static func presentar(_ destino: DestinoEntradaModelos, texto: String, almacen: AlmacenApp, estado: EstadoSecciones) {
        almacen.limpiarEstadoAutopiloto()
        almacen.asistente.entrada = texto
        almacen.asistente.entradaExternaPendiente = false
        almacen.asistente.respuesta = nil
        almacen.asistente.plan = nil
        almacen.asistente.guardia = nil
        almacen.asistente.mensaje = nil
        estado.abrirAsistente(.ficha)

        switch destino {
        case .hfURL:
            almacen.asistente.fase = .inactivo
            Task { await almacen.consultarAsistente() }
        case .civitaiURL(let url):
            let modelo = EntradaModelos.modeloCivitai(de: url)
            almacen.asistente.fase = .consultando
            Task { await planificarCivitai(modelo: modelo, almacen: almacen) }
        case .archivoLocal(let url):
            almacen.asistente.fase = .inactivo
            Task { await almacen.identificar.iniciar(ruta: url.path) }
        case .carpetaMLX(let url):
            almacen.asistente.fase = .inactivo
            Task { await almacen.identificar.iniciar(ruta: url.path) }
        }
    }

    /// Rechazo visible: el asistente lo muestra con la causa.
    static func rechazar(_ error: ErrorEntradaModelos, texto: String, almacen: AlmacenApp, estado: EstadoSecciones) {
        almacen.limpiarEstadoAutopiloto()
        almacen.asistente.entrada = texto
        almacen.asistente.entradaExternaPendiente = false
        almacen.asistente.respuesta = nil
        almacen.asistente.plan = nil
        almacen.asistente.guardia = nil
        almacen.asistente.mensaje = nil
        almacen.asistente.fase = .error(error.motivo)
        estado.abrirAsistente(.ficha)
    }

    /// `planificar` directo para Civitai, sin llamada `asistir`: el asistente
    /// no se consulta.
    static func planificarCivitai(modelo: String?, almacen: AlmacenApp) async {
        guard let modelo else {
            almacen.asistente.fase = .error(TextosZona02a.t("zona02a.entradamodelosvistaswift.001"))
            return
        }
        let entrada = EntradaPlanCatalogo.civitai(modelo: modelo, version: nil, archivo: nil)
        do {
            let plan = try await almacen.cliente.planificar(entrada)
            almacen.asistente.plan = plan
            await almacen.preverMemoria(plan: plan)
            almacen.asistente.fase = .listo
        } catch {
            almacen.asistente.fase = .error(AlmacenApp.texto(error))
        }
    }

}

extension View {
    /// Arrastrar una tarjeta de catálogo fuera de la app entrega su enlace
    /// (HF o Civitai). Si la tarjeta no tiene enlace construible, no arrastra.
    @ViewBuilder
    func enlaceDeTarjeta(_ item: ItemCatalogo, proveedor: ProveedorCatalogo) -> some View {
        if let url = PresentacionCatalogo.enlace(item, proveedor: proveedor) {
            self.onDrag { NSItemProvider(object: url as NSURL) }
        } else {
            self
        }
    }
}

/// Monitoreo local del atajo de «Soltar o pegar un modelo» (por defecto ⌘V): consume
/// la pulsación y enruta el portapapeles, igual que el comando de «Pegar», pero solo
/// cuando ningún campo de texto tiene el foco (los campos conservan su propio pegado).
@MainActor
final class GestorPegarBrida {
    static let compartido = GestorPegarBrida()

    private var almacen: AlmacenApp?
    private var estado: EstadoSecciones?
    private var atajos: AlmacenAtajos?
    private var monitor: Any?

    func instalar(almacen: AlmacenApp, estado: EstadoSecciones, atajos: AlmacenAtajos) {
        self.almacen = almacen
        self.estado = estado
        self.atajos = atajos
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { evento in
            let dejarPasar = MainActor.assumeIsolated { GestorPegarBrida.compartido.manejar(evento) }
            return dejarPasar ? evento : nil
        }
    }

    func quitar() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        almacen = nil
        estado = nil
        atajos = nil
    }

    /// Devuelve `true` para dejar pasar el evento (campo de texto o atajo
    /// no relacionado), `false` para consumirlo y enrutarlo.
    private func manejar(_ evento: NSEvent) -> Bool {
        guard let atajos, atajos.combinacion(de: "archivo.pegar-modelo")?.coincide(con: evento) == true else {
            return true
        }
        guard consultaGlobalDisponible() else { return true }
        guard almacen != nil, estado != nil else { return true }
        guard let contenido = EntradaModelosEnrutador.contenidoPortapapeles() else { return true }
        Task { await EnrutadorSoltarBrida.compartido.soltar(contenidos: [contenido], zona: .ventana) }
        return false
    }
}

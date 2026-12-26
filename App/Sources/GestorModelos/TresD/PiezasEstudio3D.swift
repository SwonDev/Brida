//
//  PiezasEstudio3D.swift — «Construir con piezas»: lo que se pide, los pasos dados y la versión que se ve
//
//  El trabajo es el mismo de la pestaña 3D (`AlmacenEstudio3D.trabajo`): se cancela, espera memoria y se guarda como los demás.
//  Aquí vive lo propio. Un cambio es otra construcción que parte de la versión que se ve; la anterior sigue ahí, como un paso.
//

import AppKit
import GestorModelosCore
import ImageIO
import Observation
import UniformTypeIdentifiers

/// Cómo se hace el objeto: a partir de una imagen de golpe, o por piezas con un modelo de texto.
enum Modo3D: String, CaseIterable, Sendable {
    case piezas, imagen
}

/// Lo que se pidió una vez y lo que salió.
struct PasoPiezas: Identifiable, Equatable {
    let texto: String
    var trabajo: Trabajo3DState
    var id: String { trabajo.jobId }
}

@Observable
@MainActor
final class FormularioPiezas {
    static let maximoImagenes = EntradaPiezas.roles.count
    static let vueltasPorDefecto = 5
    static let minutosPorDefecto = 8

    var texto = ""
    /// `nil`: lo elige Brida.
    var modeloId: String?
    var imagenes: [EntradaImagenEstudio] = []
    var vueltas = FormularioPiezas.vueltasPorDefecto
    var minutos = FormularioPiezas.minutosPorDefecto
    /// Lo pedido hasta ahora sobre este objeto, lo último al final.
    var pasos: [PasoPiezas] = []
    /// La versión que se mira. `nil`: la mejor.
    var versionVista: Int?
    var exportando: FormatoPiezas?
    var eligiendo = false
    /// Lo que falló con una imagen: sale junto a las imágenes.
    var error: String?
    /// Lo que falló con el objeto (guardarlo, abrirlo, elegir otra versión): sale junto a sus botones.
    var errorObjeto: String?

    var pedido: String { texto.trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension AlmacenEstudio3D {
    /// El trabajo, si es una construcción por piezas.
    var trabajoPiezas: Trabajo3DState? { trabajo?.dePiezas == true ? trabajo : nil }

    /// La versión que se ve en el lienzo.
    var versionPiezas: VersionPiezas? {
        guard let c = trabajoPiezas?.construccion else { return nil }
        return c.utiles.first { $0.numero == piezas.versionVista } ?? c.mejor ?? c.utiles.last
    }

    var motorPiezasInstalado: Bool { recursos?.motores["sculta"]?.instalado ?? false }

    /// El modelo que construirá: el elegido o, sin elegir, el que propone Brida. El que se ve es el que se pide.
    func modeloPiezas(_ modelos: [ModeloTextoLocal]) -> ModeloTextoLocal? {
        modelos.first { $0.ident == piezas.modeloId } ?? Self.modeloPreferido(modelos)
    }

    /// El más capaz de los que ven imágenes; si hay uno encendido casi tan grande, ese, que empieza ya. Gemelo de `_preferido`,
    /// en `generar_construccion.py`.
    static func modeloPreferido(_ modelos: [ModeloTextoLocal]) -> ModeloTextoLocal? {
        let orden = modelos.sorted { ($0.pesosGib ?? 0, $1.ident) > ($1.pesosGib ?? 0, $0.ident) }
        let filas = orden.contains(where: \.vision) ? orden.filter(\.vision) : orden
        return filas.first { $0.cargado && ($0.pesosGib ?? 0) >= casiTanGrande * (filas[0].pesosGib ?? 0) } ?? filas.first
    }

    private static let casiTanGrande = 0.4

    /// Hay un objeto terminado en el lienzo: lo que se escriba es un cambio suyo.
    var cambiaPiezas: Bool { partidaPiezas != nil }

    private var partidaPiezas: PartidaPiezas? {
        guard let t = trabajoPiezas, t.estado == "completado", !t.descartada, let v = versionPiezas else { return nil }
        return PartidaPiezas(jobId: t.jobId, version: v.numero)
    }

    /// Por qué no se puede construir. `conTexto`: como si ya se hubiera escrito el encargo.
    func motivoBloqueoPiezas(_ modelos: [ModeloTextoLocal], conTexto: Bool = false) -> String? {
        if ModoSeguro.activoGlobal { return ModoSeguro.motivoBloqueo() }
        if !motorPiezasInstalado { return TextosZona02c.t("piezas.falta-motor") }
        guard let modelo = modeloPiezas(modelos) else { return TextosZona02c.t("piezas.falta-modelo") }
        if !piezas.imagenes.isEmpty, !modelo.vision, !cambiaPiezas { return TextosZona02c.t("piezas.modelo-no-ve", modelo.nombreVisible) }
        if let trabajo, !trabajo.terminado { return TextosZona02c.t("3d.generacion-en-curso") }
        if enviando { return TextosZona02c.t("3d.enviando") }
        if !conTexto, piezas.pedido.isEmpty, cambiaPiezas || piezas.imagenes.isEmpty {
            return TextosZona02c.t(cambiaPiezas ? "piezas.escribe-cambio" : "piezas.escribe-encargo")
        }
        return nil
    }

    func construirPiezas(modelos: [ModeloTextoLocal]) async {
        guard motivoBloqueoPiezas(modelos) == nil else { return }
        let texto = piezas.pedido
        let partida = partidaPiezas
        enviando = true
        errorEnvio = nil
        piezas.error = nil
        piezas.errorObjeto = nil
        defer { enviando = false }
        do {
            let entrada = EntradaPiezas(prompt: texto, modelo: modeloPiezas(modelos)?.ident, imagenes: partida == nil ? piezas.imagenes.map(\.ruta) : [],
                                        vueltas: piezas.vueltas, minutos: piezas.minutos, partida: partida,
                                        efimero: !guardarSiempreAutomaticamente)
            let respuesta = try await cliente.construirPiezas(entrada)
            guard let jobId = respuesta.jobId else {
                errorEnvio = TextosZona02c.t("3d.trabajo-no-creado")
                return
            }
            alRegistrarUso?(modeloPiezas(modelos)?.ident, ModalidadBrida.tresD.rawValue)
            var nuevo = Trabajo3DState(jobId: jobId, estado: respuesta.estado, paso: TextosZona02c.t("3d.paso.en-cola"), salidas: [],
                                       aplazado: nil, error: nil, metricas: nil, cancelable: respuesta.cancelable ?? true)
            nuevo.efimero = entrada.efimero
            nuevo.dePiezas = true
            if partida == nil { piezas.pasos = [] }
            piezas.pasos.append(PasoPiezas(texto: texto, trabajo: nuevo))
            piezas.versionVista = nil
            piezas.texto = ""
            trabajo = nuevo
            observar(jobId)
        } catch {
            errorEnvio = Self.texto(error)
        }
    }

    /// Lo último sabido de un paso, para volver a él.
    func recordarPaso(_ t: Trabajo3DState) {
        guard t.dePiezas, let i = piezas.pasos.firstIndex(where: { $0.id == t.jobId }) else { return }
        piezas.pasos[i].trabajo = t
    }

    /// Lo que no salió no deja a nadie sin lo que tenía: vuelve el texto a su cuadro y, si era un cambio, el objeto del que partía.
    func deshacerPasoFallido(_ t: Trabajo3DState) {
        guard t.dePiezas, ["fallido", "error", "cancelado"].contains(t.estado), piezas.pasos.last?.id == t.jobId else { return }
        if piezas.pedido.isEmpty, let texto = piezas.pasos.last?.texto { piezas.texto = texto }
        guard piezas.pasos.count > 1 else { return }
        piezas.pasos.removeLast()
        piezas.versionVista = nil
        trabajo = piezas.pasos.last?.trabajo
        errorEnvio = t.error
    }

    func verPaso(_ paso: PasoPiezas) {
        guard trabajo?.terminado != false, paso.id != trabajo?.jobId else { return }
        piezas.versionVista = nil
        trabajo = paso.trabajo
    }

    /// Deja el lienzo vacío para otro objeto. Lo que no se guardó sigue en su carpeta temporal hasta que caduca.
    func empezarOtroPiezas() {
        guard trabajo?.terminado != false else { return }
        trabajo = nil
        piezas.pasos = []
        borrarCopias(Set(piezas.imagenes.map(\.ruta)))
        piezas.imagenes = []
        piezas.versionVista = nil
        piezas.texto = ""
        piezas.error = nil
        piezas.errorObjeto = nil
    }

    /// Deja de mejorar: el servicio termina con la mejor versión que haya. `false` si no se le ha podido decir.
    func quedarsePiezas() async -> Bool {
        guard let id = trabajoPiezas?.jobId else { return false }
        piezas.errorObjeto = nil
        do {
            aplicar(try await cliente.quedarsePiezas(jobId: id))
            return true
        } catch {
            piezas.errorObjeto = Self.texto(error)
            return false
        }
    }

    /// Enseña una versión. Con el objeto terminado pasa además a ser el resultado: lo que se guarda y lo que se cambia es lo que se ve.
    func verVersion(_ version: VersionPiezas) async {
        piezas.versionVista = version.numero
        guard let t = trabajoPiezas, t.estado == "completado", t.construccion?.elegida != version.numero, !piezas.eligiendo else { return }
        piezas.eligiendo = true
        piezas.errorObjeto = nil
        defer { piezas.eligiendo = false }
        do { aplicar(try await cliente.elegirVersionPiezas(jobId: t.jobId, version: version.numero)) } catch { piezas.errorObjeto = Self.texto(error) }
    }

    /// Abre un objeto de la Galería para seguir cambiándolo. Devuelve por qué no se puede.
    func abrirPiezas(jobId: String, texto: String = "") async -> String? {
        do {
            let estado = try await cliente.abrirPiezas(jobId: jobId)
            guard estado.construccion != nil else { return TextosZona02c.t("piezas.no-esta") }
            var t = Trabajo3DState(jobId: jobId, estado: "completado", paso: nil, salidas: [], aplazado: nil, error: nil, metricas: nil)
            t.dePiezas = true
            t.guardada = true
            modo = .piezas
            piezas.versionVista = nil
            trabajo = t
            piezas.pasos = [PasoPiezas(texto: texto, trabajo: t)]
            aplicar(estado)
            return nil
        } catch {
            return Self.texto(error)
        }
    }

    /// Saca la versión que se ve en ese formato, dentro de su carpeta.
    func exportarPiezas(_ formato: FormatoPiezas) async -> URL? {
        guard let id = trabajoPiezas?.jobId, let version = versionPiezas, piezas.exportando == nil else { return nil }
        piezas.exportando = formato
        piezas.errorObjeto = nil
        defer { piezas.exportando = nil }
        do {
            let r = try await cliente.exportarPiezas(jobId: id, version: version.numero, formato: formato)
            guard let ruta = r.ruta, let url = GaleriaGeneraciones.dentro(ruta, raiz: raizGaleria) else {
                piezas.errorObjeto = TextosZona02c.t("3d.no-exportar")
                return nil
            }
            return url
        } catch {
            piezas.errorObjeto = Self.texto(error)
            return nil
        }
    }

    // MARK: - Imágenes de referencia

    func anadirImagenPiezas(_ url: URL, desdeGaleria: Bool = false) {
        guard piezas.imagenes.count < FormularioPiezas.maximoImagenes else { return }
        do {
            let legible = FotoDeReferencia.enderezada(url)
            defer { if legible != url { try? FileManager.default.removeItem(at: legible) } }
            piezas.imagenes.append(try copiarImagen(legible, desdeGaleria: desdeGaleria))
            piezas.error = nil
        } catch {
            piezas.error = ErrorLegible.causa(error)
        }
    }

    func quitarImagenPiezas(_ id: String) {
        borrarCopias(Set(piezas.imagenes.filter { $0.id == id }.map(\.ruta)))
        piezas.imagenes.removeAll { $0.id == id }
    }
}

/// Una foto tal como la ve la persona. Las del iPhone son HEIC, o llevan aparte cuánto hay que girarlas, y ninguna de las dos cosas
/// llega al modelo: vería el objeto tumbado, o nada.
enum FotoDeReferencia {
    static let tipos: [UTType] = [.png, .jpeg, .webP, .heic, .heif, .tiff]
    private static let directos: Set<String> = [UTType.png.identifier, UTType.jpeg.identifier, UTType.webP.identifier]
    private static let ladoMaximo = 3072

    /// La misma, si ya se puede usar; si no, una copia JPEG derecha que borra quien la pide.
    static func enderezada(_ url: URL) -> URL {
        guard let fuente = CGImageSourceCreateWithURL(url as CFURL, nil), let tipo = CGImageSourceGetType(fuente) as String? else { return url }
        let ficha = CGImageSourceCopyPropertiesAtIndex(fuente, 0, nil) as? [CFString: Any]
        guard !directos.contains(tipo) || (ficha?[kCGImagePropertyOrientation] as? Int ?? 1) != 1 else { return url }
        let opciones: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceThumbnailMaxPixelSize: ladoMaximo]
        let copia = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("jpeg")
        guard let imagen = CGImageSourceCreateThumbnailAtIndex(fuente, 0, opciones as CFDictionary),
              let destino = CGImageDestinationCreateWithURL(copia as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return url }
        CGImageDestinationAddImage(destino, imagen, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(destino) ? copia : url
    }
}

/// Los textos de lo que cuenta el servicio con un código.
enum TextosPiezas {
    static func modo(_ modo: Modo3D) -> String {
        switch modo {
        case .piezas: TextosZona02c.t("piezas.modo.piezas")
        case .imagen: TextosZona02c.t("piezas.modo.imagen")
        }
    }

    static func fase(_ fase: ConstruccionPiezas.Fase) -> String {
        switch fase {
        case .encendiendo: TextosZona02c.t("piezas.fase.encendiendo")
        case .escribiendo: TextosZona02c.t("piezas.fase.escribiendo")
        case .compilando: TextosZona02c.t("piezas.fase.compilando")
        case .corrigiendo: TextosZona02c.t("piezas.fase.corrigiendo")
        case .mirando: TextosZona02c.t("piezas.fase.mirando")
        case .comparando: TextosZona02c.t("piezas.fase.comparando")
        case .terminado: TextosZona02c.t("piezas.fase.terminado")
        }
    }

    static func motivo(_ motivo: ConstruccionPiezas.Motivo) -> String {
        switch motivo {
        case .vueltas: TextosZona02c.t("piezas.motivo.vueltas")
        case .tiempo: TextosZona02c.t("piezas.motivo.tiempo")
        case .conforme: TextosZona02c.t("piezas.motivo.conforme")
        case .parada: TextosZona02c.t("piezas.motivo.parada")
        case .noMejora: TextosZona02c.t("piezas.motivo.no-mejora")
        case .fallo: TextosZona02c.t("piezas.motivo.fallo")
        }
    }

    static func formato(_ formato: FormatoPiezas) -> String {
        switch formato {
        case .glb: TextosZona02c.t("piezas.formato.glb")
        case .usdz: TextosZona02c.t("piezas.formato.usdz")
        case .obj: TextosZona02c.t("piezas.formato.obj")
        case .stl: TextosZona02c.t("piezas.formato.stl")
        case .tresMF: TextosZona02c.t("piezas.formato.3mf")
        case .step: TextosZona02c.t("piezas.formato.step")
        case .ply: TextosZona02c.t("piezas.formato.ply")
        }
    }
}

/// Los programas de este Mac que abren un objeto 3D, con el formato que mejor entiende cada uno.
struct ProgramaTresD: Identifiable, Equatable {
    let nombre: String
    let aplicacion: URL
    let formato: FormatoPiezas
    var id: String { nombre }

    private static let conocidos: [(nombre: String, identificador: String, formato: FormatoPiezas)] = [
        ("Blender", "org.blenderfoundation.blender", .glb), ("Unity", "com.unity3d.unityhub", .glb),
        ("Unreal Engine", "com.epicgames.UnrealEditor", .glb), ("Godot", "org.godotengine.godot", .glb),
        ("Reality Composer Pro", "com.apple.RealityComposerPro", .usdz), ("Xcode", "com.apple.dt.Xcode", .usdz),
        ("FreeCAD", "org.freecad.FreeCAD", .step), ("Fusion", "com.autodesk.fusion360", .step),
        ("Bambu Studio", "com.bambulab.bambu-studio", .tresMF), ("PrusaSlicer", "com.prusa3d.slic3r", .tresMF),
        ("OrcaSlicer", "com.softfever3d.orca-slicer", .tresMF),
    ]

    @MainActor
    static func instalados(_ buscar: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }) -> [ProgramaTresD] {
        conocidos.compactMap { c in buscar(c.identificador).map { ProgramaTresD(nombre: c.nombre, aplicacion: $0, formato: c.formato) } }
    }

    func abrir(_ archivo: URL) async throws {
        try await NSWorkspace.shared.open([archivo], withApplicationAt: aplicacion, configuration: .init())
    }
}

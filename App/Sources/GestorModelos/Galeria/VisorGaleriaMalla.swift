//
//  VisorGaleriaMalla.swift — GLB, OBJ y USDZ en la ficha de Galería
//

import AppKit
import Foundation
import GestorModelosCore
import Metal
import ModelIO
@preconcurrency import GLTFKit2
import SceneKit
import SceneKit.ModelIO
import SwiftUI

nonisolated private struct EscenaMallaTransferible: @unchecked Sendable {
    /// La escena se construye en una tarea aislada y se entrega una sola vez a
    /// SwiftUI; desde ese momento solo la modifica SceneKit en el hilo principal.
    let escena: SCNScene
}

nonisolated enum CargadorMalla3D {
    enum Tipo: String, Sendable { case glb, obj, usdz }

    enum Error: LocalizedError, Equatable {
        case ubicacion, formato, archivo, demasiadoGrande, glbInvalido, referenciaExterna
        case escenaVacia, falloCarga(String), cancelado

        var errorDescription: String? {
            switch self {
            case .ubicacion: TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.001")
            case .formato: TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.002")
            case .archivo: TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.003")
            case .demasiadoGrande: TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.004", [FormatoNumeros.bytes(CargadorMalla3D.limiteBytes)])
            case .glbInvalido: TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.005")
            case .referenciaExterna: TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.006")
            case .escenaVacia: TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.007")
            case .falloCarga(let detalle): TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.008", [String(describing: (detalle))])
            case .cancelado: TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.009")
            }
        }
    }

    private static let limiteBytes: Int64 = 256 * 1024 * 1024

    static func tipo(url: URL) throws -> Tipo {
        guard url.isFileURL else { throw Error.ubicacion }
        let atributos: [FileAttributeKey: Any]
        do { atributos = try FileManager.default.attributesOfItem(atPath: url.path) }
        catch { throw Error.archivo }
        guard (atributos[.type] as? FileAttributeType) == .typeRegular,
              let bytes = (atributos[.size] as? NSNumber)?.int64Value,
              bytes > 0 else { throw Error.archivo }
        guard bytes <= limiteBytes else { throw Error.demasiadoGrande }
        let tipo: Tipo
        switch url.pathExtension.lowercased() {
        case "glb": tipo = .glb
        case "obj": tipo = .obj
        case "usdz": tipo = .usdz
        default: throw Error.formato
        }
        if tipo == .glb { try validarGLB(url) }
        if tipo == .obj { try validarReferenciasOBJ(url) }
        return tipo
    }

    static func cargar(url: URL) async throws -> SCNScene {
        switch try tipo(url: url) {
        case .glb:
            let resultado = try await cargarGLB(url)
            return resultado.escena
        case .obj, .usdz:
            let tarea = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                let asset = MDLAsset(url: url)
                guard asset.count > 0 else { throw Error.escenaVacia }
                asset.loadTextures()
                let escena = SCNScene(mdlAsset: asset)
                guard escena.rootNode.childNodes.count > 0 else { throw Error.escenaVacia }
                return EscenaMallaTransferible(escena: escena)
            }
            let resultado = try await withTaskCancellationHandler {
                try await tarea.value
            } onCancel: {
                tarea.cancel()
            }
            return resultado.escena
        }
    }

    private static func cargarGLB(_ url: URL) async throws -> EscenaMallaTransferible {
        let estado = EstadoCargaGLB()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                estado.registrar(continuation)
                GLTFAsset.load(with: url, options: [:]) { _, status, asset, error, stop in
                    if estado.cancelado {
                        stop.pointee = true
                        return
                    }
                    if let error {
                        estado.resolver(con: .failure(Error.falloCarga(error.localizedDescription)))
                        return
                    }
                    guard status == .complete else { return }
                    guard let asset,
                          let escena = GLTFSCNSceneSource(asset: asset).defaultScene,
                          !escena.rootNode.childNodes.isEmpty else {
                        estado.resolver(con: .failure(Error.escenaVacia))
                        return
                    }
                    if asset.materials.isEmpty {
                        Self.aplicarMaterialNeutroAColoresDeVértice(escena.rootNode)
                    }
                    estado.resolver(con: .success(EscenaMallaTransferible(escena: escena)))
                }
            }
        } onCancel: {
            estado.cancelar(con: Error.cancelado)
        }
    }

    private static func validarGLB(_ url: URL) throws {
        // la validación del contenedor vive en LectorGLB
        // (GestorModelosCore), el único mecanismo de lectura GLB; aquí solo se
        // mapea su fallo al error visible de la Galería.
        do { try _ = LectorGLB.leer(url) }
        catch let error as LectorGLError {
            switch error {
            case .ilegible: throw Error.archivo
            case .demasiadoGrande: throw Error.demasiadoGrande
            case .referenciaExterna: throw Error.referenciaExterna
            default: throw Error.glbInvalido
            }
        } catch { throw Error.archivo }
    }

    /// GLTFKit2 aporta un material PBR metálico por defecto a los GLB sin
    /// material declarado. SceneKit no dispone del entorno HDR del visor glTF,
    /// así que ese fallback deja casi negros los modelos que solo usan COLOR_0.
    /// El material neutro sin iluminación conserva el atributo de color por vértice.
    private static func aplicarMaterialNeutroAColoresDeVértice(_ nodo: SCNNode) {
        if let geometria = nodo.geometry {
            let originales = geometria.materials.isEmpty ? [SCNMaterial()] : geometria.materials
            geometria.materials = originales.map { original in
                let material = (original.copy() as? SCNMaterial) ?? SCNMaterial()
                material.lightingModel = .constant
                material.diffuse.contents = NSColor.white
                material.emission.contents = NSColor.black
                material.metalness.contents = 0
                return material
            }
        }
        for hijo in nodo.childNodes { aplicarMaterialNeutroAColoresDeVértice(hijo) }
    }

    private static func validarReferenciasOBJ(_ url: URL) throws {
        let raíz = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let texto: String
        do { texto = try String(contentsOf: url, encoding: .utf8) }
        catch { throw Error.archivo }
        var materiales: [URL] = []
        for linea in texto.split(whereSeparator: \.isNewline) {
            let limpia = linea.split(separator: "#", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces) ?? ""
            guard limpia.hasPrefix("mtllib ") else { continue }
            let nombres = limpia.dropFirst("mtllib ".count).split(whereSeparator: \.isWhitespace)
            for nombre in nombres {
                let material = try rutaLocal(String(nombre), desde: raíz)
                if FileManager.default.fileExists(atPath: material.path) { materiales.append(material) }
            }
        }
        for material in materiales {
            guard let mtl = try? String(contentsOf: material, encoding: .utf8) else { continue }
            for linea in mtl.split(whereSeparator: \.isNewline) {
                let limpia = linea.split(separator: "#", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces) ?? ""
                let partes = limpia.split(whereSeparator: \.isWhitespace)
                guard let directiva = partes.first,
                      ["map_Ka", "map_Kd", "map_Ks", "map_Ke", "map_Ns", "map_Bump", "map_bump", "bump", "disp", "decal", "norm", "refl"].contains(String(directiva)),
                      let nombre = partes.last else { continue }
                _ = try rutaLocal(String(nombre), desde: raíz)
            }
        }
    }

    private static func rutaLocal(_ referencia: String, desde raíz: URL) throws -> URL {
        guard !referencia.isEmpty, !referencia.contains("://"), !referencia.hasPrefix("/"),
              !referencia.hasPrefix("~") else { throw Error.referenciaExterna }
        let ruta = raíz.appendingPathComponent(referencia).standardizedFileURL.resolvingSymlinksInPath()
        let prefijo = raíz.path.hasSuffix("/") ? raíz.path : raíz.path + "/"
        guard ruta.path.hasPrefix(prefijo) else { throw Error.referenciaExterna }
        return ruta
    }

}

nonisolated private final class EstadoCargaGLB: @unchecked Sendable {
    private let bloqueo = NSLock()
    private var yaResuelto = false
    private var canceladoInterno = false
    private var continuacion: CheckedContinuation<EscenaMallaTransferible, Swift.Error>?

    var cancelado: Bool {
        bloqueo.lock(); defer { bloqueo.unlock() }
        return canceladoInterno
    }

    func registrar(_ continuation: CheckedContinuation<EscenaMallaTransferible, Swift.Error>) {
        bloqueo.lock()
        if yaResuelto {
            bloqueo.unlock()
            continuation.resume(throwing: CargadorMalla3D.Error.cancelado)
            return
        }
        continuacion = continuation
        let cancelado = canceladoInterno
        bloqueo.unlock()
        if cancelado { cancelar(con: CargadorMalla3D.Error.cancelado) }
    }

    func cancelar(con error: Swift.Error) {
        bloqueo.lock()
        canceladoInterno = true
        guard !yaResuelto else { bloqueo.unlock(); return }
        yaResuelto = true
        let continuation = continuacion
        continuacion = nil
        bloqueo.unlock()
        continuation?.resume(throwing: error)
    }

    func resolver(con resultado: Result<EscenaMallaTransferible, Swift.Error>) {
        bloqueo.lock()
        guard !yaResuelto else { bloqueo.unlock(); return }
        yaResuelto = true
        let continuation = continuacion
        continuacion = nil
        bloqueo.unlock()
        continuation?.resume(with: resultado)
    }
}

private struct EncuadreMallaGaleria {
    let centro: SCNVector3
    let distancia: CGFloat
    let esquinas: [SCNVector3]

    init(escena: SCNScene) {
        let (minimo, maximo) = escena.rootNode.boundingBox
        let valores = [minimo.x, minimo.y, minimo.z, maximo.x, maximo.y, maximo.z]
        guard valores.allSatisfy(\.isFinite) else {
            centro = SCNVector3Zero
            distancia = 2
            esquinas = [SCNVector3Zero]
            return
        }
        centro = SCNVector3((minimo.x + maximo.x) * 0.5,
                            (minimo.y + maximo.y) * 0.5,
                            (minimo.z + maximo.z) * 0.5)
        let dx = maximo.x - minimo.x
        let dy = maximo.y - minimo.y
        let dz = maximo.z - minimo.z
        let diagonal = CGFloat(sqrt(Double(dx * dx + dy * dy + dz * dz)))
        distancia = max(0.1, diagonal * 1.35)
        esquinas = [
            SCNVector3(minimo.x, minimo.y, minimo.z), SCNVector3(minimo.x, minimo.y, maximo.z),
            SCNVector3(minimo.x, maximo.y, minimo.z), SCNVector3(minimo.x, maximo.y, maximo.z),
            SCNVector3(maximo.x, minimo.y, minimo.z), SCNVector3(maximo.x, minimo.y, maximo.z),
            SCNVector3(maximo.x, maximo.y, minimo.z), SCNVector3(maximo.x, maximo.y, maximo.z),
        ]
    }

    func colocar(_ camara: SCNNode) {
        camara.position = SCNVector3(centro.x + distancia * 0.68,
                                     centro.y + distancia * 0.48,
                                     centro.z + distancia)
        camara.look(at: centro, up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
    }
}

/// Renderiza la escena que entrega el cargador de Galería sin crear una ventana.
/// Mantiene el encuadre y la iluminación que usa `VisorEscenaMalla`.
enum RenderizadorMallaGaleriaOffscreen {
    @MainActor
    static func renderizar(escena: SCNScene, ancho: Int, alto: Int, fondo: Color) throws -> MTLTexture {
        let cantidadPixeles = ancho.multipliedReportingOverflow(by: alto)
        guard ancho > 0, alto > 0, ancho <= 4096, alto <= 4096,
              !cantidadPixeles.overflow, cantidadPixeles.partialValue <= 16_777_216 else {
            throw ErrorRenderizado3DOffscreen.dimensiones
        }
        guard let device = MTLCreateSystemDefaultDevice(),
              let cola = device.makeCommandQueue() else {
            throw ErrorRenderizado3DOffscreen.metalNoDisponible
        }

        let texturaColor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: ancho, height: alto, mipmapped: false
        )
        texturaColor.storageMode = .shared
        texturaColor.usage = [.renderTarget, .shaderRead]
        guard let textura = device.makeTexture(descriptor: texturaColor) else {
            throw ErrorRenderizado3DOffscreen.textura
        }
        let texturaProfundidad = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float, width: ancho, height: alto, mipmapped: false
        )
        texturaProfundidad.storageMode = .private
        texturaProfundidad.usage = .renderTarget
        guard let profundidad = device.makeTexture(descriptor: texturaProfundidad) else {
            throw ErrorRenderizado3DOffscreen.textura
        }

        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = escena
        renderer.autoenablesDefaultLighting = true
        let camara = SCNCamera()
        camara.fieldOfView = 50
        camara.automaticallyAdjustsZRange = true
        let nodoCamara = SCNNode()
        nodoCamara.camera = camara
        EncuadreMallaGaleria(escena: escena).colocar(nodoCamara)
        escena.rootNode.addChildNode(nodoCamara)
        renderer.pointOfView = nodoCamara

        let pase = MTLRenderPassDescriptor()
        pase.colorAttachments[0].texture = textura
        pase.colorAttachments[0].loadAction = .clear
        pase.colorAttachments[0].storeAction = .store
        pase.colorAttachments[0].clearColor = Self.clearColor(fondo)
        pase.depthAttachment.texture = profundidad
        pase.depthAttachment.loadAction = .clear
        pase.depthAttachment.storeAction = .dontCare
        pase.depthAttachment.clearDepth = 1
        guard let comando = cola.makeCommandBuffer() else {
            throw ErrorRenderizado3DOffscreen.comando
        }
        renderer.render(atTime: 0, viewport: CGRect(x: 0, y: 0, width: ancho, height: alto),
                        commandBuffer: comando, passDescriptor: pase)
        comando.commit()
        comando.waitUntilCompleted()
        guard comando.status == .completed else { throw ErrorRenderizado3DOffscreen.comando }
        return textura
    }

    private static func clearColor(_ color: Color) -> MTLClearColor {
        var convertido: NSColor?
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            convertido = NSColor(color).usingColorSpace(.deviceRGB)
        }
        let rgb = convertido ?? NSColor(calibratedWhite: 0.16, alpha: 1)
        return MTLClearColor(red: Double(rgb.redComponent), green: Double(rgb.greenComponent),
                             blue: Double(rgb.blueComponent), alpha: 1)
    }
}

struct VisorGaleriaMalla: View {
    let url: URL
    @State private var escena: SCNScene?
    @State private var error: String?
    @State private var reinicioVista = 0
    @State private var generacionCarga = UUID()
    @State private var visible = false
    @State private var tareaCarga: Task<Void, Never>?
    @AppStorage("gestorModelos.visor3D.fondo") private var fondoCompartido = FondoVisor3D.neutro.rawValue

    private var fondo: FondoVisor3D { FondoVisor3D(rawValue: fondoCompartido) ?? .neutro }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack {
                Text(TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.010")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                Text(url.pathExtension.uppercased()).font(Estilo.procedencia)
                    .foregroundStyle(Estilo.textoSecundario)
                Spacer()
                MenuBrida(
                    TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.011"),
                    opciones: FondoVisor3D.allCases.map { ($0, $0.titulo) },
                    seleccion: Binding(
                        get: { fondo },
                        set: { fondoCompartido = $0.rawValue }
                    )
                )
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.012", [String(describing: (fondo.titulo))]))
                Button(TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.013")) { reinicioVista &+= 1 }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.014"))
            }
            Group {
                if let error {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        IconoPixel(.error).foregroundStyle(Estilo.estadoError)
                        Text(ErrorLegible.legible(error)).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        Text(TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.015", [String(describing: (TextosGaleria.conPuntosDeCorte(url.lastPathComponent)))]))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        Button(TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.016")) { iniciarCarga() }.buttonStyle(.bridaSecundario)
                    }
                    .frame(maxWidth: .infinity, minHeight: 300, alignment: .topLeading)
                    .padding(Estilo.espacioControl)
                    .background(Estilo.relleno)
                } else if let escena {
                    VisorEscenaMalla(escena: escena, fondo: fondo.color, reinicio: reinicioVista)
                        .frame(height: 300)
                        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                        .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.017", [String(describing: (url.pathExtension.uppercased()))]))
                } else {
                    ZStack {
                        fondo.color
                        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                            Text(TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.018", [String(describing: (TextosGaleria.conPuntosDeCorte(url.lastPathComponent)))]))
                                .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                            EstadoCargando(seccion: TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.019"), forma: .lineas)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Estilo.espacioTarjeta)
                    }
                    .frame(height: 300)
                    .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                }
            }
            Text(TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.020"))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task(id: url) {
            visible = true
            iniciarCarga()
            await tareaCarga?.value
        }
        .onDisappear {
            visible = false
            tareaCarga?.cancel()
            tareaCarga = nil
            generacionCarga = UUID()
            escena = nil
        }
    }

    private func iniciarCarga() {
        tareaCarga?.cancel()
        let id = UUID()
        generacionCarga = id
        reinicioVista &+= 1
        error = nil
        escena = nil
        tareaCarga = Task {
            do {
                let leida = try await CargadorMalla3D.cargar(url: url)
                guard !Task.isCancelled, visible, generacionCarga == id, url.isFileURL else { return }
                escena = leida
            } catch {
                guard !Task.isCancelled, visible, generacionCarga == id else { return }
                self.error = error.localizedDescription
            }
        }
    }
}

/// Visor SceneKit de una malla ya cargada (órbita, reencuadre y rueda propios
/// de `VisorMallaSCNView`). Lo usan la ficha de la Galería y el resultado del
/// Estudio 3D.
struct VisorEscenaMalla: NSViewRepresentable {
    let escena: SCNScene
    let fondo: Color
    let reinicio: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SCNView {
        let view = VisorMallaSCNView(frame: .zero)
        view.focusRingType = .exterior
        view.allowsCameraControl = false
        view.autoenablesDefaultLighting = true
        view.antialiasingMode = .multisampling2X
        view.scene = escena
        context.coordinator.instalar(view, escena: escena, fondo: fondo, reinicio: reinicio)
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        context.coordinator.actualizar(view, escena: escena, fondo: fondo, reinicio: reinicio)
    }

    final class Coordinator {
        private weak var view: SCNView?
        private weak var camara: SCNNode?
        private var encuadre: EncuadreMallaGaleria?
        private var reinicioAplicado = 0
        private var objetivo = SCNVector3Zero
        private var distancia: CGFloat = 2
        private var fondo = Color.clear
        private var yaw: CGFloat = atan2(0.68, 1)
        private var pitch: CGFloat = asin(0.48 / sqrt(0.68 * 0.68 + 0.48 * 0.48 + 1))

        func instalar(_ view: SCNView, escena: SCNScene, fondo: Color, reinicio: Int) {
            self.view = view
            if let view = view as? VisorMallaSCNView {
                instalarControles(view)
                view.alCambiarApariencia = { [weak self, weak view] in
                    if let self, let view { self.aplicarFondo(self.fondo, en: view) }
                }
            }
            encuadrar(escena, view: view)
            aplicarFondo(fondo, en: view)
            reinicioAplicado = reinicio
        }

        func actualizar(_ view: SCNView, escena: SCNScene, fondo: Color, reinicio: Int) {
            if view.scene !== escena {
                view.scene = escena
                encuadrar(escena, view: view)
            }
            aplicarFondo(fondo, en: view)
            if reinicio != reinicioAplicado {
                colocarCamara(view)
                reinicioAplicado = reinicio
            }
        }

        private func encuadrar(_ escena: SCNScene, view: SCNView) {
            let encuadre = EncuadreMallaGaleria(escena: escena)
            self.encuadre = encuadre
            objetivo = encuadre.centro
            yaw = atan2(0.68, 1)
            pitch = asin(0.48 / sqrt(0.68 * 0.68 + 0.48 * 0.48 + 1))
            distancia = distanciaNecesaria(encuadre, aspecto: aspecto(view))
            let camera = SCNCamera()
            camera.fieldOfView = 50
            camera.automaticallyAdjustsZRange = true
            let nodoCamara = SCNNode()
            nodoCamara.camera = camera
            escena.rootNode.addChildNode(nodoCamara)
            camara = nodoCamara
            view.pointOfView = nodoCamara
            colocarCamara(view)
        }

        private func colocarCamara(_ view: SCNView) {
            guard let camara else { return }
            let elevacion = cos(pitch) * distancia
            camara.position = SCNVector3(objetivo.x + elevacion * sin(yaw),
                                         objetivo.y + distancia * sin(pitch),
                                         objetivo.z + elevacion * cos(yaw))
            camara.look(at: objetivo, up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
            view.pointOfView = camara
        }

        private func ajustarEncuadreAlAspectoActual() {
            guard let view, let encuadre else { return }
            distancia = max(distancia, distanciaNecesaria(encuadre, aspecto: aspecto(view)))
            colocarCamara(view)
        }

        private func aspecto(_ view: SCNView) -> CGFloat {
            guard view.bounds.width > 1, view.bounds.height > 1 else { return 1.5 }
            return max(0.1, view.bounds.width / view.bounds.height)
        }

        private func distanciaNecesaria(_ encuadre: EncuadreMallaGaleria, aspecto: CGFloat) -> CGFloat {
            let yawFloat = Float(yaw)
            let pitchFloat = Float(pitch)
            let ejeZ = SIMD3<Float>(cos(pitchFloat) * sin(yawFloat), sin(pitchFloat),
                                    cos(pitchFloat) * cos(yawFloat))
            let ejeX = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), ejeZ))
            let ejeY = simd_cross(ejeZ, ejeX)
            let tangenteVertical = tan(Float.pi * 25 / 180)
            let tangenteHorizontal = tangenteVertical * Float(aspecto)
            var requerida: Float = 0.1
            for esquina in encuadre.esquinas {
                let delta = vector(esquina) - vector(encuadre.centro)
                let profundidad = simd_dot(delta, ejeZ)
                let horizontal = abs(simd_dot(delta, ejeX)) / tangenteHorizontal
                let vertical = abs(simd_dot(delta, ejeY)) / tangenteVertical
                requerida = max(requerida, profundidad + max(horizontal, vertical))
            }
            return CGFloat(requerida * 1.12)
        }

        private func vector(_ punto: SCNVector3) -> SIMD3<Float> {
            SIMD3<Float>(Float(punto.x), Float(punto.y), Float(punto.z))
        }

        private func instalarControles(_ view: VisorMallaSCNView) {
            view.alArrastrar = { [weak self] delta, paneo in
                if paneo { self?.desplazar(delta.x, delta.y) }
                else { self?.orbitar(delta.x, delta.y) }
            }
            view.alDesplazar = { [weak self] delta, paneo in
                if paneo { self?.desplazar(delta.x, delta.y) }
                else { self?.acercar(delta.y) }
            }
            view.alReiniciar = { [weak self] in self?.reiniciar() }
            view.alRedimensionar = { [weak self] in self?.ajustarEncuadreAlAspectoActual() }
            view.setAccessibilityLabel(TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.021"))
            view.setAccessibilityHelp(TextosZona02b.texto("zona02b.galeriavisorgaleriamallaswift.022"))
        }

        private func orbitar(_ deltaX: CGFloat, _ deltaY: CGFloat) {
            yaw -= deltaX * 0.008
            pitch = min(1.48, max(-1.48, pitch + deltaY * 0.008))
            if let view { colocarCamara(view) }
        }

        private func desplazar(_ deltaX: CGFloat, _ deltaY: CGFloat) {
            guard let view, let camara else { return }
            let centro = vector(objetivo)
            let posicion = vector(camara.position)
            let haciaDelante = simd_normalize(centro - posicion)
            let arribaMundo = SIMD3<Float>(0, 1, 0)
            let derecha = simd_normalize(simd_cross(haciaDelante, arribaMundo))
            let arriba = simd_cross(derecha, haciaDelante)
            let distanciaActual = max(0.01, simd_distance(centro, posicion))
            let campo = Float(camara.camera?.fieldOfView ?? 50) * Float.pi / 360
            let escala = 2 * distanciaActual * tan(campo) / Float(max(1, view.bounds.height))
            let nuevoObjetivo = centro
                - derecha * Float(deltaX) * escala + arriba * Float(deltaY) * escala
            objetivo = SCNVector3(CGFloat(nuevoObjetivo.x), CGFloat(nuevoObjetivo.y), CGFloat(nuevoObjetivo.z))
            distancia = CGFloat(distanciaActual)
            colocarCamara(view)
        }

        private func acercar(_ delta: CGFloat) {
            guard let view, let encuadre else { return }
            distancia = min(encuadre.distancia * 100, max(encuadre.distancia * 0.12,
                                                          distancia * exp(-delta * 0.012)))
            colocarCamara(view)
        }

        private func reiniciar() {
            guard let view, let encuadre else { return }
            objetivo = encuadre.centro
            yaw = atan2(0.68, 1)
            pitch = asin(0.48 / sqrt(0.68 * 0.68 + 0.48 * 0.48 + 1))
            distancia = distanciaNecesaria(encuadre, aspecto: aspecto(view))
            colocarCamara(view)
        }

        private func aplicarFondo(_ color: Color, en view: SCNView) {
            fondo = color
            var nsColor: NSColor?
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                nsColor = NSColor(color).usingColorSpace(.deviceRGB)
            }
            view.backgroundColor = nsColor ?? NSColor(calibratedWhite: 0.16, alpha: 1)
        }
    }
}

final class VisorMallaSCNView: SCNView {
    var alArrastrar: ((CGPoint, Bool) -> Void)?
    var alDesplazar: ((CGPoint, Bool) -> Void)?
    var alReiniciar: (() -> Void)?
    var alRedimensionar: (() -> Void)?
    /// El color de fondo se fija al ponerlo: sin esto se quedaba el del otro tema.
    var alCambiarApariencia: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        alCambiarApariencia?()
    }
    private var puntoAnterior: NSPoint = .zero
    private var arrastreActivo = false
    private var paneoActivo = false

    override var acceptsFirstResponder: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        let cambio = abs(frame.width - newSize.width) > 1 || abs(frame.height - newSize.height) > 1
        super.setFrameSize(newSize)
        if cambio, window != nil {
            Task { @MainActor [weak self] in self?.alRedimensionar?() }
        }
    }

    override func mouseDown(with event: NSEvent) {
        enfocarYComenzar(event, paneo: event.modifierFlags.contains(.option))
    }

    override func mouseDragged(with event: NSEvent) { actualizarArrastre(event) }
    override func mouseUp(with event: NSEvent) { terminarArrastre() }

    override func rightMouseDown(with event: NSEvent) { enfocarYComenzar(event, paneo: true) }
    override func rightMouseDragged(with event: NSEvent) { actualizarArrastre(event) }
    override func rightMouseUp(with event: NSEvent) { terminarArrastre() }

    override func scrollWheel(with event: NSEvent) {
        let paneo = event.modifierFlags.contains(.shift)
        alDesplazar?(CGPoint(x: event.scrollingDeltaX, y: event.scrollingDeltaY), paneo)
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.option) {
            let delta: CGPoint
            switch event.keyCode {
            case 123: delta = CGPoint(x: -24, y: 0)
            case 124: delta = CGPoint(x: 24, y: 0)
            case 125: delta = CGPoint(x: 0, y: -24)
            case 126: delta = CGPoint(x: 0, y: 24)
            default: return super.keyDown(with: event)
            }
            alArrastrar?(delta, true)
            return
        }
        switch event.keyCode {
        case 123: alArrastrar?(CGPoint(x: -18, y: 0), false)
        case 124: alArrastrar?(CGPoint(x: 18, y: 0), false)
        case 125: alArrastrar?(CGPoint(x: 0, y: -18), false)
        case 126: alArrastrar?(CGPoint(x: 0, y: 18), false)
        case 115: alReiniciar?()
        default:
            switch event.charactersIgnoringModifiers {
            case "0": alReiniciar?()
            case "+", "=": alDesplazar?(CGPoint(x: 0, y: 24), false)
            case "-", "_": alDesplazar?(CGPoint(x: 0, y: -24), false)
            default: return super.keyDown(with: event)
            }
        }
    }

    private func enfocarYComenzar(_ evento: NSEvent, paneo: Bool) {
        window?.makeFirstResponder(self)
        arrastreActivo = true
        paneoActivo = paneo
        puntoAnterior = convert(evento.locationInWindow, from: nil)
    }

    private func actualizarArrastre(_ evento: NSEvent) {
        guard arrastreActivo else { return }
        let punto = convert(evento.locationInWindow, from: nil)
        alArrastrar?(CGPoint(x: punto.x - puntoAnterior.x, y: punto.y - puntoAnterior.y), paneoActivo)
        puntoAnterior = punto
    }

    private func terminarArrastre() {
        arrastreActivo = false
        paneoActivo = false
    }
}

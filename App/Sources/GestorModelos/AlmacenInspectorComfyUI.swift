//
//  AlmacenInspectorComfyUI.swift — estado de solo lectura del inspector de workflows ComfyUI
//
//  Importa archivos JSON únicamente por selección explícita con NSOpenPanel,
//  contrasta modelos con el inventario local de Brida y solo guarda el informe
//  cuando el usuario elige un destino mediante NSSavePanel.
//

import AppKit
import Foundation
import GestorModelosCore
import Observation
import UniformTypeIdentifiers

enum VistaGrafoComfyUI: String, CaseIterable, Identifiable, Sendable {
    case conexiones
    case nodos
    case desconocidos

    var id: String { rawValue }
}

/// Las dos cosas que se hacen con ComfyUI desde el Estudio: usar sus flujos oficiales o inspeccionar un archivo.
enum ZonaComfyUI: Hashable, Sendable {
    case oficiales, archivo
}

enum VistaParametrosComfyUI: String, CaseIterable, Identifiable, Sendable {
    case reconocidos
    case noReconocidos

    var id: String { rawValue }
}

@Observable
@MainActor
final class AlmacenInspectorComfyUI {
    var zona: ZonaComfyUI = .oficiales
    var informe: InformeWorkflowComfyUI?
    var error: String?
    var avisoExportacion: String?
    var errorExportacion: String?
    var vistaGrafo: VistaGrafoComfyUI = .conexiones
    var vistaParametros: VistaParametrosComfyUI = .reconocidos

    /// Clases de nodo de las plantillas curadas del backend; nil mientras no se hayan cargado.
    private(set) var listaCurada: Set<String>?
    private(set) var errorListaCurada: String?
    /// Bytes originales del archivo importado, solo si caben en el límite del inspector.
    private(set) var datosOriginales: Data?
    private(set) var guardandoPlantilla = false
    private(set) var plantillaGuardada: String?
    private(set) var errorPlantilla: String?
    private(set) var preparandoPlanB2 = false
    private(set) var errorPlanB2: String?
    private let ejecutor: any EjecutorBackend

    init(ejecutor: any EjecutorBackend = BackendProcessRunner()) {
        self.ejecutor = ejecutor
    }

    /// Abre NSOpenPanel para elegir un único archivo JSON de ComfyUI en modo solo lectura.
    func importarConPanel(inventario: [EntradaInventarioComfyUI]) {
        let panel = NSOpenPanel()
        panel.title = TextosZona02a.t("zona02a.almaceninspectorcomfyuiswift.001")
        panel.message = TextosZona02a.t("zona02a.almaceninspectorcomfyuiswift.002")
        panel.prompt = TextosZona02a.t("zona02a.almaceninspectorcomfyuiswift.011")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]

        guard panel.runModal() == .OK, let url = panel.url else { return }
        inspeccionarArchivo(en: url, inventario: inventario)
    }

    /// Inspecciona un archivo elegido explícitamente sin modificarlo.
    func inspeccionarArchivo(en url: URL, inventario: [EntradaInventarioComfyUI]) {
        avisoExportacion = nil
        errorExportacion = nil
        datosOriginales = nil
        plantillaGuardada = nil
        errorPlantilla = nil
        errorPlanB2 = nil
        switch InspectorComfyUI.inspeccionarArchivo(en: url, inventario: inventario) {
        case .success(let resultado):
            informe = listaCurada.map { InspectorComfyUI.marcarListaCurada(resultado, listaCurada: $0) } ?? resultado
            datosOriginales = (try? Data(contentsOf: url)).flatMap {
                $0.count <= LimitesInspectorComfyUI.estandar.maxBytes ? $0 : nil
            }
            error = nil
            vistaGrafo = resultado.conexiones.isEmpty ? .nodos : .conexiones
            vistaParametros = resultado.parametrosReconocidos.isEmpty && !resultado.parametrosNoReconocidos.isEmpty
                ? .noReconocidos
                : .reconocidos
        case .failure(let fallo):
            informe = nil
            error = fallo.localizedDescription
        }
    }

    // MARK: - Inspector accionable

    /// Origen que indica la persona para el plan de `planificar` de un modelo ausente. El workflow solo
    /// trae el nombre del archivo, así que la app no inventa la fuente: la persona la elige.
    enum OrigenComfyUI: String, CaseIterable, Identifiable, Sendable {
        case huggingFace
        case civitai

        var id: String { rawValue }

        var etiqueta: String {
            switch self {
            case .huggingFace: return "Hugging Face"
            case .civitai: return "Civitai"
            }
        }
    }

    /// Lista curada del backend (solo lectura). Sin ella el inspector no marca nodos y lo dice.
    func cargarListaCurada() async {
        guard listaCurada == nil else { return }
        do {
            let respuesta = try await ejecutor.ejecutar(.comfyuiListaCurada, jsonStdin: nil)
            let detalle = try JSONDecoder().decode(RespuestaListaCuradaComfyUI.self, from: respuesta.datos)
            if case let .fallo(_, mensaje) = detalle.error {
                throw ErrorBackend.fallo(codigo: "lista-curada", mensaje: mensaje)
            }
            let lista = Set(detalle.nodos)
            listaCurada = lista
            errorListaCurada = nil
            if let informe {
                self.informe = InspectorComfyUI.marcarListaCurada(informe, listaCurada: lista)
            }
        } catch {
            errorListaCurada = TextosZona02a.t("zona02a.almaceninspectorcomfyuiswift.003", String(describing: (ErrorLegible.causaEnFrase(error))))
        }
    }

    /// Guarda el workflow importado como plantilla. Solo si el informe está validado; el backend vuelve a
    /// comprobar los nodos y escribe un archivo nuevo en la biblioteca con permisos 0600.
    func guardarComoPlantilla() async {
        guard let informe, informe.validado, let datos = datosOriginales else { return }
        guardandoPlantilla = true
        defer { guardandoPlantilla = false }
        plantillaGuardada = nil
        errorPlantilla = nil
        do {
            let workflow = try JSONSerialization.jsonObject(with: datos, options: [.fragmentsAllowed])
            let base = (informe.nombreArchivo as NSString).deletingPathExtension
            let cuerpo = try JSONSerialization.data(
                withJSONObject: ["nombre": base.isEmpty ? "plantilla" : base, "workflow": workflow],
                options: []
            )
            let respuesta = try await ejecutor.ejecutar(.comfyuiGuardarPlantilla, jsonStdin: cuerpo)
            let detalle = try JSONDecoder().decode(RespuestaGuardarPlantillaComfyUI.self, from: respuesta.datos)
            if case let .fallo(_, mensaje) = detalle.error {
                errorPlantilla = mensaje
                return
            }
            plantillaGuardada = detalle.nombreArchivo
        } catch {
            errorPlantilla = TextosZona02a.t("zona02a.almaceninspectorcomfyuiswift.004", String(describing: (ErrorLegible.causaEnFrase(error))))
        }
    }

    /// Prepara el plan de `planificar` de un modelo ausente con el origen que indica la persona. Devuelve
    /// el plan y su entrada para registrarlo en Descargas; no descarga nada.
    func prepararPlanB2(
        _ modelo: ModeloNombradoComfyUI,
        origen: OrigenComfyUI,
        repo: String,
        revision: String?
    ) async -> (plan: RespuestaPlan, entrada: EntradaPlanCatalogo)? {
        let origenRepo = repo.trimmingCharacters(in: .whitespacesAndNewlines)
        let rev = revision?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !origenRepo.isEmpty else {
            errorPlanB2 = TextosZona02a.t("zona02a.almaceninspectorcomfyuiswift.005", String(describing: (modelo.nombre)))
            return nil
        }
        let revisionUsable = (rev?.isEmpty ?? true) ? nil : rev
        let entrada: EntradaPlanCatalogo = origen == .huggingFace
            ? .hf(repo: origenRepo, revision: revisionUsable, archivo: modelo.nombre)
            : .civitai(modelo: origenRepo, version: revisionUsable, archivo: modelo.nombre)
        preparandoPlanB2 = true
        defer { preparandoPlanB2 = false }
        errorPlanB2 = nil
        do {
            let plan = try await ClienteCatalogo(ejecutor: ejecutor).planificar(entrada)
            return (plan, entrada)
        } catch {
            errorPlanB2 = TextosZona02a.t("zona02a.almaceninspectorcomfyuiswift.006", String(describing: (ErrorLegible.causaEnFrase(error))))
            return nil
        }
    }

    /// Exporta el informe redactado a JSON únicamente si el usuario confirma destino en NSSavePanel.
    func exportarInformeConPanel() {
        guard let informe else { return }
        avisoExportacion = nil
        errorExportacion = nil

        let panel = NSSavePanel()
        panel.title = TextosZona02a.t("zona02a.almaceninspectorcomfyuiswift.007")
        panel.prompt = TextosZona02a.t("zona02a.almaceninspectorcomfyuiswift.012")
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.json]
        let base = (informe.nombreArchivo as NSString).deletingPathExtension
        let nombreSeguro = base.isEmpty ? "workflow" : base
        panel.nameFieldStringValue = "informe-comfyui-\(nombreSeguro).json"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let datos = try InspectorComfyUI.exportarJSON(informe)
            try datos.write(to: url, options: .atomic)
            PermisosBrida.restringir(url, a: 0o600, motivo: TextosZona02a.t("zona02a.almaceninspectorcomfyuiswift.008"))
            avisoExportacion = TextosZona02a.t("zona02a.almaceninspectorcomfyuiswift.009", String(describing: (url.lastPathComponent)))
        } catch {
            errorExportacion = TextosZona02a.t("zona02a.almaceninspectorcomfyuiswift.010", String(describing: (error.localizedDescription)))
        }
    }

    func limpiar() {
        informe = nil
        error = nil
        avisoExportacion = nil
        errorExportacion = nil
    }

    /// Reúne el inventario conocido de Brida (Inventario general + recursos del Estudio) para contrastar modelos.
    static func entradasInventario(app: AlmacenApp, estudio: AlmacenEstudio) -> [EntradaInventarioComfyUI] {
        var vistos = Set<String>()
        var salidas: [EntradaInventarioComfyUI] = []

        if let recursos = estudio.recursos?.recursos {
            for r in recursos where vistos.insert("recurso:\(r.id)").inserted {
                salidas.append(EntradaInventarioComfyUI(
                    id: r.id,
                    nombre: r.nombre,
                    nombreArchivo: r.archivo
                ))
            }
        }

        if let filas = app.inventario.valor {
            for fila in filas where vistos.insert("modelo:\(fila.id)").inserted {
                salidas.append(EntradaInventarioComfyUI(
                    id: fila.id,
                    nombre: fila.modelo.nombreVisible,
                    nombreArchivo: nil
                ))
            }
        }

        return salidas
    }

#if !BRIDA_SIN_CAPTURAS
    // MARK: - Escenarios deterministas solo para capturas (`--seccion=estudio --estudio=comfyui-*`)

    func prepararCaptura(_ escenario: String) {
        guard ArgumentosCaptura.valor("seccion") != nil else { return }
        zona = .archivo
        let inventarioMuestra = [
            EntradaInventarioComfyUI(
                id: "diffusion_models/krea2_turbo_int8_convrot.safetensors",
                nombre: "Krea 2 Turbo",
                nombreArchivo: "krea2_turbo_int8_convrot.safetensors"
            ),
        ]

        switch escenario {
        case "comfyui-vacio":
            limpiar()
        case "comfyui-error":
            if case .failure(let fallo) = InspectorComfyUI.inspeccionar(
                datos: Data(#"{"nodes": ["#.utf8),
                nombreArchivo: "workflow_incompleto.json",
                inventario: inventarioMuestra
            ) {
                limpiar()
                error = fallo.localizedDescription
            }
        case "comfyui-krea2":
            let json = Self.muestraKrea2
            if case .success(let inf) = InspectorComfyUI.inspeccionar(
                datos: Data(json.utf8),
                nombreArchivo: "retrato_krea2_editorial.json",
                inventario: inventarioMuestra
            ) {
                informe = inf
                error = nil
                vistaGrafo = .conexiones
                vistaParametros = .reconocidos
            }
        case "comfyui-parcial":
            let json = Self.muestraParcial
            if case .success(let inf) = InspectorComfyUI.inspeccionar(
                datos: Data(json.utf8),
                nombreArchivo: "workflow_personalizado_v99.json",
                inventario: inventarioMuestra
            ) {
                informe = inf
                error = nil
                vistaGrafo = .nodos
                vistaParametros = .noReconocidos
            }
        case "comfyui-posible":
            let json = Self.muestraPosible
            if case .success(let inf) = InspectorComfyUI.inspeccionar(
                datos: Data(json.utf8),
                nombreArchivo: "workflow_posible_coincidencia.json",
                inventario: inventarioMuestra
            ) {
                informe = inf
                error = nil
                vistaGrafo = .nodos
                vistaParametros = .reconocidos
            }
        case "comfyui-secretos":
            let json = Self.muestraSecretos
            if case .success(let inf) = InspectorComfyUI.inspeccionar(
                datos: Data(json.utf8),
                nombreArchivo: "wf-hf_abc1234567890xyz.json",
                inventario: inventarioMuestra
            ) {
                informe = inf
                error = nil
                vistaGrafo = .nodos
                vistaParametros = .noReconocidos
            }
        case "comfyui-acciones":
            if case .success(let inf) = InspectorComfyUI.inspeccionar(
                datos: Data(Self.muestraAcciones.utf8),
                nombreArchivo: "retrato_editorial_v3.json",
                inventario: inventarioMuestra
            ) {
                informe = listaCurada.map { InspectorComfyUI.marcarListaCurada(inf, listaCurada: $0) } ?? inf
                error = nil
                vistaGrafo = .nodos
                vistaParametros = .reconocidos
            }
        case "comfyui-plantilla":
            if case .success(let inf) = InspectorComfyUI.inspeccionar(
                datos: Data(Self.muestraValidada.utf8),
                nombreArchivo: "retrato_krea2_listo.json",
                inventario: inventarioMuestra
            ) {
                informe = listaCurada.map { InspectorComfyUI.marcarListaCurada(inf, listaCurada: $0) } ?? inf
                error = nil
                vistaGrafo = .nodos
                vistaParametros = .reconocidos
            }
        default:
            break
        }
    }

    /// Workflow con un modelo ausente, una LoRA ausente y un nodo fuera de la lista curada.
    /// `SheetSage2AudioToABC` sí figura en la lista curada; `NodoExternoPersonalizado` no.
    private static let muestraAcciones = """
    {
      "last_node_id": 4,
      "last_link_id": 3,
      "nodes": [
        {"id": 1, "type": "CheckpointLoaderSimple", "title": "Modelo base",
         "widgets_values": ["modelo_xl_ausente_v3.safetensors"], "inputs": [], "outputs": []},
        {"id": 2, "type": "LoraLoader", "title": "LoRA de estilo",
         "widgets_values": ["estilo_editorial_v2.safetensors", 0.8, 0.8], "inputs": [], "outputs": []},
        {"id": 3, "type": "SheetSage2AudioToABC", "title": "Paso curado",
         "widgets_values": [], "inputs": [], "outputs": []},
        {"id": 4, "type": "NodoExternoPersonalizado", "title": "Nodo de terceros",
         "widgets_values": [], "inputs": [], "outputs": []}
      ],
      "links": [],
      "version": 0.4
    }
    """

    /// Workflow listo: modelo presente en el inventario y solo nodos nativos.
    private static let muestraValidada = """
    {
      "last_node_id": 2,
      "last_link_id": 1,
      "nodes": [
        {"id": 1, "type": "UNETLoader", "title": "Modelo base",
         "widgets_values": ["krea2_turbo_int8_convrot.safetensors", "default"], "inputs": [], "outputs": []},
        {"id": 2, "type": "KSampler", "title": "Muestreo",
         "widgets_values": [42, "fixed", 8, 1.0, "euler", "simple", 1], "inputs": [], "outputs": []}
      ],
      "links": [],
      "version": 0.4
    }
    """

    private static let muestraKrea2 = """
    {
      "last_node_id": 11,
      "last_link_id": 11,
      "version": 0.4,
      "nodes": [
        { "id": 1, "type": "UNETLoader", "title": "Krea 2 Turbo", "inputs": [], "outputs": [{"name":"MODEL","type":"MODEL","links":[1]}], "widgets_values": ["krea2_turbo_int8_convrot.safetensors", "default"] },
        { "id": 10, "type": "LoraLoaderModelOnly", "title": "LoRA Detalle", "inputs": [{"name":"model","type":"MODEL","link":1}], "outputs": [{"name":"MODEL","type":"MODEL","links":[2]}], "widgets_values": ["krea2_detalle_fino.safetensors", 0.75] },
        { "id": 2, "type": "CLIPLoader", "title": "Codificador de texto", "inputs": [], "outputs": [{"name":"CLIP","type":"CLIP","links":[3]}], "widgets_values": ["qwen3vl_4b_fp8_scaled.safetensors", "krea2"] },
        { "id": 3, "type": "VAELoader", "inputs": [], "outputs": [{"name":"VAE","type":"VAE","links":[4]}], "widgets_values": ["qwen_image_vae.safetensors"] },
        { "id": 4, "type": "CLIPTextEncode", "title": "Prompt positivo", "inputs": [{"name":"clip","type":"CLIP","link":3}], "outputs": [{"name":"CONDITIONING","type":"CONDITIONING","links":[5,6]}], "widgets_values": ["retrato editorial con luz lateral, 85mm, detalle nítido"] },
        { "id": 5, "type": "ConditioningZeroOut", "inputs": [{"name":"conditioning","type":"CONDITIONING","link":6}], "outputs": [{"name":"CONDITIONING","type":"CONDITIONING","links":[7]}], "widgets_values": [] },
        { "id": 6, "type": "EmptyLatentImage", "inputs": [], "outputs": [{"name":"LATENT","type":"LATENT","links":[8]}], "widgets_values": [1024, 1024, 1] },
        { "id": 7, "type": "KSampler", "inputs": [{"name":"model","type":"MODEL","link":2},{"name":"positive","type":"CONDITIONING","link":5},{"name":"negative","type":"CONDITIONING","link":7},{"name":"latent_image","type":"LATENT","link":8}], "outputs": [{"name":"LATENT","type":"LATENT","links":[9]}], "widgets_values": [42198472, "fixed", 8, 1.0, "euler", "simple", 1.0] },
        { "id": 8, "type": "VAEDecode", "inputs": [{"name":"samples","type":"LATENT","link":9},{"name":"vae","type":"VAE","link":4}], "outputs": [{"name":"IMAGE","type":"IMAGE","links":[10]}], "widgets_values": [] },
        { "id": 9, "type": "SaveImage", "inputs": [{"name":"images","type":"IMAGE","link":10}], "outputs": [], "widgets_values": ["brida_krea2"] }
      ],
      "links": [
        [1, 1, 0, 10, 0, "MODEL"],
        [2, 10, 0, 7, 0, "MODEL"],
        [3, 2, 0, 4, 0, "CLIP"],
        [4, 3, 0, 8, 1, "VAE"],
        [5, 4, 0, 7, 1, "CONDITIONING"],
        [6, 4, 0, 5, 0, "CONDITIONING"],
        [7, 5, 0, 7, 2, "CONDITIONING"],
        [8, 6, 0, 7, 3, "LATENT"],
        [9, 7, 0, 8, 0, "LATENT"],
        [10, 8, 0, 9, 0, "IMAGE"]
      ]
    }
    """

    private static let muestraParcial = """
    {
      "last_node_id": 4,
      "last_link_id": 3,
      "version": 99.4,
      "nodes": [
        { "id": 1, "type": "CheckpointLoaderSimple", "inputs": [], "outputs": [{"name":"MODEL","type":"MODEL","links":[1]}], "widgets_values": ["/Users/<usuario>/privado/flux1-dev.safetensors"] },
        { "id": 2, "type": "LoadImage", "inputs": [], "outputs": [{"name":"IMAGE","type":"IMAGE","links":[2]}], "widgets_values": ["/Users/<usuario>/Pictures/ref.png", "image"] },
        { "id": 3, "type": "MyCustomSuperSampler", "title": "Sampler comunitario", "inputs": [{"name":"model","type":"MODEL","link":1},{"name":"image","type":"IMAGE","link":2}], "outputs": [{"name":"IMAGE","type":"IMAGE","links":[3]}], "widgets_values": ["hf_abcdefghijklmnopqrstuvwxyz123456", 42] },
        { "id": 4, "type": "ComfyUI_MagicDetailer", "inputs": [{"name":"image","type":"IMAGE","link":3}], "outputs": [], "widgets_values": ["ultra_detail_x4.pth", 0.65] }
      ],
      "links": [
        [1, 1, 0, 3, 0, "MODEL"],
        [2, 2, 0, 3, 1, "IMAGE"],
        [3, 3, 0, 4, 0, "IMAGE"]
      ]
    }
    """

    /// Mismo nombre de archivo base que el inventario pero otra extensión: «Posible coincidencia».
    private static let muestraPosible = """
    {
      "last_node_id": 2,
      "last_link_id": 1,
      "version": 0.4,
      "nodes": [
        { "id": 1, "type": "CheckpointLoaderSimple", "title": "Checkpoint candidato", "inputs": [], "outputs": [{"name":"MODEL","type":"MODEL","links":[1]}], "widgets_values": ["krea2_turbo_int8_convrot.gguf"] },
        { "id": 2, "type": "LoraLoader", "title": "LoRA", "inputs": [{"name":"model","type":"MODEL","link":1}], "outputs": [], "widgets_values": ["barfoo.safetensors", 0.75, 0.8] }
      ],
      "links": [[1, 1, 0, 2, 0, "MODEL"]]
    }
    """

    /// Secretos en campos raros y anidados: todo se muestra redactado.
    private static let muestraSecretos = """
    {
      "last_node_id": 2,
      "last_link_id": 1,
      "version": "1.0-hf_abc1234567890xyz",
      "nodes": [
        { "id": 1, "type": "CheckpointLoaderSimple", "title": "~/Privado/Checkpoint", "inputs": [], "outputs": [{"name":"MODEL","type":"MODEL","links":[1]}], "widgets_values": ["/mnt/modelos/secretos/flux1-dev.safetensors"],
          "extra": { "webhook": "https://usuario:claveSecreta456@hooks.example.com/notify", "notas": "sk-proj-ABCDEFGH1234567890XYZ" } },
        { "id": 2, "type": "NodoPersonalizado_sk-aaaaaaaaaaaaaaaa", "inputs": [{"name":"model","type":"MODEL","link":1,"opciones":{"token":"token-sintetico-1","ruta":"C:/Users/<usuario>/secreto.txt"}}], "outputs": [], "widgets_values": ["Bearer TokenSuperSecreto123456", "../secretos/clave.pem"] }
      ],
      "links": [[1, 1, 0, 2, 0, "/data/enlaces/tipo_secreto.txt"]],
      "extra": { "token": "hf_zxcvbnmasdfghjkl123456", "ruta": "/root/oculto/workflow.json", "anidado": {"mas": {"api_key": "sk-qwertyuiopasdfgh123456"}} },
      "webhook_privado": "https://usuario:clave@ejemplo.com/aviso"
    }
    """
#endif
}

// portabilidad: fixture sintético — valores de mentira para las pruebas de redacción.

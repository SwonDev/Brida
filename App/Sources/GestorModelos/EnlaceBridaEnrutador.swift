//
//  EnlaceBridaEnrutador.swift — enrutado de enlaces brida://
//
//  Decodifica un enlace válido y lo lleva a la navegación existente:
//  sección elegida, búsqueda (panel), ficha de modelo, generación o chat.
//  El permiso de los discos lo da macOS: ese enlace abre Ajustes del Sistema.
//  No tiene efectos si el enlace se rechaza.
//

import AppKit
import GestorModelosCore

/// Enrutado de enlaces brida:// a la navegación existente.
@MainActor
enum EnlaceBridaEnrutador {
    static func enrutar(_ texto: String, estado: EstadoSecciones, panel: PanelGlobal,
                        gestor: GestorVentanasFicha? = nil, preferencias: PreferenciasApp? = nil,
                        arreglar: (String) -> Void = { _ in },
                        abrirAjustesDelSistema: (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        if let permiso = DestinoAviso.permisoDiscos.enlace, texto == permiso.absoluteString {
            abrirAjustesDelSistema(permiso)
            return
        }
        guard case .success(let destino) = EnlaceBrida.parsear(texto) else { return }
        switch destino {
        case .seccion(let seccion):
            estado.seleccionar(seccion)
        case .controlUI(let seccion, let consulta, let pestana):
            estado.solicitarControl(seccion: seccion.id, consulta: consulta, pestana: pestana)
            estado.seleccionar(seccion)
        case .modelo(let id):
            // Abre la ficha concreta, no solo la sección.
            gestor?.abrir(IdFichaModelo(origen: .inventario, id: id))
            estado.seleccionar(Seccion.inventario)
        case .generacion(let id, let tipo):
            // El resultado de Spotlight abre la ficha de la generación.
            guard let galeria = Seccion.todasPorId["galeria"] else { return }
            let pestana = tipo.flatMap { PestanaGaleria.deTipoDeReferencia($0)?.rawValue }
            estado.solicitarControl(seccion: galeria.id,
                                    consulta: ReferenciaControlGaleria.consulta(jobId: id),
                                    pestana: pestana)
            estado.seleccionar(galeria)
        case .chat(let id):
            // Abre la conversación concreta en el Asistente.
            guard let uuid = UUID(uuidString: id) else { return }
            estado.abrirAsistente(.vision)
            AperturaChatBrida.abrir(id: uuid)
        case .lora:
            // Las LoRA viven en el Estudio de imagen.
            guard let estudio = Seccion.todasPorId["estudio"] else { return }
            estado.solicitarControl(seccion: estudio.id, pestana: "imagen")
            estado.seleccionar(estudio)
        case .buscar(let consulta):
            panel.consulta = consulta
            panel.abrir()
        case .avisos:
            guard let actividad = Seccion.todasPorId["actividad"] else { return }
            estado.solicitarControl(seccion: actividad.id, pestana: VistaActividad.pestanaAvisos)
            estado.seleccionar(actividad)
        case .trabajar(let modelo, let carpeta, let encargo):
            estado.abrirTrabajar(PeticionTrabajar(modelo: modelo, carpeta: carpeta.map { URL(filePath: $0, directoryHint: .isDirectory) },
                                                  encargo: encargo), origen: .fuera)
        case .sesionTrabajar(let id):
            estado.abrirTrabajar(sesion: id)
        case .tareasTrabajar:
            estado.abrirTareas()
        case .arreglar(let instancia):
            arreglar(instancia)
        case .comando(let id):
            guard let preferencias else { return }
            _ = ejecutarComandoUI(id, estado: estado, preferencias: preferencias, panel: panel)
        }
    }
}
